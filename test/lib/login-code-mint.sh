#!/bin/bash
# shellcheck shell=bash
# Runs on the test server (test/run.sh): mint a Pocket
# ID one-time login code through the admin API — the same "Login code" action
# the admin UI offers — and print it. The code is single-use; it is entered on
# the login page's code alternative (POCKET_ID_URL/login/alternative/code).
#
# Env: POCKET_ID_URL, POCKET_ID_ADMIN_URL, STATIC_API_KEY (required), USERNAME (default
# quantum-test), TTL (default 30m), REDIRECT (optional raw redirect target of
# the sign-in page, e.g. /interaction?interaction=<id> from the browser
# address bar; URL-encoded here).
# stdout: the code only, so the script is scriptable. stderr: hints.
set -euo pipefail
P=${POCKET_ID_URL:?POCKET_ID_URL not set}
KEY=${STATIC_API_KEY:?STATIC_API_KEY not set}
USERNAME=${USERNAME:-quantum-test}
TTL=${TTL:-30m}
REDIRECT=${REDIRECT:-}

api() { # api <method> <path> [json] — admin API with the static key
  local args=(-sS -X "$1" -H "X-API-Key: $KEY")
  [ $# -ge 3 ] && args+=(-H 'Content-Type: application/json' -d "$3")
  curl "${args[@]}" "$POCKET_ID_ADMIN_URL/api$2"
}

USERID=$(api GET "/admin/users?search=$USERNAME" | jq -r --arg n "$USERNAME" \
  'first(.data[] | select(.username == $n) | .id) // empty')
[ -n "$USERID" ] || { echo "login-code: user '$USERNAME' not found (seeded users: quantum-test, outsider)" >&2; exit 1; }

CODE=$(api POST "/admin/users/$USERID/one-time-access-token" "{\"ttl\":\"$TTL\"}" | jq -r .token)
[ -n "$CODE" ] && [ "$CODE" != null ] || { echo "login-code: minting failed for $USERNAME" >&2; exit 1; }

echo "login-code: code for $USERNAME (ttl $TTL, single-use): $CODE" >&2
echo "login-code: enter it at $P/login/alternative/code" >&2
if [ -n "$REDIRECT" ]; then
  enc=$(jq -rn --arg r "$REDIRECT" '$r | @uri')
  echo "login-code: full link: $P/login/alternative/code?redirect=$enc" >&2
fi
printf '%s\n' "$CODE"
