#!/bin/bash
# shellcheck shell=bash
# Host-side prestart hook for immich-server, run by test/lib/quadlet-up.sh
# before every start, once the volume sources exist. Env from quadlet-up.sh:
# STATE, NAME, PROD_PORT, FINAL_PORT, REMAP (unused here — the listen port
# remap is the TEST_LISTEN_ENV=IMMICH_PORT hint in hints/immich-server.env;
# immich-healthcheck reads the same env, so the health check follows).
#
# Patches the state-dir copy of etc/immich/immich-config.json (already
# URL-rewritten by quadlet-up.sh), two oauth settings:
# - autoRegister: production deliberately disables auto-registration (users
#   are created by hand, see docs/features.md), but a fresh ephemeral test
#   instance has no users, so every sign-in would fail with "OAuth
#   authentication failed". Test mode flips it to true so fixture users are
#   created on first sign-in; roleClaim still maps their Pocket ID group to
#   the Immich role.
# - allowInsecureRequests: the fixture Pocket ID is plain HTTP on localhost
#   (production is HTTPS), and immich's OIDC discovery refuses http issuers
#   without it (openid-client's allowInsecureRequests; immich v3 has no
#   env-var override for config values — both verified against the image).
# Dies loudly when the repo config no longer has the expected shape.
set -euo pipefail

CONFIG=$STATE/etc/immich/immich-config.json
[ -f "$CONFIG" ] || { echo "prestart[immich-server]: no config copy at $CONFIG" >&2; exit 1; }

sed -i 's/"autoRegister": false/"autoRegister": true/' "$CONFIG"
if ! grep -q '"allowInsecureRequests"' "$CONFIG"; then
  sed -i 's/"autoRegister": true/"autoRegister": true,\n    "allowInsecureRequests": true/' "$CONFIG"
fi
if ! grep -q '"autoRegister": true' "$CONFIG" || ! grep -q '"allowInsecureRequests": true' "$CONFIG"; then
  echo "prestart[immich-server]: unexpected oauth shape in $CONFIG — the repo config changed, adjust this hook" >&2
  exit 1
fi
echo "prestart[immich-server]: $CONFIG oauth.autoRegister -> true, oauth.allowInsecureRequests -> true (fresh instance, http fixture issuer)" >&2
