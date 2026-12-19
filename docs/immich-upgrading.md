# Upgrading Immich

Minor and patch releases install themselves; a new major release needs a PR. Immich's own guide: [Upgrading](https://docs.immich.app/install/upgrading/).

## Version pins

| Quadlet | Image | Updates |
|---|---|---|
| [`immich-server`](../etc/containers/systemd/immich-server.container) | `ghcr.io/immich-app/immich-server:v3` | automatically within the major version; health check, so a broken update is rolled back |
| [`immich-machine-learning`](../etc/containers/systemd/immich-machine-learning.container) | `ghcr.io/immich-app/immich-machine-learning:v3` | automatically within the major version; no health check |
| [`immich-postgres`](../etc/containers/systemd/immich-postgres.container) | `ghcr.io/immich-app/postgres:<version>@sha256:…` | only by PR |
| [`immich-redis`](../etc/containers/systemd/immich-redis.container) | `docker.io/valkey/valkey:9@sha256:…` | only by PR |

Why:

- **Server and machine learning follow the major tag (`v3`), not `release`.** Major releases have breaking changes and may migrate the database on startup. A failed health check puts the old image back, but not the old database, so the automatic rollback does not protect a major upgrade.
- **Postgres and Valkey are pinned by digest**, exactly as in Immich's `docker/docker-compose.yml` of each release. Immich only changes them together with a release. A Postgres major version also needs a data migration, not just a new image.
- The two `v3` images must stay on the same version: change them together.

## Upgrade to a new major version

1. Read the [release notes](https://github.com/immich-app/immich/releases) and the [breaking changes](https://github.com/immich-app/immich/discussions?discussions_q=label%3Achangelog%3Abreaking-change+sort%3Adate_created), plus the migration guide if the release has one (for v4: [v4 migration](https://immich.app/blog/v4-migration)).
2. Compare the quadlets with that release's compose file, `https://github.com/immich-app/immich/blob/vX.Y.Z/docker/docker-compose.yml`. Take over:
   - the major tag for `immich-server` and `immich-machine-learning` (`v3` → `v4`),
   - the Postgres and Valkey images including their digests,
   - new or changed environment variables, volumes and health checks.
3. Snapshot the Immich data on the server. It is crash-consistent with Postgres running; the nightly backup ([`wysecloud-backup`](../bootstrap/files/usr/local/bin/wysecloud-backup)) ignores and never prunes this name:

   ```sh
   sudo btrfs subvolume snapshot -r /var/mnt/data/@immich /var/mnt/data/@snapshots/@immich.pre-v4
   ```

4. Merge the PR. Within 5 minutes [`wysecloud-gitops-sync`](../bootstrap/files/usr/local/bin/wysecloud-gitops-sync) restarts the changed quadlets.
5. Check that everything is healthy and on the new version:

   ```sh
   sudo podman ps
   sudo podman exec immich_server grep -m1 '"version"' /usr/src/app/server/package.json
   ```

6. Once it works, delete the snapshot: `sudo btrfs subvolume delete /var/mnt/data/@snapshots/@immich.pre-v4`.

**Going back**: revert the PR, stop the Immich services, then move `@immich` aside and replace it with a writable snapshot of `@immich.pre-v4` (`btrfs subvolume snapshot` without `-r`). Switching back the images alone does not work once the database was migrated.

## Within a major version

Nothing to do, but when Immich changes the Postgres or Valkey digest in a minor release's compose file, update the pin in a PR.
