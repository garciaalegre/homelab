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
| Signed deployments | The server only deploys commits signed by a key listed in a root-owned file outside the repo. A stolen GitHub account can push, but nothing gets deployed. → [gitops](gitops.md#signed-commits-github-is-not-trusted) |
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
- **Never `iptables-save` (or `netfilter-persistent save`) on a Docker host.**
  It dumps Docker's own chains with the container IPs and bridge names of that
  moment; restored at every boot, they pile up under Docker's fresh rules and
  can DNAT ports to containers that no longer exist. Keep only your own chain
  in `/etc/iptables/rules.v4` and let Docker build the rest:

  ```
  *filter
  :DOCKER-USER - [0:0]
  -A DOCKER-USER -p udp -m udp --dport 53 -j ACCEPT
  -A DOCKER-USER -p tcp -m tcp --dport 53 -j ACCEPT
  -A DOCKER-USER -s 172.16.0.0/12 -j ACCEPT
  -A DOCKER-USER -p udp -m udp --dport 51820 -j ACCEPT
  -A DOCKER-USER -p tcp -m tcp --dport 80 -j ACCEPT
  -A DOCKER-USER -p tcp -m tcp --dport 443 -j ACCEPT
  -A DOCKER-USER -s <vpn-subnet> -p udp -m udp --dport 8555 -j ACCEPT
  -A DOCKER-USER -s <lan-subnet> -p udp -m udp --dport 8555 -j ACCEPT
  -A DOCKER-USER -s <vpn-subnet> -p tcp -m tcp --dport 8555 -j ACCEPT
  -A DOCKER-USER -s <lan-subnet> -p tcp -m tcp --dport 8555 -j ACCEPT
  -A DOCKER-USER -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
  -A DOCKER-USER -j DROP
  COMMIT
  ```
  Docker never flushes `DOCKER-USER`, so these survive container restarts.
  Validate edits with `iptables-restore --test` before installing them.
- **Two firewalls can coexist silently** on a box running Tailscale:
  `iptables -S` shows Tailscale's tables, yours only appear in
  `nft list ruleset`. Never `flush ruleset` in `/etc/nftables.conf`.
