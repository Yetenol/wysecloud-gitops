#!/bin/bash
# shellcheck shell=bash
# Runs in the driver image (host network): drives a real OIDC authorization
# code flow with PKCE from Miniflux through the fixture Pocket ID, the way a
# browser would:
#   Miniflux login initiation -> Pocket ID authorize (S256 challenge)
#   -> one-time login code -> consent -> callback -> authenticated session.
#
# Pocket ID is passkey-only; the admin-minted one-time login code (the same
# "Login code" action the admin UI offers) is its scriptable sign-in seam.
# Codes are single-use, so every run mints a fresh one.
#
# Miniflux specifics (verified against the image in miniflux.container):
# - the login page links to /oauth2/oidc/redirect, which 302s to Pocket ID's
#   /authorize with a code_challenge (pkceEnabled: true in miniflux.json)
# - the callback sets the MinifluxSessionID cookie and redirects to /unread;
#   an authenticated GET / also 302s to /unread
# - Pocket ID remembers the consent per client after the first grant
#
# Env: USERNAME (fixture user, default quantum-test), STATIC_API_KEY,
#      MINIFLUX_URL, POCKET_ID_URL (defaults: the fixture addresses).
set -euo pipefail
M=${MINIFLUX_URL:-http://localhost:8080}
P=${POCKET_ID_URL:-http://localhost:1411}
USERNAME=${USERNAME:-quantum-test}
JAR_M=$(mktemp) JAR_P=$(mktemp)
trap 'rm -f "$JAR_M" "$JAR_P" /tmp/flow-h /tmp/flow-body' EXIT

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

# 0. Mint a fresh one-time login code for the test user.
USERID=$(api GET "/admin/users?search=$USERNAME" | jq -r --arg n "$USERNAME" \
  'first(.data[] | select(.username == $n) | .id) // empty')
[ -n "$USERID" ] || fail "user $USERNAME not found in the test Pocket ID"
TOKEN=$(api POST "/admin/users/$USERID/one-time-access-token" '{"ttl":"5m"}' | jq -r .token)
[ -n "$TOKEN" ] && [ "$TOKEN" != null ] || fail "could not mint a login code for $USERNAME"
step "minted login code for $USERNAME"

# 1. Login initiation: the sign-in page links to /oauth2/oidc/redirect, which
#    redirects to Pocket ID's authorize endpoint with a PKCE S256 challenge
#    (pkceEnabled: true in etc/pocket-id/clients/miniflux.json).
req "$JAR_M" "$M/"
grep -q '<title>Sign In' /tmp/flow-body || fail "expected the Miniflux sign-in page"
req "$JAR_M" "$M/oauth2/oidc/redirect"
[ "$CODE" = 302 ] || fail "login initiation returned HTTP $CODE, expected 302"
case $LOC in "$P"/authorize?*) ;; *) fail "redirect does not go to Pocket ID /authorize: $LOC";; esac
case $LOC in *code_challenge=*S256*) ;; *) fail "no PKCE S256 challenge in: $LOC";; esac
AUTHORIZE=$LOC
step "miniflux redirects to pocket id authorize (PKCE S256)"

# 2. Sign in with the one-time login code.
req "$JAR_P" "$P/api/one-time-access-token" -X POST -H 'Content-Type: application/json' \
  -d "{\"token\":\"$TOKEN\"}"
[ "$CODE" = 200 ] || fail "login code exchange returned HTTP $CODE: $(head -c 200 /tmp/flow-body)"
step "signed in as $USERNAME"

# 3. Authorize with the session and follow the redirects the way a browser
#    would: through the interaction (consent) steps until Pocket ID redirects
#    back to Miniflux.
req "$JAR_P" "$AUTHORIZE"
case $LOC in *"error="*) fail "Pocket ID rejected the authorize request: $LOC";; esac
REDIRECT=""
for _ in 1 2 3 4 5 6; do
  case $LOC in /*) LOC=$P$LOC;; esac   # Pocket ID redirects relative
  case $LOC in
    *interaction/error*|*"error="*) fail "Pocket ID refused the authorize request: $LOC";;
    "$M"/*) REDIRECT=$LOC; break;;
    "$P"/interaction?interaction=*)
      ID=${LOC##*interaction=}
      req "$JAR_P" "$P/api/oidc/interactions/$ID"
      [ "$CODE" = 200 ] || fail "get interaction returned HTTP $CODE"
      STEP=$(jq -r '.currentStep // empty' /tmp/flow-body)
      [ -n "$STEP" ] || fail "interaction $ID has no current step"
      req "$JAR_P" "$P/api/oidc/interactions/$ID/complete" -X POST -H 'Content-Type: application/json' \
        -d "{\"step\":\"$STEP\"}"
      [ "$CODE" = 200 ] || fail "complete step $STEP returned HTTP $CODE: $(head -c 200 /tmp/flow-body)"
      step "completed interaction step $STEP"
      LOC=$(jq -r '.redirectUrl // empty' /tmp/flow-body)
      [ -n "$LOC" ] || fail "completing step $STEP produced no redirect"
      ;;
    "$P"/authorize?*) req "$JAR_P" "$LOC";;
    *) fail "unexpected redirect (HTTP $CODE): $LOC";;
  esac
done
[ -n "$REDIRECT" ] || fail "flow did not reach the client callback"
case $REDIRECT in *"code="*) ;; *) fail "redirect carries no authorization code: $REDIRECT";; esac

# 4. Callback: Miniflux exchanges the code server-side (with the PKCE verifier
#    from its session cookie) and sets its session.
req "$JAR_M" "$REDIRECT"
case $LOC in /*) LOC=$M$LOC;; esac   # Miniflux redirects relative, too
case $LOC in "$M/unread"*) ;; *) fail "callback did not redirect to /unread: HTTP $CODE $LOC";; esac
step "callback accepted, miniflux session established"

# 5. Authenticated visit: /unread answers 200 and is not the sign-in page.
req "$JAR_M" "$LOC"
[ "$CODE" = 200 ] || fail "authenticated GET /unread returned HTTP $CODE"
if grep -q '<title>Sign In' /tmp/flow-body; then fail "still on the sign-in page after callback"; fi
echo "FLOW OK: signed in through Pocket ID (PKCE), Miniflux session established"
