#!/bin/bash
# shellcheck shell=bash
# Runs in the driver image (repo at /pwd ro, state dir at /tmp/test rw):
# builds the test-mode copies of the repo config. Only URLs, the port and
# secret file paths are rewritten; every other field comes from the repo
# verbatim, so a config bug in the repo fails the test.
set -euo pipefail
T=/tmp/test
mkdir -p "$T/secrets/clients"

cp -R /pwd/etc/pocket-id "$T/pocket-id-conf"

# Client JSONs: secrets are written to the temp dir instead of the production
# path, and the logo URLs are dropped — Pocket ID downloads them when the
# client is applied and they are cosmetic (auth tests do not need them; some
# networks cannot reach the icon CDN). The client under test (backups)
# additionally gets the test URLs. Every other field stays verbatim.
for f in "$T"/pocket-id-conf/clients/*.json; do
  jq --arg dir "$T/secrets/clients" '
    del(.logoUrl, .darkLogoUrl)
    | if .secret then .secret.file = ($dir + "/" + .id + ".env") else . end
  ' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
done
jq '
  .callbackURLs = ["http://localhost:8080/api/auth/oidc/callback"]
  | .launchURL = "http://localhost:8080"
' "$T/pocket-id-conf/clients/backups.json" > "$T/pocket-id-conf/clients/backups.json.tmp" \
  && mv "$T/pocket-id-conf/clients/backups.json.tmp" "$T/pocket-id-conf/clients/backups.json"

# Quantum config: test port and issuer. Scopes, adminGroup, the read-only
# source and the indexing rules stay verbatim.
sed -e 's|^  port: 80$|  port: 8080|' \
    -e 's|^      issuerUrl: .*|      issuerUrl: http://localhost:1411|' \
    /pwd/etc/filebrowser/config.yaml > "$T/filebrowser-config.yaml"
# Fail loudly if the repo config ever changes shape, instead of silently
# testing the wrong thing.
grep -q '^  port: 8080$' "$T/filebrowser-config.yaml"
grep -q '^      issuerUrl: http://localhost:1411$' "$T/filebrowser-config.yaml"
