# Monitoring

| Tool | Watches | Alerts |
|---|---|---|
| **Uptime Kuma** | HTTP(S) through the proxy for every UI, container state (via the read-only socket proxy), PLC bridges (TCP), push monitors | Telegram |
| **Beszel** (hub + agent) | CPU, RAM, disks (including the recordings HDD), temperatures, per-container usage, with history | Telegram, by threshold |
| **autoheal** | Restarts containers labelled `autoheal=true` that turn `unhealthy` (5 min grace after start). Never the proxy: a restart loop there would lock every UI | — |
| **Diun** | New versions of the images in use, Mondays 08:00. Updates nothing | Telegram |
| **Push watchdogs** | Things no HTTP check can see (below) | Uptime Kuma push → Telegram |

## Push watchdogs

A *Push* monitor inverts the direction: the server calls Uptime Kuma, and
silence is the alarm. That also covers the case where the server itself dies.
The scripts call Uptime Kuma **from inside its own container**
(`docker exec uptime-kuma curl http://uptime-kuma:3001/api/push/…`): no DNS,
no proxy, no TLS, so they keep working when the internet does not.

- [`frigate-watchdog.sh`](../scripts/frigate-watchdog.sh), every 10 min:
  recordings disk mounted **and writable**, Frigate healthy, every camera
  delivering frames, at least one recording in 48 h. It reports *why* it
  fails. It exists because the recordings disk once got unmounted and
  Frigate stopped recording for days without anyone noticing.
- [`backup.sh`](../scripts/backup.sh) reports every night; a missed night
  is an alert.

## Health checks

Images without a shell (distroless: Beszel) cannot have a health check;
Uptime Kuma watches them instead. Lessons:

- Health checks reveal silent failures: AdGuard's one exposed an access list
  that was dropping DNS queries without any error.
- **A bad health check + autoheal = restart loop.** Check that a service is
  stably `healthy` before labelling it.
- To watch for crashed containers, iterate over *all* services
  (`docker compose ps --all`): a fully stopped container disappears from the
  default list, which is exactly the case you want to catch.
