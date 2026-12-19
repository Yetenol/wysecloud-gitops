# Reverse proxy

**Goal**: port 443 on wysecloud serves `files.yetenol.de` (OpenCloud) and `photos.yetenol.de` (Immich) with Let's Encrypt certificates, from the LAN and from the internet. Adding a service should not mean touching the proxy itself.

**Decision**: Traefik v3 as its own quadlet. Each service has its own route file in `etc/traefik/dynamic/`, read by Traefik's file provider. Traefik gets no access to the Podman socket. One wildcard certificate comes from Let's Encrypt via DNS-01 at Porkbun. The FRITZ!Box shares 443 with wysecloud over IPv4 and IPv6.

## Requirements

1. **Let's Encrypt DNS-01**: the certificate comes from a TXT record, so issuing it needs no open port, and it can be a wildcard.
2. **Works well with quadlets**: rootful Podman, systemd units, the gitops sync, SELinux enforcing.
3. **Routing config per service**: adding a service means adding a file, not editing a shared config.
4. **Trustworthy**: maintained upstream, an official image, few third-party parts in the TLS and credential path, safe to keep in a public repo, and safe to expose on 443.

## Options compared

### Traefik v3 with route files (chosen)
- **DNS-01**: built in. lego supports Porkbun and about 150 other providers, wildcard certificates and automatic renewal, in the official image.
- **Quadlets**: the file provider watches a directory. The gitops sync writes files into it and Traefik picks up changes without a restart. Backends are reached by container name through aardvark-dns on `proxy.network`.
- **Config per service**: one small YAML file per service, next to the other files in `etc/`.
- **Trust**: Docker Official Image, maintained by Traefik Labs, MIT licensed, CVE process in the open. No socket: a compromised Traefik controls only itself.

### Traefik v3 with labels (Docker provider)
- Routes live as `Label=traefik.*` lines in each quadlet, and Traefik reads them through Podman's Docker-compatible socket.
- **The socket is the problem.** On a rootful host it is root-equivalent. A filtering socket proxy (`CONTAINERS=1`, `EVENTS=1`) blocks starting containers, but it still allows `GET /containers/<id>/json`, and that returns each container's environment, including every value from an `EnvironmentFile=` (Immich's `DB_PASSWORD`, the Porkbun keys). Exposed on 443, that is too much to hand to the proxy. The proxy would also be another third-party image.

### Caddy with caddy-docker-proxy
- **DNS-01**: each DNS provider is a plugin, so a custom image built with xcaddy. `AutoUpdate=registry` no longer covers it.
- Same socket problem as Traefik with labels, and the label plugin comes from a single maintainer.
- Caddy with a Caddyfile in `etc/caddy/` avoids the socket, but still needs the custom build for DNS-01, and all routes are in one file.

### nginx-proxy with acme-companion
- Socket-based like the label options, two containers that share volumes, unofficial Podman support, DNS-01 through acme.sh is awkward to configure.

### SWAG (linuxserver) / Nginx Proxy Manager
- NPM keeps its config in a database edited through a web UI, which does not fit gitops. SWAG uses nginx conf files and certbot plugins. Not recommended here.

### Summary

| | DNS-01 | Quadlet fit | Config per service | Trust |
|---|---|---|---|---|
| **Traefik + route files** | built in, ~150 providers | good (file watch) | yes (one file each) | official image, no socket |
| Traefik + labels | built in, ~150 providers | good (labels via socket) | yes (labels) | official image, socket leaks env |
| Caddy + docker-proxy | plugin, custom build | good (labels via socket) | yes (shorter labels) | 3 parties, self-built image, socket |
| Caddy + Caddyfile | plugin, custom build | good | no (central file) | high, but self-built image |
| nginx-proxy + acme-companion | acme.sh, awkward | fair (2 containers) | yes (env) | community, socket |
| SWAG / NPM | good | fair | no | community / UI state |

## How it fits together

- `etc/containers/systemd/proxy.network`: a shared bridge network. Traefik and every exposed service join it. Postgres, Valkey and ML stay on `immich.network` only.
- `etc/containers/systemd/traefik.container`: publishes 80 and 443. Its static config is `Environment=TRAEFIK_*`. It stays off until `dns.env` exists.
- `etc/traefik/dynamic/`: mounted read-only at `/dynamic`.
  - `immich.yml`, `opencloud.yml`: one router and one service each, pointing at `http://<container name>:<port>`.
  - `plutoscloud.yml`: the bare `yetenol.de` goes to Nextcloud on plutoscloud, another host in the LAN, at `https://plutoscloud.fritz.box`. plutoscloud only speaks https, so Traefik checks its certificate with `serverName: yetenol.de`. plutoscloud renews that certificate itself over HTTP-01, so port 80 on the FRITZ!Box must stay shared with plutoscloud.
  - `middlewares.yml`: `security-headers`, attached to the `websecure` entrypoint, so every route gets it.
- The mount uses lowercase `z` (shared label), so files the sync adds later stay readable to the container.
- `/var/mnt/data/@traefik/secrets/dns.env`: created by hand, mode 0600, never committed:
  ```
  TRAEFIK_CERTIFICATESRESOLVERS_LE_ACME_DNSCHALLENGE_PROVIDER=porkbun
  PORKBUN_API_KEY=pk1_...
  PORKBUN_SECRET_API_KEY=sk1_...
  ```
- `/var/mnt/data/@traefik/acme/acme.json`: the Let's Encrypt account and certificate. It is in the nightly snapshots and the offsite backup, so a reinstall does not request a new certificate.
- **Wildcard certificate** (`yetenol.de` + `*.yetenol.de`) on the `websecure` entrypoint: a new service needs no certificate request, and its subdomain does not appear in the public Certificate Transparency logs.
- **Large uploads**: Traefik v3 cuts off requests after 60 s by default, which breaks Immich video uploads. `readTimeout=0` turns that off, as Immich's reverse-proxy docs recommend.
- **Firewall**: 80 and 443 are open, 2283 and 9200 are closed. Immich has no `PublishPort` any more, and OpenCloud runs on `proxy.network` with `PROXY_TLS=false` instead of `Network=host`.

### Sync behaviour

- A changed route file matches no quadlet (the sync greps the quadlets for the file's full path), so nothing restarts. Traefik's file watcher reloads the route.
- A route file deleted from the repo is deleted from `/etc`, and Traefik drops the route.
- Keep the full path `/etc/traefik/dynamic/<name>.yml` out of quadlet comments, or the sync restarts that service on every route change.

### Security headers

`middlewares.yml` sets HSTS, `X-Content-Type-Options: nosniff`, `X-Frame-Options: SAMEORIGIN` and `Referrer-Policy: strict-origin-when-cross-origin`. `SAMEORIGIN` instead of `DENY`, because OpenCloud frames its own pages. HSTS starts at 300 s; raise it to a year once both services work over https.

## DNS, Porkbun and the FRITZ!Box

- **DNS records**, IPv4 and IPv6, for `*` (or for `files` and `photos`), kept current by a Porkbun DDNS updater (not part of this repo):
  - **A**: the FRITZ!Box's public IPv4 address.
  - **AAAA**: wysecloud's **own** global IPv6 address, not the FRITZ!Box's. There is no NAT on IPv6, and the address changes whenever the provider changes the prefix, so the updater should run on wysecloud or read the address from it.
- **Porkbun API access**: turn it on **only** for this domain. A Porkbun API key works for every domain with API access turned on.
- **FRITZ!Box**: one port share for wysecloud with 443 over IPv4 and IPv6. Not 80: it stays a LAN-only redirect to https. The IPv6 share opens the FRITZ!Box firewall for wysecloud's interface ID; check that the ID it shows matches the address in the AAAA record.
- **LAN clients** resolve the public addresses too. Over IPv6 they reach wysecloud directly, without the FRITZ!Box firewall in between. Over IPv4 they loop back through the FRITZ!Box, and only once 443 is shared. OpenCloud calls its own `OC_URL` for OpenID Connect the same way, from inside its container; check its sign-in once 443 is shared.
- **IPv6 inside Podman**: `proxy.network` has `IPv6=true`, otherwise netavark forwards the published ports over IPv4 only. The firewall is an `inet` table and covers both.

## Add a service

1. In its quadlet: `Network=proxy.network`, no `PublishPort=`.
2. Add `etc/traefik/dynamic/<name>.yml`, copied from `immich.yml`: host name, container name, port.

No firewall change and no new certificate.

## Rollout

The merge moves Immich and OpenCloud behind Traefik. From then on they are only reachable by name, and that needs DNS and the 443 port share. So prepare everything first and do the merge and the port share together.

1. On wysecloud: install the new `wysecloud-init` by hand (bootstrap changes are not synced) or create `@traefik/{secrets,acme}` by hand. Write `dns.env` with mode 0600.
2. Set up the Porkbun DDNS records and check that `photos.yetenol.de` resolves to the public IPv4 and to wysecloud's IPv6 address.
3. Merge. The sync starts traefik and restarts immich-server and opencloud.
4. Check, before opening the port:
   - `ls -Z /etc/traefik/dynamic` shows `container_file_t`.
   - The certificate was issued: `/var/mnt/data/@traefik/acme/acme.json`, `journalctl -u traefik`.
   - `curl --resolve photos.yetenol.de:443:<wysecloud LAN IP> https://photos.yetenol.de` answers with a valid certificate.
   - `podman network inspect proxy` lists an IPv6 subnet.
5. Share 443 for wysecloud on the FRITZ!Box, IPv4 and IPv6.
6. Check:
   - https works from the LAN and over mobile data, with `curl -4` and `curl -6` (mobile data is often IPv6 only, or IPv4 behind CGNAT).
   - A large Immich video upload succeeds.
   - The OpenCloud desktop and mobile clients sign in again (the URL changed from `https://wysecloud:9200`).
   - The Immich apps use `https://photos.yetenol.de`.
7. Clean up: remove the self-signed certificate for OpenCloud from `wysecloud-init` (`@opencloud/tls`).
