#!/bin/bash
# shellcheck shell=bash
# Run one service stack locally, `dotnet run` style — a single command that
# owns the whole lifecycle:
#   1. ensures the shared fixture is up (starts it if not; reuses it if it is),
#   2. starts the stack from its quadlet (test/lib/quadlet-up.sh),
#   3. prints the stack's localhost URL and a fresh single-use login code for
#      browser sign-in (unless --no-code; the fixture is ephemeral, so every
#      run needs a new one), hands the URL to the default browser (unless
#      RUN_NO_OPEN=1) and prints a hint command for tailing the service's logs,
#   4. on Ctrl-C (or when the service container exits) stops the stack — and
#      the fixture too, if this command started it. A fixture that was already
#      running is left running; only this run's containers are stopped.
#
# Usage: bash test/lib/run.sh <quadlet-name-or-service> [--no-code]
# The name is the quadlet file base name (filebrowser, miniflux) or the
# public service name (immich -> the immich-server quadlet behind the
# photos.yetenol.de route; resolved via test/lib/routemap.sh).
# Invoked through bash: the scripts are not tracked executable (the bit does
# not survive a Windows working copy).
#
# WYSE_TEST_ID (optional, lowercase letters/digits/dashes, e.g. the git
# worktree name) isolates this run's state dir, container names and driver
# image from another instance on the same host; WYSE_TEST_PORT_OFFSET
# (non-negative integer) shifts the host ports so instances can run
# simultaneously (listen remap via test/hints/, see test/README.md).
#
# The granular pieces remain for the test suite, which needs the fixture up
# across several tests per file: test/lib/fixture.sh up|down and
# test/lib/quadlet-up.sh <name> (see test/README.md). `bats -r test/` is the
# "fixture up, run all service tests, fixture down" command.
set -euo pipefail

NAME=${1:?usage: run.sh <quadlet-name-or-service> [--no-code]}
shift
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
STATE=${STATE:-${TMPDIR:-/tmp}/wysecloud-gitops-test${WYSE_TEST_ID:+-$WYSE_TEST_ID}}
export STATE   # children (fixture.sh, quadlet-up.sh) must use the same dir
PREFIX=wysecloud-test${WYSE_TEST_ID:+-$WYSE_TEST_ID}-

log() { echo "run[$NAME]: $*" >&2; }
die() { log "$*"; exit 1; }

case ${WYSE_TEST_ID:-} in
  '') ;;
  *[!a-z0-9-]*) die "WYSE_TEST_ID must be lowercase letters, digits and dashes (got: $WYSE_TEST_ID)";;
esac
case ${WYSE_TEST_PORT_OFFSET:-0} in
  *[!0-9]*) die "WYSE_TEST_PORT_OFFSET must be a non-negative integer (got: ${WYSE_TEST_PORT_OFFSET:-})";;
esac

NO_CODE=0
case ${1:-} in
  --no-code) NO_CODE=1 ;;
  '') ;;
  *) die "unknown argument: $1 (usage: run.sh <quadlet-name-or-service> [--no-code])" ;;
esac

# A service can be named by its quadlet (filebrowser) or by its public
# service name (immich -> the immich-server quadlet behind the
# photos.yetenol.de route); see resolve_quadlet in routemap.sh.
# shellcheck source=/dev/null
source "$REPO/test/lib/routemap.sh"
RESOLVED=$(resolve_quadlet "$NAME") \
  || die "no quadlet etc/containers/systemd/$NAME.container and no route etc/traefik/dynamic/$NAME.yml"
if [ "$RESOLVED" != "$NAME" ]; then
  log "service $NAME resolves to quadlet $RESOLVED"
  NAME=$RESOLVED
fi
QUADLET=$REPO/etc/containers/systemd/$NAME.container

# Hand a URL to the desktop's default browser, detached so it never blocks.
# Honors $BROWSER (a single command); returns 1 when no opener
# exists (headless box), leaving the URL printed above as the fallback.
open_url() {
  local -a opener
  if [ -n "${BROWSER:-}" ]; then
    opener=("$BROWSER")
  elif command -v xdg-open >/dev/null 2>&1; then
    opener=(xdg-open)
  elif command -v open >/dev/null 2>&1; then
    opener=(open)
  elif command -v cmd.exe >/dev/null 2>&1; then
    opener=(cmd.exe /c start)
  else
    return 1
  fi
  "${opener[@]}" "$1" >/dev/null 2>&1 &
  disown
}

[ -f "$QUADLET" ] || die "no quadlet $QUADLET"

FIXTURE_STARTED=0
VAR=$(printf '%s' "$NAME" | tr 'a-z-' 'A-Z_')_URL
mkdir -p "${TMPDIR:-/tmp}"   # mktemp below fails if TMPDIR does not exist yet
BEFORE=$(mktemp)
: > "$BEFORE"

cleanup() {
  trap - EXIT INT TERM
  set +e
  if [ "$FIXTURE_STARTED" = 1 ]; then
    log "stopping the fixture (this run started it)"
    bash "$REPO/test/lib/fixture.sh" down
  elif [ -f "$STATE/containers" ]; then
    # fixture was already up: stop only the containers this run added and
    # unregister them, so the fixture keeps running for the next stack
    log "stopping this run's stack (fixture left running)"
    comm -13 <(sort -u "$BEFORE") <(sort -u "$STATE/containers") | while IFS= read -r c; do
      podman rm -f "$c" >/dev/null 2>&1
      sed -i "/^${c#"$PREFIX"}\$/d" "$STATE/stack-containers" 2>/dev/null
    done
    cp "$BEFORE" "$STATE/containers"
    sed -i "/^${VAR}=/d" "$STATE/state.env" 2>/dev/null
  fi
  rm -f "$BEFORE"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# --- 1. ensure the fixture ----------------------------------------------------
if [ -f "$STATE/state.env" ]; then
  podman exec "${PREFIX}pocket-id" /app/pocket-id healthcheck >/dev/null 2>&1 \
    || die "stale fixture state in $STATE (Pocket ID not running) — bash test/lib/fixture.sh down first"
  log "fixture already up, reusing it"
else
  log "starting the fixture"
  bash "$REPO/test/lib/fixture.sh" up
  FIXTURE_STARTED=1
fi

# --- 2. start the stack ---------------------------------------------------------
[ -f "$STATE/containers" ] && cp "$STATE/containers" "$BEFORE"
bash "$REPO/test/lib/quadlet-up.sh" "$NAME"

# --- 3. print the URL and login code, open the URL, hint at the logs -----------
CNAME=$PREFIX$(sed -n 's/^ContainerName=//p' "$QUADLET" | head -1)
CNAME=${CNAME:-$PREFIX$NAME}
URL=$(sed -n "s/^${VAR}=//p" "$STATE/state.env")
[ -n "$URL" ] || die "no $VAR in $STATE/state.env — the service has no routable test port"
PURL=$(sed -n 's/^POCKET_ID_URL=//p' "$STATE/state.env")
echo
echo "  $NAME running at $URL"
if [ "$NO_CODE" = 0 ]; then
  # best-effort: a fresh single-use login code for browser sign-in, via the
  # standalone helper (reused, not duplicated). The fixture is ephemeral, so
  # every run needs a new code.
  if CODE=$(bash "$REPO/test/lib/login-code.sh" 2>/dev/null); then
    echo "  sign in with this login code (single-use): $CODE"
    echo "  enter it at $PURL/login/alternative/code"
  else
    log "could not mint a login code — run: bash test/lib/login-code.sh"
  fi
fi
echo "  tail the logs with: podman logs -f $CNAME"
echo "  Ctrl-C to stop"
echo
if [ -z "${RUN_NO_OPEN:-}" ]; then
  if open_url "$URL"; then
    log "opened $URL in the default browser (set RUN_NO_OPEN=1 to skip)"
  else
    log "no browser opener found — open $URL by hand"
  fi
fi
podman wait "$CNAME" >/dev/null
log "service container stopped"
