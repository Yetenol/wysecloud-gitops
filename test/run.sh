#!/bin/bash
# Run one service on a disposable test server, to look at it in the browser.
# Ctrl-C removes the server and its data. Usage: bash test/run.sh <service>
set -euo pipefail
# shellcheck source=/dev/null
source "$(dirname "$0")/server/server.sh"
if ! grep -qx "${1:-}" <<<"$(services)"; then
  echo "usage: bash test/run.sh <service>, one of: $(services | xargs)" >&2; exit 1
fi
trap server_down EXIT
echo "booting the test server, a first run downloads the images..."
server_up "$1"
failed_units
# The browser trusts this one certificate, and --test-type hides its warning about the flags
test_key=$(on_server sh -c 'openssl x509 -in /etc/test-tls/cert.pem -noout -pubkey | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64')
cat <<EOF

Open in a separate browser profile, from PowerShell or cmd on Windows ("start brave" works too):
  cmd /c start chrome --user-data-dir=%TEMP%\\$SERVER --test-type --ignore-certificate-errors-spki-list=$test_key "--host-resolver-rules=MAP *.yetenol.de 127.0.0.1:$(podman port "$SERVER" 443 | cut -d: -f2)" https://auth.yetenol.de/login/alternative/code
Login code (single use, 30 min): $(on_repo_script login-code-mint.sh 2>/dev/null)
Then open: https://$(route "$1")

Shell on the server: podman exec -it $SERVER bash
Ctrl-C removes it. Log:
EOF
on_server journalctl -f -n 0 -o cat -u "$1"
