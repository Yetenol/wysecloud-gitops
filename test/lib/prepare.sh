#!/bin/bash
# shellcheck shell=bash
# Runs in the driver image (repo at /pwd ro, state dir at /tmp/test rw): builds
# the test-mode copy of etc/pocket-id/ that fixture.sh applies with the repo's
# own wysecloud-pocket-id-apply. All rewrites are derived from the repo's own
# declarations via test/lib/routemap.sh:
#   - client URLs (launchURL, callbackURLs): public https hosts -> the
#     service's test address http://localhost:<port> (traefik route map plus
#     test/hints). Every other field — pkceEnabled, allowedGroups, scopes,
#     adminGroup — stays verbatim, so a config bug in the repo fails the test.
#   - secret file paths -> the production-mirroring layout under the state
#     dir (mnt/@pocket-id/secrets/clients/<id>.env), so quadlet-up.sh finds
#     them by prefix remap alone.
#   - logo URLs dropped (cosmetic; Pocket ID downloads them at apply time,
#     and some networks cannot reach the icon CDN).
set -euo pipefail
T=/tmp/test
export REPO=/pwd   # used by the sourced routemap.sh
# shellcheck source=/dev/null
source /pwd/test/lib/routemap.sh

CONF=$T/pocket-id-conf
rm -rf "$CONF"
cp -R /pwd/etc/pocket-id "$CONF"
mkdir -p "$T/mnt/@pocket-id/secrets/clients"

# shellcheck disable=SC2016 # the jq filter is single-quoted on purpose; ($dir is jq, not shell
filter='del(.logoUrl, .darkLogoUrl)
  | if .secret then .secret.file = ($dir + "/" + .id + ".env") else . end'
for h in "${!ROUTE_CONTAINER[@]}"; do
  p=$(test_port_of "${ROUTE_CONTAINER[$h]}") || continue
  filter+=" | if .launchURL then .launchURL |= gsub(\"https://$h\"; \"http://localhost:$p\") else . end"
  filter+=" | if .callbackURLs then .callbackURLs |= map(gsub(\"https://$h\"; \"http://localhost:$p\")) else . end"
done

for f in "$CONF"/clients/*.json; do
  jq --arg dir "$T/mnt/@pocket-id/secrets/clients" "$filter" "$f" > "$f.tmp" && mv "$f.tmp" "$f"
done
echo "prepare: $CONF ready ($(find "$CONF/clients" -name '*.json' | wc -l) clients)" >&2
