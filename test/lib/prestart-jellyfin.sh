#!/bin/bash
# shellcheck shell=bash
# Host-side prestart hook for jellyfin, run by test/lib/quadlet-up.sh before
# every start of the stack, once the volume sources exist. Env from
# quadlet-up.sh: STATE, NAME, PROD_PORT, FINAL_PORT, REMAP. Two duties:
#
# 1. Disk-space preflight (always). Jellyfin refuses to start when /config/data
#    (and /cache, /config) has 2GiB or less free — StorageHelper.
#    TestDataDirectorySize — and the container then exits before the health
#    check ever passes. In test mode all of those live under $STATE/mnt, so
#    check that filesystem here and fail with the actual reason instead of
#    letting the container crash (a small /tmp tmpfs is the usual cause; put
#    the state dir on a larger filesystem with TMPDIR or STATE).
#
# 2. Listen remap (REMAP=1, with PROD_PORT/FINAL_PORT). Jellyfin takes its
#    listen port only from network.xml in its config volume — JELLYFIN_* env
#    vars and CMD args are ignored (verified against the image) — so seed the
#    file before the container starts. The quadlet mounts
#    /var/mnt/data/@jellyfin/config -> /config, remapped to
#    $STATE/mnt/@jellyfin/config, and Jellyfin's config dir inside it is
#    config/ (JELLYFIN_CONFIG_DIR=/config/config), so the file is
#    $STATE/mnt/@jellyfin/config/config/network.xml. A minimal file with just
#    the port elements suffices — Jellyfin keeps its defaults for the rest
#    (verified against jellyfin/jellyfin:latest, 12.4, whose elements are
#    InternalHttpPort/PublicHttpPort; 10.x used HttpServerPortNumber, which
#    12.4 silently ignores — a stale element name means the container binds
#    the default port and the health check then fails loudly).
set -euo pipefail

# --- 1. disk space ----------------------------------------------------------------
# df -Pk: POSIX output, 1KiB blocks, field 4 is Available.
avail=$(df -Pk "$STATE/mnt" 2>/dev/null | tail -1 \
  | { read -r _fs _total _used a _rest; printf '%s' "$a"; })
case $avail in
  ''|*[!0-9]*)
    echo "prestart[jellyfin]: cannot determine the free space under $STATE/mnt" >&2
    exit 1;;
esac
if [ "$avail" -le 2097152 ]; then   # 2GiB in 1KiB blocks
  echo "prestart[jellyfin]: only $((avail / 1024))MiB free under $STATE/mnt — jellyfin needs more than 2GiB for /config/data and refuses to start" >&2
  echo "prestart[jellyfin]: put the state dir on a larger filesystem, e.g. TMPDIR=<dir> bash test/lib/run.sh jellyfin (or STATE=<dir>)" >&2
  exit 1
fi
echo "prestart[jellyfin]: $((avail / 1024 / 1024))GiB free under $STATE/mnt (jellyfin needs >2GiB)" >&2

# --- 2. listen remap ----------------------------------------------------------------
[ "${REMAP:-0}" = 1 ] || exit 0

XML=$STATE/mnt/@jellyfin/config/config/network.xml
mkdir -p "$(dirname "$XML")"

if [ -f "$XML" ]; then
  # fixture reused, Jellyfin wrote its own file: move the port elements, keep
  # everything else
  sed -i -E "s#<(InternalHttpPort|PublicHttpPort)>[0-9]+</\1>#<\1>$FINAL_PORT</\1>#g" "$XML"
  grep -q ">$FINAL_PORT</" "$XML" \
    || { echo "prestart[jellyfin]: no InternalHttpPort/PublicHttpPort element in $XML — cannot remap the listen port to $FINAL_PORT" >&2; exit 1; }
  echo "prestart[jellyfin]: $XML listen port -> $FINAL_PORT (was $PROD_PORT)" >&2
else
  cat > "$XML" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<NetworkConfiguration xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">
  <InternalHttpPort>$FINAL_PORT</InternalHttpPort>
  <PublicHttpPort>$FINAL_PORT</PublicHttpPort>
</NetworkConfiguration>
EOF
  echo "prestart[jellyfin]: seeded $XML with listen port $FINAL_PORT (default $PROD_PORT)" >&2
fi
