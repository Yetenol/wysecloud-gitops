#!/bin/bash
# shellcheck shell=bash
# Mint a Pocket ID one-time login code for browser sign-in against the local
# fixture. Prints the code on stdout (scriptable: CODE=$(bash test/lib/login-code.sh),
# or the full sign-in link with PRINT_LINK=1 in the environment); hints and the
# ready-to-open sign-in link go to stderr. The code is single-use — the link
# opens the login page's code alternative with the code already filled in
# (POCKET_ID_URL/login/alternative/code?code=..., the page you reach from the
# login screen via "sign in with a code") and submits it on a click.
#
# Usage: bash test/lib/login-code.sh [username] [ttl] [redirect]
#   username  fixture user (default: quantum-test; also seeded: outsider)
#   ttl       code lifetime (default: 30m)
#   redirect  optional redirect target of the sign-in page, e.g. the
#             /interaction?interaction=<id> path from the browser address bar
#             during an OIDC sign-in; must stay on the Pocket ID origin and is
#             URL-encoded into the link
#   PRINT_LINK=1 env  stdout carries the full sign-in link instead of the code
#
# Requires the fixture to be up (bash test/lib/run.sh <name>, or
# bash test/lib/fixture.sh up). The minting runs in the driver image, so the
# host needs only podman. Invoked through bash: the scripts are not tracked
# executable (the bit does not survive a Windows working copy).
# Honors WYSE_TEST_ID and STATE like the other test/lib scripts.
set -euo pipefail
USERNAME=${1:-quantum-test}
TTL=${2:-30m}
REDIRECT=${3:-}
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
STATE=${STATE:-${TMPDIR:-/tmp}/wysecloud-gitops-test${WYSE_TEST_ID:+-$WYSE_TEST_ID}}
DRIVER_IMAGE=localhost/wysecloud-test-driver${WYSE_TEST_ID:+:$WYSE_TEST_ID}

die() { echo "login-code: $*" >&2; exit 1; }

case ${WYSE_TEST_ID:-} in
  '') ;;
  *[!a-z0-9-]*) die "WYSE_TEST_ID must be lowercase letters, digits and dashes (got: $WYSE_TEST_ID)";;
esac
[ -f "$STATE/state.env" ] \
  || die "fixture not up — start it with: bash test/lib/run.sh <name> (or bash test/lib/fixture.sh up)"
# shellcheck source=/dev/null
source "$STATE/state.env"

podman run --rm --network host \
  -v "$REPO":/pwd:ro,z \
  -e POCKET_ID_URL="$POCKET_ID_URL" -e STATIC_API_KEY="$STATIC_API_KEY" \
  -e USERNAME="$USERNAME" -e TTL="$TTL" -e REDIRECT="$REDIRECT" \
  -e PRINT_LINK="${PRINT_LINK:-}" \
  "$DRIVER_IMAGE" bash /pwd/test/lib/login-code-mint.sh
