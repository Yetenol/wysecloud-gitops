# wysecloud-gitops

[![OpenCloud](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Ffiles.yetenol.de%2Fstatus.php&query=%24.productversion&prefix=v&label=OpenCloud)](https://files.yetenol.de)
[![Immich](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fphotos.yetenol.de%2Fapi%2Fserver%2Fversion-history&query=%24%5B0%5D.version&prefix=v&label=Immich)](https://photos.yetenol.de)
[![Jellyfin](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fvideos.yetenol.de%2FSystem%2FInfo%2FPublic&query=%24.Version&prefix=v&label=Jellyfin)](https://videos.yetenol.de)
[![Miniflux](https://img.shields.io/website?url=https%3A%2F%2Ffeeds.yetenol.de%2Fhealthcheck&label=Miniflux&up_message=up&down_message=down)](https://feeds.yetenol.de)
[![Pocket ID](https://img.shields.io/website?url=https%3A%2F%2Fauth.yetenol.de%2Fhealthz&label=Pocket%20ID&up_message=up&down_message=down)](https://auth.yetenol.de)
[![Quantum](https://img.shields.io/website?url=https%3A%2F%2Fbackups.yetenol.de%2Fhealth&label=Quantum&up_message=up&down_message=down)](https://backups.yetenol.de)

Home server `wysecloud` as code: Fedora CoreOS running Podman quadlets. `etc/` and `usr/local/` are synced to the server as soon as a merge to `main` lands (see [Event-based updates](#event-based-updates)), systemd units and which of them are enabled included; `bootstrap/` builds the install config from them. Data and secrets live on the USB data disk, so the SSD can be reinstalled without a restore. The repo is public: never commit secrets.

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

**Configure**: units go in `etc/systemd/system/`, quadlets in `etc/containers/systemd/` and scripts in `usr/local/bin/`; enable a unit by listing it in [`50-wysecloud.preset`](etc/systemd/system-preset/50-wysecloud.preset). Only what [`config.bu`](bootstrap/config.bu) sets directly is not synced: the user and its SSH key, the network keyfile in `bootstrap/files/` and the timezone. A wrong push there could lock the server out, so apply those changes by hand or reinstall.

**Add a service**: a merge is enough, no SSH or reboot needed.

- **Data and secrets** go in a `@<name>` subvolume on the data disk. Describe it in `usr/local/lib/wysecloud/setup/<name>`, as the existing services do. The snippet creates the subvolume, its directories and its generated secrets, but only what is missing. Give each of the service's quadlets `Requires=` and `After=wysecloud-setup@<name>.service`. When the sync starts the new service, the setup runs first; it also runs at every boot.
- **Backups**: `wysecloud-backup` snapshots every top-level subvolume, and `wysecloud-offsite` copies the snapshots. A subvolume named `@<name>-cache` is left out: use it for anything that can be regenerated.
- **Web address**: to serve the service on `https://<name>.yetenol.de`, add `Network=proxy.network` to the quadlet and a route file `etc/traefik/dynamic/<name>.yml`, as Immich does. No port to open and no new certificate needed (see [docs/reverse-proxy.md](docs/reverse-proxy.md)).
- **Pocket ID sign-in**: a confidential client gets its secret file in `@pocket-id/secrets/clients/` (see [docs/identity-provider.md](docs/identity-provider.md)).

## Integrate and deploy

Push to a feature branch — CI runs `bats -r test/`, and `main` accepts only PRs that passed CI; you find test results or failure details on the [Pull Request](https://github.com/Yetenol/wysecloud-gitops/pulls). A merge to `main` deploys by itself: the GitHub webhook queues `wysecloud-gitops-sync` on the server, which fetches the repo and applies it (see [Event-based updates](#event-based-updates)). Only what [`config.bu`](bootstrap/config.bu) sets directly is not synced — apply those changes by hand or reinstall. The example uses [Jujutsu](https://jj-vcs.github.io/jj/); plain git works just as well.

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

- **Services**: the badges above link to each public URL (OpenCloud, Immich, Jellyfin, Miniflux, Pocket ID, Quantum).
- **Runbooks**: [Backup](docs/backup.md) — [Reverse proxy](docs/reverse-proxy.md) — [Identity provider](docs/identity-provider.md) — [DynDNS](docs/dyndns.md) — [Immich upgrades](docs/immich-upgrading.md) — [Jellyfin](docs/jellyfin.md)

## Event-based updates

Changes reach the server when they happen instead of on a poll. A timer at boot and hourly catches any event that was missed, e.g. while the server was down.

- **Config**: on every push GitHub sends a webhook to `https://hooks.yetenol.de/github`. Traefik forwards it to [`wysecloud-hook`](usr/local/bin/wysecloud-hook) on the host. The script checks the signature and, for a push to `main`, queues [`wysecloud-gitops-sync`](usr/local/bin/wysecloud-gitops-sync). The sync fetches the repo itself, so the webhook only decides when to sync, never what. Fallback: `wysecloud-gitops-sync.timer`.
- **DNS**: the FRITZ!Box calls [`wysecloud-ddns`](usr/local/bin/wysecloud-ddns) when its addresses change, and the script updates the A and AAAA records for `yetenol.de` and `*.yetenol.de` at Porkbun (see [docs/dyndns.md](docs/dyndns.md)). Fallback: `wysecloud-ddns-check.timer`.
- **OS and images** still follow their own schedules (see [Automatic updates](#automatic-updates)). `wysecloud-hook` dispatches on GitHub's event type, so another event, such as a new `config-*` release triggering a reinstall, can be added there.

Set up the webhook once in the repo's settings (Webhooks → Add webhook): Payload URL `https://hooks.yetenol.de/github`, content type `application/json`, the `WEBHOOK_SECRET` from `/var/mnt/data/@traefik/secrets/webhook.env` (generated by `wysecloud-setup`) as the secret, and only the push event. GitHub lists every delivery and its response there. Logs on the server: `journalctl -u 'wysecloud-hook@*' -u wysecloud-gitops-sync`.

## Automatic updates

- **Fedora CoreOS**: Zincati installs new releases and reboots daily between 04:00 and 05:00 ([`55-updates-strategy.toml`](etc/zincati/config.d/55-updates-strategy.toml)). Go back to the previous deployment with `sudo rpm-ostree rollback --reboot`.
- **Containers**: `podman-auto-update.timer` (enabled in [`50-wysecloud.preset`](etc/systemd/system-preset/50-wysecloud.preset)) runs daily around midnight. It pulls the newest image of the tag of every quadlet with `AutoUpdate=registry` and restarts the service. If the restart fails, Podman goes back to the previous image; then old images are pruned. A restart only counts as failed if systemd says so: with `Notify=healthy` that is a health check that does not pass within `TimeoutStartSec`, without it only a container that exits right away. See what would update with `sudo podman auto-update --dry-run`.
- **OpenCloud trash**: OpenCloud never empties trash on its own, and every delete through it lands there, from the web UI or a synced client. `wysecloud-trash-purge.timer` runs `opencloud storage-users trash-bin purge-expired` nightly at 02:00, which deletes items older than 30 days in personal and project spaces (`STORAGE_USERS_PURGE_TRASH_BIN_PERSONAL_DELETE_BEFORE` / `..._PROJECT_DELETE_BEFORE` in `opencloud.container`; `0` keeps them forever).
- **Pinned images** (by version tag or `@sha256:` digest) never update on their own: change them in a PR. Immich's are explained in [`immich-upgrading.md`](docs/immich-upgrading.md).

## Reinstall

Pick the eMMC in the **F12** boot menu (it is disabled in the BIOS boot order). It wipes the SSD without a prompt and reboots; the containers start on the existing data disk. `wysecloud-ssh-host-keys` restores the SSH host keys from `@ssh` on the data disk before sshd starts, so clients see no host key warning. Afterwards set up the offsite backup again: `/etc/wysecloud/offsite.env` and the credentials in `/etc/credstore.encrypted` — the credstore is encrypted with a host key and is lost with the SSD (see [docs/backup.md](docs/backup.md)).

The eMMC holds the stock [live ISO](https://docs.fedoraproject.org/en-US/fedora-coreos/bare-metal/) with these kernel arguments (`coreos-installer iso kargs modify`). Rewrite it when `config.bu`'s Butane version is raised; the same image on a USB stick works as a fallback.

```
# set install_dev by-id, never /dev/sdX: sda/sdb swap with the data disk attached, and this disk gets wiped
coreos.inst.install_dev=/dev/disk/by-id/ata-INTEL_SSDSCKKF256H6L_BTLY63710SLD256J
coreos.inst.ignition_url=https://github.com/Yetenol/wysecloud-gitops/releases/latest/download/config.ign
```

Roll back the install config by marking an older `config-*` release as latest.

## The data disk

Mounted by its btrfs label `wysecloud-data`; keep the label unique. A new disk only needs `sudo mkfs.btrfs -L wysecloud-data /dev/disk/by-id/<disk>-part1`, `wysecloud-setup` sets it up on the next boot. To move to a bigger disk, `btrfs send`/`receive` the subvolumes, then remove the label from the old one.
