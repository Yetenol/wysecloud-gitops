#!/bin/bash
# shellcheck shell=bash
# Runs in the driver image: creates the test users in the test Pocket ID
# through its admin API — the same API wysecloud-pocket-id-apply uses.
#   quantum-test: member of "admins" (the backups client's allowedGroups),
#     email verified — may sign in and gets Quantum admin rights.
#   outsider:     member of "users" only — Pocket ID must refuse the sign-in.
set -euo pipefail
P=${POCKET_ID_URL:-http://localhost:1411}
API="$P/api/admin"
KEY="X-API-Key: $STATIC_API_KEY"

api() { # api <method> <path> [json] — fatal on non-2xx, prints the body
  local args=(-sS -X "$1" -H "$KEY")
  if [ $# -ge 3 ]; then args+=(-H 'Content-Type: application/json' -d "$3"); fi
  local out code
  out=$(curl "${args[@]}" -w '\n%{http_code}' "$API$2")
  code=${out##*$'\n'}
  [[ $code == 2* ]] || { echo "seed: $1 $2: HTTP $code: ${out%$'\n'*}" >&2; exit 1; }
  printf '%s' "${out%$'\n'*}"
}

group_id() {
  api GET "/user-groups?search=$1" \
    | jq -r --arg n "$1" 'first(.data[] | select(.name == $n) | .id) // empty'
}

make_user() { # make_user <username> <group>
  local username=$1 group=$2 uid gid
  uid=$(api POST /users "{\"username\":\"$username\",\"email\":\"$username@example.invalid\",\"firstName\":\"Test\",\"lastName\":\"User\"}" | jq -r .id)
  gid=$(group_id "$group")
  [ -n "$gid" ] || { echo "seed: group $group not found (apply step failed?)" >&2; exit 1; }
  api PUT "/users/$uid/user-groups" "{\"userGroupIds\":[\"$gid\"]}" >/dev/null
  api PATCH "/users/$uid" '{"emailVerified":true}' >/dev/null
  echo "seed: $username in group $group"
}

make_user quantum-test admins
make_user outsider users
