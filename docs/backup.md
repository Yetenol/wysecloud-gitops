# Backup

**Goal**: the nightly btrfs snapshots in `@snapshots` reach a Hetzner Storage Box offsite, the server holds no credential that can delete them, and restores are tested regularly. Failure alerting is out of scope for this rollout — deferred to a future server monitoring and security audit system (see [Deferred: failure alerts](#deferred-failure-alerts)).

**Current state**: [`wysecloud-backup`](../usr/local/bin/wysecloud-backup) and [`wysecloud-offsite`](../usr/local/bin/wysecloud-offsite) exist and are wired (`wysecloud-backup.timer` at 03:00 → `OnSuccess=wysecloud-offsite.service`). Since PR 2 the offsite script uses restic's **rclone backend** over SSH with an append-only key: the forced command in the box's `authorized_keys` (`rclone serve restic --stdio --append-only …`) replaces the arguments restic sends, so the server can add and read backups but never delete, and `init` and pruning run from the workstation. The offsite leg is **live**: `offsite.env`, both credentials and the repository exist, acceptance passed on 2026-12-23 (deletes denied with 403), and the **first full upload is running** (started 2026-12-23, ~611 GB, 30+ h — the snapshot appears only when it finishes; progress = `journalctl -u wysecloud-offsite` plus the box's fill level). Execution status: see [Rollout status](#rollout-status) — PR 1–3 are executed; **PR 5** adds Filebrowser Quantum on `backups.yetenol.de` as an independent alternative to the PR 3 Backrest UI; next is **PR 4** (monthly restore drill).

The rollout below is a stack of small PRs. Each one is mergeable on its own; the manual steps between them are run on the server or workstation and never put secrets in the repo.

## Rollout status

Dated snapshot of what has actually been executed — update it as PRs land. All
`uXXXXX` placeholders in this document refer to the real Storage Box
username/hostname, which live in the Hetzner Console and the password manager
(never committed: the repo is public).

- **2026-12-24 — PR 5 opened** (this PR, not yet executed): adds Filebrowser
  Quantum on `backups.yetenol.de` as an **independent alternative** to the
  PR 3 Backrest UI on `restore.yetenol.de` — own vhost, Pocket ID client,
  env file, known_hosts and subvolumes; reuses the same read-only sub-account
  and restic key (copied files). Backrest + oauth2-proxy stay untouched;
  removing them later is a plain revert of PR 3. See the PR 5 section for
  the design, the automatic no-SSH bring-up (one-off bootstrap script) and
  the acceptance checks.
- **2026-12-23 — PR 3 executed** (repo changes merged as PR #33, bring-up
  fixes #34 and #35). Read-only sub-account created in the Console (base
  directory `wysecloud`, read-only; username and credentials in the password
  manager). Sub-account SSH key generated on the workstation
  (`~/.ssh/id_ed25519_storagebox_readonly`), public key installed on the box at
  `wysecloud/.ssh/authorized_keys` (OpenSSH + RFC 4716 forms, via the admin
  key). Verified before merge: key auth on port 22, the sub-account is chrooted
  to the repository root, writes are denied over SFTP; `restic 0.20.0 --no-lock
  snapshots` through the sub-account listed `bd6f7367`; a Backrest 1.15.1
  container running the exact `etc/backrest/config.json` answered
  `ListSnapshots` with that snapshot. `/etc/wysecloud/backrest-known_hosts`
  created on the server (port 22 host key, RSA fingerprint
  `SHA256:EMlfI8GsRIfpVkoW1H2u0zYVpFGKkIMKHFZIRkf2ioI`, matching Hetzner's
  published list; port 22 offers only RSA, the same key as port 23). After
  merge: private key piped to `@backrest/secrets/id_ed25519`,
  `/etc/wysecloud/backrest.env` written with the verified URI, Backrest restic
  password typed into `@backrest/secrets/restic-password`, both units started.
  Bring-up fixes: #34 (oauth2-proxy names env vars after its cfg tags, so
  slice flags are plural; cookie secret must be URL-safe base64; X-Forwarded-*
  trust scoped to the proxy subnets) and #35 (`EMAILS_VERIFIED=true` so new
  users default to verified — oauth2-proxy refuses unverified ID tokens, and
  existing users need a one-time "Email verified" flip, done for the admin via
  the admin API). **Browser acceptance passed**: Pocket ID sign-in lands in
  Backrest on https://restore.yetenol.de (oauth2-proxy log shows authenticated
  requests reaching the Backrest API with 200). Open items: delete partial
  snapshot `bd6f7367` after the first full snapshot completes (workstation,
  admin password); monthly prune calendar entry; first full upload still
  running.
- **2026-12-23 — PR 2 executed** (repo changes merged as PR #32). Admin key =
  the existing `anton@pc` workstation key (decision taken; no dedicated
  `id_ed25519_storagebox_admin` created). Append-only key generated on the
  workstation, installed on the box with
  `command="rclone serve restic --stdio --append-only wysecloud",restrict`.
  Repository initialized from the workstation (restic 0.20.0) with three keys
  (admin, server, Backrest) — all in the password manager. Both server
  credentials created: `wysecloud-restic-password` via `systemd-ask-password`
  on the server, `wysecloud-offsite-ssh-key` piped over ssh stdin
  (fingerprint-verified `SHA256:dhnrEFPGPNk4DQj/T4swpnPy0F/JXS56ssQ4essPDLY`).
  `offsite.env` restored (no `OFFSITE_PATH`). Acceptance passed:
  `backup --only pocket-id` saved snapshot `bd6f7367` (tag `partial`),
  `forget latest` denied with 403 (append-only proven; port 23 honors
  `command=`), no shell/SFTP with the append-only key. **First full upload
  started 2026-12-23 ~15:12 server time, still running** (~611 GB, 30+ h;
  box at 6.4 MB used before start — fill level is the progress metric; the
  03:00 nightly will collide with it via the restic lock, harmless journal
  noise until it finishes). Open items: delete partial snapshot `bd6f7367`
  after the first full snapshot completes (workstation, admin password);
  monthly prune calendar entry (outside 03:00–09:00); **read-only sub-account
  for Backrest not yet created in the Console** (PR 3 precondition).
- **2026-12-23 — PR 1 executed and cleaned up** (merged as PR #30). Smoke test
  passed: repository `init`, `backup --only pocket-id` (snapshot tagged
  `partial`), `snapshots`/`ls latest` listed it, and `restore latest
  --target /restore` produced a byte-identical copy (`diff -r` clean against
  the local `@snapshots` snapshot). Cleanup verified: scratch repository
  deleted on the box, throwaway key removed from `authorized_keys` (auth
  fails now), `offsite.env` removed, smoke credentials deleted from the
  server credstore and the workstation. The offsite service is dormant
  again — **the next step is PR 2**. `/etc/wysecloud/offsite-known_hosts` on
  the server still holds the box's host keys, verified against Hetzner's
  published fingerprints; PR 2 reuses it.
- **Box**: BX11 with SSH support (port 23) and daily automatic snapshots
  enabled in the Console. The workstation key `anton@pc` is the **admin key**
  (decision taken at PR 2; no dedicated `id_ed25519_storagebox_admin` was
  created) — in `authorized_keys` in OpenSSH and RFC 4716 forms, alongside
  the append-only key's forced-command line.
- **Server**: no TPM2, so the credstore uses the
  `/var/lib/systemd/credential.secret` fallback. No `@kyoo` subvolume exists.
- **Size**: ~611 GB to back up, `@opencloud` 610 GB of it. The BX11 (1 TB)
  fits with ~390 GB headroom but sits below the 1.5–2× rule of thumb — watch
  the fill level at the monthly prune.
- **Landed**: PR `offsite-restore-xattr` merged as PR #31 — restores skip
  `security.*` xattrs, fixing restic's non-zero exit on SELinux labels.

## Layers of protection

- **Local btrfs snapshots** (`@snapshots`): accidental deletion, bad upgrades. Gone with the data disk.
- **Restic repository on the Storage Box**: loss of the data disk or the server. The server writes through an **append-only** key (PR 2); deleting and pruning needs the admin key, which only the workstation holds.
- **Storage Box snapshots** (taken by Hetzner): a read-only `/home/.zfs/snapshot` (the path on port 23; port 22 uses `/.zfs/snapshot`) that no SSH/SFTP key and not even the box password can delete — only the Hetzner Console can. Covers what append-only cannot: a restic/rclone bug, a careless prune from the workstation, or a wiped box. They are **not full backups** — Hetzner tracks only changed files, and a restore rolls back the *same* box — so they die with the box or the Hetzner account: they protect against logical damage on the box, not loss of the account.

## Keys and secrets

| What | Where | Can |
|---|---|---|
| Hetzner account login (+ 2FA) | password manager | everything, incl. deleting Storage Box snapshots |
| Storage Box password | password manager, offline | read/write/delete all files (SFTP/WebDAV/SMB); not the ZFS snapshots |
| Admin SSH key (the `anton@pc` workstation key) | workstation only, never on the server | full SFTP on port 23: `init`, `forget --prune`, deleting files |
| Admin restic password (from `init`) | password manager | decrypt and manage the repository |
| Append-only SSH key | server, `/etc/credstore.encrypted/wysecloud-offsite-ssh-key` | only `rclone serve restic --append-only`: add and read backups, no delete, no SFTP |
| Server restic password (`restic key add`) | server, `/etc/credstore.encrypted/wysecloud-restic-password`; also password manager | decrypt the repository; revocable with `restic key remove` |
| Read-only sub-account (base dir `wysecloud`) | Hetzner Console; credentials in password manager; SSH key in `@backrest/secrets/id_ed25519` on the server, copied to `@restic-mount/secrets/id_ed25519` for the Quantum UI (PR 5 bootstrap) | read-only access to its own directory only: no uploads, no deletes |
| Backrest restic password (`restic key add`, PR 2; also used by the Quantum UI, PR 5) | password manager; `@backrest/secrets/restic-password` on the server, copied to `@restic-mount/secrets/restic-password` (PR 5 bootstrap) | decrypt and read the repository through the sub-account; revocable with `restic key remove` |
| Smoke-test key (PR 1 only) | server, temporarily | full SFTP; removed from the box after the smoke test |

A compromised server can still **read** the backups (it needs a restic key to write them) — append-only protects against deletion, not disclosure.

The credstore is encrypted with `--with-key=host`: the TPM on TPM2 hardware, otherwise `/var/lib/systemd/credential.secret` — either way the encrypted files live on the system SSD. **A reinstall loses both server credentials**; they are recreated from the password manager (see [Disaster recovery](#disaster-recovery)).

## Which Storage Box to buy

**Product: Storage Box, not Storage Share or Object Storage.** Only the Storage Box gives SFTP/SCP/rsync plus the restricted shell on **port 23**, where Hetzner supports restic both over SFTP and via `rclone serve restic` over SSH — what PR 2 uses for the append-only key. Storage Share is Nextcloud/WebDAV (no SFTP), Object Storage is S3-only (an option later, if S3 Object Lock immutability is wanted; more expensive).

**Size**: measure what actually gets backed up on the server — every top-level subvolume except `@snapshots`, `@restore` and `@*-cache`:

```sh
sudo du -sh /var/mnt/data/@* | grep -vE '@(snapshots|restore)|-cache'
```

Restic deduplicates across snapshots and compresses, but photos and videos are already compressed, so the repository starts at roughly the live size and grows slowly (the offsite retention keeps 7 daily, 5 weekly, 12 monthly snapshots; mostly-static data adds little). Storage Box snapshots also use space, for files changed or deleted since they were taken. Rule of thumb: **the smallest box that is ≥ 1.5–2× the sum above**. On wysecloud `@opencloud` dominates by far — 610 GB of the ~611 GB total measured in December 2026, with `@jellyfin` and `@immich` still small — check it first.

Leftover subvolumes of removed services are backed up too, since `wysecloud-backup` snapshots every top-level subvolume. Kyoo was reverted (#29): if `@kyoo` still exists on the data disk, delete it (or rename it to `@kyoo-cache`) before the first full upload.

Upgrading or downgrading later is possible in the Hetzner Console (prorated, data stays in place; downgrading requires the data to fit the smaller plan), so start at the smallest size that fits today.

Tiers as of late 2026, excluding VAT — **verify current prices in the Hetzner Console before ordering**, they change:

| Box | Size | Price/month |
|---|---|---|
| BX11 | 1 TB | ~€3.20 |
| BX21 | 5 TB | ~€10.90 |
| BX31 | 10 TB | ~€20.80 |
| BX41 | 20 TB | ~€40.60 |

All include unlimited traffic, billed hourly with a monthly cap. Pick the nearest datacenter (FSN/NBG/HEL) for upload speed.

**After ordering, in the Hetzner Console**:

1. Note the username (`uXXXXX`) and host (`uXXXXX.your-storagebox.de`). Enable **SSH support** (port 23). Store the box password in the password manager.
2. **Enable automatic snapshots**: daily, at a time outside the upload window (e.g. 14:00), with all the plan's slots (10/20/30/40 for BX11–BX41). Once the slots are full the oldest is deleted, so the slot count is how many days of silent damage you can roll back. Hidden snapshots still count; leave *Display snapshot directory* on so restores from `/home/.zfs/snapshot` (the port 23 path) work over SFTP.
3. Do **not** create a Hetzner API token for the server: it could delete the Storage Box snapshots.

**Workstation SSH config** (used by every workstation command below):

```
# ~/.ssh/config
Host storagebox
  HostName uXXXXX.your-storagebox.de
  User uXXXXX
  Port 23
  IdentityFile ~/.ssh/id_ed25519_storagebox_admin  # admin key — currently the anton@pc workstation key; point this at its file
  IdentitiesOnly yes
```

**Workstation restic**: portable binary at `~/Tools/restic/restic.exe` (v0.20.0, same as the server image, checksum-verified against the release's SHA256SUMS), not on PATH — use the full path in the commands below or add the folder to PATH.

Port 23 matters: port 22 is SFTP-only and expects keys in RFC 4716 format, port 23 takes OpenSSH format (single line, file ending in a newline).

## PR 1 — Runbook, example config, smoke-test filter

*Base of the stack. Safe to merge: nothing changes on the server while `/etc/wysecloud/offsite.env` is absent.*

Repo changes:

- Add this document and `etc/wysecloud/offsite.env.example` (documents `OFFSITE_HOST`, `OFFSITE_USER`, `OFFSITE_PATH`, `OFFSITE_PORT`, `OFFSITE_KNOWN_HOSTS`; the real `offsite.env` stays manual — the sync leaves files the repo never listed alone).
- Add a repeatable `--only <subvolume>` filter to `wysecloud-offsite backup`. A filtered run is tagged `partial` instead of `nightly`, so it never counts toward the `--tag nightly` retention: otherwise a partial snapshot taken after the nightly one would be the day's kept snapshot and the full one would be pruned.
- Point the README's reinstall note at this document, and say there that the credstore is lost with the SSD.

Manual steps after merge (the "start small, verify I can view it" gate). The smoke test uses a **throwaway key and password** with full SFTP access; both are removed afterwards and never become the admin credentials.

1. Buy the box and do the Console steps above. On the workstation, generate the throwaway key and add its public key to the box's `.ssh/authorized_keys` (with the box password).
2. Create the encrypted credentials and config. The password and keyscan steps run on the server; the key step runs **on the workstation** and pipes the key over ssh stdin, so it never lands on the server's disk (`shred` is unreliable on btrfs/SSD):

   ```sh
   # on the server:
   sudo mkdir -p /etc/credstore.encrypted /etc/wysecloud
   # throwaway repository password for the scratch repo (prompts; nothing in the shell history):
   sudo systemd-ask-password -n 'smoke-test restic password:' \
     | sudo systemd-creds encrypt --with-key=host --name=wysecloud-restic-password - /etc/credstore.encrypted/wysecloud-restic-password
   # ssh-keyscan takes a host, not user@host:
   ssh-keyscan -p 23 uXXXXX.your-storagebox.de | sudo tee /etc/wysecloud/offsite-known_hosts

   # on the workstation — the throwaway key never touches the server's disk:
   ssh wysecloud 'sudo systemd-creds encrypt --with-key=host --name=wysecloud-offsite-ssh-key - /etc/credstore.encrypted/wysecloud-offsite-ssh-key' \
     < ~/.ssh/id_ed25519_smoke
   ```

   Compare the fingerprints (`ssh-keygen -lf /etc/wysecloud/offsite-known_hosts`) with those Hetzner publishes in its Storage Box docs, then write `/etc/wysecloud/offsite.env` from the example with `OFFSITE_PATH=wysecloud-smoke`.

3. **Smoke test against the scratch repository**, one small subvolume only:

   ```sh
   sudo wysecloud-offsite init
   sudo wysecloud-offsite backup --only pocket-id
   ```

4. **Acceptance — you can view and restore the snapshot**:

   ```sh
   sudo wysecloud-offsite snapshots                 # lists the snapshot, tag partial
   sudo wysecloud-offsite ls latest                 # lists its files under /backup/pocket-id
   sudo wysecloud-offsite restore latest --target /restore
   # restic restores the full stored path, and the live subvolume has changed since
   # 03:00: compare against the local snapshot the upload was taken from
   snap=$(ls -d /var/mnt/data/@snapshots/@pocket-id.* | tail -1)
   sudo diff -r /var/mnt/data/@restore/backup/pocket-id "$snap"   # no output
   sudo rm -rf /var/mnt/data/@restore/backup
   ```

   (`--target /restore` is `/var/mnt/data/@restore`, mounted by the script's passthrough branch.)

   Restores skip `security.*` xattrs: the container cannot set or remove SELinux labels, and restic's attempt (`xattr.LRemove ... security.selinux: permission denied`) made every restore exit non-zero even though all data was restored. Restored files therefore get default labels; the quadlets' `:Z` volume mounts relabel them when the service starts (see [Disaster recovery](#disaster-recovery)).

5. Clean up: delete `wysecloud-smoke` on the box, **remove the throwaway key's line from the box's `authorized_keys`**, and `sudo rm /etc/wysecloud/offsite.env` so the service goes dormant again until PR 2. Do not start the full upload yet — it would run for 30+ hours with a full-access key on the server.

## PR 2 — Append-only key on the server, first full upload

*Stacked on PR 1. Ransomware on the server must not be able to delete the offsite copies.*

Repo changes:

- Switch `wysecloud-offsite` from the `sftp:` backend to restic's **rclone backend**: `RESTIC_REPOSITORY=rclone:` with `-o rclone.program="ssh -F /dev/null -p $OFFSITE_PORT -i /creds/wysecloud-offsite-ssh-key -o UserKnownHostsFile=/known_hosts -o StrictHostKeyChecking=yes -o ServerAliveInterval=60 $OFFSITE_USER@$OFFSITE_HOST"`. The forced command on the box replaces whatever arguments restic sends, so the repository path lives in `authorized_keys`, not in `offsite.env`.
- Remove `init` and the Sunday `forget --prune` from the on-server script: `forget` certainly fails with an append-only key (deletes are denied); `init` only creates new files and may not fail, but the repository is created from the workstation anyway, so the server never needs it. The prune becomes a workstation task (below). The monthly `check --read-data-subset=2%` stays: it only reads, and the lock files it creates are new files, which append-only allows.
- Update `offsite.env.example` and this document for the two-key layout.

Manual steps after merge:

1. **Workstation**: generate the admin key (`~/.ssh/id_ed25519_storagebox_admin`) and the append-only key. Add both to the box's `.ssh/authorized_keys`:

   ```
   ssh-ed25519 AAAA… wysecloud-admin
   command="rclone serve restic --stdio --append-only wysecloud",restrict ssh-ed25519 AAAA… wysecloud-append-only
   ```

   Check `ssh storagebox cat .ssh/authorized_keys` — only these two lines, the smoke-test key is gone.

2. **Workstation**: create the real repository, the server's own restic key, and the Backrest restic key (PR 3). Save all three passwords in the password manager when restic prompts for them. Also create the read-only Storage Box sub-account for Backrest in the Hetzner Console now (base directory `wysecloud`, read-only) and store its credentials in the password manager. All of this happens **before** the first upload starts: `key add` takes an exclusive lock on the repository and would block behind the running upload for its entire 30+ hours.

   ```sh
   restic -r sftp:storagebox:wysecloud init          # admin password
   restic -r sftp:storagebox:wysecloud key add       # server password
   restic -r sftp:storagebox:wysecloud key add       # Backrest password
   ```

3. **Server**: replace both credentials, then restore `offsite.env` from the example (no `OFFSITE_PATH`). The password step runs on the server; the key step runs **on the workstation** and pipes the key over ssh stdin as in PR 1:

   ```sh
   # on the server:
   sudo systemd-ask-password -n 'server restic password:' \
     | sudo systemd-creds encrypt --with-key=host --name=wysecloud-restic-password - /etc/credstore.encrypted/wysecloud-restic-password

   # on the workstation:
   ssh wysecloud 'sudo systemd-creds encrypt --with-key=host --name=wysecloud-offsite-ssh-key - /etc/credstore.encrypted/wysecloud-offsite-ssh-key' \
     < ~/.ssh/id_ed25519_append_only
   ```

4. **Acceptance — before the full upload**, with the append-only key on the server:

   ```sh
   sudo wysecloud-offsite backup --only pocket-id    # works
   sudo wysecloud-offsite snapshots                  # lists it
   sudo wysecloud-offsite forget latest              # must FAIL (append-only)
   ```

   and on the workstation, that the key cannot open a shell or SFTP session: `sftp -P 23 -i <append-only key> uXXXXX@uXXXXX.your-storagebox.de` must fail. Hetzner documents restic via rclone over SSH but not that port 23 honors `command=` in `authorized_keys` — **verified on 2026-12-23: it does** (deletes denied with 403, no shell/SFTP). If any check here ever fails (e.g. after a reinstall), stop and keep relying on the Storage Box snapshots until it is solved.

5. Start the full upload: `sudo systemctl start wysecloud-offsite.service` (or wait for 03:00). The first upload takes 30+ hours — the unit has `TimeoutStartSec=infinity` for that reason; watch `journalctl -u wysecloud-offsite -f`. PR 3 (Backrest) can be rolled out while the upload runs: restic writes the snapshot file last, so the first snapshot appears in Backrest only when the upload completes — the journal is the live progress view.

### Monthly prune from the workstation

Put it in the calendar; nothing on the server does it any more. Run it outside 03:00–09:00: `prune` takes an exclusive lock, and the nightly backup cannot get its lock while it runs.

```sh
# 1. look before deleting: no snapshot dated in the future, none from another host,
#    the newest nightly from last night. A compromised server can add fake
#    snapshots with future dates, so that retention keeps them and drops real ones.
restic -r sftp:storagebox:wysecloud snapshots
# 2. prune the nightly snapshots only; partial ones are removed by hand when no longer needed
restic -r sftp:storagebox:wysecloud forget --host wysecloud --tag nightly \
  --keep-daily 7 --keep-weekly 5 --keep-monthly 12 --prune
# 3. fill level of the box
ssh storagebox df -h
```

Caveats: append-only does not stop an attacker from *filling* the box (step 3, and the Storage Box snapshots keep the old state); the box password can delete the repository files, but not the Storage Box snapshots.

## PR 3 — Browser access on restore.yetenol.de (Backrest)

*Stacked on PR 2. Can be rolled out while the first full upload is still running — the repository and the Backrest restic key already exist from PR 2 step 2. The first snapshot appears when the upload completes; from the second night on, each nightly snapshot shows up as it finishes.*

Backrest (no backup plans, read-only use) behind oauth2-proxy in reverse-proxy mode, with a Pocket ID client `restore` (`allowedGroups: ["admins"]`) declared in `etc/pocket-id/clients/` — the pattern from [identity-provider.md](identity-provider.md).

Repo changes:

- `etc/backrest/config.json`: Backrest's **declarative external config**
  (`BACKREST_EXTERNAL_CONFIG`). In this mode the file is read-only truth: the
  UI and API refuse config changes, only operational actions (browse
  snapshots, restore files) stay enabled, and a SIGHUP reloads it. The repo
  entry pins the repository `guid` (from `restic cat config`), so a later URI
  change does not trip Backrest's fail-fast URI check. Secrets stay out of the
  file via Backrest's secret expansion: `"uri": "${BACKREST_REPO_URI}"` (from
  `/etc/wysecloud/backrest.env`) and `"password":
  "${file:/secrets/restic-password}"`. No `plans` are declared, so nothing
  runs on a schedule.
- `etc/containers/systemd/backrest.container`: the Backrest quadlet
  (`ghcr.io/garethgeorge/backrest:v1`, restic from the image at
  `/bin/restic`). Dormant until `/etc/wysecloud/backrest.env` exists
  (`ConditionPathExists`), like `wysecloud-offsite` until `offsite.env`.
  Mutable state in `@backrest/data`, restic cache in `@backrest-cache` (not
  backed up), hand-written secrets mounted from `@backrest/secrets`.
- `etc/containers/systemd/oauth2-proxy.container`: oauth2-proxy
  (`quay.io/oauth2-proxy/oauth2-proxy:v7.15.6`, pinned — quay.io has no
  floating major tag) in reverse-proxy mode in front of Backrest, OIDC
  against `https://auth.yetenol.de`, client `restore`, PKCE S256. The image
  has no shell, hence no healthcheck. Cookie secret generated by
  `wysecloud-setup` into `@backrest/secrets/oauth2-proxy.env`; client secret
  written by `wysecloud-pocket-id-apply` into
  `@pocket-id/secrets/clients/restore.env`.
- `etc/traefik/dynamic/restore.yml`: `restore.yetenol.de` → oauth2-proxy:4180.
- `etc/pocket-id/clients/restore.json`: confidential client with PKCE,
  callback `https://restore.yetenol.de/oauth2/callback`,
  `allowedGroups: ["admins"]`.
- `usr/local/lib/wysecloud/setup/backrest`: creates `@backrest`,
  `@backrest-cache`, `secrets/` (mode 0700) and the oauth2-proxy cookie
  secret.
- `etc/wysecloud/backrest.env.example`: documents `BACKREST_REPO_URI`.

Storage access through the **read-only sub-account** (base directory
`wysecloud`, read-only in the Console), not the append-only write key: a
sub-account only sees its own directory — chrooted, its `/` is the repository
root — and read-only means no uploads or deletes. Restic cannot create lock
files on read-only storage, so the repo entry carries `--no-lock` plus
`-o sftp.args=…` (key, known_hosts, BatchMode) in Backrest's `flags`. It uses
its own restic key (created in PR 2 step 2), so it can be revoked separately.
The sub-account's `authorized_keys` lives at `wysecloud/.ssh/authorized_keys`
on the box — inside the repository root; restic tolerates unknown root
entries (`check` passes, verified with restic 0.20.0), and port 22 takes the
key in RFC 4716 form (port 23 would take OpenSSH form; both are installed).

Manual steps after merge:

1. **Workstation → server**: pipe the sub-account's private key into place
   (generated on the workstation as `~/.ssh/id_ed25519_storagebox_readonly`;
   the public key is already on the box):

   ```sh
   ssh wysecloud 'sudo install -m 600 /dev/stdin /var/mnt/data/@backrest/secrets/id_ed25519' \
     < ~/.ssh/id_ed25519_storagebox_readonly
   ```

2. **Server**: write `/etc/wysecloud/backrest.env` from the example (mode
   0644, like `offsite.env`) with the verified URI — real values in the
   password manager, never in the repo:

   ```
   BACKREST_REPO_URI=sftp:uXXXXX-subY@uXXXXX.your-storagebox.de:/
   ```

3. **Server, typed by hand**: the Backrest restic password from the password
   manager:

   ```sh
   sudo systemd-ask-password -n 'Backrest restic password:' \
     | sudo install -m 600 /dev/stdin /var/mnt/data/@backrest/secrets/restic-password
   ```

4. **Server**: `sudo systemctl start backrest.service oauth2-proxy.service`.

5. **Acceptance**: open `https://restore.yetenol.de` — it redirects to Pocket
   ID; sign in with the passkey of a user in `admins`. Backrest shows the
   repository and its snapshots (the list grows as uploads finish), and offers
   no config editing (external config mode). A user not in `admins` is refused
   by Pocket ID.

Verified while implementing (2026-12-23, before merge): sub-account key auth
on port 22, chroot to the repository root, writes denied over SFTP; `restic
0.20.0 --no-lock snapshots` through the sub-account listed snapshot
`bd6f7367`; a Backrest 1.15.1 container running the exact
`etc/backrest/config.json` answered `ListSnapshots` with that snapshot.
`/etc/wysecloud/backrest-known_hosts` on the server holds the box's port 22
host key (RSA, fingerprint `SHA256:EMlfI8GsRIfpVkoW1H2u0zYVpFGKkIMKHFZIRkf2ioI`,
matching Hetzner's published list; port 22 offers only RSA, the same key as
port 23).

Caveat: Pocket ID runs on this server, so in a server-loss disaster `auth.yetenol.de` is down too and this UI is unreachable. Disaster recovery goes through the workstation with the admin key regardless; this PR is convenience only.

## PR 4 — Monthly restore drill

*Stacked on PR 2; independent of the Backrest UI (PR 3). A backup that is never restored is a hypothesis.*

Repo changes:

- New `usr/local/bin/wysecloud-restore-test` plus `etc/systemd/system/wysecloud-restore-test.{service,timer}` (monthly, in the afternoon, well after the upload window) and a preset entry. Each run picks the next subvolume in rotation and:
  1. Restores it from the newest `nightly` snapshot into `@restore/drill`, with `restore --verify`.
  2. Compares it against the **local snapshot of the same day** in `@snapshots` (`@<name>.<day>`, the day the offsite snapshot was taken from), never against the live subvolume, which has changed since 03:00. Small subvolumes are compared in full (`diff -r`); for the large ones (`@jellyfin`, `@immich`, anything over a size limit) only a random sample of files is restored with `--include` and hash-compared — the monthly `check --read-data-subset` covers the rest of the repository.
  3. For a subvolume with a Postgres data directory (`@immich`, `@miniflux`): starts a throwaway container from the **same image as the service's quadlet**, with `--network none` and no names shared with the real service, on the restored directory, and runs `pg_dump > /dev/null`. A file match proves the bytes; this proves the database opens.
  4. Logs PASS/FAIL to the journal, exits non-zero on FAIL (the unit shows as failed; alerting comes with the future monitoring system, see [Deferred: failure alerts](#deferred-failure-alerts)), and deletes `@restore/drill`.
- Document the drill and the workstation browse path (`restic mount`, or the restic-browser desktop app, with the admin password) in this document.

Acceptance: the timer runs and the journal shows PASS; a deliberately corrupted comparison file shows FAIL and the unit exits non-zero.

## PR 5 — Filebrowser Quantum as an alternative browse UI (backups.yetenol.de)

*Additive, independent of PR 3: the Backrest UI on `restore.yetenol.de` keeps running unchanged. This PR adds a second, plain-file-manager browse UI on `backups.yetenol.de`. Backrest is a backup orchestrator (plans, scheduling, pruning); Quantum is just a file manager over a decrypted read-only mount of the same repository, and it does the Pocket ID sign-in itself, so it needs no oauth2-proxy. If the Backrest UI is ever unwanted, revert PR 3 — this UI keeps working (own files; the shared key material stays valid unless a key is removed from the repository by hand).*

**Design** (all verified on 2026-12-24 in a Docker sandbox with the exact pinned images, restic 0.20.0 and Filebrowser Quantum 2.0.2-stable; the filebrowser tag has since moved to `2-stable`, which follows the current stable minor line so `podman-auto-update` picks up new releases — `2.0-stable` had frozen at 2.0.x):

- `etc/containers/systemd/restic-mount.container`: runs `restic mount` in the digest-pinned restic image (which ships `fusermount` and `openssh-client`), with `AddDevice=/dev/fuse`, `AddCapability=SYS_ADMIN`, `label=disable` via `PodmanArgs`. The mountpoint is a bind mount of `@restic-mount-cache/mount` **with shared propagation**: the FUSE mount created inside the container propagates to the host path and becomes visible to the filebrowser container, which bind-mounts the same path read-only. Verified: with a pure-shared mount point the host and a second container see the mount; new snapshots appear in it within about a minute without a remount. Requires `/var/mnt/data` to be a shared mount (systemd default — check with `findmnt` in the acceptance below). `--no-lock` and the `sftp.args` are the verified Backrest flags; both UIs and the nightly upload read/write concurrently without lock conflicts. The repo URI comes from `/etc/wysecloud/backups.env` (`RESTIC_REPOSITORY`, read by restic directly).
- `etc/containers/systemd/filebrowser.container`: [Filebrowser Quantum](https://github.com/gtsteffaniak/filebrowser) (`ghcr.io/gtsteffaniak/filebrowser:2-stable`), serving `backups.yetenol.de` via Traefik (`etc/traefik/dynamic/backups.yml`). **Runs as root** (`User=root`): restic's FUSE mount has no `allow_other` option, so only the mounting user can read it — the image's default uid 1000 gets EACCES (verified). The source is the FUSE mount with `readOnly: true` and **indexing disabled** (a global `viewable` rule, Quantum v2 docs "Conditional rules → Disable indexing"): an index walk would read the whole repository through the FUSE mount and SFTP, and without an index the listings are live reads. Verified: browsing the mount through Quantum's API works, deletes are refused (403), and the FUSE mount is read-only at the kernel level anyway.
- `etc/filebrowser/config.yaml`: repo-managed, mounted read-only. OIDC against Pocket ID (password login disabled → redirect), `http.trustProxyHeaders: true` so the callback derived from the request URL stays `https://backups.yetenol.de/api/auth/oidc/callback` behind Traefik, `scopes` includes `groups` (Pocket ID requirement), `adminGroup: admins`.
- `etc/pocket-id/clients/backups.json`: **new** client `backups` (the PR 3 `restore` client is untouched), callback `https://backups.yetenol.de/api/auth/oidc/callback`, secret variable `FB_OIDC_CLIENT_SECRET` in `@pocket-id/secrets/clients/backups.env`; `wysecloud-pocket-id-apply` creates the client, writes the secret and restarts `filebrowser.service`.
- New subvolumes via `usr/local/lib/wysecloud/setup/{restic-mount,filebrowser}`: `@restic-mount/secrets` (backed up; **copies** of the Backrest UI's two secret files — shared key material, own files), `@restic-mount-cache/{mount,cache}` (not backed up — a `*-cache` subvolume, so `wysecloud-backup` never snapshots the FUSE mount), `@filebrowser/data` (nocow SQLite). Both units stay dormant until `/etc/wysecloud/backups.env` exists (`ConditionPathExists`).
- `usr/local/bin/wysecloud-quantum-bootstrap`: **one-off script** (delete it together with removing the Backrest UI later) that copies the deployed Backrest credentials into this service's own files — called from `setup/restic-mount` through a guarded hook, idempotent (creates only what is missing, never overwrites). Both new units get `RestartSec=15` so first-deploy races (the concurrent `wysecloud-pocket-id-apply` client-secret creation, transient SFTP failures) retry gently instead of hitting the systemd start limit while nobody can SSH.
- Nothing of PR 3 is modified or deleted: `backrest.container`, `oauth2-proxy.container`, `etc/backrest/config.json`, `setup/backrest`, `backrest.env.example`, `restore.json`, `restore.yml` all stay as they are.

**Bring-up at merge — no SSH needed** (prerequisite: the PR 3 Backrest UI is deployed, it is the credential source). The sync installs the new files, runs the setups — which create the subvolumes and call the one-off `wysecloud-quantum-bootstrap` from `setup/restic-mount` — and only then restarts the quadlets, so by restart time the units' `ConditionPathExists` passes:

- the bootstrap copies `@backrest/secrets/{restic-password,id_ed25519}` → `@restic-mount/secrets/` (`cp -a`, modes preserved), writes `/etc/wysecloud/backups.env` from `backrest.env` (`BACKREST_REPO_URI=` → `RESTIC_REPOSITORY=`, mode 0644) and copies `backrest-known_hosts` → `backups-known_hosts` — each only if missing, never overwriting;
- `wysecloud-pocket-id-apply` (triggered by the new `backups.json`) creates the `backups` client and writes `FB_OIDC_CLIENT_SECRET` into `@pocket-id/secrets/clients/backups.env`, concurrently with the sync;
- the sync restarts `restic-mount.service`/`filebrowser.service`; `filebrowser` retries every 15s (`RestartSec=15`) until the client secret file exists.

The bootstrap is idempotent and runs again on later boots via `setup/restic-mount` — once everything exists it is a no-op. **It is a one-off**: when the Backrest UI is removed (revert PR 3), delete `usr/local/bin/wysecloud-quantum-bootstrap` in the same change; the guarded hook in `setup/restic-mount` then no-ops (drop those lines too if you like).

Manual fallback (Backrest not deployed, or after a reinstall, where `/etc/wysecloud/*.env` was lost with the SSD): write the files by hand from the password manager — `backups.env` with `RESTIC_REPOSITORY=sftp:…` (see `etc/wysecloud/backups.env.example`), `backups-known_hosts` (the box's port 22 host key), the two secrets into `@restic-mount/secrets/` (mode 0600) — then `sudo systemctl start restic-mount.service filebrowser.service`. After a reinstall, restoring `backrest.env` and running `sudo /usr/local/bin/wysecloud-quantum-bootstrap` once does the same automatically.

Acceptance:

- Bring-up needed no SSH: after the merge sync both units are `active` (`systemctl is-active restic-mount.service filebrowser.service`) — verify whenever you next have a session.
- `findmnt -o TARGET,PROPAGATION /var/mnt/data` shows `shared` — otherwise the FUSE mount cannot propagate to the host and filebrowser sees an empty directory; stop and solve that first.
- `journalctl -u restic-mount` shows `Now serving the repository at /mnt/restic` (index load over SFTP takes minutes on a cold cache; `TimeoutStartSec=900`), and `sudo ls /var/mnt/data/@restic-mount-cache/mount/snapshots` lists the snapshots **on the host** (propagation proof).
- https://backups.yetenol.de redirects to Pocket ID; a user in `admins` gets in, sees the snapshot tree, can download a file; upload/delete are refused. A user not in `admins` is refused by Pocket ID. The Backrest UI on https://restore.yetenol.de still works unchanged.
- The next nightly snapshot appears in both UIs within a couple of minutes, without restarting anything.
- If a signing-in user does not get Quantum admin rights: `adminGroup` spelling caveat (gtsteffaniak/filebrowser#2910) — Quantum's docs say Pocket ID emits the group's friendly name, reporters found the group *name* works. Try the other spelling (`Admins` vs `admins`) in `etc/filebrowser/config.yaml` and delete `@filebrowser/data/database.sqlite` so the groups re-sync on the next login.
- Not verifiable outside the host: SELinux behavior of the FUSE mount across containers (`label=disable` on both units, same as `wysecloud-offsite`'s restic runs) and the end-to-end OIDC login against the real Pocket ID.

Rollback: revert the PR — the sync stops and disables `filebrowser.service`/`restic-mount.service` and deletes their files; the Backrest UI is not involved. The new subvolumes and manual files (`backups.env`, `backups-known_hosts`) are left on disk and can be deleted by hand.

## Deferred: failure alerts

Formerly PR 2 of this stack, dropped from the rollout and deferred to a future server monitoring and security audit system. It would have added:

- `wysecloud-notify@.service` plus `usr/local/bin/wysecloud-notify`: posts "`<unit>` failed on wysecloud" with the last journal lines to a push channel (e.g. an ntfy topic). The topic URL would live in `/etc/wysecloud/notify.env` (manual, like `offsite.env`; the topic name is the secret).
- `OnFailure=wysecloud-notify@%n.service` on `wysecloud-backup`, `wysecloud-offsite`, `wysecloud-gitops-sync` and `wysecloud-restore-test`.
- A staleness check with its **own daily timer** (e.g. `wysecloud-offsite-stale.{service,timer}` — `wysecloud-offsite` itself has no timer, it is started by `OnSuccess=`): fails when the newest `nightly` snapshot in the repository is older than 2 days. This catches what `OnFailure=` cannot — a timer that stopped firing, or `offsite.env` missing after a reinstall.

Until then: failures and skips are in the journal (`systemctl is-failed wysecloud-backup.service wysecloud-offsite.service`, `journalctl -u wysecloud-backup -u wysecloud-offsite`), and the newest snapshot's date in Backrest (PR 3) or `restic snapshots` from the workstation is the manual staleness check. The journal only records units that ran — a timer that never fires leaves no entry, which is what the staleness check existed to catch. Not covered from the server either way: the box's fill level (the append-only key cannot run `df`) — check it during the monthly prune.

## Disaster recovery

Needed, all outside the server: the Hetzner account login, the box password, the admin SSH key (workstation; a copy in the password manager), the admin restic password, the box's host key fingerprint.

- **Reinstall** (data disk intact): the credstore is gone with the SSD. Recreate both credentials as in PR 2 step 3 — the server restic password from the password manager, a new append-only key whose line replaces the old one in `authorized_keys` — and `offsite.env` from the example. With alerting deferred, a forgotten recreate is silent: check that the next nightly snapshot appears (Backrest, or `journalctl -u wysecloud-offsite`).
- **Data disk lost**: new disk (`mkfs.btrfs -L wysecloud-data`), boot, then restore subvolume by subvolume. For each, create the subvolume, restore into it, check ownership, start the service:

  ```sh
  sudo btrfs subvolume create /var/mnt/data/@pocket-id
  sudo wysecloud-offsite restore latest --include /backup/pocket-id --target /restore
  sudo cp -a --reflink=always /var/mnt/data/@restore/backup/pocket-id/. /var/mnt/data/@pocket-id/
  ```

  Restores skip `security.*` xattrs, so the files carry default SELinux labels; starting the service relabels them through the quadlet's `:Z` volume mount. To relabel before starting: `sudo restorecon -R /var/mnt/data/@pocket-id`.

- **Box damaged or repository deleted** (same box only — snapshots die with the box or the Hetzner account): restore from a Storage Box snapshot in the Hetzner Console. A full restore rolls back the whole box and deletes everything newer; to keep newer data, copy the repository out of `/home/.zfs/snapshot/<name>/wysecloud` (the port 23 path) over SFTP instead.
- **Once**, after PR 4: do a full restore from the workstation onto an empty disk, to prove the password manager holds everything needed.

## Rollback

Revert the PR. The offsite service goes dormant again as soon as `/etc/wysecloud/offsite.env` is removed; the local snapshots in `@snapshots` are unaffected by all of this. After reverting PR 2, the server needs a full-access key again (the `sftp:` backend cannot use the append-only key).
