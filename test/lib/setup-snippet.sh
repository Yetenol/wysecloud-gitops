#!/bin/bash
# shellcheck shell=bash
# Runs in the driver image (repo at /pwd ro, state dir at /tmp/test rw):
# apply one service's REAL setup snippet (usr/local/lib/wysecloud/setup/<svc>)
# with test helpers — mkdir instead of btrfs subvolumes, the same
# missing/write semantics — so the secret-generation logic, file layout and
# variable names come from the repo verbatim. Only the filesystem primitives
# differ (a test state dir is not a btrfs data disk).
#
# Env: DATA (default /tmp/test/mnt, the test-mode /var/mnt/data), REPO
# (default /pwd). Usage: setup-snippet.sh <service>
set -euo pipefail
SVC=${1:?usage: setup-snippet.sh <service>}
DATA=${DATA:-/tmp/test/mnt}
REPO=${REPO:-/pwd}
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

# shellcheck source=/dev/null
source "$REPO/usr/local/lib/wysecloud/setup/$SVC"
