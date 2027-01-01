# wysecloud-gitops

[![OpenCloud](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Ffiles.yetenol.de%2Fstatus.php&query=%24.productversion&prefix=v&label=OpenCloud)](https://files.yetenol.de)
[![Immich](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fphotos.yetenol.de%2Fapi%2Fserver%2Fversion-history&query=%24%5B0%5D.version&prefix=v&label=Immich)](https://photos.yetenol.de)
[![Jellyfin](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fvideos.yetenol.de%2FSystem%2FInfo%2FPublic&query=%24.Version&prefix=v&label=Jellyfin)](https://videos.yetenol.de)
[![Miniflux](https://img.shields.io/website?url=https%3A%2F%2Ffeeds.yetenol.de%2Fhealthcheck&label=Miniflux&up_message=up&down_message=down)](https://feeds.yetenol.de)
[![Pocket ID](https://img.shields.io/website?url=https%3A%2F%2Fauth.yetenol.de%2Fhealthz&label=Pocket%20ID&up_message=up&down_message=down)](https://auth.yetenol.de)
[![Quantum](https://img.shields.io/website?url=https%3A%2F%2Fbackups.yetenol.de%2Fhealth&label=Quantum&up_message=up&down_message=down)](https://backups.yetenol.de)

Home server `wysecloud`: Fedora CoreOS running Podman quadlets, deployed by merging to `main`. All services sit behind a reverse proxy with single sign-on through an OpenID Connect identity provider — the badges above link to each public URL. Data and secrets live on a separate USB data disk, so the SSD can be reinstalled without a restore. The repo is public: never commit secrets.

- **Features**: [Deployment, updates, backups, recovery](docs/features.md)

## Develop locally

**Prerequisites**

- [Podman](https://podman.io) — the only runtime needed; every check tool runs in a container
- [bats](https://bats-core.readthedocs.io) — runs the test suite
- Optional: [Jujutsu](https://jj-vcs.github.io/jj/) for the branch workflow below; plain git works just as well

**Test**: one suite, the same tests locally and in CI — build and validate the install config, the quadlets, the firewall and the shell scripts, and run the real services with the repo's config driving real Pocket ID sign-in flows (see [test/README.md](test/README.md)). Needs Podman and bats; CI also publishes the per-test results on the PR:

```sh
# setup: brew install bats-core
bats -r test/
```

**Run a service locally**: try a quadlet's configuration against a local Pocket ID — in a browser or with the scripted sign-in flows. One command ensures the identity fixture, starts the stack from its quadlet (rewriting only what must differ in test mode — URLs, ports, secret paths), prints its localhost address, opens it in the default browser (`RUN_NO_OPEN=1` to skip) and prints a hint for tailing the service logs; Ctrl-C stops the stack, and the fixture too if the command started it:

```sh
bash test/lib/run.sh filebrowser    # opens http://localhost:8080 + prints a login code and a log-tailing hint, Ctrl-C to stop
bash test/lib/run.sh opencloud      # OpenCloud on http://localhost:9200 (first start runs `opencloud init`)
bash test/lib/run.sh immich         # the whole stack (server, postgres, valkey, machine learning) at http://localhost:2283
```

Invoked through `bash`: the scripts are not tracked executable (the bit does not survive a Windows working copy), so run them as `bash <script>` rather than `./<script>`.

Open the printed address (also stored as `<NAME>_URL` in the fixture's `state.env`) in a browser and sign in with the login code `run.sh` printed — fresh on every run, since the fixture is ephemeral (`--no-code` suppresses it; `bash test/lib/login-code.sh` mints more, with optional username, ttl, and a `/interaction?interaction=...` redirect from the browser address bar for a ready-to-open link) — or register a localhost-bound passkey after signing in once. One stack at a time — containers bind their ports on the host network. The name is the quadlet's file name (`filebrowser`, `miniflux`) or the public service name (`immich`, resolved to the `immich-server` quadlet behind the `photos.yetenol.de` route). A `test/hints/<name>.env` is needed only when test mode must deviate from the quadlet — a different test port, an emulated dependency, a skipped host-file volume, a `test/lib/prestart-<name>.sh` hook (immich patches `oauth.autoRegister` for a fresh instance); miniflux needs none. The granular pieces — `bash test/lib/fixture.sh up|down` and `bash test/lib/quadlet-up.sh <name>` — are what the bats suite uses per test file (see [test/README.md](test/README.md)).

**Configure**: units go in `etc/systemd/system/`, quadlets in `etc/containers/systemd/` and scripts in `usr/local/bin/`; enable a unit by listing it in [`50-wysecloud.preset`](etc/systemd/system-preset/50-wysecloud.preset). Only what [`config.bu`](bootstrap/config.bu) sets directly is not synced: the user and its SSH key, the network keyfile in `bootstrap/files/` and the timezone. A wrong push there could lock the server out, so apply those changes by hand or reinstall. `bootstrap/` builds the install image (`config.ign`) from `config.bu` and these same trees; CI publishes it as a release asset.

**Add a service**: a merge is enough, no SSH or reboot needed.

- **Data and secrets** go in a `@<name>` subvolume on the data disk. Describe it in `usr/local/lib/wysecloud/setup/<name>`, as the existing services do. The snippet creates the subvolume, its directories and its generated secrets, but only what is missing. Give each of the service's quadlets `Requires=` and `After=wysecloud-setup@<name>.service`. When the sync starts the new service, the setup runs first; it also runs at every boot.
- **Backups**: `wysecloud-backup` snapshots every top-level subvolume, and `wysecloud-offsite` copies the snapshots. A subvolume named `@<name>-cache` is left out: use it for anything that can be regenerated.
- **Web address**: to serve the service on `https://<name>.yetenol.de`, add `Network=proxy.network` to the quadlet and a route file `etc/traefik/dynamic/<name>.yml`, as Immich does. No port to open and no new certificate needed. Keep the route file's full path out of quadlet comments, or the sync restarts the service on every route change.
- **Pocket ID sign-in**: a confidential client gets its secret file in `@pocket-id/secrets/clients/` (format: see the header of [`wysecloud-pocket-id-apply`](usr/local/bin/wysecloud-pocket-id-apply)).

## Integrate and deploy

Open a pull request — CI runs `bats -r test/` on it, and `main` accepts only PRs that passed CI; you find failure details as annotations on the PR's Checks tab. A merge to `main` deploys by itself and publishes a new `config-*` release when `config.ign` changed: the GitHub webhook queues `wysecloud-gitops-sync` on the server, which fetches the repo and applies it. Only what [`config.bu`](bootstrap/config.bu) sets directly is not synced — apply those changes by hand or reinstall. The example uses [Jujutsu](https://jj-vcs.github.io/jj/); plain git works just as well.

```sh
# setup: brew install jj; jj git init --colocate; jj bookmark track main@origin
#        jj config set --user user.name "$(git config user.name)"; jj config set --user user.email "$(git config user.email)"
jj git fetch
jj new main -m "Add Miniflux"
bats -r test/
jj git push --named miniflux=@
```

## Access production

The server may be accessed through local network ssh with the credential added in install [`config.bu`](bootstrap/config.bu).

```sh
ssh wysecloud 'systemctl --failed' # anything not running
ssh wysecloud 'journalctl -u wysecloud-gitops-sync -u "wysecloud-hook@*"' # what the last sync did
```
