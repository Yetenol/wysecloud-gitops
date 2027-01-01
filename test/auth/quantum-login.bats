# shellcheck shell=bash
# Auth tests: real OIDC sign-in flows against the fixture in test/lib/fixture.sh
# (a real Pocket ID) plus the service stack started from its quadlet by
# test/lib/quadlet-up.sh — here Filebrowser Quantum from filebrowser.container
# with test/hints/filebrowser.env. Run the whole suite from the repo root with:
# bats -r test/
#
# bats runs setup_file in its own process, so the fixture state is loaded in
# setup(), which shares the test's process.

setup_file() {
  REPO_ROOT=$(cd "$BATS_TEST_DIRNAME/../.." && pwd)
  # Invoke through bash, not by path: the executable bit does not survive a
  # Windows working copy (core.fileMode=false), but CI checks out on Linux.
  run bash "$REPO_ROOT/test/lib/fixture.sh" up
  if [ "$status" -ne 0 ]; then
    echo "$output" >&2
    false
  fi
  run bash "$REPO_ROOT/test/lib/quadlet-up.sh" filebrowser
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

flow() { # flow <username> <success|denied>
  run podman run --rm --network host \
    -v "$REPO_ROOT":/pwd:ro,z \
    -e USERNAME="$1" -e EXPECT="$2" -e STATIC_API_KEY="$STATIC_API_KEY" \
    -e QUANTUM_URL="$FILEBROWSER_URL" -e POCKET_ID_URL="$POCKET_ID_URL" \
    "localhost/wysecloud-test-driver${WYSE_TEST_ID:+:$WYSE_TEST_ID}" bash /pwd/test/lib/flow-quantum-login.sh
  if [ "$status" -ne 0 ]; then echo "$output"; fi
}

@test "Quantum: sign-in through Pocket ID completes and grants admin rights" {
  flow quantum-test success
  [ "$status" -eq 0 ]
  [[ "$output" == *"FLOW OK"* ]]
}

@test "Quantum: a user outside the client's allowedGroups is refused" {
  flow outsider denied
  [ "$status" -eq 0 ]
  [[ "$output" == *"FLOW OK (denied)"* ]]
}
