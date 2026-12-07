# Monitoring

| Tool | Watches | Alerts |
|---|---|---|
| **Uptime Kuma** | HTTP(S) through the proxy for every UI, container state (via the read-only socket proxy), PLC bridges (TCP), push monitors | Telegram |
| **Beszel** (hub + agent) | CPU, RAM, disks (including the recordings HDD), temperatures, per-container usage, with history | Telegram, by threshold |
| **autoheal** | Restarts containers labelled `autoheal=true` that turn `unhealthy` (5 min grace after start). Never the proxy: a restart loop there would lock every UI | — |
| **Diun** | New versions of the images in use, Mondays 08:00. Updates nothing | Telegram |
| **Push watchdogs** | Things no HTTP check can see (below) | Uptime Kuma push → Telegram |
| **healthchecks.io** | The whole house from outside: server, power, internet line | Email / Telegram |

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

## Who watches the watcher?

Everything above runs on the same server. If the server dies, the power goes
out or the internet line drops, Uptime Kuma cannot tell anyone. So the server
also pings an **external** dead man's switch ([healthchecks.io](https://healthchecks.io),
free plan):

- [`heartbeat.sh`](../scripts/heartbeat.sh), every 5 min (`heartbeat.timer`),
  pings `HEALTHCHECKS_PING_URL`. On the healthchecks.io side: period 5 min,
  grace 10 min. No ping for 15 min → alert.
- It sends `/fail` when the monitoring itself is broken (Docker not answering,
  Uptime Kuma stopped or unhealthy), the one thing Uptime Kuma cannot report.
- A second check pings from the rescue box (`/etc/cron.d/heartbeat` on the
  netbook, every 5 min): if only the server's check goes silent, the server is
  down; if both do, it is the power or the internet line.

## PLC heartbeats

Pinging the serial-to-TCP bridges only proves the bridge is alive, and a TCP
probe on the PLC port can kick out Node-RED (those bridges accept a single
client). Instead, **Node-RED pushes to Uptime Kuma after every successful
read** of each PLC, rate-limited to one push a minute
(`http://uptime-kuma:3001/api/push/<token>`, both on the `backend` network).
No push for a few minutes → the PLC, its bridge or Node-RED is down.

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
