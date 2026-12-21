# Kyoo (trial next to Jellyfin)

**Goal**: the same films and series as [Jellyfin](jellyfin.md), but with Pocket ID sign-in that Kyoo supports itself. Jellyfin depends on the community SSO plugin, which is archived.

**Decision**: try [Kyoo](https://github.com/zoriya/Kyoo) on `https://kyoo.yetenol.de` while Jellyfin keeps running on `videos.yetenol.de`. Both read the same folders read-only. If Kyoo wins, it moves to `videos.yetenol.de` and Jellyfin is removed. `kyoo` is the software's name on purpose: the address is only for the trial.

## What it gives up compared with Jellyfin

- **Apps**: web, Android, Android TV and Chromecast. Nothing for iOS, Apple TV, webOS, Tizen, Kodi or Infuse.
- **Libraries**: there are none, and no types. Kyoo scans one folder and tells films from episodes by file name. "Television" (recorded broadcasts) is no separate shelf; its items appear as films.
- **Groups**: Kyoo ignores Pocket ID's `groups` claim. Pocket ID decides who may sign in (`admins`, `users`), but admin rights in Kyoo come from being the **first account**, or from an admin in Kyoo's user settings.
- **Maturity**: mostly one developer. Release 5.4.0 (November 2026).

## How it fits together

Seven quadlets on their own `kyoo.network`, like Kyoo's compose file:

- `kyoo-postgres`: database (accounts, library, watch state).
- `kyoo-auth`: accounts, sessions, sign-in with Pocket ID; signs the JWTs the other services check.
- `kyoo-api`, `kyoo-front` (web app), `kyoo-scanner` (finds videos, fetches metadata from TMDB and TVDB with Kyoo's own API keys), `kyoo-transcoder` (Quick Sync on `/dev/dri`).
- `kyoo-proxy`: a second Traefik, Kyoo's own router. The API, transcoder and scanner accept only a JWT; this Traefik asks `kyoo_auth` to swap the session cookie or API key for one (forwardAuth) on every request, as Kyoo's compose file and Helm chart do. Its routes are `etc/kyoo/proxy.yml`. It is the only Kyoo container on `proxy.network`; `traefik/dynamic/kyoo.yml` sends all of `kyoo.yetenol.de` to it. The scanner also calls the API through it.

Data:

- `@kyoo` (snapshots and offsite backup): `postgres/`, `images/` (posters, backed up because Kyoo does not download them again for items it knows), `profile-pictures/`, `secrets/db.env` (database password) and `secrets/jwt.pem` (the JWT signing key; without a fixed key every restart signs everybody out).
- `@kyoo-cache`, not backed up: `transcoder/` (segments, emptied by Kyoo) and `metadata/` (extracted subtitles, thumbnails, keyframes).
- `wysecloud-setup@kyoo` creates both before the containers start (`usr/local/lib/wysecloud/setup/kyoo`). `kyoo_auth` runs as uid 65532, so the setup gives it `profile-pictures/` and `jwt.pem`.

The five Kyoo images follow the minor tag `5.4` with `AutoUpdate=registry`, so patch releases install themselves. They must stay on the same version: a new minor version is a PR that changes all five tags together (a minor release may migrate the database). Postgres has no auto-update; a new major version needs a dump and restore.

## Read-only media

`kyoo-scanner` and `kyoo-transcoder` mount the project space "Mauz" (`projects/7174f634-…`) read-only at `/video`. Kyoo writes nothing next to the files: images, subtitles and thumbnails go to `@kyoo` and `@kyoo-cache`.

The whole space is mounted, not one mount per folder: Podman refuses a missing mount source, and a folder that does not exist yet would keep the scanner off. Which folders are scanned is `LIBRARY_IGNORE_PATTERN` in `etc/kyoo/kyoo.env`: everything outside `Movies/`, `Shows/` and `Television/` is ignored, the same folders as `etc/jellyfin/libraries/`. Add a folder to the pattern to scan it. Kyoo's other way to skip a folder, an `.ignore` file, cannot be written on a read-only mount. The scanner and transcoder stay off (`ConditionPathIsDirectory`) until the space exists.

## Settings as files

Everything is environment variables, so there is no apply script: `etc/kyoo/kyoo.env` is read by every Kyoo container, and a change restarts them all through the gitops sync. Settings that only concern one container's mounts (paths) are in its quadlet. Secrets are not in the repo: the database password comes from `@kyoo/secrets/db.env`, the Pocket ID client secret from `@pocket-id/secrets/clients/kyoo.env`.

What is not a file: which accounts are admins, and watch state. They are data in `@kyoo/postgres`.

## Sign-in with Pocket ID

- **Client**: `etc/pocket-id/clients/kyoo.json`, **confidential**, for `admins` and `users`. Kyoo does not do PKCE, so it is off. `wysecloud-pocket-id-apply` writes the secret to `@pocket-id/secrets/clients/kyoo.env` as `OIDC_POCKETID_SECRET` and restarts `kyoo-auth`. Until the file exists, `kyoo-auth` fails to start.
- **Endpoints**: Kyoo does not read Pocket ID's discovery document; `kyoo.env` names the authorize, token and userinfo endpoints.
- **Callback**: `https://kyoo.yetenol.de/auth/oidc/logged/pocketid`. Kyoo's `OIDC.md` shows another path; this one is what its code sends (`auth/oidc.go`).
- **Accounts**: a Pocket ID sign-in creates a Kyoo account with the Pocket ID username. Registration with a password is off (`DISABLE_REGISTRATION`). Kyoo cannot turn password login off, but accounts from Pocket ID have no password.
- **Admin**: the first account gets every permission (`FIRST_USER_CLAIMS`). Every later one may browse and play (`EXTRA_CLAIMS`).
- **Apps**: the Android app signs in through the same Pocket ID page (redirect to the `kyoo://` scheme).

## Rollout

1. Merge. The sync creates `@kyoo` and `@kyoo-cache` and starts the containers; `wysecloud-pocket-id-apply` creates the client, writes its secret and restarts `kyoo-auth`. Check `systemctl status 'kyoo-*'`.
2. **Right away**, open `https://kyoo.yetenol.de` and sign in with Pocket ID yourself: the first account becomes admin.
3. Check that the library fills (`journalctl -u kyoo-scanner`) and that only Movies, Shows and Television show up. Play a video that needs transcoding; if it fails, look at `journalctl -u kyoo-transcoder` and try `GOCODER_HWACCEL=vaapi`.
4. Install the Android or Android TV app, enter `https://kyoo.yetenol.de`, sign in with Pocket ID.

## If Kyoo replaces Jellyfin

Change `PUBLIC_URL`, `JWT_ISSUER`, the callback in `etc/pocket-id/clients/kyoo.json` and the host in `traefik/dynamic/kyoo.yml` to `videos.yetenol.de`, and remove Jellyfin's quadlet, `etc/jellyfin/`, its apply units and script, its setup and Pocket ID client. Signed-in apps then need the new address.
