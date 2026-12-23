# Backup

**Goal**: the nightly btrfs snapshots in `@snapshots` reach a Hetzner Storage Box offsite, the server holds no credential that can delete them, and restores are tested regularly.

**Current state**: [`wysecloud-backup`](../usr/local/bin/wysecloud-backup) and [`wysecloud-offsite`](../usr/local/bin/wysecloud-offsite) exist and are wired (`wysecloud-backup.timer` at 03:00 → `OnSuccess=wysecloud-offsite.service`). The offsite leg is **dormant**: `wysecloud-offsite.service` has `ConditionPathExists=/etc/wysecloud/offsite.env`, and that file, the credentials and the restic repository do not exist yet.

The rollout below is a stack of small PRs. Each one is mergeable on its own; the manual steps between them are run on the server or workstation and never put secrets in the repo.

## Which Storage Box to buy

**Product: Storage Box, not Storage Share or Object Storage.** Only the Storage Box gives SFTP/SCP/rsync plus the restricted shell on **port 23** whose whitelist includes `rclone serve restic --stdio` — that is what restic needs, and what PR 2 uses for the append-only key. Storage Share is Nextcloud/WebDAV (no SFTP), Object Storage is S3-only (an option later, if S3 Object Lock immutability is wanted; more expensive).

**Size**: measure what actually gets backed up on the server — every top-level subvolume except `@snapshots`, `@restore` and `@*-cache`:

```sh
sudo du -sh /var/mnt/data/@* | grep -vE '@(snapshots|restore)|-cache'
```

Restic deduplicates across snapshots and compresses, but photos and videos are already compressed, so the repository starts at roughly the live size and grows slowly (the offsite retention keeps 7 daily, 5 weekly, 12 monthly snapshots; mostly-static data adds little). Rule of thumb: **the smallest box that is ≥ 1.5–2× the sum above**. The video libraries (`@jellyfin`, `@kyoo`) dominate — check them first. Upgrading to a larger box later is possible in Robot (prorated), so start at the smallest size that fits today.

Tiers as of late 2026, excluding VAT — **verify current prices in Robot before ordering**, they change:

| Box | Size | Price/month |
|---|---|---|
| BX11 | 1 TB | ~€3.20 |
| BX21 | 5 TB | ~€10.90 |
| BX31 | 10 TB | ~€20.80 |
| BX41 | 20 TB | ~€40.60 |

All include unlimited traffic, billed hourly with a monthly cap. Pick the nearest datacenter (FSN/NBG/HEL) for upload speed.

**After ordering, in Robot**: note the username (`uXXXXX`) and host (`uXXXXX.your-storagebox.de`). SSH/SFTP run on **port 23**. **Store the box password offline** — it can wipe the box, WebDAV/SMB use it too, and it is the only recovery if the SSH keys are lost.

## PR 1 — Runbook, example config, smoke-test filter

*Base of the stack. Safe to merge: nothing changes on the server while `/etc/wysecloud/offsite.env` is absent.*

Repo changes:

- Add this document and `etc/wysecloud/offsite.env.example` (documents `OFFSITE_HOST`, `OFFSITE_USER`, `OFFSITE_PATH`, `OFFSITE_PORT`, `OFFSITE_KNOWN_HOSTS`; the real `offsite.env` stays manual — the sync leaves files the repo never listed alone).
- Add a repeatable `--only <subvolume>` filter to `wysecloud-offsite backup`, so the first uploads can be limited to small subvolumes while the video libraries are left out.
- Point the README's reinstall note at this document.

Manual steps after merge (the "start small, verify I can view it" gate):

1. Buy the box (above). Generate an SSH keypair for the server on the workstation.
2. On the server, create the encrypted credentials and config (secrets never in the repo):

   ```sh
   sudo mkdir -p /etc/credstore.encrypted /etc/wysecloud
   # restic repository password, generated once and kept in the password manager:
   openssl rand -base64 32 | sudo systemd-creds encrypt --with-key=host - /etc/credstore.encrypted/wysecloud-restic-password
   sudo systemd-creds encrypt --with-key=host ~/id_ed25519_offsite /etc/credstore.encrypted/wysecloud-offsite-ssh-key
   sudo ssh-keyscan -p 23 uXXXXX@uXXXXX.your-storagebox.de | sudo tee /etc/wysecloud/offsite-known_hosts
   # check the fingerprint against the one shown in Robot, then write /etc/wysecloud/offsite.env
   ```

3. **Smoke test against a scratch repository** (`OFFSITE_PATH=wysecloud-smoke` in `offsite.env`), one small subvolume only:

   ```sh
   sudo wysecloud-offsite init
   sudo wysecloud-offsite backup --only pocket-id
   ```

4. **Acceptance — you can view the snapshot**:

   ```sh
   sudo wysecloud-offsite snapshots                 # lists the snapshot
   sudo wysecloud-offsite ls latest                 # lists its files
   sudo wysecloud-offsite restore latest --target /restore
   sudo diff -r /var/mnt/data/@restore/pocket-id /var/mnt/data/@pocket-id   # identical
   ```

   (`--target /restore` is `/var/mnt/data/@restore`, mounted by the script's passthrough branch.)
5. Delete the scratch repository on the box (SFTP with the same key), set the real `OFFSITE_PATH` (e.g. `wysecloud`), run `init` again, and lift the `--only` filter for the real nightly runs. The first full upload takes many hours — the unit has `TimeoutStartSec=infinity` for that reason; watch `journalctl -u wysecloud-offsite -f`.

## PR 2 — Append-only key on the server

*Stacked on PR 1. Ransomware on the server must not be able to delete the offsite copies.*

Repo changes:

- Switch `wysecloud-offsite` from the `sftp:` backend to restic's **rclone backend**: `RESTIC_REPOSITORY=rclone:$OFFSITE_PATH` with `-o rclone.program="ssh -p $OFFSITE_PORT -i /creds/wysecloud-offsite-ssh-key …"`. The repository itself is unchanged — restic repos are backend-independent, so no re-upload.
- Remove the Sunday `forget --prune` from the on-server script; document the prune command in this runbook as a **workstation** task (see below).
- Update `offsite.env.example` and this document for the two-key layout.

Manual steps after merge:

1. Generate a second keypair (the append-only key). On the box, add to `.ssh/authorized_keys` (OpenSSH single-line format, port 23 honors `command=`):

   ```
   command="rclone serve restic --stdio --append-only wysecloud",restrict ssh-ed25519 AAAA… wysecloud-append-only
   ```

2. Replace the server's credstore key with the append-only private key. Keep the **admin key and the restic password off the server** (password manager); they are needed for `init`, `forget --prune`, `key add` and full restores:

   ```sh
   # workstation, with the admin key:
   restic -r sftp:uXXXXX@uXXXXX.your-storagebox.de:wysecloud forget --keep-daily 7 --keep-weekly 5 --keep-monthly 12 --prune
   ```

3. Acceptance: the nightly backup still succeeds; `snapshots`, `ls` and `restore` still work with the append-only key; any delete (`forget`, or `rm` over SFTP with that key) is refused — the key can only speak append-only restic, not even SFTP.

Caveats: append-only does not stop an attacker from *filling* the box (watch its fill level in Robot), and the box password (offline, above) can still wipe everything.

## PR 3 — Monthly restore drill

*Stacked on PR 2. A backup that is never restored is a hypothesis.*

Repo changes:

- New `usr/local/bin/wysecloud-restore-test` plus `etc/systemd/system/wysecloud-restore-test.{service,timer}` (monthly, after the 03:00 backup window) and a preset entry. The script restores one rotating subvolume from the newest offsite snapshot into `@restore/drill`, hash-compares a sample of files against the live subvolume, logs PASS/FAIL to the journal and cleans up.
- Document the drill and the workstation browse path (`restic mount`, or the emuell/restic-browser desktop app with the admin key) in this document.

Acceptance: the timer runs and the journal shows PASS; a deliberately corrupted comparison shows FAIL.

## PR 4 — optional: browser access on restore.yetenol.de

*Stacked on PR 3, only if wanted.* Backrest (no backup plans, read-only use) behind oauth2-proxy in reverse-proxy mode, with a Pocket ID client `restore` (`allowedGroups: ["admins"]`) declared in `etc/pocket-id/clients/` — the pattern from [identity-provider.md](identity-provider.md). Give it a read-only sub-account on the box, not the append-only write key.

Caveat: Pocket ID runs on this server, so in a server-loss disaster `auth.yetenol.de` is down too and this UI is unreachable. Disaster recovery goes through the workstation with the admin key regardless; this PR is convenience only.

## Rollback

Revert the PR. The offsite service goes dormant again as soon as `/etc/wysecloud/offsite.env` is removed; the local snapshots in `@snapshots` are unaffected by all of this.
