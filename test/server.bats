# shellcheck shell=bash
# Boots the real server once per service and checks what must hold for each.
# The cases come from the quadlets: a new service is covered without a change.
# shellcheck source=/dev/null
source "$BATS_TEST_DIRNAME/server/server.sh"

teardown() { server_down; }

check_service() {
  local service=$1 host; host=$(route "$service")
  server_up "$service"

  echo "# every unit starts"
  run failed_units; echo "$output"; [ -z "$output" ]
  [ "$(on_server systemctl is-active "$service")" = active ]

  echo "# https://$host answers through Traefik with a valid certificate"
  on_server env CURL_HOME=/etc/test-tls curl -sSf -o /dev/null --max-time 20 "https://$host/"

  if [ -f "$ROOT/test/lib/flow-$service-login.sh" ]; then
    echo "# sign-in through Pocket ID"
    on_repo_script "flow-$service-login.sh" USERNAME=quantum-test APP_URL="https://$host"
  fi
  if [ "$service" = filebrowser ]; then
    echo "# a user outside allowedGroups is refused"
    on_repo_script flow-filebrowser-login.sh USERNAME=outsider EXPECT=denied APP_URL="https://$host"
  fi
}

for service in $(services); do
  signs_in=; [ ! -f "$ROOT/test/lib/flow-$service-login.sh" ] || signs_in=' and signs in'
  bats_test_function --description "$service starts, answers$signs_in" -- check_service "$service"
done
