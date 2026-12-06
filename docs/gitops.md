# GitOps

```mermaid
sequenceDiagram
  participant Dev as Laptop / GitHub web
  participant GH as GitHub Actions
  participant S as Server (timer, every 15 min)
  Dev->>GH: push to main
  GH->>GH: compose policy · shellcheck · yamllint · hadolint · gitleaks · build
  GH-->>GH: on success: move branch `deploy` to this commit
  S->>GH: git fetch deploy (HTTPS, no credentials, no open port)
  S->>S: pre-flight checks · apply · wait for health
  S-->>Dev: Telegram ✅ deployed / ❌ rolled back / ⚠️ needs a human
```

## Why pull, not push

- **No inbound port and no secret on the server.** The repo is public, so
  the server fetches it over HTTPS anonymously.
- **No self-hosted runner.** A runner on the server would execute any
  workflow of the repository with Docker access, i.e. root.

## What `scripts/deploy.sh` does

1. Fetches `origin/deploy`; if nothing changed, exits.
2. **Refuses** and notifies (once per commit) when:
   - the working tree has uncommitted changes (the server is never edited by hand),
   - the history is not linear (force push),
   - a container is already unhealthy (it would mask the result),
   - a managed file was edited on the server (e.g. from Frigate's UI),
   - the new compose file does not validate with the server's `.env`.
3. Computes **which services actually change** by comparing
   `docker compose config --hash '*'` before and after.
4. If one of them is **critical** (`wg-easy`, `nginx-proxy`, `adguard`), it
   stops and asks for a manual run with `--include-critical` — from the
   rescue path, because a bad VPN update would cut the session doing it.
5. Applies: `git reset --hard`, copies managed files
   (`scripts/managed-files.txt`), rebuilds if the Dockerfile changed,
   `pull`, `up -d --remove-orphans`, restarts services whose mounted files
   changed.
6. Waits up to 5 min for every container to be healthy. If not, **rolls
   back** to the previous commit, records the failed commit so it is not
   retried, and notifies.

`deploy.sh` copies itself to `/tmp` before running, because the deployment
overwrites the script that is executing.

## Mandatory variables as a safety net

The compose file uses `${DATA_DIR:?...}`. If `.env` lacks a path, Compose
refuses to start instead of mounting `/npm/data` at the filesystem root, and
the pre-flight check turns that into a notification.

## Day to day

| I want to… | I do |
|---|---|
| Update a non-critical image | Change its digest, push. It arrives on its own |
| Update the VPN / proxy / DNS | Push, get the notice, connect through the rescue path, `scripts/deploy.sh --include-critical` |
| Undo the last change | `git revert HEAD && git push` |
| See what would happen | `scripts/deploy.sh --plan` on the server |
| Pause deployments | `sudo systemctl stop homelab-deploy.timer` |
