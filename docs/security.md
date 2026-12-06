# Security

## Rules that are never broken

1. **Only WireGuard (`51820/udp`) is forwarded from the internet.** Web UIs,
   SSH, panels and PLCs are reached from inside the tunnel.
2. **Admin panels bind to `127.0.0.1`** (proxy admin, wg-easy, AdGuard,
   Portainer) and are opened through an SSH tunnel:
   `ssh -L 8181:localhost:81 -L 9000:localhost:9000 <user>@<server>`.
3. **Nothing holding the Docker socket is ever published** through the proxy.
   Controlling Portainer means being root on the host.
4. **No single failure may lock me out**: if WireGuard or the whole server
   dies, a second box reachable through Tailscale gives SSH access to the LAN.
5. **No secrets in Git.** `.env` (mode 600) holds them; `.env.example`
   documents them. CI runs gitleaks on every push.
6. **Firewall changes over the network always carry a revert timer** and are
   verified from a *new* SSH session (the open one survives via conntrack).

## Layers, outside in

| Layer | What it does |
|---|---|
| Router | Forwards `51820/udp` only. Verified from mobile data: `nmap` finds no open TCP port; WireGuard does not answer unauthenticated packets |
| WireGuard / Tailscale | Two independent ways in. Tailscale needs no open port and no DuckDNS |
| Proxy access list | `LAN + VPN` only, no authentication bypass |
| TLS | Let's Encrypt through **DNS-01** on DuckDNS: certificates renew with port 80 closed |
| Split-horizon DNS | AdGuard rewrites `*.<domain>` to the server's LAN IP, so the names work inside without any public port |
| Docker `DOCKER-USER` chain | Docker bypasses the host firewall for published ports; the few that must be published (WebRTC) are filtered there |
| Compose policy | CI rejects any port on `0.0.0.0` that is not allow-listed (`ci/allowed-ports.txt`) |
| Docker socket | Autoheal and Diun go through `docker-socket-proxy` with `POST=0` (read-only + container restarts). Verified: `POST /containers/create` → **403** |
| Cameras | Treated as hostile hardware: no internet access (bogus default gateway set over ONVIF), P2P cloud disabled |

## Lessons that shaped this

- **Docker ignores `ufw`.** A `ports:` entry is reachable from wherever the
  router lets traffic in, whatever `ufw status` says. Bind to `127.0.0.1` in
  the compose file or filter in `DOCKER-USER`.
- **`docker.sock:ro` protects nothing.** Read-only applies to the socket
  file, not to the API behind it: a container with it can start a
  privileged container. Use a filtering proxy.
- **A socket proxy with `POST=1` is barely a proxy.** `ALLOW_RESTARTS` works
  with `POST=0`; enabling POST also allows `/containers/create`.
- **With MASQUERADE, the proxy sees the VPN container's IP**, not the
  client's: access lists cannot tell VPN users apart.
- **The VPN can only be tested from outside.** From inside, it fails because
  of NAT loopback; a 0.5 ms ping never came over mobile data.
- **Two firewalls can coexist silently** on a box running Tailscale:
  `iptables -S` shows Tailscale's tables, yours only appear in
  `nft list ruleset`. Never `flush ruleset` in `/etc/nftables.conf`.
