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
- `lib/fixture.sh up|down` — the shared fixture: a real Pocket ID with
  `etc/pocket-id/` applied by the repo's own `wysecloud-pocket-id-apply` and
  test users seeded through the admin API. No service containers — those are
  started per test file (below). State lives in
  `${TMPDIR:-/tmp}/wysecloud-gitops-test` — suffixed with `-$WYSE_TEST_ID`
  when that is set, or `$STATE` outright (addresses, test API key, the list
  of started containers).
- `lib/quadlet-up.sh <name>` — the general service fixture: starts the stack
  declared by `etc/containers/systemd/<name>.container` against the running
  fixture, with test-mode rewrites derived from the repo's own declarations
  (see Design). `<name>` is the quadlet file base name or the public service
  name (`immich` → the `immich-server` quadlet behind the `photos.yetenol.de`
  route, resolved via `routemap.sh`). Registers the containers and
  `<NAME>_URL` in the state dir.
- `lib/run.sh <name>` — the single interactive command (`dotnet run` style),
  taking the same names as `quadlet-up.sh`: ensures the fixture is up, starts
  the stack, prints its URL and a fresh single-use login code for browser
  sign-in (`--no-code` suppresses it; mint more with `lib/login-code.sh`),
  opens the URL in the default browser (`RUN_NO_OPEN=1` to skip, `$BROWSER`
  to override) and prints a `podman logs -f` hint for tailing the service
  logs; Ctrl-C stops the stack, and the fixture too if the command started
  it (a fixture that was already running is left running).
- `lib/routemap.sh` — sourced module: the map from public URLs to containers
  and their test host ports, derived from `etc/traefik/dynamic/*.yml`, the
  quadlets' `ContainerName`s and `hints/`, shifted by `WYSE_TEST_PORT_OFFSET`.
- `lib/prepare.sh` — builds the test-mode copy of `etc/pocket-id/` (runs in
  the driver image): client URLs rewritten via the route map, secret paths to
  the production-mirroring state layout, logo URLs dropped.
- `lib/setup-snippet.sh` — runs a service's real setup snippet
  (`usr/local/lib/wysecloud/setup/<svc>`) with test helpers (mkdir instead of
  btrfs), in the driver image: secret-generation logic and variable names
  come from the repo verbatim. A snippet that starts a container itself
  (opencloud's `opencloud init`) cannot run podman in the driver image, so
  the call is recorded and `quadlet-up.sh` replays it on the host right after
  the snippet finishes — same arguments, same output redirect, same rootless
  ownership mapping.
- `lib/seed.sh` — creates the test users through Pocket ID's admin API.
- `lib/login-code.sh` — mints a one-time login code for browser sign-in
  (host wrapper; the minting runs in the driver image via
  `lib/login-code-mint.sh`). Prints the code on stdout, the sign-in page URL
  and an optional full link (with a `redirect` argument) on stderr.
- `lib/flow-*.sh` — the sign-in flows, run in the driver image.
- `lib/prestart-<name>.sh` / `lib/apply-<name>.sh` — optional per-service
  hooks run by `quadlet-up.sh`: the prestart hook runs before every start once
  the volume sources exist (preflight checks, and — with `REMAP=1`, when no
  `TEST_LISTEN_*` hint applies — a listen-port remap no hint can express;
  jellyfin preflights the >2GiB of disk space it needs and seeds
  `network.xml`, its port ignoring env vars and CMD args); the apply hook
  runs a deferred apply-oneshot dependency (jellyfin's
  `wysecloud-jellyfin-apply`) against the healthy stack, invoking the repo's
  own apply script with the test-mode paths and URLs.
- `lib/annotate.sh` — turns bats' TAP output into PR annotations in CI
  (stdout workflow commands, no token scopes).
- `hints/<name>.env` — per-service test hints: only what the repo's
  conventions cannot express (a deviating test port, a listen port remap for
  `WYSE_TEST_PORT_OFFSET`, an emulated dependency, a skipped host-file
  volume, a manual condition file). Per-service logic beyond hints lives in
  the `lib/prestart-<name>.sh` / `lib/apply-<name>.sh` hooks.
- `auth/*.bats` — the tests; `setup_file` brings the fixture up and starts
  the service stack with `quadlet-up.sh`, once per file.
- `Containerfile.driver` — alpine + bash/curl/jq/openssl.

## Design

- **All containers run with `--network host`**, so `localhost` means the same
  thing in every container: no published ports, no DNS setup, identical on
  Linux CI, WSL and podman machine. Pocket ID gets
  `APP_URL=http://localhost:1411` — `localhost` is a valid WebAuthn RPID, an
  IP address is not — and otherwise mirrors the production env of
  `etc/containers/systemd/pocket-id.container`.
- **Services start from their quadlets, not from test code.**
  `quadlet-up.sh` translates `Image`, `Environment`, `EnvironmentFile`,
  `Volume`, `User`, `PodmanArgs`, `Exec` and `HealthCmd` into `podman run`
  args, resolves `[Unit]` dependencies (`wysecloud-setup@<svc>` runs the real
  setup snippet; `<x>.service` with a quadlet starts recursively; an apply
  oneshot with a repo script `usr/local/bin/<x>`, e.g. `wysecloud-jellyfin-apply`,
  runs after the stack is healthy via `lib/apply-<name>.sh`; non-service
  units like `network-online.target` are ignored — there is no systemd in
  test mode), and rewrites only what must differ in test mode:
  - public `https://<host>.yetenol.de` URLs → `http://localhost:<port>`,
    with the port derived from the traefik route map plus `hints/`;
  - container hostnames in URL position → `localhost` (e.g. the
    `DATABASE_URL` a setup snippet generates for `miniflux_postgres`);
    bare container hostnames (immich's `DB_HOSTNAME=immich_postgres`) cannot
    be rewritten safely — an env value can equal a container name without
    meaning the host (`OAUTH2_CLIENT_ID=miniflux`) — so every stack
    container name is mapped to loopback via `podman run --add-host` instead;
  - `/var/mnt/data` → the state dir (volume sources, `EnvironmentFile`
    locations); repo config files mounted from `/etc` → rewritten copies in
    the state dir, patchable in test mode by the `lib/prestart-<name>.sh`
    hook (immich flips `oauth.autoRegister`); host paths outside
    `/var/mnt/data` and `/etc` die loudly (skip them via
    `TEST_SKIP_VOLUMES`);
  - the listen port, when `hints/` says the test port must differ from
    production or `WYSE_TEST_PORT_OFFSET` shifts it
    (`TEST_LISTEN_CONFIG`/`TEST_LISTEN_KEY` for config files, `TEST_LISTEN_ENV`
    for env vars, `TEST_LISTEN_ARGS` for image CMD args, or a
    `lib/prestart-<name>.sh` hook that performs the remap itself with
    `REMAP=1`);
  - a setup snippet that starts a container itself (opencloud's
    `opencloud init`) defers the run: the driver image has no podman, so
    `setup-snippet.sh` records the call (arguments and output redirect) and
    `quadlet-up.sh` replays it on the host under `podman unshare` right after
    the snippet finishes — same rootless ownership mapping as a directly
    started stack container.
  Every other field — `pkceEnabled`, `allowedGroups`, scopes, `adminGroup`,
  read-only sources — comes from the repo **verbatim**, so a config bug in
  the repo fails the test. `prepare.sh` fails loudly if the repo config
  changes shape.
- **The production tooling is what's tested**: `usr/local/bin/wysecloud-pocket-id-apply`
  runs unmodified against the test Pocket ID and applies `etc/pocket-id/`;
  the setup snippets run with only their filesystem primitives swapped.
- **Pocket ID is passkey-only**; the admin-minted one-time login code (the
  same "Login code" action the admin UI offers) is the scriptable sign-in
  seam. Codes are single-use, so every flow run mints a fresh one through
  the admin API.
- The flow follows redirects the way a browser does, including Pocket ID's
  consent interaction (`/api/oidc/interactions/:id/complete`).
- **`WYSE_TEST_ID` + `WYSE_TEST_PORT_OFFSET` isolate instances.** Exporting
  `WYSE_TEST_ID=<name>` (lowercase letters/digits/dashes, e.g. the git
  worktree name) before `bats -r test/` or `run.sh` suffixes the state dir,
  container names, the Pocket ID data volume and the driver image tag, so two
  worktrees on one host no longer share state or stop each other's
  containers. `WYSE_TEST_PORT_OFFSET=<n>` (non-negative integer) shifts every
  test host port — Pocket ID binds 1411+<n> via its `PORT` env (and its v3.6
  cluster peer UDP port 1414+<n> via `CLUSTER_PORT`), stack ports
  shift in the route map, and each app's listen port is remapped to match
  through `hints/` (`TEST_LISTEN_ENV` / `TEST_LISTEN_CONFIG` /
  `TEST_LISTEN_ARGS`; a port-binding container without a listen-remap hint
  dies loudly under an offset). Two worktrees can then run stacks
  simultaneously, e.g. `WYSE_TEST_ID=falcon WYSE_TEST_PORT_OFFSET=10000 bats
  -r test/`. `STATE` overrides the state dir outright.
- **One stack at a time per instance**: containers bind their ports on the
  host network, so within one instance (one `WYSE_TEST_ID`) a test file's
  stack must not overlap another's — separate instances stay clear of each
  other through `WYSE_TEST_PORT_OFFSET`. Each `auth/*.bats` file runs its own
  fixture lifecycle (`setup_file`/`teardown_file`), and bats runs files
  sequentially.

## What the Quantum tests cover

`auth/quantum-login.bats` starts the stack with
`quadlet-up.sh filebrowser` — from `filebrowser.container` plus
`hints/filebrowser.env` (test port 8080 instead of the config file's 80,
restic-mount emulated, the manual `backups.env` condition satisfied) — and
drives the full OIDC authorization-code flow against the real Filebrowser
Quantum with `etc/filebrowser/config.yaml` and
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

## What the Miniflux tests cover

`auth/miniflux-login.bats` starts the stack with `quadlet-up.sh miniflux` —
at offset 0 the hints stay inactive and production ports are kept (8080,
5432); `hints/miniflux.env` and `hints/miniflux-postgres.env` only activate
under `WYSE_TEST_PORT_OFFSET` (listen remap via `LISTEN_ADDR`, `PGPORT` and
postgres CMD args). The OIDC URLs come from the route map, the
`miniflux-postgres` dependency starts recursively from its own quadlet, and
the `DATABASE_URL` the setup snippet generates for `miniflux_postgres` is
rewritten to `localhost` (with the shifted port made explicit under an
offset). The flow
drives the authorization-code flow **with PKCE** (`pkceEnabled: true` in
`miniflux.json`): login initiation → authorize with an S256 challenge →
login code → consent → callback → authenticated session.

## Running the Immich stack

`bash test/lib/run.sh immich` resolves the public service name to the
`immich-server` quadlet (via `etc/traefik/dynamic/immich.yml`) and starts
its dependencies from their own quadlets: `immich-postgres`, `immich-redis`
(Valkey) and `immich-machine-learning`. The test-mode deviations, all
declared in `test/hints/immich-*.env`:

- `/etc/localtime` is skipped (a host file, not a repo file; `TZ` is set
  anyway), and so are the ML container's `/var/lib/immich/model-cache`
  (a host path outside `/var/mnt/data`; models download into the
  container layer instead) and the OpenCloud Pictures external library
  (the fixture has no OpenCloud, and a fresh Immich has no library
  pointing at `/pictures`);
- `lib/prestart-immich-server.sh` patches two oauth settings in the
  state-dir copy of `etc/immich/immich-config.json`: `autoRegister` →
  `true` (production deliberately disables auto-registration, but a
  fresh ephemeral instance has no users, so every sign-in would fail
  with "OAuth authentication failed") and `allowInsecureRequests` →
  `true` (the fixture issuer is plain http localhost, which immich's
  OIDC discovery refuses otherwise; immich v3 has no env-var override
  for config values). Fixture users are created on first sign-in, with
  `roleClaim` mapping their Pocket ID group to the Immich role;
- the listen port remap under `WYSE_TEST_PORT_OFFSET` is the
  `TEST_LISTEN_ENV=IMMICH_PORT` hint (the server and `immich-healthcheck`
  both read that env), but the stack does not support an offset yet: the
  run dies loudly at the first port-binding dependency (postgres, redis,
  ML — their hints declare the port but no remap) rather than silently
  colliding with another instance.

There is no `auth/immich-login.bats` flow yet — the stack is exercised
through `run.sh` only.

## Adding a test for a new app

1. Start the stack by hand to see what it needs — `bash test/lib/run.sh <name>`
   (Ctrl-C stops it), or the granular pieces:
   `bash test/lib/fixture.sh up && bash test/lib/quadlet-up.sh <name>` (then
   `bash test/lib/fixture.sh down`; all invoked through `bash` — the scripts
   are not tracked executable). Add `hints/<name>.env` only if the test port
   must differ from production, a dependency must be emulated (e.g. needs
   `/dev/fuse`), or a manual `ConditionPathExists` file must be satisfied —
   see `hints/filebrowser.env` for the recognized keys. Under
   `WYSE_TEST_PORT_OFFSET` every port-binding container needs a listen remap
   hint (`TEST_LISTEN_ENV` / `TEST_LISTEN_CONFIG` / `TEST_LISTEN_ARGS`) or a
   `lib/prestart-<name>.sh` hook, or the run dies loudly; at offset 0
   production ports are kept. A dependency that is an apply oneshot (repo
   script `usr/local/bin/<unit>`, no quadlet) is deferred and run after the
   stack is healthy — add `lib/apply-<name>.sh` to invoke it with test-mode
   paths (see `lib/apply-jellyfin.sh`). A setup snippet that starts a
   container itself (opencloud's `opencloud init`) needs no hint — the run
   is deferred to the host automatically (see Design).
2. Write `lib/flow-<app>.sh` (runs in the driver image; copy the structure
   of `flow-quantum-login.sh`) and `auth/<app>.bats` (copy
   `auth/miniflux-login.bats`: fixture up, `quadlet-up.sh <name>`, flow).

Ports are bound on the host network while a stack is up: 1411 (Pocket ID)
plus each stack container's test port (from the route map or `hints/`), all
shifted by `WYSE_TEST_PORT_OFFSET` when set.
`fixture.sh down` stops every registered container and removes volumes and
state — including files containers wrote with their own uids (via
`podman unshare`).
