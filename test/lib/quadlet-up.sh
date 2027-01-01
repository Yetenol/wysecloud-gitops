#!/bin/bash
# shellcheck shell=bash
# Start one service stack from its quadlet, in test mode, against the running
# fixture (test/lib/fixture.sh up). This is the general fixture: no per-service
# start code — the container definition comes from etc/containers/systemd/
# <name>.container verbatim, and only what must differ in test mode is rewritten.
#
# Usage: test/lib/quadlet-up.sh <quadlet-name-or-service>
# Host needs: bash, podman, coreutils, grep, sed. Anything needing curl/jq/
# openssl (setup snippets, flows) runs in the driver image.
#
# The name is the quadlet file base name (miniflux) or the public service
# name (immich -> the immich-server quadlet behind the photos.yetenol.de
# route; resolved via test/lib/routemap.sh, resolve_quadlet).
#
# What is general (derived from the repo's own declarations, see
# test/lib/routemap.sh):
#   - [Container] keys -> podman run args (Image, Environment, EnvironmentFile,
#     Volume, User, PodmanArgs, Exec, HealthCmd; Network is replaced by the
#     host network, as in the rest of the fixture)
#   - [Unit] Requires/After/Wants -> dependencies: wysecloud-setup@<svc> runs
#     the real setup snippet with test helpers (test/lib/setup-snippet.sh);
#     a snippet that starts a container itself (opencloud init) defers the run
#     — setup-snippet.sh records it (the driver image has no podman) and this
#     script replays it on the host right after the snippet finishes;
#     <x>.service with a quadlet starts recursively (this script re-execs
#     itself); an apply oneshot (usr/local/bin/<x> exists, e.g.
#     wysecloud-jellyfin-apply) is deferred and runs after this stack is
#     healthy — through test/lib/apply-<name>.sh when present (it invokes the
#     repo script with the test-mode paths and URLs), else the repo script
#     bare in the driver; anything else must be emulated via hints;
#     non-service units (network-online.target) are ignored — there is no
#     systemd in test mode
#   - public https URLs -> http://localhost:<test port> (traefik route map)
#   - container hostnames in URL position -> localhost (e.g. the
#     DATABASE_URL a setup snippet generates for miniflux_postgres)
#   - /var/mnt/data -> the state dir (volumes, EnvironmentFile locations);
#     repo config files mounted from /etc -> rewritten copies in the state dir;
#     host paths outside /var/mnt/data and /etc die loudly (skip them via
#     hints, TEST_SKIP_VOLUMES)
#   - bare container hostnames (immich's DB_HOSTNAME=immich_postgres) do not
#     resolve on the host network, so every stack container name is mapped to
#     loopback via podman's --add-host
#   - ConditionPathExists -> honored, or overridden by hints
#
# What stays per-service is only what conventions cannot express, in
# test/hints/<name>.env (optional): TEST_PORT (the test port before the
# offset, when it must differ from production or the container is unrouted),
# TEST_LISTEN_CONFIG/TEST_LISTEN_KEY (the listen port lives in a config file),
# TEST_LISTEN_ENV (the listen port lives in an Environment= value and is
# rewritten there, or the var is added for in-container clients like PGPORT),
# TEST_LISTEN_ARGS (the listen port goes in image CMD args, %PORT%
# placeholder), TEST_SKIP_DEPS (emulate a dependency: setup snippet, no
# container), TEST_SKIP_VOLUMES (leave out volume sources that are host files,
# not repo files), TEST_SATISFY_CONDITIONS. See test/hints/filebrowser.env for
# the format. Under WYSE_TEST_PORT_OFFSET a container whose shifted port differs
# from the port it binds by default needs a listen remap hint, or
# test/lib/prestart-<name>.sh — a host-side hook run before every start (once
# the volume sources exist) with STATE/NAME/PROD_PORT/FINAL_PORT/REMAP in its
# environment; REMAP=1 when no hint applies and the hook owns the remap (e.g.
# jellyfin seeds network.xml in its config volume, its port ignoring env vars
# and CMD args), and the hook may also run preflight checks (jellyfin refuses
# to start with under 2GiB free in its config volume) or patch the state-dir
# config copies (immich flips oauth.autoRegister — a fresh instance has no
# users to sign in as) — or the run dies loudly.
#
# The stack registers itself in the state dir: $STATE/containers (fixture.sh
# down stops them), $STATE/stack-containers (hostname rewrites) and
# <NAME>_URL in $STATE/state.env (for flows and interactive poking).
# Containers bind their ports on the host network. WYSE_TEST_ID (optional,
# lowercase letters/digits/dashes) suffixes the state dir, container names and
# driver image tag; WYSE_TEST_PORT_OFFSET (optional, non-negative integer)
# shifts every test host port, with each app's listen port remapped via hints
# (below) so several git worktrees can run stacks simultaneously. Without an
# offset, run one stack at a time.
set -euo pipefail

NAME=${1:?usage: quadlet-up.sh <quadlet-name-or-service>}
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
STATE=${STATE:-${TMPDIR:-/tmp}/wysecloud-gitops-test${WYSE_TEST_ID:+-$WYSE_TEST_ID}}
QUADLETS=$REPO/etc/containers/systemd
DRIVER_IMAGE=localhost/wysecloud-test-driver${WYSE_TEST_ID:+:$WYSE_TEST_ID}

log() { echo "quadlet-up[$NAME]: $*" >&2; }
die() { log "$*"; exit 1; }

case ${WYSE_TEST_ID:-} in
  '') ;;
  *[!a-z0-9-]*) die "WYSE_TEST_ID must be lowercase letters, digits and dashes (got: $WYSE_TEST_ID)";;
esac
case ${WYSE_TEST_PORT_OFFSET:-0} in
  *[!0-9]*) die "WYSE_TEST_PORT_OFFSET must be a non-negative integer (got: ${WYSE_TEST_PORT_OFFSET:-})";;
esac

# shellcheck source=/dev/null
source "$REPO/test/lib/routemap.sh"

# A service can be named by its quadlet (miniflux) or by its public service
# name (immich -> the immich-server quadlet behind the photos.yetenol.de
# route); see resolve_quadlet in routemap.sh.
RESOLVED=$(resolve_quadlet "$NAME") \
  || die "no quadlet $QUADLETS/$NAME.container and no route $REPO/etc/traefik/dynamic/$NAME.yml"
if [ "$RESOLVED" != "$NAME" ]; then
  log "service $NAME resolves to quadlet $RESOLVED"
  NAME=$RESOLVED
fi
HINTS=$REPO/test/hints/$NAME.env

[ -f "$QUADLETS/$NAME.container" ] || die "no quadlet $QUADLETS/$NAME.container"
[ -f "$STATE/state.env" ] || die "fixture not up ($STATE/state.env missing) — run test/lib/fixture.sh up first"

# hints (optional; simple KEY=VALUE assignments, see test/hints/filebrowser.env)
TEST_PORT=""
TEST_LISTEN_CONFIG=""
TEST_LISTEN_KEY=""
TEST_LISTEN_ENV=""
TEST_LISTEN_ARGS=""
TEST_SKIP_DEPS=""
TEST_SKIP_VOLUMES=""
TEST_SATISFY_CONDITIONS=0
if [ -f "$HINTS" ]; then
  # shellcheck source=/dev/null
  source "$HINTS"
  log "hints: $HINTS"
fi

# dependency cycle guard / dedup: names already started in this stack
case " ${QUADLET_UP_VISITED:-} " in
  *" $NAME "*) log "already started in this stack, skipped"; exit 0;;
esac
QUADLET_UP_VISITED="${QUADLET_UP_VISITED:-} $NAME"
export QUADLET_UP_VISITED

driver() { # driver <repo-script> [args...] — run a repo script in the driver image
  # The state dir is mounted at its HOST path (not /tmp/test): a setup snippet
  # that starts a container itself defers the run to the host (recorded by
  # test/lib/setup-snippet.sh — the driver image has no podman), and the
  # recorded paths must resolve on the host. DATA/STATE tell the snippet where
  # its /var/mnt/data and the state dir are; WYSE_TEST_PORT_OFFSET lets
  # scripts inside the driver derive shifted ports (routemap).
  podman run --rm --network host \
    -v "$REPO":/pwd:ro,z -v "$STATE":"$STATE":z \
    -e DATA="$STATE/mnt" -e STATE="$STATE" \
    -e WYSE_TEST_PORT_OFFSET="${WYSE_TEST_PORT_OFFSET:-0}" \
    "$DRIVER_IMAGE" bash "/pwd/$1" "${@:2}"
}

run_setup() { # <svc> — the real setup snippet with test helpers, in the driver
  local svc=$1 f cmd rootless
  log "setup snippet $svc"
  driver test/lib/setup-snippet.sh "$svc"
  # Replay the container runs the snippet deferred (e.g. opencloud init): the
  # driver image has no podman. Under podman unshare the replayed container
  # gets the same rootless ownership mapping as a directly started stack
  # container, and the snippet's output redirect (into a subuid-owned
  # directory) works; rootful podman needs no unshare.
  f=$STATE/deferred-podman/$svc
  [ -f "$f" ] || return 0
  rootless=$(podman info --format '{{.Host.Security.Rootless}}' 2>/dev/null || true)
  while IFS= read -r cmd; do
    log "deferred setup container run on the host: $cmd"
    if [ "$rootless" = "true" ]; then
      podman unshare bash -c "$cmd"
    else
      bash -c "$cmd"
    fi
  done < "$f"
  rm -f "$f"
}

# --- parse the quadlet --------------------------------------------------------
declare -A C=()
declare -a ENV=() ENVFILE=() VOL=() REQUIRES=() AFTER=() WANTS=() CONDS=() APPLY_DEPS=()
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
      elif [ -f "$REPO/usr/local/bin/$dep" ]; then
        # apply oneshot (e.g. wysecloud-jellyfin-apply): no container of its
        # own — it runs against this stack once the stack is healthy
        APPLY_DEPS+=("$dep")
        log "dep $dep: apply oneshot, deferred until the stack is healthy"
      else
        die "dep $dep: no quadlet $dep.container, no repo script usr/local/bin/$dep and not in TEST_SKIP_DEPS"
      fi;;
  esac
}
for u in ${REQUIRES[@]+"${REQUIRES[@]}"} ${AFTER[@]+"${AFTER[@]}"} ${WANTS[@]+"${WANTS[@]}"}; do
  case $u in
    *.service) start_dep "${u%.service}";;
    *) log "ignoring $u (not a service — no systemd in test mode)";;
  esac
done

# --- route port (production port of routed containers) ---------------------------
routeport=""
for h in "${!ROUTE_CONTAINER[@]}"; do
  [ "${ROUTE_CONTAINER[$h]}" = "$CONTAINER_NAME" ] && routeport=${ROUTE_PORT[$h]}
done

# --- repo config copies (Volume sources under /etc) ------------------------------
declare -A COPY=()
old_listen_port=""
for v in ${VOL[@]+"${VOL[@]}"}; do
  src=${v%%:*}
  case " $TEST_SKIP_VOLUMES " in
    *" $src "*) log "volume $src skipped (TEST_SKIP_VOLUMES)"; continue;;
  esac
  case $src in
    /etc/*)
      [ -f "$REPO$src" ] || die "volume source $src is not a repo file (manual production file? skip it via TEST_SKIP_VOLUMES in $HINTS)"
      dst=$STATE$src
      mkdir -p "$(dirname "$dst")"
      if [ "$TEST_LISTEN_CONFIG" = "$src" ]; then
        old_listen_port=$(grep -E "^[[:space:]]*${TEST_LISTEN_KEY}:" "$REPO$src" | head -1 | grep -oE '[0-9]+' | head -1 || true)
        [ -n "$old_listen_port" ] || die "no ${TEST_LISTEN_KEY} port found in $src"
        listen_port=$((10#${TEST_PORT:-$old_listen_port} + 10#$PORT_OFFSET))
        sed -E "s|^([[:space:]]*${TEST_LISTEN_KEY}:[[:space:]]*)$old_listen_port|\1$listen_port|" "$REPO$src" > "$dst"
        log "config copy $src: listen port $old_listen_port -> $listen_port"
      else
        cp "$REPO$src" "$dst"
      fi
      rewrite_file "$dst"
      COPY[$src]=$dst
      ;;
  esac
done

# --- listen port remap (deviating test port / WYSE_TEST_PORT_OFFSET) -------------
# prod_port — the port the container binds without test-mode remap: the config
# file listen port, else the traefik route port, else the TEST_PORT hint
# (unrouted dependencies like miniflux_postgres declare their port there).
# test_pre — the test port before the offset: TEST_PORT hint, else route port,
# else config listen port. final_port — test_pre + WYSE_TEST_PORT_OFFSET.
# A remap is needed whenever final_port differs from prod_port; the mechanism
# comes from hints (TEST_LISTEN_CONFIG, TEST_LISTEN_ENV, TEST_LISTEN_ARGS).
prod_port=$old_listen_port
[ -n "$prod_port" ] || prod_port=$routeport
[ -n "$prod_port" ] || prod_port=$TEST_PORT
test_pre=$TEST_PORT
[ -n "$test_pre" ] || test_pre=$routeport
[ -n "$test_pre" ] || test_pre=$old_listen_port
final_port=""
if [ -n "$test_pre" ]; then final_port=$((10#$test_pre + 10#$PORT_OFFSET)); fi
remap=0
prestart=""
prestart_remap=0
if [ -f "$REPO/test/lib/prestart-$NAME.sh" ]; then
  prestart=$REPO/test/lib/prestart-$NAME.sh
fi
if [ -n "$final_port" ] && [ "$final_port" != "$prod_port" ]; then
  remap=1
  if [ -z "$TEST_LISTEN_CONFIG" ] && [ -z "$TEST_LISTEN_ENV" ] && [ -z "$TEST_LISTEN_ARGS" ]; then
    # no listen hint: the prestart hook may perform the remap itself (e.g.
    # jellyfin seeds network.xml in its config volume — its listen port
    # ignores env vars and CMD args)
    if [ -n "$prestart" ]; then
      prestart_remap=1
      log "listen remap via test/lib/prestart-$NAME.sh (port $prod_port -> $final_port)"
    else
      die "test port $final_port differs from the port $CONTAINER_NAME binds by default ($prod_port) but no listen remap hint (TEST_LISTEN_CONFIG/TEST_LISTEN_ENV/TEST_LISTEN_ARGS) or test/lib/prestart-$NAME.sh — see test/hints/"
    fi
  fi
fi

# --- stack containers (for hostname rewrites) ------------------------------------
if [ -f "$STATE/stack-containers" ]; then
  while IFS= read -r cn; do STACK_CONTAINERS+=("$cn"); done < "$STATE/stack-containers"
fi
STACK_CONTAINERS+=("$CONTAINER_NAME")

# --- build podman run -------------------------------------------------------------
run_args=(run -d --name "$CNAME" --network host)
# Bare container hostnames (immich's DB_HOSTNAME=immich_postgres,
# REDIS_HOSTNAME=immich_redis) do not resolve on the host network; map every
# stack container name to loopback so they do. URL-position hostnames are
# rewritten to localhost separately (routemap.sh rewrite_hostnames).
declare -A add_host_seen=()
for cn in ${STACK_CONTAINERS[@]+"${STACK_CONTAINERS[@]}"}; do
  [ -n "${add_host_seen[$cn]:-}" ] && continue
  add_host_seen[$cn]=1
  run_args+=(--add-host "$cn:127.0.0.1")
done
[ -n "${C[User]:-}" ] && run_args+=(--user "${C[User]}")
if [ -n "${C[PodmanArgs]:-}" ]; then read -ra _pa <<< "${C[PodmanArgs]}"; run_args+=("${_pa[@]}"); fi
listen_env_seen=0
for e in ${ENV[@]+"${ENV[@]}"}; do
  k=${e%%=*}; v=$(rewrite_value "${e#*=}")
  if [ "$remap" = 1 ] && [ -n "$TEST_LISTEN_ENV" ] && [ "$k" = "$TEST_LISTEN_ENV" ]; then
    # the listen port lives in this env var's value (e.g. LISTEN_ADDR=0.0.0.0:8080)
    case $v in
      "$prod_port") v=$final_port;;
      *:"$prod_port") v=${v%:"$prod_port"}:$final_port;;
      *) die "TEST_LISTEN_ENV=$k value '$v' does not carry the listen port $prod_port";;
    esac
    listen_env_seen=1
    log "listen env $k: port $prod_port -> $final_port"
  fi
  run_args+=(-e "$k=$v")
done
if [ "$remap" = 1 ] && [ -n "$TEST_LISTEN_ENV" ] && [ "$listen_env_seen" = 0 ]; then
  # not set by the quadlet: add it with the final port (e.g. PGPORT for
  # in-container clients and healthchecks like pg_isready)
  run_args+=(-e "$TEST_LISTEN_ENV=$final_port")
  log "listen env $TEST_LISTEN_ENV=$final_port (added)"
fi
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
  case " $TEST_SKIP_VOLUMES " in
    *" $src "*) continue;; # logged in the config-copy loop above
  esac
  case $src in
    /var/mnt/data/*) nsrc=$(rewrite_hostpath "$src"); mkdir -p "$nsrc";;
    /etc/*) nsrc=${COPY[$src]:-$(die "no state copy for $src")};;
    /*) die "volume source $src is a host path outside /var/mnt/data and /etc — skip it in test mode via TEST_SKIP_VOLUMES in $HINTS";;
    *) die "volume source $src not absolute";;
  esac
  run_args+=(-v "$nsrc:$rest")
done
run_args+=("${C[Image]}")
if [ -n "${C[Exec]:-}" ]; then read -ra _ex <<< "${C[Exec]}"; run_args+=("${_ex[@]}"); fi
if [ "$remap" = 1 ] && [ -n "$TEST_LISTEN_ARGS" ]; then
  [ -z "${C[Exec]:-}" ] || die "TEST_LISTEN_ARGS and Exec are both set for $NAME — both would replace the image CMD"
  read -ra _la <<< "${TEST_LISTEN_ARGS//%PORT%/$final_port}"
  run_args+=("${_la[@]}")
  log "listen args: ${TEST_LISTEN_ARGS//%PORT%/$final_port}"
fi

if [ -n "$prestart" ]; then
  # host-side hook, run before every start once the volume sources above
  # exist; REMAP=1 when no TEST_LISTEN_* hint applies and the hook owns the
  # listen remap (it may also do preflight checks, e.g. jellyfin's disk space)
  NAME=$NAME STATE=$STATE PROD_PORT=$prod_port FINAL_PORT=$final_port REMAP=$prestart_remap bash "$prestart"
fi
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
  if [ "$remap" = 1 ] && [ -n "$prod_port" ]; then
    # hardcoded healthcheck port (e.g. filebrowser's 127.0.0.1:80); healthchecks
    # that read their config (miniflux -healthcheck auto, pg_isready via PGPORT)
    # follow the remapped listen port on their own — the sed is a no-op for them
    hc=$(printf '%s' "$hc" | sed -e "s|127.0.0.1:$prod_port|127.0.0.1:$final_port|g" \
                                 -e "s|localhost:$prod_port|localhost:$final_port|g")
  fi
  # podman runs a quadlet HealthCmd through the container's shell; emulate
  # that for command lines with shell metacharacters (immich-redis pipes
  # redis-cli into grep), exec form otherwise (images without a shell)
  hc_shell=0
  if grep -q '[|&;<>]' <<< "$hc"; then hc_shell=1; fi
  healthy=""
  for _ in $(seq 60); do
    if [ "$hc_shell" = 1 ]; then
      if podman exec "$CNAME" /bin/sh -c "$hc" >/dev/null 2>&1; then healthy=1; break; fi
    else
      read -ra _hc <<< "$hc"
      if podman exec "$CNAME" "${_hc[@]}" >/dev/null 2>&1; then healthy=1; break; fi
    fi
    # fail fast when the container died, instead of spinning out the whole
    # wait in silence (e.g. jellyfin refusing to start for lack of disk space)
    if [ "$(podman inspect --format '{{.State.Running}}' "$CNAME" 2>/dev/null)" != "true" ]; then
      podman logs "$CNAME" >&2 || true
      die "$CNAME exited before becoming healthy (logs above)"
    fi
    sleep 1
  done
  if [ -z "$healthy" ]; then podman logs "$CNAME" >&2 || true; die "$CNAME did not become healthy"; fi
  log "healthy"
fi

# --- apply oneshots (deferred deps) ------------------------------------------------
if [ -n "${APPLY_DEPS[*]:-}" ]; then
  if [ -f "$REPO/test/lib/apply-$NAME.sh" ]; then
    # the per-service hook invokes the repo's apply script(s) with the
    # test-mode paths and URLs
    log "running test/lib/apply-$NAME.sh (for deps: ${APPLY_DEPS[*]})"
    driver "test/lib/apply-$NAME.sh"
  else
    for dep in "${APPLY_DEPS[@]}"; do
      log "running apply oneshot usr/local/bin/$dep"
      driver "usr/local/bin/$dep"
    done
  fi
fi
