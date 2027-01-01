#!/bin/bash
# shellcheck shell=bash
# Runs in the driver image (repo at /pwd ro, state dir rw at its host path —
# quadlet-up.sh's driver mounts it there and passes STATE/DATA/
# WYSE_TEST_PORT_OFFSET in the env): the
# test-mode run of wysecloud-jellyfin-apply.service, invoked by
# test/lib/quadlet-up.sh once the jellyfin stack is healthy (the quadlet's
# Wants=wysecloud-jellyfin-apply.service is deferred to this hook). It runs
# the repo's own usr/local/bin/wysecloud-jellyfin-apply unmodified — startup
# wizard, plugin install, config, libraries, SSO — with only what must differ
# in test mode overridden through the script's env seams:
#   - CONF: a copy of etc/jellyfin with the public URLs rewritten to the test
#     addresses (routemap: the SSO OidEndpoint -> the fixture Pocket ID, the
#     branding login button -> the test jellyfin address) and the SSO
#     SchemeOverride flipped https -> http — the test address is http, and the
#     redirect_uri scheme must match the callback URL the fixture Pocket ID
#     has registered for the jellyfin client
#   - SECRETS: the admin.env the setup snippet generated under the state dir
#   - OIDC_ENV: the jellyfin client secret the fixture's pocket-id apply wrote
#   - JELLYFIN_URL: the test address of the container
# Library paths are skipped by the apply itself (no podman in the driver, and
# /media is empty without OpenCloud) — as in production before the first
# project space exists. The plugin install downloads from GitHub, so the host
# needs internet access, like the image pull does.
set -euo pipefail
export REPO=/pwd
: "${STATE:?must run via the quadlet-up.sh driver, which passes STATE}"
# shellcheck source=/dev/null
source /pwd/test/lib/routemap.sh

# stack container names, for the hostname rewrites in routemap
if [ -f "$STATE/stack-containers" ]; then
  while IFS= read -r cn; do STACK_CONTAINERS+=("$cn"); done < "$STATE/stack-containers"
fi

port=$(test_port_of jellyfin) \
  || { echo "apply-jellyfin: no test port derivable for jellyfin" >&2; exit 1; }

CONF=$STATE/jellyfin-conf
rm -rf "$CONF"
cp -R "$REPO/etc/jellyfin" "$CONF"
find "$CONF" -type f | while IFS= read -r f; do rewrite_file "$f"; done
for f in "$CONF"/sso/*.json; do
  [ -e "$f" ] || continue
  jq 'if .SchemeOverride == "https" then .SchemeOverride = "http" else . end' "$f" > "$f.tmp" \
    && mv "$f.tmp" "$f"
done

CONF=$CONF \
SECRETS=$STATE/mnt/@jellyfin/secrets \
OIDC_ENV=$STATE/mnt/@pocket-id/secrets/clients/jellyfin.env \
JELLYFIN_URL=http://localhost:$port \
bash "$REPO/usr/local/bin/wysecloud-jellyfin-apply"
