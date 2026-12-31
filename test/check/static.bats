# shellcheck shell=bash
# Static checks for the repo, one test per step of the old bootstrap/check.sh:
# build config.ign with butane, validate it, dry-run the quadlets, check the
# nftables config and lint the shell scripts. Every tool runs in a container,
# so the host needs only podman (and bats). Run from the repo root with:
#   bats -r test/check/

setup() {
  REPO_ROOT=$(cd "$BATS_TEST_DIRNAME/../.." && pwd)
  cd "$REPO_ROOT" || false
  PODMAN=${PODMAN:-podman}
  FCOS=quay.io/fedora/fedora-coreos:stable
}

# The ignition-validate test needs config.ign; build it if the butane test
# did not run (e.g. when filtering with bats -f).
ensure_config_ign() {
  [ -f "$REPO_ROOT/bootstrap/config.ign" ] || "$REPO_ROOT/bootstrap/build.sh" >/dev/null
}

@test "butane: config.bu builds to config.ign" {
  run "$REPO_ROOT/bootstrap/build.sh"
  [ "$status" -eq 0 ]
  [ -f "$REPO_ROOT/bootstrap/config.ign" ]
}

@test "ignition-validate: config.ign is valid" {
  ensure_config_ign
  run "$PODMAN" run --rm -i quay.io/coreos/ignition-validate:release - < "$REPO_ROOT/bootstrap/config.ign"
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
