#!/bin/bash
# shellcheck shell=bash
# Start one service stack from its quadlet, in test mode, against the running
# fixture (test/lib/fixture.sh up). This is the general fixture: no per-service
# start code — the container definition comes from etc/containers/systemd/
# <name>.container verbatim, and only what must differ in test mode is rewritten.
#
# Usage: test/lib/quadlet-up.sh <quadlet-name>
# Host needs: bash, podman, coreutils, grep, sed. Anything needing curl/jq/
# openssl (setup snippets, flows) runs in the driver image.
#
# What is general (derived from the repo's own declarations, see
# test/lib/routemap.sh):
#   - [Container] keys -> podman run args (Image, Environment, EnvironmentFile,
#     Volume, User, PodmanArgs, Exec, HealthCmd; Network is replaced by the
#     host network, as in the rest of the fixture)
#   - [Unit] Requires/After/Wants -> dependencies: wysecloud-setup@<svc> runs
#     the real setup snippet with test helpers (test/lib/setup-snippet.sh);
#     <x>.service with a quadlet starts recursively (this script re-execs
#     itself); anything else must be emulated via hints
#   - public https URLs -> http://localhost:<test port> (traefik route map)
#   - container hostnames in URL position -> localhost (e.g. the
#     DATABASE_URL a setup snippet generates for miniflux_postgres)
#   - /var/mnt/data -> the state dir (volumes, EnvironmentFile locations);
#     repo config files mounted from /etc -> rewritten copies in the state dir
#   - ConditionPathExists -> honored, or overridden by hints
#
# What stays per-service is only what conventions cannot express, in
# test/hints/<name>.env (optional): TEST_PORT (when the test host port must
# differ from production), TEST_LISTEN_CONFIG/TEST_LISTEN_KEY (when the listen
# port lives in a config file — env-var-based listen remap is not supported
# yet), TEST_SKIP_DEPS (emulate a dependency: setup snippet, no container),
# TEST_SATISFY_CONDITIONS. See test/hints/filebrowser.env for the format.
#
# The stack registers itself in the state dir: $STATE/containers (fixture.sh
# down stops them), $STATE/stack-containers (hostname rewrites) and
# <NAME>_URL in $STATE/state.env (for flows and interactive poking).
# Run one stack at a time: containers bind their ports on the host network.
# WYSE_TEST_ID (optional, lowercase letters/digits/dashes) suffixes the state
# dir, container names and driver image tag so several git worktrees can hold
# independent instances; host ports are still shared (one stack at a time).
set -euo pipefail

NAME=${1:?usage: quadlet-up.sh <quadlet-name>}
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
STATE=${STATE:-${TMPDIR:-/tmp}/wysecloud-gitops-test${WYSE_TEST_ID:+-$WYSE_TEST_ID}}
QUADLETS=$REPO/etc/containers/systemd
DRIVER_IMAGE=localhost/wysecloud-test-driver${WYSE_TEST_ID:+:$WYSE_TEST_ID}
HINTS=$REPO/test/hints/$NAME.env

log() { echo "quadlet-up[$NAME]: $*" >&2; }
die() { log "$*"; exit 1; }

case ${WYSE_TEST_ID:-} in
  '') ;;
  *[!a-z0-9-]*) die "WYSE_TEST_ID must be lowercase letters, digits and dashes (got: $WYSE_TEST_ID)";;
esac

[ -f "$QUADLETS/$NAME.container" ] || die "no quadlet $QUADLETS/$NAME.container"
[ -f "$STATE/state.env" ] || die "fixture not up ($STATE/state.env missing) — run test/lib/fixture.sh up first"

# hints (optional; simple KEY=VALUE assignments, see test/hints/filebrowser.env)
TEST_PORT=""
TEST_LISTEN_CONFIG=""
TEST_LISTEN_KEY=""
TEST_SKIP_DEPS=""
TEST_SATISFY_CONDITIONS=0
if [ -f "$HINTS" ]; then
  # shellcheck source=/dev/null
  source "$HINTS"
  log "hints: $HINTS"
fi

# shellcheck source=/dev/null
source "$REPO/test/lib/routemap.sh"

# dependency cycle guard / dedup: names already started in this stack
case " ${QUADLET_UP_VISITED:-} " in
  *" $NAME "*) log "already started in this stack, skipped"; exit 0;;
esac
QUADLET_UP_VISITED="${QUADLET_UP_VISITED:-} $NAME"
export QUADLET_UP_VISITED

driver() { # driver <repo-script> [args...] — run a repo script in the driver image
  podman run --rm --network host \
    -v "$REPO":/pwd:ro,z -v "$STATE":/tmp/test:z \
    "$DRIVER_IMAGE" bash "/pwd/$1" "${@:2}"
}

run_setup() { # <svc> — the real setup snippet with test helpers, in the driver
  log "setup snippet $1"
  driver test/lib/setup-snippet.sh "$1"
}

# --- parse the quadlet --------------------------------------------------------
declare -A C=()
declare -a ENV=() ENVFILE=() VOL=() REQUIRES=() AFTER=() WANTS=() CONDS=()
section=""
while IFS= read -r line || [ -n "$line" ]; do
  line=${line%$'\r'}
  case $line in ''|'#'*|';'*) continue;; esac
  case $line in
    \[*\]) section=${line:1:${#line}-2}; continue;;
  esac
  key=${line%%=*}; val=${line#*=}
  case $val in
    \"*\") val=${val:1:${#val}-2};;
    \'*\') val=${val:1:${#val}-2};;
  esac
  case $section in
    Unit)
      case $key in
        Requires) read -ra _r <<< "$val"; REQUIRES+=("${_r[@]}");;
        After)    read -ra _r <<< "$val"; AFTER+=("${_r[@]}");;
        Wants)    read -ra _r <<< "$val"; WANTS+=("${_r[@]}");;
        ConditionPathExists|ConditionPathIsDirectory) CONDS+=("$val");;
      esac;;
    Container)
      case $key in
        Environment) ENV+=("$val");;
        EnvironmentFile) ENVFILE+=("$val");;
        Volume) VOL+=("$val");;
        Network) : ;; # test mode: host network, like the rest of the fixture
        *) C[$key]=$val;;
      esac;;
  esac
done < "$QUADLETS/$NAME.container"

CONTAINER_NAME=${C[ContainerName]:-$NAME}
CNAME=wysecloud-test${WYSE_TEST_ID:+-$WYSE_TEST_ID}-$CONTAINER_NAME
log "parsed $NAME.container (container $CONTAINER_NAME)"

# --- conditions ----------------------------------------------------------------
if [ "$TEST_SATISFY_CONDITIONS" != 1 ]; then
  for c in ${CONDS[@]+"${CONDS[@]}"}; do
    [ -e "$c" ] || die "condition $c not satisfied (hints: TEST_SATISFY_CONDITIONS=1 overrides)"
  done
fi

# --- dependencies ---------------------------------------------------------------
start_dep() { # <unit name without .service>
  local dep=$1
  case $dep in
    wysecloud-setup@*) run_setup "${dep#wysecloud-setup@}";;
    *)
      if [ -f "$QUADLETS/$dep.container" ]; then
        case " $TEST_SKIP_DEPS " in
          *" $dep "*)
            run_setup "$dep"
            log "dep $dep emulated (setup snippet only, no container)";;
          *)
            log "starting dep $dep"
            bash "$0" "$dep";;
        esac
      else
        die "dep $dep: no quadlet $dep.container and not in TEST_SKIP_DEPS"
      fi;;
  esac
}
for u in ${REQUIRES[@]+"${REQUIRES[@]}"} ${AFTER[@]+"${AFTER[@]}"} ${WANTS[@]+"${WANTS[@]}"}; do
  start_dep "${u%.service}"
done

# --- test port consistency ------------------------------------------------------
# TEST_PORT may only differ from the production port when the listen setting
# can be rewritten (config file today; env-var listen remap is not supported).
routeport=""
for h in "${!ROUTE_CONTAINER[@]}"; do
  [ "${ROUTE_CONTAINER[$h]}" = "$CONTAINER_NAME" ] && routeport=${ROUTE_PORT[$h]}
done
if [ -n "$TEST_PORT" ] && [ -n "$routeport" ] && [ "$TEST_PORT" != "$routeport" ] \
   && [ -z "$TEST_LISTEN_CONFIG" ]; then
  die "TEST_PORT=$TEST_PORT differs from the production port $routeport, but no TEST_LISTEN_CONFIG hint — cannot remap the listen port"
fi

# --- repo config copies (Volume sources under /etc) ------------------------------
declare -A COPY=()
old_listen_port=""
for v in ${VOL[@]+"${VOL[@]}"}; do
  src=${v%%:*}
  case $src in
    /etc/*)
      [ -f "$REPO$src" ] || die "volume source $src is not a repo file (manual production file? emulate the service via TEST_SKIP_DEPS)"
      dst=$STATE$src
      mkdir -p "$(dirname "$dst")"
      if [ "$TEST_LISTEN_CONFIG" = "$src" ]; then
        old_listen_port=$(grep -E "^[[:space:]]*${TEST_LISTEN_KEY}:" "$REPO$src" | head -1 | grep -oE '[0-9]+' | head -1 || true)
        [ -n "$old_listen_port" ] || die "no ${TEST_LISTEN_KEY} port found in $src"
        sed -E "s|^([[:space:]]*${TEST_LISTEN_KEY}:[[:space:]]*)$old_listen_port|\1${TEST_PORT:-$old_listen_port}|" "$REPO$src" > "$dst"
        log "config copy $src: listen port $old_listen_port -> ${TEST_PORT:-$old_listen_port}"
      else
        cp "$REPO$src" "$dst"
      fi
      rewrite_file "$dst"
      COPY[$src]=$dst
      ;;
  esac
done

# --- stack containers (for hostname rewrites) ------------------------------------
if [ -f "$STATE/stack-containers" ]; then
  while IFS= read -r cn; do STACK_CONTAINERS+=("$cn"); done < "$STATE/stack-containers"
fi
STACK_CONTAINERS+=("$CONTAINER_NAME")

# --- build podman run -------------------------------------------------------------
run_args=(run -d --name "$CNAME" --network host)
[ -n "${C[User]:-}" ] && run_args+=(--user "${C[User]}")
if [ -n "${C[PodmanArgs]:-}" ]; then read -ra _pa <<< "${C[PodmanArgs]}"; run_args+=("${_pa[@]}"); fi
for e in ${ENV[@]+"${ENV[@]}"}; do
  k=${e%%=*}; v=$(rewrite_value "${e#*=}")
  run_args+=(-e "$k=$v")
done
for f in ${ENVFILE[@]+"${ENVFILE[@]}"}; do
  rf=$(rewrite_hostpath "$f")
  [ -f "$rf" ] || die "env file $f (remapped: $rf) not found — its setup snippet or apply step did not run"
  while IFS= read -r l || [ -n "$l" ]; do
    case $l in ''|'#'*) continue;; esac
    k=${l%%=*}; v=$(rewrite_value "${l#*=}")
    run_args+=(-e "$k=$v")
  done < "$rf"
  log "env file $f -> $rf"
done
for v in ${VOL[@]+"${VOL[@]}"}; do
  src=${v%%:*}; rest=${v#*:}
  case $src in
    /var/mnt/data/*) nsrc=$(rewrite_hostpath "$src"); mkdir -p "$nsrc";;
    /etc/*) nsrc=${COPY[$src]:-$(die "no state copy for $src")};;
    /*) nsrc=$src;;
    *) die "volume source $src not absolute";;
  esac
  run_args+=(-v "$nsrc:$rest")
done
run_args+=("${C[Image]}")
if [ -n "${C[Exec]:-}" ]; then read -ra _ex <<< "${C[Exec]}"; run_args+=("${_ex[@]}"); fi

podman rm -f "$CNAME" >/dev/null 2>&1 || true
podman "${run_args[@]}" >/dev/null
log "started $CNAME (${C[Image]})"

# --- register in the state dir -----------------------------------------------------
echo "$CNAME" >> "$STATE/containers"
echo "$CONTAINER_NAME" >> "$STATE/stack-containers"
if port=$(test_port_of "$CONTAINER_NAME"); then
  var=$(printf '%s' "$NAME" | tr 'a-z-' 'A-Z_')_URL
  url=http://localhost:$port
  sed -i "/^$var=/d" "$STATE/state.env"
  printf '%s=%s\n' "$var" "$url" >> "$STATE/state.env"
  log "at $url (state.env: $var)"
fi

# --- health wait ---------------------------------------------------------------------
if [ -n "${C[HealthCmd]:-}" ]; then
  hc=${C[HealthCmd]}
  if [ -n "$old_listen_port" ] && [ -n "$TEST_PORT" ]; then
    hc=$(printf '%s' "$hc" | sed -e "s|127.0.0.1:$old_listen_port|127.0.0.1:$TEST_PORT|g" \
                                 -e "s|localhost:$old_listen_port|localhost:$TEST_PORT|g")
  fi
  read -ra _hc <<< "$hc"
  healthy=""
  for _ in $(seq 60); do
    if podman exec "$CNAME" "${_hc[@]}" >/dev/null 2>&1; then healthy=1; break; fi
    sleep 1
  done
  if [ -z "$healthy" ]; then podman logs "$CNAME" >&2 || true; die "$CNAME did not become healthy"; fi
  log "healthy"
fi
