# Homelab

A self-hosted home automation and security stack running on a single
second-hand **Dell OptiPlex 5060** (Debian 13, Docker Compose), managed
remotely and deployed with **pull-based GitOps**.

It replaces a Windows XP + WinCC panel that controlled the heating and the
garden of a house, and adds VPN access, cameras with object detection,
monitoring, ad-blocking DNS and automated backups — with a security model
where **the only port open to the internet is WireGuard**.

```mermaid
flowchart LR
  internet((Internet)) -- "51820/udp only" --> router[Router]
  router --> wg

  subgraph server["OptiPlex · Debian · Docker"]
    wg[wg-easy<br/>VPN] --> npm[Nginx Proxy Manager<br/>TLS via DNS-01]
    npm --> nodered[Node-RED<br/>PLC dashboard]
    npm --> frigate[Frigate<br/>NVR + OpenVINO]
    npm --> kuma[Uptime Kuma]
    npm --> beszel[Beszel]
    adguard[AdGuard Home<br/>DNS]
    proxy[docker-socket-proxy<br/>read-only] --- autoheal & diun
  end

  nodered -- "Host Link / TCP" --> bridge[ser2net box] -- RS-232 --> cp1e[Omron CP1E<br/>heating]
  nodered -- "Host Link / TCP" --> usr[Serial-Ethernet] --> cp1l[Omron CP1L<br/>garden]
  frigate -- RTSP --> cams[4 cameras<br/>Tapo + Anyka ONVIF]
  rescue[Rescue box<br/>Tailscale subnet router] -. "second way in" .- server
```

## Highlights

| | |
|---|---|
| **Zero exposed services** | Only `51820/udp` is forwarded. Web UIs are reachable through the VPN; admin panels bind to `127.0.0.1` and need an SSH tunnel. A second box with Tailscale is an independent rescue path. → [security](docs/security.md) |
| **GitOps without opening ports** | Push to `main` → CI validates → promotes a `deploy` branch → the server pulls it every 15 min, applies only what changed, waits for health checks and **rolls back automatically**. Only commits **signed with a key that never leaves the laptop** are deployed, so a stolen GitHub account is not enough. Changes to the VPN, proxy or DNS are never applied unattended. → [gitops](docs/gitops.md) |
| **Policy as CI** | Every image pinned by digest, no port on `0.0.0.0` unless allow-listed, no Docker socket unless allow-listed, no secrets in the compose file. → [`ci/check-compose.sh`](ci/check-compose.sh) |
| **Industrial PLCs from a browser** | Two Omron PLCs (CP1E, CP1L) speak Host Link C-mode over TCP, with frames built and checksummed by hand in Node-RED. → [plc-node-red](docs/plc-node-red.md) |
| **Cheap cameras tamed** | No-name Anyka cameras with a broken web UI, no NTP and no RTC are managed over raw ONVIF SOAP: clock, bitrate, gateway (no internet for them). → [cameras](docs/cameras.md) |
| **Monitoring that watches itself** | Uptime Kuma + Beszel with Telegram alerts, autoheal for unhealthy containers, Diun for new images, and push-style watchdogs for things no HTTP check can see (is Frigate actually writing to disk?). → [monitoring](docs/monitoring.md) |
| **Backups 3-2-1-ish** | Nightly restic: local second disk + Google Drive (encrypted, scoped OAuth), consistent SQLite dumps, push alert if a night is missed. → [backups](docs/backups.md) |

## Repository layout

```
docker-compose.yml        the whole stack (one Compose project)
.env.example              every host-specific value and secret, documented
Dockerfile                Node-RED image (Dashboard 2.0)
config/frigate/           Frigate configuration (deployed to $DATA_DIR by deploy.sh)
scripts/
  deploy.sh               pull-based deployment with health checks and rollback
  backup.sh               nightly restic backup (local + Google Drive)
  frigate-watchdog.sh     "is Frigate recording?" → Uptime Kuma push monitor
  heartbeat.sh            external dead man's switch (healthchecks.io)
  onvif-cameras.py        manage ONVIF cameras: clock, video, network, reboot
  collect-host-config.sh  copy host /etc files into the backup (not into Git)
  install-units.sh        render and install the systemd units
  lib.sh                  shared helpers
  managed-files.txt       repo files that deploy.sh copies into $DATA_DIR
systemd/                  units for deploy, backup, watchdogs, heartbeat and camera clock
ci/                       compose policy checks and their allow-lists
docs/                     how and why everything works
```

## Documentation

1. [Architecture](docs/architecture.md) — hardware, networks, services
2. [Security](docs/security.md) — exposure, layers, rescue path
3. [GitOps](docs/gitops.md) — CI, deploy branch, rollback
4. [Monitoring](docs/monitoring.md) — Uptime Kuma, Beszel, autoheal, Diun, watchdogs
5. [DNS](docs/dns.md) — AdGuard Home, rewrites, fallback resolver
6. [Cameras](docs/cameras.md) — Frigate, go2rtc, ONVIF on cheap cameras
7. [PLCs and Node-RED](docs/plc-node-red.md) — Omron Host Link over TCP
8. [Backups](docs/backups.md) — restic, Google Drive, restore test
9. [Updating](docs/updating.md) — digest pinning and safe upgrades
10. **[Replicate it](docs/replicate.md)** — from a blank Debian box to this stack

## Status

Running in production since July 2026. Node-RED flows live in a separate
private repository (they contain internal names and addresses).

## License

[MIT](LICENSE)
