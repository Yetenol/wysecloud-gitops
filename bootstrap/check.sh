#!/bin/bash
# Every check for this repo, used by CI and locally: build config.ign and
# validate it, check the quadlets and the firewall with the server's own Podman
# and nft, and lint the shell scripts. Every tool runs in a container.
set -euo pipefail
cd "$(dirname "$0")/.."
podman=${PODMAN:-podman}
fcos=quay.io/fedora/fedora-coreos:stable

echo "== butane"
bootstrap/build.sh

echo "== ignition-validate"
"$podman" run --rm -i quay.io/coreos/ignition-validate:release - < bootstrap/config.ign

echo "== quadlet -dryrun"
"$podman" run --rm -v "$PWD":/pwd:ro,z -e QUADLET_UNIT_DIRS=/pwd/etc/containers/systemd \
  "$fcos" /usr/libexec/podman/quadlet -dryrun > /dev/null

echo "== nft -c"
# nft -c needs netlink; NET_ADMIN in the container's own network namespace is enough.
"$podman" run --rm --cap-add=NET_ADMIN -v "$PWD":/pwd:ro,z \
  "$fcos" nft -c -f /pwd/etc/sysconfig/nftables.conf

echo "== shellcheck"
"$podman" run --rm -v "$PWD":/pwd:ro,z -w /pwd docker.io/koalaman/shellcheck:stable \
  bootstrap/*.sh usr/local/bin/* usr/local/lib/wysecloud/setup/* test/lib/*.sh test/auth/*.bats

echo "All checks passed"
