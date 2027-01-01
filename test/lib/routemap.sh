#!/bin/bash
# shellcheck shell=bash
# Shared test-fixture module (sourced, not executed): the map from public
# URLs to containers and their test-mode host ports, derived from the repo's
# own declarations so no test hardcodes an address:
#   - etc/traefik/dynamic/*.yml: Host(`<public host>`) -> http://<container>:<port>
#     (routes whose target is not a container of this repo, e.g. hooks.yml's
#     host.containers.internal or plutoscloud.yml's external https URL, are
#     ignored)
#   - etc/containers/systemd/*.container: ContainerName (the quadlet file
#     name may differ, e.g. miniflux-postgres.container -> miniflux_postgres)
#   - test/hints/<quadlet>.env: TEST_PORT overrides the route port when test
#     mode must bind a different host port (filebrowser: 80 -> 8080)
#
# Expects REPO (default: the repo root, self-located) and optionally STATE,
# HINTS_DIR, WYSE_TEST_ID. Provides:
#   test_port_of <container>   — test host port; fails if undeterminable
#   resolve_quadlet <name>     — quadlet base name for a service name: the
#                                 quadlet of that name, else the quadlet behind
#                                 the traefik route file of that name
#   rewrite_value <string>     — public URLs + container hostnames -> localhost
#                                 (for env values and config file lines)
#   rewrite_hostpath <string>  — public URLs + /var/mnt/data -> $STATE/mnt
#                                 (for volume sources and EnvironmentFile paths)
#   rewrite_file <path>        — rewrite_value line-wise, in place
#   STACK_CONTAINERS           — array of container names in the running stack
#                                 (quadlet-up.sh fills it from the state dir;
#                                 rewrite_value maps their URL hosts to localhost)

REPO=${REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}
# WYSE_TEST_ID (optional, lowercase letters/digits/dashes, e.g. a git worktree
# name) isolates one test instance from another on the same host: the state
# dir carries the ID (container/volume/image names get it in fixture.sh,
# quadlet-up.sh, run.sh). WYSE_TEST_PORT_OFFSET (optional, non-negative
# integer, default 0) additionally shifts every derived test host port so
# instances can run simultaneously; each app's listen port must be remapped to
# match (hints in quadlet-up.sh, Pocket ID's PORT env in fixture.sh).
STATE=${STATE:-${TMPDIR:-/tmp}/wysecloud-gitops-test${WYSE_TEST_ID:+-$WYSE_TEST_ID}}
HINTS_DIR=${HINTS_DIR:-$REPO/test/hints}
PORT_OFFSET=${WYSE_TEST_PORT_OFFSET:-0}

declare -A ROUTE_CONTAINER=()    # public host -> container name
declare -A ROUTE_PORT=()         # public host -> production (container) port
declare -A ROUTE_QUADLET=()      # route file base name -> quadlet base name
declare -A CONTAINER_QUADLET=()  # container name -> quadlet file base name
declare -A HINT_PORT=()          # container name -> test host port (hints)
STACK_CONTAINERS=()

for q in "$REPO"/etc/containers/systemd/*.container; do
  cn=$(sed -n 's/^ContainerName=//p' "$q" | head -1)
  [ -n "$cn" ] && CONTAINER_QUADLET[$cn]=$(basename "$q" .container)
done

for h in "$HINTS_DIR"/*.env; do
  [ -e "$h" ] || continue
  tp=$(sed -n 's/^TEST_PORT=//p' "$h" | head -1 | tr -d "\"' ")
  [ -n "$tp" ] || continue
  base=$(basename "$h" .env)
  for cn in "${!CONTAINER_QUADLET[@]}"; do
    [ "${CONTAINER_QUADLET[$cn]}" = "$base" ] && HINT_PORT[$cn]=$tp
  done
done

# shellcheck disable=SC2016 # backticks are literal here: they are traefik's Host(`...`) syntax
for f in "$REPO"/etc/traefik/dynamic/*.yml; do
  url=$(grep -oE 'url: http://[^ ]+' "$f" | head -1 | sed 's|url: http://||' || true)
  [ -n "$url" ] || continue
  cn=${url%%:*}
  # only containers this repo declares (hooks.yml, plutoscloud.yml point elsewhere)
  [ -n "${CONTAINER_QUADLET[$cn]:-}" ] || continue
  # the route file name is the public service name (https://<name>.yetenol.de)
  ROUTE_QUADLET[$(basename "$f" .yml)]=${CONTAINER_QUADLET[$cn]}
  host=$(grep -oE 'Host\(`[^`]+`\)' "$f" | head -1 | sed 's/Host(`//; s/`)//' || true)
  [ -n "$host" ] || continue
  ROUTE_CONTAINER[$host]=$cn
  ROUTE_PORT[$host]=${url##*:}
done

test_port_of() { # <container name> — prints the test host port (incl. offset)
  local cn=$1 h p=""
  if [ -n "${HINT_PORT[$cn]:-}" ]; then p=${HINT_PORT[$cn]}
  else
    for h in "${!ROUTE_CONTAINER[@]}"; do
      if [ "${ROUTE_CONTAINER[$h]}" = "$cn" ]; then p=${ROUTE_PORT[$h]}; break; fi
    done
  fi
  [ -n "$p" ] || return 1
  printf '%s' "$((10#$p + 10#$PORT_OFFSET))"
}

# resolve_quadlet <name> — the quadlet base name a service name resolves to:
# the quadlet of that name when it exists (miniflux), else the quadlet behind
# the traefik route file of that name (immich -> immich-server, the quadlet
# serving https://photos.yetenol.de via etc/traefik/dynamic/immich.yml).
# Fails when neither exists.
resolve_quadlet() {
  local name=$1
  if [ -f "$REPO/etc/containers/systemd/$name.container" ]; then
    printf '%s' "$name"
  elif [ -n "${ROUTE_QUADLET[$name]:-}" ]; then
    printf '%s' "${ROUTE_QUADLET[$name]}"
  else
    return 1
  fi
}

url_sed_args() { # sed args rewriting public https URLs to localhost test addresses
  local args=() h p
  for h in "${!ROUTE_CONTAINER[@]}"; do
    p=$(test_port_of "${ROUTE_CONTAINER[$h]}") || continue
    args+=(-e "s|https://$h|http://localhost:$p|g")
  done
  printf '%s\n' "${args[@]}"
}

rewrite_url() { # <string> — public URLs only
  local args=()
  mapfile -t args < <(url_sed_args)
  if [ ${#args[@]} -gt 0 ]; then printf '%s' "$1" | sed "${args[@]}"; else printf '%s' "$1"; fi
}

rewrite_hostnames() { # <string> — container names in URL-authority host position
  # only an exact host match is rewritten (postgres://miniflux:pw@miniflux_postgres/db
  # keeps its user and db name); bare hostnames without a scheme are left alone.
  # Under WYSE_TEST_PORT_OFFSET the port shifts too: an explicit port is the
  # container's pre-offset test port, and a missing port (e.g. the setup
  # snippet's DATABASE_URL) gets the container's shifted test port made
  # explicit — at offset 0 nothing changes.
  local v=$1 cn scheme auth userinfo hostport host port rest p
  for cn in "${STACK_CONTAINERS[@]}"; do
    if [[ $v =~ ^([a-zA-Z][a-zA-Z0-9+.-]*://)([^/]*)(/.*)?$ ]]; then
      scheme=${BASH_REMATCH[1]}; auth=${BASH_REMATCH[2]}; rest=${BASH_REMATCH[3]:-}
      userinfo=""; hostport=$auth
      if [[ $auth == *@* ]]; then userinfo=${auth%%@*}@; hostport=${auth##*@}; fi
      host=${hostport%%:*}; port=""
      [[ $hostport == *:* ]] && port=:${hostport##*:}
      if [ "$host" = "$cn" ]; then
        if [ "$PORT_OFFSET" != 0 ]; then
          if [ -n "$port" ]; then
            p=${port#:}
            [[ $p =~ ^[0-9]+$ ]] && port=:$((10#$p + 10#$PORT_OFFSET))
          elif p=$(test_port_of "$cn"); then
            port=:$p
          fi
        fi
        v=$scheme$userinfo"localhost"$port$rest
      fi
    fi
  done
  printf '%s' "$v"
}

rewrite_value() { # <string> — for env values and config file lines
  rewrite_hostnames "$(rewrite_url "$1")"
}

rewrite_hostpath() { # <host path> — for volume sources and EnvironmentFile locations
  local args=()
  mapfile -t args < <(url_sed_args)
  args+=(-e "s|/var/mnt/data|$STATE/mnt|g")
  printf '%s' "$1" | sed "${args[@]}"
}

rewrite_file() { # <path> — rewrite_value line-wise, in place
  local args=() tmp line
  mapfile -t args < <(url_sed_args)
  [ ${#args[@]} -gt 0 ] && sed -i "${args[@]}" "$1"
  tmp=$(mktemp)
  while IFS= read -r line || [ -n "$line" ]; do
    rewrite_hostnames "$line"
    printf '\n'
  done < "$1" > "$tmp"
  cat "$tmp" > "$1"
  rm -f "$tmp"
}
