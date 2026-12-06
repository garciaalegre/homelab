# Updating

## Principles

- **Every image is pinned by digest** (`image:tag@sha256:…`). `docker compose
  pull` changes nothing; an update is a deliberate commit that changes the
  digest. Nothing changes on its own while I am away.
- Diun announces new versions on Mondays. Updates are batched, one service
  at a time.
- Rollback is `git revert`.

## Risk classes

| Risk | Services | When |
|---|---|---|
| 🔴 Can cut remote access | wg-easy, nginx-proxy, adguard | Preferably on site; remotely only through the rescue path. `deploy.sh` never applies them unattended |
| 🟠 Affects the house | node-red, frigate | Remotely, checking the dashboard / cameras afterwards |
| 🟢 Low | everything else | Any time |

Major versions with migrations (read the release notes, back up the data
folder first): wg-easy 14 → 15 (rewrite: settings moved from env vars to its
own database), Frigate minor versions (config schema), Uptime Kuma 1 → 2
(database migration on first start).

## One service

```bash
# 1. New digest without pulling
docker buildx imagetools inspect ghcr.io/blakeblackshear/frigate:0.18.4 \
  --format '{{json .Manifest.Digest}}'
# 2. Edit docker-compose.yml: image: ...:0.18.4@sha256:<digest>
# 3. Commit ("frigate 0.18.3 → 0.18.4") and push. deploy.sh does the rest.
```

Node-RED is built locally: the version lives in the `Dockerfile` (`FROM`
and the Dashboard package). Diun cannot watch it.

## Host OS

`unattended-upgrades` installs security updates but holds back the kernel,
firmware and bootloader: those are upgraded by hand, **on site**, because a
box that does not come back from a reboot cannot be fixed remotely. Never
upgrade the rescue box and the VPN on the same day.
