#!/bin/bash
# shellcheck shell=bash
# Runs in the driver image (host network): drives a real OIDC authorization
# code flow against the fixture the way a browser would:
#   Quantum login initiation -> Pocket ID authorize -> one-time login code
#   -> consent -> callback -> authenticated Quantum session.
#
# Pocket ID is passkey-only; the admin-minted one-time login code (the same
# "Login code" action the admin UI offers) is its scriptable sign-in seam.
# Codes are single-use, so every run mints a fresh one.
#
# Env: USERNAME (fixture user), EXPECT=success|denied, STATIC_API_KEY,
#      QUANTUM_URL, POCKET_ID_URL (defaults: the fixture addresses).
set -euo pipefail
Q=${QUANTUM_URL:-http://localhost:8080}
P=${POCKET_ID_URL:-http://localhost:1411}
EXPECT=${EXPECT:-success}
JAR_Q=$(mktemp) JAR_P=$(mktemp)
trap 'rm -f "$JAR_Q" "$JAR_P" /tmp/flow-h /tmp/flow-body' EXIT

fail() { echo "FLOW FAIL: $*" >&2; exit 1; }
step() { echo "flow: $*" >&2; }

req() { # req <jar> <url> [curl args...] — sets CODE, LOC; body in /tmp/flow-body
  local jar=$1 url=$2; shift 2
  CODE=$(curl -s -o /tmp/flow-body -D /tmp/flow-h -w '%{http_code}' -c "$jar" -b "$jar" "$@" "$url") \
    || fail "request failed: $url"
  LOC=$(awk 'BEGIN{IGNORECASE=1} /^Location:/{sub(/\r$/,"",$2); print $2}' /tmp/flow-h)
}

api() { # api <method> <path> [json] — Pocket ID admin API with the static key
  local args=(-sS -X "$1" -H "X-API-Key: $STATIC_API_KEY")
  if [ $# -ge 3 ]; then args+=(-H 'Content-Type: application/json' -d "$3"); fi
  curl "${args[@]}" "$P/api$2"
}

denied_ok() { # denied_ok <how the refusal showed up> — EXPECT=denied reached its goal
  req "$JAR_Q" "$Q/api/users"
  [ "$CODE" != 200 ] || fail "denied user got HTTP 200 from the Quantum admin API"
  echo "FLOW OK (denied): user outside allowedGroups was refused ($1)"
  exit 0
}

# 0. Mint a fresh one-time login code for the test user.
USERID=$(api GET "/admin/users?search=$USERNAME" | jq -r --arg n "$USERNAME" \
  'first(.data[] | select(.username == $n) | .id) // empty')
[ -n "$USERID" ] || fail "user $USERNAME not found in the test Pocket ID"
TOKEN=$(api POST "/admin/users/$USERID/one-time-access-token" '{"ttl":"5m"}' | jq -r .token)
[ -n "$TOKEN" ] && [ "$TOKEN" != null ] || fail "could not mint a login code for $USERNAME"
step "minted login code for $USERNAME"

# 1. Login initiation: Quantum redirects to Pocket ID's authorize endpoint
#    (the SPA at / triggers this client-side; the API endpoint is the
#    scriptable seam).
req "$JAR_Q" "$Q/api/auth/oidc/login"
[ "$CODE" = 302 ] || fail "login initiation returned HTTP $CODE, expected 302"
case $LOC in "$P"/authorize?*) ;; *) fail "redirect does not go to Pocket ID /authorize: $LOC";; esac
AUTHORIZE=$LOC
step "quantum redirects to pocket id authorize"

# 2. A client misconfiguration (e.g. PKCE required but never sent) shows up
#    here as an error redirect instead of the sign-in page.
req "$JAR_P" "$AUTHORIZE"
case $LOC in *"error="*) fail "Pocket ID rejected the authorize request: $LOC";; esac

# 3. Sign in with the one-time login code.
req "$JAR_P" "$P/api/one-time-access-token" -X POST -H 'Content-Type: application/json' \
  -d "{\"token\":\"$TOKEN\"}"
[ "$CODE" = 200 ] || fail "login code exchange returned HTTP $CODE: $(head -c 200 /tmp/flow-body)"
step "signed in as $USERNAME"

# 4. Authorize with the session and follow the redirects the way a browser
#    would: through the interaction (consent) steps until Pocket ID redirects
#    back to Quantum — or refuses (a user outside the client's allowedGroups),
#    as an error redirect or a 403 at the interaction complete step, depending
#    on the Pocket ID version.
req "$JAR_P" "$AUTHORIZE"
REDIRECT=""
for _ in 1 2 3 4 5 6; do
  case $LOC in /*) LOC=$P$LOC;; esac   # Pocket ID redirects relative
  case $LOC in
    *interaction/error*|*"error="*)
      if [ "$EXPECT" = denied ]; then
        denied_ok "$LOC"
      fi
      fail "Pocket ID refused the authorize request: $LOC"
      ;;
    "$Q"/*)
      REDIRECT=$LOC; break
      ;;
    "$P"/interaction?interaction=*)
      ID=${LOC##*interaction=}
      req "$JAR_P" "$P/api/oidc/interactions/$ID"
      [ "$CODE" = 200 ] || fail "get interaction returned HTTP $CODE"
      STEP=$(jq -r '.currentStep // empty' /tmp/flow-body)
      [ -n "$STEP" ] || fail "interaction $ID has no current step"
      req "$JAR_P" "$P/api/oidc/interactions/$ID/complete" -X POST -H 'Content-Type: application/json' \
        -d "{\"step\":\"$STEP\"}"
      # Newer Pocket ID v3 images refuse a user outside the client's
      # allowedGroups here with a 403 API error instead of an error redirect.
      if [ "$CODE" = 403 ] && jq -e '.code == "oidc_access_denied"' /tmp/flow-body >/dev/null 2>&1; then
        if [ "$EXPECT" = denied ]; then
          denied_ok "HTTP 403 oidc_access_denied at interaction step $STEP"
        fi
        fail "Pocket ID denied interaction step $STEP: $(head -c 200 /tmp/flow-body)"
      fi
      [ "$CODE" = 200 ] || fail "complete step $STEP returned HTTP $CODE: $(head -c 200 /tmp/flow-body)"
      step "completed interaction step $STEP"
      LOC=$(jq -r '.redirectUrl // empty' /tmp/flow-body)
      [ -n "$LOC" ] || fail "completing step $STEP produced no redirect"
      ;;
    "$P"/authorize?*)
      req "$JAR_P" "$LOC"
      ;;
    *) fail "unexpected redirect (HTTP $CODE): $LOC";;
  esac
done
[ -n "$REDIRECT" ] || fail "flow did not reach the client callback"

if [ "$EXPECT" = denied ]; then
  # Reached only if the refusal did not come as an error redirect or a 403
  # above: a user outside the client's allowedGroups must never receive a
  # code and never get a Quantum session.
  case $REDIRECT in *"code="*) fail "Pocket ID issued a code to a user outside allowedGroups";; esac
  denied_ok "no authorization code issued"
fi

case $REDIRECT in *"code="*) ;; *) fail "redirect carries no authorization code: $REDIRECT";; esac

# 5. Callback: Quantum exchanges the code server-side and sets its session.
req "$JAR_Q" "$REDIRECT"
case $LOC in /*) LOC=$Q$LOC;; esac   # Quantum redirects relative, too
case $LOC in "$Q/"*) ;; *) fail "callback did not redirect to Quantum: HTTP $CODE $LOC";; esac
step "callback accepted, quantum session established"

# 6. Authenticated visit.
req "$JAR_Q" "$Q/"
[ "$CODE" = 200 ] || fail "authenticated GET / returned HTTP $CODE"

# 7. Admin rights: adminGroup maps the Pocket ID group to Quantum admin.
req "$JAR_Q" "$Q/api/users"
[ "$CODE" = 200 ] || fail "admin API returned HTTP $CODE — adminGroup mapping broken?"
echo "FLOW OK: signed in through Pocket ID, session established, admin rights present"
