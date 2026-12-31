#!/bin/bash
# Build bootstrap/config.ign from bootstrap/config.bu. Do not commit the result:
# CI builds it on every push to main and publishes it as a release asset.
#
# The butane image is pinned by version + digest (multi-arch manifest list);
# bump both together in a PR when updating — CI validates the new pin against
# config.bu before it reaches a release. The floating `release` tag currently
# equals v2.28.0. This script is the single source for the pin and the flags:
# test/check/static.bats and the publish workflow both go through it.
# OUT overrides the output path; OUT=/dev/stdout streams the JSON to stdout
# (used by the static checks to validate without writing files), with the
# status line on stderr so the stream stays clean.
set -euo pipefail
cd "$(dirname "$0")/.."
BUTANE=quay.io/coreos/butane:v2.28.0@sha256:143e7efd568e46e6f2bcb6f4250d01b0b49227232cc21a7150f8d39e577b9ea5
OUT=${OUT:-bootstrap/config.ign}
podman run --rm -i -v "$PWD":/pwd:z -w /pwd "$BUTANE" \
  --strict --pretty --files-dir . < bootstrap/config.bu > "$OUT"
echo "Wrote $OUT" >&2
