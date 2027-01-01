#!/bin/bash
# shellcheck shell=bash
# Shared fixture for test/: a real Pocket ID as the identity provider, with
# this repo's own etc/pocket-id/ applied by the repo's own
# wysecloud-pocket-id-apply and test users seeded through the admin API.
# Service stacks are NOT started here — test/lib/quadlet-up.sh <name> starts
# any service from its quadlet against this fixture (see test/README.md).
#
# Design (see test/README.md):
# - All containers run with --network host, so "localhost" means the same
#   thing in every container: no published ports, no DNS setup, identical on
#   Linux CI, WSL and podman machine.
# - Pocket ID gets APP_URL=http://localhost:<1411+offset> ("localhost" is a
#   valid WebAuthn RPID; an IP address is not) and otherwise mirrors the
#   production env of etc/containers/systemd/pocket-id.container. The port
#   must match what test/lib/routemap.sh derives for pocket-id from the
#   traefik route (pocket-id.yml) plus WYSE_TEST_PORT_OFFSET; the host-side
#   healthz check below fails loudly if they ever diverge.
# - etc/pocket-id/ is copied to the state dir and only its URLs and secret
#   paths are rewritten to the test addresses ("test mode", test/lib/prepare.sh);
#   every other field — pkceEnabled, allowedGroups, scopes — is used verbatim,
#   so a config bug in the repo fails the test.
# - usr/local/bin/wysecloud-pocket-id-apply runs unmodified against the test
#   Pocket ID: the production tooling is what applies the clients.
#
# Usage: test/lib/fixture.sh up | down
# Host needs: bash, podman, coreutils. Everything that needs curl/jq/openssl
# runs in the driver image (test/Containerfile.driver).
#
# WYSE_TEST_ID (optional, lowercase letters/digits/dashes, e.g. a git worktree
# name) isolates this instance from another one on the same host: the state
# dir, container names, the data volume and the driver image tag all carry
# the ID. WYSE_TEST_PORT_OFFSET (optional, non-negative integer) shifts every
# test host port — Pocket ID binds 1411 + offset via its PORT env (and its
# v3.6 cluster peer UDP port 1414 + offset via CLUSTER_PORT), stack ports
# shift in routemap.sh with listen remap via test/hints/ — so instances can
# run stacks simultaneously. STATE overrides the state dir like in the other
# test/lib scripts.

set -euo pipefail
cd "$(dirname "$0")/../.."

STATE_DIR="${STATE:-${TMPDIR:-/tmp}/wysecloud-gitops-test${WYSE_TEST_ID:+-$WYSE_TEST_ID}}"
DRIVER_IMAGE=localhost/wysecloud-test-driver${WYSE_TEST_ID:+:$WYSE_TEST_ID}
POCKET_ID_IMAGE=ghcr.io/pocket-id/pocket-id:v3          # = pocket-id.container
PID_NAME=wysecloud-test${WYSE_TEST_ID:+-$WYSE_TEST_ID}-pocket-id
PID_VOLUME=wysecloud-test${WYSE_TEST_ID:+-$WYSE_TEST_ID}-pid-data

log() { echo "$*" >&2; }
die() { log "$*"; exit 1; }

case ${WYSE_TEST_ID:-} in
  '') ;;
  *[!a-z0-9-]*) die "WYSE_TEST_ID must be lowercase letters, digits and dashes (got: $WYSE_TEST_ID)";;
esac
case ${WYSE_TEST_PORT_OFFSET:-0} in
  *[!0-9]*) die "WYSE_TEST_PORT_OFFSET must be a non-negative integer (got: ${WYSE_TEST_PORT_OFFSET:-})";;
esac
# 1411 = the pocket-id route port (pocket-id.yml); routemap.sh derives the
# same port + WYSE_TEST_PORT_OFFSET for client URL rewrites, so both shift
# together. PORT (image default 1411) makes the offset effective. v3.6's
# cluster peer listener binds a fixed UDP port (default 1414) independent of
# PORT — CLUSTER_PORT shifts it too, or concurrent instances collide on it.
PORT_OFFSET=${WYSE_TEST_PORT_OFFSET:-0}
POCKET_ID_PORT=$((1411 + 10#$PORT_OFFSET))
CLUSTER_PORT=$((1414 + 10#$PORT_OFFSET))
POCKET_ID_URL=http://localhost:$POCKET_ID_PORT

rand_b64() { head -c 32 /dev/urandom | base64; }
rand_hex() { head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n'; }

# driver <repo-script> [podman-run-args...] — run a repo script in the driver
# image with the repo at /pwd (ro) and the state dir at /tmp/test (rw).
# Invoked through bash: the executable bit does not survive a Windows working
# copy (core.fileMode=false), but CI checks the repo out on Linux.
driver() {
  local script=$1; shift
  podman run --rm --network host \
    -v "$PWD":/pwd:ro,z -v "$STATE_DIR":/tmp/test:z \
    -e STATIC_API_KEY="$STATIC_API_KEY" \
    -e WYSE_TEST_PORT_OFFSET="$PORT_OFFSET" \
    "$@" "$DRIVER_IMAGE" bash "/pwd/$script"
}

wait_healthy() { # wait_healthy <container> <cmd...>
  local name=$1; shift
  for _ in $(seq 60); do
    if podman exec "$name" "$@" >/dev/null 2>&1; then return 0; fi
    sleep 1
  done
  podman logs "$name" >&2 || true
  die "$name did not become healthy"
}

up() {
  [ ! -e "$STATE_DIR" ] || die "$STATE_DIR exists — run down first (another run active?)"
  mkdir -p "$STATE_DIR"
  STATIC_API_KEY=$(rand_hex)
  ENCRYPTION_KEY=$(rand_b64)
  printf 'STATIC_API_KEY=%s\n' "$STATIC_API_KEY" > "$STATE_DIR/pocket-id.env"
  chmod 0600 "$STATE_DIR/pocket-id.env"

  log "building driver image"
  podman build -q -t "$DRIVER_IMAGE" -f test/Containerfile.driver test >/dev/null

  log "starting Pocket ID ($POCKET_ID_IMAGE)"
  podman run -d --name "$PID_NAME" --network host \
    -e APP_URL="$POCKET_ID_URL" \
    -e PORT="$POCKET_ID_PORT" \
    -e CLUSTER_PORT="$CLUSTER_PORT" \
    -e TRUST_PROXY=false \
    -e ALLOW_USER_SIGNUPS=disabled \
    -e ANALYTICS_DISABLED=true \
    -e EMAILS_VERIFIED=true \
    -e 'ENABLED_FEATURES=["customClaims"]' \
    -e AUTO_CREATE_CLIENT_SECRET=false \
    -e ENCRYPTION_KEY="$ENCRYPTION_KEY" \
    -e STATIC_API_KEY="$STATIC_API_KEY" \
    -v "$PID_VOLUME":/app/data \
    "$POCKET_ID_IMAGE" >/dev/null
  wait_healthy "$PID_NAME" /app/pocket-id healthcheck
  # host-side check, in the driver image so the host needs no curl: the port
  # above must be the one test/lib/routemap.sh derives for pocket-id from the
  # traefik route (pocket-id.yml), or client URL rewrites point nowhere
  podman run --rm --network host "$DRIVER_IMAGE" \
    curl -sf -o /dev/null "$POCKET_ID_URL/healthz" \
    || die "Pocket ID not reachable at $POCKET_ID_URL — port mismatch with the route map?"

  log "preparing the test-mode copy of etc/pocket-id/"
  driver test/lib/prepare.sh

  log "applying etc/pocket-id/ with the repo's own wysecloud-pocket-id-apply"
  driver usr/local/bin/wysecloud-pocket-id-apply \
    -e CONF=/tmp/test/pocket-id-conf \
    -e ENV_FILE=/tmp/test/pocket-id.env \
    -e POCKET_ID_URL="$POCKET_ID_URL"

  log "seeding test users"
  driver test/lib/seed.sh -e POCKET_ID_URL="$POCKET_ID_URL"

  # A user with zero passkeys gets Pocket ID's "add a passkey" page on every
  # /settings visit (where the login-code link lands); the skip does not
  # survive a session end, so seed one throwaway passkey per fixture up.
  log "seeding a throwaway passkey for the browser sign-in user"
  driver test/lib/seed-passkey.sh -e POCKET_ID_URL="$POCKET_ID_URL"

  # service stacks register themselves here (test/lib/quadlet-up.sh); down
  # stops everything listed
  echo "$PID_NAME" > "$STATE_DIR/containers"
  : > "$STATE_DIR/stack-containers"
  cat > "$STATE_DIR/state.env" <<EOF
POCKET_ID_URL=$POCKET_ID_URL
STATIC_API_KEY=$STATIC_API_KEY
EOF
  log "fixture up: Pocket ID at $POCKET_ID_URL"
  log "start a service stack with: test/lib/quadlet-up.sh <quadlet-name>"
}

down() {
  if [ -f "$STATE_DIR/containers" ]; then
    while IFS= read -r c; do
      podman rm -f "$c" >/dev/null 2>&1 || true
    done < "$STATE_DIR/containers"
  fi
  podman rm -f "$PID_NAME" >/dev/null 2>&1 || true
  podman volume rm -f "$PID_VOLUME" >/dev/null 2>&1 || true
  # files a container wrote with its own uid (e.g. postgres) belong to a
  # subuid the host user cannot delete directly; podman unshare maps them
  rm -rf "$STATE_DIR" 2>/dev/null || podman unshare rm -rf "$STATE_DIR"
  log "fixture down"
}

case ${1:-} in
  up) up ;;
  down) down ;;
  *) die "usage: $0 up|down" ;;
esac
