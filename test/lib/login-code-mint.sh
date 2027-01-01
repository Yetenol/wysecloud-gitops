#!/bin/bash
# shellcheck shell=bash
# Runs in the driver image (invoked by test/lib/login-code.sh): mint a Pocket
# ID one-time login code through the admin API — the same "Login code" action
# the admin UI offers — and print it. The code is single-use; the sign-in link
# opens the login page's code alternative with the code already filled in
# (POCKET_ID_URL/login/alternative/code?code=...) and submits it on a click.
#
# Env: POCKET_ID_URL, STATIC_API_KEY (required), USERNAME (default
# quantum-test), TTL (default 30m), REDIRECT (optional raw redirect target of
# the sign-in page, e.g. /interaction?interaction=<id> from the browser
# address bar; must stay on the Pocket ID origin, URL-encoded here),
# PRINT_LINK=1 (stdout carries the full sign-in link instead of the bare code).
# stdout: the code only (or the full link with PRINT_LINK=1), so the script is
# scriptable. stderr: hints, including the ready-to-open sign-in link.
set -euo pipefail
P=${POCKET_ID_URL:?POCKET_ID_URL not set}
KEY=${STATIC_API_KEY:?STATIC_API_KEY not set}
USERNAME=${USERNAME:-quantum-test}
TTL=${TTL:-30m}
REDIRECT=${REDIRECT:-}

api() { # api <method> <path> [json] — admin API with the static key
  local args=(-sS -X "$1" -H "X-API-Key: $KEY")
  [ $# -ge 3 ] && args+=(-H 'Content-Type: application/json' -d "$3")
  curl "${args[@]}" "$P/api$2"
}

USERID=$(api GET "/admin/users?search=$USERNAME" | jq -r --arg n "$USERNAME" \
  'first(.data[] | select(.username == $n) | .id) // empty')
[ -n "$USERID" ] || { echo "login-code: user '$USERNAME' not found (seeded users: quantum-test, outsider)" >&2; exit 1; }

CODE=$(api POST "/admin/users/$USERID/one-time-access-token" "{\"ttl\":\"$TTL\"}" | jq -r .token)
[ -n "$CODE" ] && [ "$CODE" != null ] || { echo "login-code: minting failed for $USERNAME" >&2; exit 1; }

# The sign-in page takes the code prefilled from the link (?code=) and submits
# it only on a click, so a scanner opening the link cannot burn the code.
LINK="$P/login/alternative/code?code=$(jq -rn --arg c "$CODE" '$c | @uri')"
if [ -n "$REDIRECT" ]; then
  LINK="$LINK&redirect=$(jq -rn --arg r "$REDIRECT" '$r | @uri')"
fi

echo "login-code: code for $USERNAME (ttl $TTL, single-use): $CODE" >&2
echo "login-code: sign-in link (code prefilled, click to submit): $LINK" >&2
if [ "${PRINT_LINK:-}" = 1 ]; then
  printf '%s\n' "$LINK"
else
  printf '%s\n' "$CODE"
fi
