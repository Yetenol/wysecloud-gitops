# DynDNS

**Goal**: the A and AAAA records for `yetenol.de` and `*.yetenol.de` at Porkbun follow the public addresses as soon as they change: the FRITZ!Box's IPv4, and wysecloud's own IPv6 address.

**Decision**: the FRITZ!Box's own DynDNS client calls `wysecloud-ddns` on wysecloud over the LAN as soon as its addresses change. The script updates Porkbun through its API. An hourly timer checks the records too, in case a call was missed. The IPv6 interface ID is fixed (`::443`), so the AAAA address follows from the prefix the FRITZ!Box sends.

## Requirements

1. **Right addresses**: A is the FRITZ!Box's public IPv4. AAAA is wysecloud's address, not the FRITZ!Box's: IPv6 has no NAT.
2. **Fast**: updated when the address changes, not on the next poll.
3. **Trustworthy**: the Porkbun keys can change every record of the domain. As few third parties as possible get them (the same rule as in [reverse-proxy.md](reverse-proxy.md)).
4. **Fits the host**: Fedora CoreOS, no extra packages, config in this repo.

## Options compared

### FRITZ!Box call to a script on wysecloud (chosen)
- The FRITZ!Box sends its IPv4 and the LAN prefix the moment they change. wysecloud adds its fixed interface ID and updates Porkbun.
- No image and no package: bash, curl, jq and nmcli ship with CoreOS, and systemd's socket activation provides the HTTP listener.
- The keys stay on wysecloud, next to Traefik's in `dns.env`.

### Script on a timer only
- Same script, but it polls. A change goes unnoticed for up to one polling interval. It is kept here as the fallback check.

### qdm12/ddns-updater
- Supports Porkbun, IPv4 and IPv6 (`ipv6_suffix` for a fixed interface ID). Needs `Network=host`, or Podman's NAT hides the host's IPv6 address.
- Polls, has one maintainer, and its third-party image would hold the Porkbun keys.

### porkbun-ddns (mietzen), ddclient
- porkbun-ddns: Porkbun only, small project, one maintainer.
- ddclient: not in CoreOS (it would need rpm-ostree layering), Porkbun support only in recent versions, and open issues with picking the IPv6 address.

### FRITZ!Box DynDNS straight to Porkbun
- Not possible: Porkbun has no dyndns2 endpoint, only a JSON API. Bridges such as frigabun exist, but add another service and party. The FRITZ!Box sends only its own IPv6 address or the prefix, not wysecloud's.

## How it works

- **FRITZ!Box** (Internet → Freigaben → DynDNS, provider "Benutzerdefiniert"):
  - Update-URL: `http://10.0.0.4:8245/?ip4=<ipaddr>&prefix=<ip6lanprefix>&key=<pass>`
  - Domainname: `yetenol.de`, Benutzername: anything, Kennwort: the `DDNS_KEY` from `dns.env`
  - Use the IP address, not `wysecloud.fritz.box`: the firewall accepts the call over IPv4 only.
- **`wysecloud-ddns.socket`** listens on 8245. Systemd starts `wysecloud-ddns@.service` for each connection, with the connection as stdin and stdout. `wysecloud-ddns serve` reads one request, checks the key, and answers `good`, or `911` if Porkbun failed, so the FRITZ!Box shows the error and tries again later.
- **Firewall**: 8245 is open only for the FRITZ!Box (`10.0.0.1`). The key is a second check: the call is plain HTTP on the LAN.
- **`wysecloud-ddns-check.timer`**: at boot and hourly, `wysecloud-ddns check` gets the IPv4 from Porkbun's ping API and the prefix from the interface, and fixes the records if they differ. This covers calls made while wysecloud was down or Porkbun failed.
- **Records**: A and AAAA for `*` and for the bare `yetenol.de`, which the wildcard does not cover (`DDNS_NAMES="* @"` in the units). They are created if missing and edited only if they differ, with Porkbun's minimum TTL of 600 s. So after a change, resolvers can return the old address for up to 10 minutes. Explicit records such as `photos` take precedence over the wildcard: delete them, or add them to `DDNS_NAMES`.
- **Secrets**: `/var/mnt/data/@traefik/secrets/dns.env` (mode 0600) holds the Porkbun keys for Traefik and this script, and the key the FRITZ!Box sends:
  ```
  DDNS_KEY=<openssl rand -hex 24>
  ```
- **Logs**: `journalctl -u 'wysecloud-ddns*'`.

### Fixed IPv6 interface ID

By default NetworkManager uses `stable-privacy` (RFC 7217) interface IDs. They are derived from the prefix, so a new prefix also brings a new interface ID. That breaks the FRITZ!Box IPv6 port share, which opens one interface ID, and the AAAA record could not be computed from the prefix.

`bootstrap/files/etc/NetworkManager/system-connections/wired.nmconnection` sets `addr-gen-mode=eui64` and `token=::443`: wysecloud's address is always `<prefix>::443`. The script reads the token from NetworkManager and refuses to update AAAA if none is set.

The keyfile is in `bootstrap/`, not `etc/`: a wrong network config pushed by the sync could cut the server off, and NetworkManager needs the file at mode 0600, which the sync does not set.

## Rollout

Bootstrap changes are not synced, so install them by hand on wysecloud:

1. Copy `wysecloud-ddns` to `/usr/local/bin/` (mode 0755) and the four `wysecloud-ddns*` units to `/etc/systemd/system/`. Add `DDNS_KEY` to `dns.env`.
2. Fixed interface ID: copy `wired.nmconnection` to `/etc/NetworkManager/system-connections/` with mode 0600, then `sudo nmcli connection reload && sudo nmcli connection up wired`. SSH over IPv4 stays up. Check `ip -6 addr show dev enp1s0`: the global address ends in `::443`.
3. In the FRITZ!Box IPv6 port share for wysecloud, check that the interface ID is now `::443`.
4. `sudo systemctl daemon-reload && sudo systemctl enable --now wysecloud-ddns.socket wysecloud-ddns-check.timer`
5. Merge, so the sync opens 8245 in the firewall.
6. `sudo systemctl start wysecloud-ddns-check.service` and `journalctl -u wysecloud-ddns-check`: it creates or fixes the records. Check: `dig +short A photos.yetenol.de @1.1.1.1` and the same for `AAAA`.
7. Set up DynDNS on the FRITZ!Box as above. After saving, it calls right away. Its DynDNS status should show success, and `journalctl -u 'wysecloud-ddns@*'` should show the call.
