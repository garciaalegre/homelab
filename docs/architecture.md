# Architecture

## Hardware

| Box | Role |
|---|---|
| **Dell OptiPlex 5060** (i5-8500, 8th-gen Intel iGPU) | Runs everything in Docker on Debian 13, no hypervisor. SSD for system and data, 2 TB HDD for recordings and the local backup |
| **Old netbook** (Debian 12, i386) | Serial-to-TCP bridge for one PLC (`ser2net`), secondary DNS (`dnsmasq`), and the **rescue path**: Tailscale subnet router for the whole LAN |
| USR serial-to-Ethernet converter | Bridge for the second PLC |
| Omron **CP1E** | Heating: wood stove, boiler, valves per floor |
| Omron **CP1L** | Garden: irrigation schedules, lights |
| 2 × TP-Link Tapo, 2 × Anyka no-name cameras | Frigate inputs |

The PLC ladder programs were left untouched: only the HMI (a WinCC flexible
panel on Windows XP) was replaced by Node-RED. **Safety logic stays in the
PLCs**; the server is a convenience, not a dependency.

## Resilience of the server itself

- BIOS set from Linux (`/sys/class/firmware-attributes`): power on after AC
  loss, Wake-on-LAN, daily auto power-on as a last resort.
- Data disk mounted with `nofail,x-systemd.device-timeout=10`: a dead disk
  must not drop systemd into an emergency shell that asks for a keyboard.
- Hardware watchdog (`iTCO_wdt`), capped journal, Docker log rotation,
  `unattended-upgrades` with kernel/firmware/grub held back (those are
  upgraded by hand, on site).
- Tested by pulling the power cable: back online with every container
  healthy in ~28 s.

## Networks

| Network | Range | Purpose |
|---|---|---|
| LAN | `192.168.x.0/24` | Home network |
| WireGuard | `10.8.0.0/24` | VPN clients (wg-easy) |
| Tailscale | `100.64.0.0/10` | Rescue path through the netbook |
| Docker `proxy` | bridge | Nginx Proxy Manager's front side |
| Docker `backend` | bridge | Everything else; services reach each other by name |

No service except the proxy publishes HTTP ports: Node-RED and Frigate's UI
have no `ports:` at all and are reached as `node-red:1880` / `frigate:5000`
from the proxy.

## Services

| Service | Purpose | Doc |
|---|---|---|
| wg-easy | WireGuard VPN, the only internet-facing service | [security](security.md) |
| Nginx Proxy Manager | Reverse proxy, Let's Encrypt via DNS-01 on DuckDNS | [security](security.md) |
| DuckDNS | Keeps the dynamic IP updated; DNS-01 challenges | [security](security.md) |
| AdGuard Home | DNS, ad blocking, split-horizon rewrites | [dns](dns.md) |
| Node-RED | HMI for both PLCs (Dashboard 2.0) | [plc-node-red](plc-node-red.md) |
| Frigate | NVR with OpenVINO object detection on the iGPU | [cameras](cameras.md) |
| Uptime Kuma, Beszel | Availability and resource monitoring | [monitoring](monitoring.md) |
| autoheal, Diun, docker-socket-proxy | Self-healing, update notices, restricted Docker API | [monitoring](monitoring.md) |
| Portainer | Docker UI, SSH tunnel only | [security](security.md) |

## Why not…

- **Kubernetes?** It schedules containers across many machines. On one box
  it only adds moving parts and makes recovery after a power cut slower.
- **Several Compose stacks?** Segmentation is already given by the `proxy`
  and `backend` networks; splitting would break name resolution between
  services for no real gain.
- **Self-hosted Gitea?** It would go down together with the server it
  deploys. GitHub is the source of truth precisely because it is elsewhere.
