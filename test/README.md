# Tests

A bats suite that runs the **real services with this repo's own config** and
drives real sign-in flows against them — the runtime bugs that static checks
cannot see (wrong env var names, OIDC client settings an app cannot honor,
claim requirements). Same suite locally and in CI:

```sh
bats -r test/        # needs bash, podman and bats on the host
```

CI runs the suite in the `test` job of `.github/workflows/test.yml` on every
pull request. Failures reach the PR as annotations: the test step tees bats'
TAP output to a file and feeds it to `lib/annotate.sh`, which prints
`::error::` workflow commands
to stdout — the runner converts them with no token scopes, so the job needs
`contents: read` only. Everything that needs curl/jq/openssl
runs in the driver image (`Containerfile.driver`), so the host needs nothing
but podman.

## Layout

- `check/*.bats` — the static checks: butane transpile + ignition-validate
  (no files written), quadlet dry-run, nftables check, shellcheck. Every tool
  runs in a container.
- `lib/fixture.sh up|down` — starts/stops the fixture: a real Pocket ID and
  the real service container(s), wired with the repo's files. State lives in
  `${TMPDIR:-/tmp}/wysecloud-gitops-test` (addresses, test API key).
- `lib/prepare.sh` — builds the *test-mode* copies of the repo config
  (runs in the driver image).
- `lib/seed.sh` — creates the test users through Pocket ID's admin API.
- `lib/flow-*.sh` — the sign-in flows, run in the driver image.
- `lib/annotate.sh` — turns bats' TAP output into PR annotations in CI
  (stdout workflow commands, no token scopes).
- `auth/*.bats` — the tests; `setup_file` brings the fixture up once per file.
- `Containerfile.driver` — alpine + bash/curl/jq/openssl.

## Design

- **All containers run with `--network host`**, so `localhost` means the same
  thing in every container: no published ports, no DNS setup, identical on
  Linux CI, WSL and podman machine. Pocket ID gets
  `APP_URL=http://localhost:1411` — `localhost` is a valid WebAuthn RPID, an
  IP address is not — and otherwise mirrors the production env of
  `etc/containers/systemd/pocket-id.container`.
- **Test mode rewrites only what must differ**: URLs, the port, secret file
  paths, and the cosmetic logo URLs (Pocket ID downloads them at apply time).
  Every other field — `pkceEnabled`, `allowedGroups`, scopes, `adminGroup`,
  read-only sources — comes from the repo **verbatim**, so a config bug in the
  repo fails the test. `prepare.sh` fails loudly if the repo config changes
  shape.
- **The production tooling is what's tested**: `usr/local/bin/wysecloud-pocket-id-apply`
  runs unmodified against the test Pocket ID and applies `etc/pocket-id/`.
- **Pocket ID is passkey-only**; the admin-minted one-time login code (the
  same "Login code" action the admin UI offers) is the scriptable sign-in
  seam. Codes are single-use, so every flow run mints a fresh one through the
  admin API.
- The flow follows redirects the way a browser does, including Pocket ID's
  consent interaction (`/api/oidc/interactions/:id/complete`).

## What the Quantum tests cover

`auth/quantum-login.bats` drives the full OIDC authorization-code flow
against a real Filebrowser Quantum with `etc/filebrowser/config.yaml` and
`etc/pocket-id/clients/backups.json`:

1. sign-in completes: login initiation → authorize → login code → consent →
   callback → authenticated session, and the `adminGroup` mapping grants
   admin rights (`/api/users` answers 200);
2. a user outside the client's `allowedGroups` is refused
   (`oidc_access_denied` — as an error redirect or a 403 at the interaction
   complete step, depending on the Pocket ID version) and gets no session.

This is the bug class from PRs #17, #18, #34, #35 and #38 — e.g. setting
`"pkceEnabled": true` in `backups.json` makes test 1 fail with Pocket ID's
"client requires PKCE, but the code_challenge parameter is missing".

## Adding a test for a new app

1. Extend `lib/fixture.sh up` to start the app container with its repo config
   (test-mode copy from `lib/prepare.sh` if URLs must differ).
2. Add the app's client to the seed users/groups as needed.
3. Write `lib/flow-<app>.sh` (runs in the driver image) and `auth/<app>.bats`.

Ports 1411 (Pocket ID) and 8080 (Quantum) are bound on the host network while
the fixture is up; `fixture.sh down` removes containers, volumes and state.
