# wysecloud-gitops

Declarative config for the `wysecloud` home server (Fedora CoreOS): OpenCloud,
Immich and anything else run as Podman quadlets.

Merging to `main` changes the running system within 5 minutes. The same repo
rebuilds the machine from scratch.

How a change reaches the server:

1. You open a pull request. CI runs `bootstrap/check.sh`; once it passes, the PR
   is merged into `main` (see [Making changes](#making-changes)).
2. Every 5 minutes `wysecloud-gitops-sync.timer` pulls the repo.
3. It checks the quadlets with `quadlet -dryrun` and the firewall with `nft -c`.
   If either fails, the service fails and nothing is applied.
4. Otherwise it installs the changed files under `/etc`,
5. runs `systemctl daemon-reload` and tmpfiles,
6. and restarts the affected containers.

## Layout

| Path | Purpose | Applied by |
|---|---|---|
| `etc/` | Mirrored to `/etc` (quadlets, app config, tmpfiles, firewall, Zincati, rpm-ostree layering lock) | Ignition at install, then sync timer live |
| `bootstrap/files/` | Host basics: sync, init and backup scripts and units, data disk mount, hostname | Ignition, once at install |
| `bootstrap/config.bu` | Complete install config: user `anton` with SSH key, time zone, `bootstrap/files/`, `etc/` | `build.sh` |
| `bootstrap/build.sh` | Builds `bootstrap/config.ign` from `config.bu` (not committed) | `check.sh`, by hand |
| `bootstrap/check.sh` | Every check: build and validate `config.ign`, `quadlet -dryrun`, `nft -c`, `shellcheck`. All tools run in containers. | CI, by hand |
| `.github/workflows/ci.yml` | Runs `check.sh` on every push and PR; on `main` publishes `config.ign` as a release asset | GitHub Actions |
| `config.ign` release asset | `https://github.com/Yetenol/wysecloud-gitops/releases/latest/download/config.ign` | `coreos-installer` |

This repo is meant to be public: it contains no secrets. Git holds only
hand-written sources: no generated files, no custom installer image.

## Making changes

Every change reaches `main` through a pull request that has passed CI:

```sh
git switch -c <topic>
# edit, optionally run bootstrap/check.sh (needs only Podman)
git commit -am "…" && git push -u origin HEAD
gh pr create --fill && gh pr merge --auto --squash
```

On every merge to `main`, CI publishes the checked `config.ign` as a new
release `config-<YYYYMMDD>-<sha7>` and marks it latest, unless it equals the
current latest one. Every installed config traces back to a commit. Rollback:
mark an older release as latest.

GitHub settings (set by hand in the web UI):

- Settings → General → Pull Requests: "Allow auto-merge" and "Automatically
  delete head branches" on.
- Settings → Rules → Rulesets → branch ruleset `main`: enforcement Active,
  target the default branch, empty bypass list (applies to admins too),
  restrict deletions, block force pushes, require a pull request (0 approvals),
  require status check `check`.

## What lives where

The SSD holds only the OS, this repo and re-downloadable caches. Everything
else lives on the USB data disk, which the services use directly, so the SSD
can be reinstalled without any backup or restore.

| Kind | Where | Backed up |
|---|---|---|
| Config written by hand (quadlets, `immich-config.json`, firewall) | this repo | git |
| Data and the generated config/secrets that belong to it | data disk: `@opencloud`, `@immich` | nightly snapshots + offsite |
| Regenerable cache (Immich thumbnails, encoded videos) | data disk: `@immich-cache` | no |
| Re-downloadable (container images, ML models) | SSD | no |

- `/var/mnt/data`
  - `@opencloud`: OpenCloud data, mounted as `/var/lib/opencloud`
    - `config/`: `opencloud.yaml`, `init-output.txt` (admin password)
    - `tls/`: self-signed certificate
  - `@immich`
    - `secrets/`: `db.env`, `album-creator.env`
    - `postgres/`: Immich database (nodatacow)
    - `data/`: library, upload, profile, backups (Immich DB dumps)
  - `@immich-cache`: thumbs, encoded-video (not backed up)
  - `@snapshots`: written by `wysecloud-backup`

Generated config such as `opencloud.yaml` or the DB password is treated as data:
it only works with the data next to it, so it lives and is backed up with it.

`wysecloud-init` runs before the containers. On an existing disk it only checks
the layout. On a brand-new disk it creates the subvolumes and generates the
secrets, the OpenCloud config and a certificate. It refuses to generate a secret
next to existing data it would not match (e.g. a DB without `db.env`).
`album-creator.env` (`API_KEY=…`) has to be created by hand in the Immich web UI;
until then `immich-folder-albums` stays off.

## Adding a service (e.g. Miniflux)

1. Add `etc/containers/systemd/miniflux.container` (plus `.network` / `.volume` files).
   Put its data and secrets on the data disk, e.g. a `@miniflux` subvolume
   (`Volume=/var/mnt/data/@miniflux/db:/var/lib/postgresql/data:Z`,
   `EnvironmentFile=/var/mnt/data/@miniflux/secrets/miniflux.env`,
   `RequiresMountsFor=/var/mnt/data`). Pure caches can go to the SSD; add those
   directories to `etc/tmpfiles.d/wysecloud-gitops.conf`.
2. Secrets never go in git. Extend `wysecloud-init` to create the directories
   and generate the secrets on a brand-new disk, and add the subvolume to
   `SUBVOLS` in `wysecloud-backup` and `wysecloud-offsite`.
3. Check locally: `bootstrap/check.sh`.
4. Open a PR (see [Making changes](#making-changes)). After the merge, to deploy immediately: `sudo systemctl start wysecloud-gitops-sync`.
   Logs: `journalctl -u wysecloud-gitops-sync`. Changes to `bootstrap/` are
   not synced: install them on the host by hand.

Removing a file from `etc/` stops its service and deletes it from `/etc`.
Files in `/etc` that the repo never contained are not touched.

## Sync rules

- A changed `.container` file restarts its service.
- A changed `.network` / `.volume` file starts its service. It does not recreate an
  existing network or volume.
- Any other changed file restarts every `.container` that mentions its path
  (e.g. `/etc/immich/immich-config.json` → `immich-server`).
- `etc/sysconfig/nftables.conf` is loaded with `nft -f` (only replaces the `wysecloud`
  table; Podman's tables stay). Opening a port for a new service = add a rule here.
- A changed file in `etc/zincati/` restarts Zincati.
- If any quadlet fails `quadlet -dryrun` or the firewall fails `nft -c`, nothing is
  applied and the service fails.
- Hand edits to managed files are reverted on the next run.

## Backups

`wysecloud-backup.timer` (03:00) takes read-only snapshots of `@opencloud` and
`@immich` in `@snapshots` (14 daily + 6 monthly). Snapshots are atomic, so the
live Postgres directory is crash-consistent; Immich's own nightly DB dump in
`@immich/data/backups` is included as well. On success `wysecloud-offsite`
uploads the newest snapshots with restic.

`wysecloud-offsite` does nothing until `/etc/wysecloud/offsite.env` exists. Its
config and credentials (`systemd-creds --with-key=host`) live on the SSD, so
after a reinstall they have to be set up again.

## Reinstalling

1. Boot the Fedora CoreOS live ISO. Find the internal SSD: it is the disk with
   `TRAN` = `sata` in `lsblk -o NAME,SIZE,TRAN,MODEL`. Install to its
   `/dev/disk/by-id/ata-…` path, not to `/dev/sdX`: with the USB disk plugged in,
   `sda` and `sdb` can swap, and the installer wipes the whole target disk.
   ```sh
   ls -l /dev/disk/by-id/ | grep ata-
   sudo coreos-installer install /dev/disk/by-id/ata-<model>_<serial> \
     --ignition-url https://github.com/Yetenol/wysecloud-gitops/releases/latest/download/config.ign
   ```
2. Reboot. On first boot Ignition writes `etc/` and `bootstrap/files/`, the
   data disk is mounted, `wysecloud-init` finds the existing layout, and the
   containers start on the existing data. The sync timer clones this repo and
   takes over. Nothing is restored. Container images and ML models are
   downloaded again.

### eMMC reinstaller

The internal eMMC (`/dev/mmcblk0`) holds the official live ISO with the install
options embedded. It is reachable only through the F12 boot menu: its entry is
disabled in the BIOS boot sequence, so the firmware never falls back to it.
Booting it reinstalls right away, without a countdown, and reboots into the
SSD. It always fetches the latest released `config.ign`. Set it up with:

```sh
coreos-installer download -s stable -p metal -f iso
coreos-installer iso kargs modify \
  -a coreos.inst.install_dev=/dev/disk/by-id/ata-INTEL_SSDSCKKF256H6L_BTLY63710SLD256J \
  -a coreos.inst.ignition_url=https://github.com/Yetenol/wysecloud-gitops/releases/latest/download/config.ign \
  fedora-coreos-*-live-iso.x86_64.iso
sudo dd if=fedora-coreos-*-live-iso.x86_64.iso of=/dev/mmcblk0 bs=4M status=progress conv=fsync
```

`iso kargs modify` only fills the ISO's reserved kernel-argument area; the
image stays the signed official one. Refresh the eMMC when `config.bu`'s Butane
version is raised (the ISO's Ignition must understand the spec), or about once
a year.

If the data disk is missing, `wysecloud-init` and every container that needs it
fail instead of starting empty. Logs: `journalctl -u wysecloud-init`.

## The data disk

The data disk is found by its filesystem label `wysecloud-data`, not by UUID
or device name, so it can be replaced by any btrfs filesystem with that label.
Keep the label unique: with two filesystems labelled `wysecloud-data` attached,
either one may be mounted.

- New disk: `sudo mkfs.btrfs -L wysecloud-data /dev/disk/by-id/<disk>-part1`.
  On the next boot `wysecloud-init` creates the subvolumes and secrets.
- Moving to a bigger disk: copy the subvolumes over with `btrfs send`/`receive`
  (or `btrfs replace` in place), then make sure only the new disk carries the label.
- Relabel an existing disk (works while mounted):
  `sudo btrfs filesystem label /var/mnt/data wysecloud-data`.

A file in `bootstrap/files/` or `etc/` whose path already exists in the FCOS
image (e.g. `/etc/rpm-ostreed.conf`) must be listed under `storage.files` in
`config.bu` with `overwrite: true`, otherwise Ignition fails on first boot.

## TODO

- Boot-test `config.ign` in a FCOS VM in CI to catch runtime errors such as
  writing over existing files.
