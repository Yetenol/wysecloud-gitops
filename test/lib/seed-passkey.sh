#!/bin/bash
# shellcheck shell=bash
# Runs in the driver image (invoked by test/lib/fixture.sh after seed.sh):
# register a throwaway passkey for a fixture user through the WebAuthn
# registration ceremony, driven entirely with curl/jq/openssl — no browser.
#
# Why: Pocket ID's web UI sends any signed-in user with zero passkeys to its
# "add a passkey" page on every visit under /settings — which is where the
# login-code link lands after sign-in. The skip it offers lives in localStorage
# and is deliberately deleted when the session ends, so it cannot survive a
# fixture restart. Seeding one passkey per fixture up makes the prompt never
# appear. The key is throwaway (generated here, fresh on every up, never
# leaves this script); sign-in stays via the admin-minted login code.
#
# The ceremony uses attestation format "none", which needs no signature — only
# SHA-256 and CBOR encoding of small fixed structures, assembled here with
# printf/openssl into files (bash variables cannot hold NUL bytes). The session
# that may enroll comes from exchanging a fresh admin-minted login code, the
# same seam test/lib/login-code-mint.sh uses; Pocket ID lets such a session
# enroll within a short window after sign-in.
#
# Env: POCKET_ID_URL, STATIC_API_KEY (required), USERNAME (default quantum-test).
# Fails loudly: a changed upstream endpoint must not silently bring the
# add-passkey prompt back.
set -euo pipefail
P=${POCKET_ID_URL:?POCKET_ID_URL not set}
KEY=${STATIC_API_KEY:?STATIC_API_KEY not set}
USERNAME=${USERNAME:-quantum-test}

log() { echo "seed-passkey: $*" >&2; }
die() { log "$*"; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

api() { # api <method> <path> [json] — admin API with the static key
  local args=(-sS -X "$1" -H "X-API-Key: $KEY")
  [ $# -ge 3 ] && args+=(-H 'Content-Type: application/json' -d "$3")
  curl "${args[@]}" "$P/api$2"
}

b64url() { base64 -w0 | tr '+/' '-_' | tr -d '='; }   # base64url, no padding

# 1. A session that may enroll: mint a login code and exchange it for a cookie jar.
USERID=$(api GET "/admin/users?search=$USERNAME" | jq -r --arg n "$USERNAME" \
  'first(.data[] | select(.username == $n) | .id) // empty')
[ -n "$USERID" ] || die "user '$USERNAME' not found (seeded users: quantum-test, outsider)"
CODE=$(api POST "/admin/users/$USERID/one-time-access-token" '{"ttl":"5m"}' | jq -r .token)
[ -n "$CODE" ] && [ "$CODE" != null ] || die "minting a login code for $USERNAME failed"
JAR=$tmp/jar
HTTP=$(curl -sS -c "$JAR" -o /dev/null -w '%{http_code}' -X POST \
  -H 'Content-Type: application/json' -d "{\"token\":\"$CODE\"}" \
  "$P/api/one-time-access-token")
[ "$HTTP" = 200 ] || die "exchanging the login code returned HTTP $HTTP"

# 2. Registration start: challenge and rp.id. The response also sets the
#    session-id cookie that register/finish requires, so save cookies again.
curl -sS -b "$JAR" -c "$JAR" "$P/api/webauthn/register/start" -o "$tmp/start.json" \
  || die "register/start request failed"
CHALLENGE=$(jq -r .challenge "$tmp/start.json")
RP_ID=$(jq -r .rp.id "$tmp/start.json")
[ -n "$CHALLENGE" ] && [ "$CHALLENGE" != null ] && [ -n "$RP_ID" ] && [ "$RP_ID" != null ] \
  || die "register/start returned no challenge or rp.id"

# 3. Build the credential. Layout (WebAuthn attestation, fmt "none"):
#      authData = rpIdHash || flags || signCount || aaguid || credIdLen || credId || coseKey
#      coseKey  = {1:2, 3:-7, -1:1, -2:x, -3:y}     (COSE EC2 key, ES256, P-256)
#      attObj   = {"fmt":"none", "attStmt":{}, "authData":authData}
printf '%s' "$RP_ID" | openssl dgst -sha256 -binary > "$tmp/rpidhash"
printf '\x45\x00\x00\x00\x00' > "$tmp/flags"       # UP|UV|AT, signCount 0
head -c 16 /dev/zero > "$tmp/aaguid"
openssl rand 32 > "$tmp/credid"
printf '\x00\x20' > "$tmp/credidlen"               # credentialId length 32, big-endian
openssl ecparam -name prime256v1 -genkey -noout -out "$tmp/key.pem"
# The uncompressed point is the last 65 bytes of the DER public key: 0x04 || x || y
openssl ec -in "$tmp/key.pem" -pubout -outform DER 2>/dev/null | tail -c 65 > "$tmp/point"
dd if="$tmp/point" bs=1 skip=1 count=32 of="$tmp/x" 2>/dev/null
dd if="$tmp/point" bs=1 skip=33 count=32 of="$tmp/y" 2>/dev/null
[ "$(wc -c < "$tmp/x")" = 32 ] && [ "$(wc -c < "$tmp/y")" = 32 ] \
  || die "could not extract the P-256 public key"
{
  printf '\xa5\x01\x02\x03\x26\x20\x01\x21\x58\x20'   # map(5){1:2, 3:-7, -1:1, -2:bytes(32)
  cat "$tmp/x"
  printf '\x22\x58\x20'                               # -3:bytes(32)
  cat "$tmp/y"
} > "$tmp/cose"
cat "$tmp/rpidhash" "$tmp/flags" "$tmp/aaguid" "$tmp/credidlen" "$tmp/credid" "$tmp/cose" \
  > "$tmp/authdata"

# clientDataJSON — origin must match APP_URL, challenge must match start's
jq -cn --arg c "$CHALLENGE" --arg o "$P" \
  '{type:"webauthn.create",challenge:$c,origin:$o,crossOrigin:false}' > "$tmp/clientdata.json"

# attestationObject; the byte-string length prefix wraps authData (< 256 bytes)
LEN=$(wc -c < "$tmp/authdata")
[ "$LEN" -lt 256 ] || die "authData too long for a one-byte CBOR length: $LEN"
{
  printf '\xa3\x63fmt\x64none\x67attStmt\xa0\x68authData\x58'
  printf '%b' "\\x$(printf '%02x' "$LEN")"
  cat "$tmp/authdata"
} > "$tmp/attobj"

CRED_ID=$(b64url < "$tmp/credid")
jq -n --arg id "$CRED_ID" \
  --arg att "$(b64url < "$tmp/attobj")" \
  --arg cd "$(b64url < "$tmp/clientdata.json")" \
  '{id:$id, rawId:$id, response:{attestationObject:$att, clientDataJSON:$cd}, type:"public-key"}' \
  > "$tmp/finish.json"

# 4. Finish.
RESP=$(curl -sS -b "$JAR" -X POST -H 'Content-Type: application/json' \
  -d @"$tmp/finish.json" "$P/api/webauthn/register/finish") \
  || die "register/finish request failed"
echo "$RESP" | jq -e '.id' >/dev/null \
  || die "register/finish refused the credential: $RESP"
log "registered a throwaway passkey for $USERNAME (fmt none, key generated in this script)"
