#!/bin/bash
# shellcheck shell=bash
# Runs in the driver image (repo at /pwd ro, state dir rw at its host path):
# apply one service's REAL setup snippet (usr/local/lib/wysecloud/setup/<svc>)
# with test helpers — mkdir instead of btrfs subvolumes, the same
# missing/write semantics — so the secret-generation logic, file layout and
# variable names come from the repo verbatim. Only the filesystem primitives
# differ (a test state dir is not a btrfs data disk).
#
# Env: DATA (default /tmp/test/mnt, the test-mode /var/mnt/data), REPO
# (default /pwd), STATE (default: the parent of DATA — the state dir,
# mounted at its host path so recorded paths resolve on the host too).
# Usage: setup-snippet.sh <service>
set -euo pipefail
SVC=${1:?usage: setup-snippet.sh <service>}
DATA=${DATA:-/tmp/test/mnt}
REPO=${REPO:-/pwd}
STATE=${STATE:-$(dirname "$DATA")}
QUADLETS=${QUADLETS:-$REPO/etc/containers/systemd}   # production: /etc/containers/systemd
export QUADLETS   # used by the sourced setup snippet (e.g. opencloud reads its image from the quadlet)
SV=$DATA/@$SVC
export SV   # used by the sourced setup snippet
mkdir -p "$DATA"

subvol() { mkdir -p "$1"; }
nocow() { mkdir -p "$1"; }
empty() { [ -z "$(ls -A "$1" 2>/dev/null)" ]; }
missing() {
  [ ! -e "$1" ] || return 1
  [ $# -lt 2 ] || empty "$2" \
    || { echo "setup[$SVC]: $1 missing but $2 has data" >&2; exit 1; }
}
write() {
  local f=$1; shift
  (umask 077; printf '%s\n' "$@" > "$f")
  echo "setup[$SVC]: generated $f" >&2
}

# podman shim: the driver image has no podman, so a setup snippet that starts
# a container itself (opencloud's `opencloud init`) cannot run it here. The
# call is recorded instead and quadlet-up.sh replays it on the host right
# after the snippet finishes — same arguments, same output redirect (captured
# from the call's stdout), same rootless ownership mapping. Paths must therefore
# be host-valid: quadlet-up.sh mounts the state dir at its host path and sets
# DATA accordingly.
podman() {
  local out="" line arg quoted
  # The call's stdout is the snippet's redirect target, if it redirected one
  # (e.g. > init-output.txt). Duplicate it to fd 9 first: in $(...) readlink
  # would see its own stdout (the capture pipe), not the shell's.
  exec 9>&1
  if [ -f /proc/self/fd/9 ]; then out=$(readlink /proc/self/fd/9); fi
  exec 9>&-
  line=podman
  for arg in "$@"; do printf -v quoted '%q' "$arg"; line+=" $quoted"; done
  mkdir -p "$STATE/deferred-podman"
  if [ -n "$out" ]; then
    printf '%s > %q\n' "$line" "$out" >> "$STATE/deferred-podman/$SVC"
  else
    printf '%s\n' "$line" >> "$STATE/deferred-podman/$SVC"
  fi
  echo "setup[$SVC]: no podman in the driver — deferred to the host: $line" >&2
}

# shellcheck source=/dev/null
source "$REPO/usr/local/lib/wysecloud/setup/$SVC"
