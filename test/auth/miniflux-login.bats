# shellcheck shell=bash
# Auth tests: a real OIDC sign-in flow with PKCE from Miniflux through the
# fixture Pocket ID. The Miniflux stack (miniflux + miniflux-postgres) is
# started from its quadlets by test/lib/quadlet-up.sh — no hints file, no
# per-service start code: production ports are kept (8080, 5432), the OIDC
# URLs are rewritten from the traefik route map, and the DATABASE_URL the
# setup snippet generates for miniflux_postgres is rewritten to localhost.
# Run the whole suite from the repo root with: bats -r test/

setup_file() {
  REPO_ROOT=$(cd "$BATS_TEST_DIRNAME/../.." && pwd)
  # Invoke through bash, not by path: the executable bit does not survive a
  # Windows working copy (core.fileMode=false), but CI checks out on Linux.
  run bash "$REPO_ROOT/test/lib/fixture.sh" up
  if [ "$status" -ne 0 ]; then
    echo "$output" >&2
    false
  fi
  run bash "$REPO_ROOT/test/lib/quadlet-up.sh" miniflux
  if [ "$status" -ne 0 ]; then
    echo "$output" >&2
    false
  fi
}

teardown_file() {
  bash "$REPO_ROOT/test/lib/fixture.sh" down >/dev/null 2>&1 || true
}

setup() {
  REPO_ROOT=$(cd "$BATS_TEST_DIRNAME/../.." && pwd)
  # shellcheck disable=SC1091
  source "${STATE:-${TMPDIR:-/tmp}/wysecloud-gitops-test${WYSE_TEST_ID:+-$WYSE_TEST_ID}}/state.env"
}

@test "Miniflux: sign-in through Pocket ID completes (PKCE)" {
  run podman run --rm --network host \
    -v "$REPO_ROOT":/pwd:ro,z \
    -e USERNAME=quantum-test -e STATIC_API_KEY="$STATIC_API_KEY" \
    -e MINIFLUX_URL="$MINIFLUX_URL" -e POCKET_ID_URL="$POCKET_ID_URL" \
    "localhost/wysecloud-test-driver${WYSE_TEST_ID:+:$WYSE_TEST_ID}" bash /pwd/test/lib/flow-miniflux-login.sh
  if [ "$status" -ne 0 ]; then echo "$output"; fi
  [ "$status" -eq 0 ]
  [[ "$output" == *"FLOW OK"* ]]
}
