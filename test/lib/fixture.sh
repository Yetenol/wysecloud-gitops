#!/bin/bash
# shellcheck shell=bash
# Test fixture for test/: a real Pocket ID and a real Filebrowser Quantum,
# wired with this repo's own files, plus scripted OIDC login flows.
#
# Design (see test/README.md):
# - All containers run with --network host, so "localhost" means the same
#   thing in every container: no published ports, no DNS setup, identical on
#   Linux CI, WSL and podman machine.
# - Pocket ID gets APP_URL=http://localhost:1411 ("localhost" is a valid
#   WebAuthn RPID; an IP address is not) and otherwise mirrors the production
#   env of etc/containers/systemd/pocket-id.container.
# - etc/pocket-id/ and etc/filebrowser/config.yaml are copied to a temp dir
#   and only their URLs and secret paths are rewritten to the test addresses
#   ("test mode"); every other field — pkceEnabled, allowedGroups, scopes,
#   adminGroup — is used verbatim, so a config bug in the repo fails the test.
# - usr/local/bin/wysecloud-pocket-id-apply runs unmodified against the test
#   Pocket ID: the production tooling is what applies the clients.
#
# Usage: test/lib/fixture.sh up | down
# Host needs: bash, podman, coreutils. Everything that needs curl/jq/openssl
# runs in the driver image (test/Containerfile.driver).

set -euo pipefail
cd "$(dirname "$0")/../.."

STATE_DIR="${TMPDIR:-/tmp}/wysecloud-gitops-test"
DRIVER_IMAGE=localhost/wysecloud-test-driver
POCKET_ID_IMAGE=ghcr.io/pocket-id/pocket-id:v3          # = pocket-id.container
QUANTUM_IMAGE=ghcr.io/gtsteffaniak/filebrowser:2-stable # = filebrowser.container
PID_NAME=wysecloud-test-pocket-id
Q_NAME=wysecloud-test-quantum
POCKET_ID_URL=http://localhost:1411
QUANTUM_URL=http://localhost:8080

log() { echo "$*" >&2; }
die() { log "$*"; exit 1; }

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
  mkdir -p "$STATE_DIR/secrets/clients" "$STATE_DIR/restic"
  STATIC_API_KEY=$(rand_hex)
  ENCRYPTION_KEY=$(rand_b64)
  printf 'STATIC_API_KEY=%s\n' "$STATIC_API_KEY" > "$STATE_DIR/pocket-id.env"
  chmod 0600 "$STATE_DIR/pocket-id.env"

  log "building driver image"
  podman build -q -t "$DRIVER_IMAGE" -f test/Containerfile.driver test >/dev/null

  log "starting Pocket ID ($POCKET_ID_IMAGE)"
  podman run -d --name "$PID_NAME" --network host \
    -e APP_URL="$POCKET_ID_URL" \
    -e TRUST_PROXY=false \
    -e ALLOW_USER_SIGNUPS=disabled \
    -e ANALYTICS_DISABLED=true \
    -e EMAILS_VERIFIED=true \
    -e 'ENABLED_FEATURES=["customClaims"]' \
    -e AUTO_CREATE_CLIENT_SECRET=false \
    -e ENCRYPTION_KEY="$ENCRYPTION_KEY" \
    -e STATIC_API_KEY="$STATIC_API_KEY" \
    -v wysecloud-test-pid-data:/app/data \
    "$POCKET_ID_IMAGE" >/dev/null
  wait_healthy "$PID_NAME" /app/pocket-id healthcheck

  log "preparing test-mode copies of the repo config"
  driver test/lib/prepare.sh

  log "applying etc/pocket-id/ with the repo's own wysecloud-pocket-id-apply"
  driver usr/local/bin/wysecloud-pocket-id-apply \
    -e CONF=/tmp/test/pocket-id-conf \
    -e ENV_FILE=/tmp/test/pocket-id.env \
    -e POCKET_ID_URL="$POCKET_ID_URL"

  log "seeding test users"
  driver test/lib/seed.sh

  log "starting Quantum ($QUANTUM_IMAGE)"
  local secret
  secret=$(sed -n 's/^FB_OIDC_CLIENT_SECRET=//p' "$STATE_DIR/secrets/clients/backups.env")
  [ -n "$secret" ] || die "no client secret in secrets/clients/backups.env (apply step failed?)"
  podman run -d --name "$Q_NAME" --network host --user root \
    -e FILEBROWSER_CONFIG=/tmp/test/filebrowser-config.yaml \
    -e FB_OIDC_CLIENT_SECRET="$secret" \
    -v "$STATE_DIR":/tmp/test:ro,z \
    -v wysecloud-test-q-data:/home/filebrowser/data \
    -v "$STATE_DIR/restic":/mnt/restic:ro,z \
    "$QUANTUM_IMAGE" >/dev/null
  wait_healthy "$Q_NAME" curl -sf -o /dev/null http://127.0.0.1:8080/health

  # The flow mints its own single-use login codes through the admin API, so
  # the state only carries the addresses and the (test) static API key.
  cat > "$STATE_DIR/state.env" <<EOF
POCKET_ID_URL=$POCKET_ID_URL
QUANTUM_URL=$QUANTUM_URL
STATIC_API_KEY=$STATIC_API_KEY
EOF
  log "fixture up: Pocket ID at $POCKET_ID_URL, Quantum at $QUANTUM_URL"
}

down() {
  podman rm -f "$PID_NAME" "$Q_NAME" >/dev/null 2>&1 || true
  podman volume rm -f wysecloud-test-pid-data wysecloud-test-q-data >/dev/null 2>&1 || true
  rm -rf "$STATE_DIR"
  log "fixture down"
}

case ${1:-} in
  up) up ;;
  down) down ;;
  *) die "usage: $0 up|down" ;;
esac
