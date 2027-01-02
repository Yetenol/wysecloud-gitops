# shellcheck shell=bash
# Sourced by test/run.sh and test/server.bats: one disposable server per
# workspace. Podman picks a free port; --rm deletes the data with the server.
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
SERVER=wysecloud-test-$(basename "$ROOT" | tr -c 'a-zA-Z0-9\n' -)-$(cksum <<<"$ROOT" | cut -c1-5)
QUADLETS=$ROOT/etc/containers/systemd

# The services behind Traefik, by quadlet name
services() { grep -l '^Network=proxy.network' "$QUADLETS"/*.container | xargs -n1 basename -s .container | grep -vxE 'traefik|pocket-id'; }

# route <service>: its public hostname, from the Traefik route to its container
route() {
  local name; name=$(sed -n 's/^ContainerName=//p' "$QUADLETS/$1.container")
  # shellcheck disable=SC2016 # a literal backtick
  grep -lF "http://$name:" "$ROOT"/etc/traefik/dynamic/*.yml | xargs grep -hoP 'Host\(`\K[^`]+' | head -1
}

on_server() { podman exec -i "$SERVER" "$@"; }

# server_up <service>: boot with Traefik, Pocket ID and every quadlet of the
# service (immich-server -> immich-*) and wait until systemd is done
server_up() {
  local group=${1%-server}
  # Into the workstation's store, which the server shares: downloaded once
  # (CI's Podman 4.9 has no pull --policy)
  local image
  # shellcheck disable=SC2013 # one image per word
  for image in $(sed -n 's/^Image=//p' "$QUADLETS"/{traefik,pocket-id,"$group"*}.container); do
    podman image exists "$image" || podman pull -q "$image" >/dev/null || return
  done
  podman build -q -t "localhost/$SERVER" --build-arg SERVICE="$group" \
    -f "$ROOT/test/server/Containerfile" "$ROOT" >/dev/null || return
  podman run -d --rm --replace --name "$SERVER" --privileged --systemd=always \
    -p 127.0.0.1::443 -v /var/mnt/data -v /var/lib/containers \
    -v "$(podman info --format '{{.Store.GraphRoot}}')":/host-images:ro \
    "localhost/$SERVER" >/dev/null || return
  local deadline=$((SECONDS + 600))
  # degraded (exit code 1) is normal, see failed_units
  until [[ $(on_server systemctl is-system-running 2>/dev/null) =~ ^(running|degraded)$ ]]; do
    podman container exists "$SERVER" || { echo "the server stopped while booting" >&2; return 1; }
    [ $SECONDS -lt $deadline ] || { echo "still booting after 10 min:" >&2; on_server systemctl list-jobs >&2; return 1; }
    sleep 2
  done
  on_repo_script seed.sh
}

server_down() { podman rm -fv -t 5 "$SERVER" >/dev/null 2>&1 || true; }

# The repo's units that failed, with their log. Fedora CoreOS units that
# cannot run in a container (auditd, chronyd, ...) fail too, not ours to test.
failed_units() {
  on_server sh -c 'systemctl --failed --plain --no-legend | cut -d" " -f1 | while read -r u; do
    systemctl show -P SourcePath -P FragmentPath "$u" | grep -q "^/etc/" || continue
    echo "FAILED: $u"; journalctl -b --no-pager -o cat -n 20 -u "$u"; done'
}

# on_repo_script <test/lib script> [VAR=value...]: run it on the server, with
# the public names leading to Traefik. Traefik rejects API keys, so the admin
# API is called on the container directly.
on_repo_script() {
  local script=$1; shift
  # shellcheck disable=SC2016 # expanded on the server
  on_server env "$@" CURL_HOME=/etc/test-tls bash -c '
    STATIC_API_KEY=$(sed -n "s/^STATIC_API_KEY=//p" /var/mnt/data/@pocket-id/secrets/pocket-id.env)
    POCKET_ID_ADMIN_URL=http://$(podman inspect pocket-id --format "{{(index .NetworkSettings.Networks \"proxy\").IPAddress}}"):1411
    POCKET_ID_URL=https://auth.yetenol.de
    export STATIC_API_KEY POCKET_ID_ADMIN_URL POCKET_ID_URL
    exec bash -s' < "$ROOT/test/lib/$script"
}
