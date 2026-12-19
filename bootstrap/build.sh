#!/bin/bash
# Build bootstrap/config.ign from bootstrap/config.bu. Do not commit the result:
# CI builds it on every push to main and publishes it as a release asset.
set -euo pipefail
cd "$(dirname "$0")/.."
podman run --rm -i -v "$PWD":/pwd:z -w /pwd quay.io/coreos/butane:release \
  --strict --pretty --files-dir . < bootstrap/config.bu > bootstrap/config.ign
echo "Wrote bootstrap/config.ign"
