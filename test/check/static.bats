# shellcheck shell=bash
# Static checks for the repo: transpile config.bu with butane and validate
# the result as Ignition (no config.ign is written), dry-run the quadlets,
# check the nftables config and lint the shell scripts. Every tool runs in a
# container, so the host needs only podman (and bats). Part of the suite in
# test/; run everything from the repo root with:
#   bats -r test/

setup() {
  REPO_ROOT=$(cd "$BATS_TEST_DIRNAME/../.." && pwd)
  cd "$REPO_ROOT" || false
  PODMAN=${PODMAN:-podman}
  FCOS=quay.io/fedora/fedora-coreos:stable
}

# Transpile config.bu and validate the result in one pipeline, without
# writing config.ign anywhere. pipefail makes a butane failure fail the
# pipeline too, not just a validator failure.
transpile_and_validate() {
  set -o pipefail
  "$PODMAN" run --rm -i -v "$PWD":/pwd:z -w /pwd \
    quay.io/coreos/butane:release --strict --pretty --files-dir . \
    < bootstrap/config.bu |
    "$PODMAN" run --rm -i quay.io/coreos/ignition-validate:release -
}

@test "butane: config.bu transpiles cleanly" {
  # bats captures the Ignition JSON on stdout; nothing is written to disk.
  run "$PODMAN" run --rm -i -v "$PWD":/pwd:z -w /pwd \
    quay.io/coreos/butane:release --strict --pretty --files-dir . \
    < bootstrap/config.bu
  [ "$status" -eq 0 ]
}

@test "ignition-validate: the transpiled config is valid" {
  run transpile_and_validate
  [ "$status" -eq 0 ]
}

@test "quadlet -dryrun: the quadlets generate valid units" {
  run "$PODMAN" run --rm -v "$REPO_ROOT":/pwd:ro,z \
    -e QUADLET_UNIT_DIRS=/pwd/etc/containers/systemd \
    "$FCOS" /usr/libexec/podman/quadlet -dryrun
  [ "$status" -eq 0 ]
}

@test "nft -c: the nftables config parses" {
  # nft -c needs netlink; NET_ADMIN in the container's own network namespace is enough.
  run "$PODMAN" run --rm --cap-add=NET_ADMIN -v "$REPO_ROOT":/pwd:ro,z \
    "$FCOS" nft -c -f /pwd/etc/sysconfig/nftables.conf
  [ "$status" -eq 0 ]
}

@test "shellcheck: the shell scripts and bats files lint clean" {
  run "$PODMAN" run --rm -v "$PWD":/pwd:ro,z -w /pwd docker.io/koalaman/shellcheck:stable \
    bootstrap/*.sh usr/local/bin/* usr/local/lib/wysecloud/setup/* test/lib/*.sh test/*/*.bats
  [ "$status" -eq 0 ]
}
