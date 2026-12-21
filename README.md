# wysecloud-gitops

[![OpenCloud](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Ffiles.yetenol.de%2Fstatus.php&query=%24.productversion&prefix=v&label=OpenCloud)](https://files.yetenol.de)
[![Immich](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fphotos.yetenol.de%2Fapi%2Fserver%2Fversion-history&query=%24%5B0%5D.version&prefix=v&label=Immich)](https://photos.yetenol.de)
[![Miniflux](https://img.shields.io/website?url=https%3A%2F%2Ffeeds.yetenol.de%2Fhealthcheck&label=Miniflux&up_message=up&down_message=down)](https://feeds.yetenol.de)
[![Pocket ID](https://img.shields.io/website?url=https%3A%2F%2Fauth.yetenol.de%2Fhealthz&label=Pocket%20ID&up_message=up&down_message=down)](https://auth.yetenol.de)

Home server `wysecloud` as code: Fedora CoreOS running Podman quadlets. `etc/` and `usr/local/` are synced to the server within 5 minutes of a merge to `main`, systemd units and which of them are enabled included; `bootstrap/` builds the install config from them. Data and secrets live on the USB data disk, so the SSD can be reinstalled without a restore. The repo is public: never commit secrets.

## Configure the server

Edit `etc/`, check locally (needs only Podman) and merge through a pull request; `main` accepts only PRs that passed CI. The example uses [Jujutsu](https://jj-vcs.github.io/jj/); plain git works just as well.

```sh
# setup: brew install jj gh; jj git init --colocate; jj bookmark track main@origin
jj git fetch
jj new main -m "Add Miniflux"
bootstrap/check.sh
jj git push --named miniflux=@
```

Units go in `etc/systemd/system/` and scripts in `usr/local/bin/`; enable a unit by listing it in [`50-wysecloud.preset`](etc/systemd/system-preset/50-wysecloud.preset). Only what [`config.bu`](bootstrap/config.bu) sets directly is not synced: the user and its SSH key, the network keyfile in `bootstrap/files/` and the timezone. A wrong push there could lock the server out, so apply those changes by hand or reinstall.

**Add a service**: besides its quadlet, keep its data and secrets in a `@<name>` subvolume on the data disk. To serve it on `https://<name>.yetenol.de`, add `Network=proxy.network` to the quadlet and a route file `etc/traefik/dynamic/<name>.yml`, as Immich does: no port to open and no new certificate needed (see [docs/reverse-proxy.md](docs/reverse-proxy.md)). Also generate its secrets in `wysecloud-init` and add the subvolume to `SUBVOLS` in `wysecloud-backup` and `wysecloud-offsite`.

**DNS**: the FRITZ!Box tells wysecloud when its addresses change, and `wysecloud-ddns` updates the A and AAAA records for `yetenol.de` and `*.yetenol.de` at Porkbun (see [docs/dyndns.md](docs/dyndns.md)).

## Automatic updates

- **Fedora CoreOS**: Zincati installs new releases and reboots daily between 04:00 and 05:00 ([`55-updates-strategy.toml`](etc/zincati/config.d/55-updates-strategy.toml)). Go back to the previous deployment with `sudo rpm-ostree rollback --reboot`.
- **Containers**: `podman-auto-update.timer` (enabled in [`50-wysecloud.preset`](etc/systemd/system-preset/50-wysecloud.preset)) runs daily around midnight. It pulls the newest image of the tag of every quadlet with `AutoUpdate=registry` and restarts the service. If the restart fails, Podman goes back to the previous image; then old images are pruned. A restart only counts as failed if systemd says so: with `Notify=healthy` that is a health check that does not pass within `TimeoutStartSec`, without it only a container that exits right away. See what would update with `sudo podman auto-update --dry-run`.
- **Pinned images** (by version tag or `@sha256:` digest) never update on their own: change them in a PR. Immich's are explained in [`immich-upgrading.md`](docs/immich-upgrading.md).

## Reinstall

Pick the eMMC in the **F12** boot menu (it is disabled in the BIOS boot order). It wipes the SSD without a prompt and reboots; the containers start on the existing data disk. `wysecloud-ssh-host-keys` restores the SSH host keys from `@ssh` on the data disk before sshd starts, so clients see no host key warning. Afterwards set up `/etc/wysecloud/offsite.env` again (see `wysecloud-offsite`).

The eMMC holds the stock [live ISO](https://docs.fedoraproject.org/en-US/fedora-coreos/bare-metal/) with these kernel arguments (`coreos-installer iso kargs modify`). Rewrite it when `config.bu`'s Butane version is raised; the same image on a USB stick works as a fallback.

```
# set install_dev by-id, never /dev/sdX: sda/sdb swap with the data disk attached, and this disk gets wiped
coreos.inst.install_dev=/dev/disk/by-id/ata-INTEL_SSDSCKKF256H6L_BTLY63710SLD256J
coreos.inst.ignition_url=https://github.com/Yetenol/wysecloud-gitops/releases/latest/download/config.ign
```

Roll back the install config by marking an older `config-*` release as latest.

## The data disk

Mounted by its btrfs label `wysecloud-data`; keep the label unique. A new disk only needs `sudo mkfs.btrfs -L wysecloud-data /dev/disk/by-id/<disk>-part1`, `wysecloud-init` sets it up on the next boot. To move to a bigger disk, `btrfs send`/`receive` the subvolumes, then remove the label from the old one.
