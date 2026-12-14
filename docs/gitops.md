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
  S->>S: verify commit signatures · pre-flight checks · apply · wait for health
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
   - **a new commit is not signed by a trusted key** (see below),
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

## Signed commits: GitHub is not trusted

Pull-based GitOps moves the risk to the Git host: whoever can push to `main`
(a stolen session, token or laptop SSH key) would run code as root on the
server within 15 minutes, because CI promotes anything that passes the
checks. So the server does not trust GitHub, only a signature:

- Every commit is **signed with an SSH key that never leaves the laptop**
  (passphrase-protected, not stored in the keychain). GitHub only gets the
  public half, to show "Verified".
- The list of trusted keys lives **on the server**, root-owned, outside the
  repository: `/etc/homelab/allowed_signers`. If it were in the repo, an
  attacker would simply add a key to it.
- `deploy.sh` checks **every** commit between the deployed one and the new
  one (`%G?` must be `G`), not only the tip: signing on top of a foreign
  commit that was pulled by mistake does not launder it.
- If anything is unsigned or signed by an unknown key, nothing is applied
  and a Telegram notice explains how to approve it — which requires an SSH
  session on the server (key + VPN or Tailscale), a different factor from
  the GitHub account:

  ```bash
  scripts/deploy.sh --plan               # what would change
  scripts/deploy.sh --approve <commit>   # deploy exactly that commit
  ```
- It fails closed: a missing or unreadable `allowed_signers` blocks every
  deployment instead of skipping the check.

Consequence: edits made on github.com are signed by GitHub, not by me, so
they always need `--approve`. CI keeps the same commit when it promotes
`deploy` (fast-forward), so the signature survives promotion.

Setup:

```bash
# Laptop: a signing key separate from the SSH login key
ssh-keygen -t ed25519 -f ~/.ssh/git_signing -C "git-signing"
git -C <repo> config gpg.format ssh
git -C <repo> config user.signingkey ~/.ssh/git_signing   # asks for the passphrase on every commit
#   (or point it to the .pub and load the key for a while: ssh-add -t 1h ~/.ssh/git_signing)
git -C <repo> config commit.gpgsign true
# GitHub: Settings → SSH and GPG keys → New SSH key → type "Signing key"

# Server: trusted keys, one line per key: <email> namespaces="git" <public key>
sudo install -d -m 755 /etc/homelab
echo "me@example.com namespaces=\"git\" $(cat git_signing.pub)" | sudo tee /etc/homelab/allowed_signers
sudo chmod 644 /etc/homelab/allowed_signers
```

## Mandatory variables as a safety net

The compose file uses `${DATA_DIR:?...}`. If `.env` lacks a path, Compose
refuses to start instead of mounting `/npm/data` at the filesystem root, and
the pre-flight check turns that into a notification.

## Day to day

| I want to… | I do |
|---|---|
| Update a non-critical image | Change its digest, push. It arrives on its own |
| Update the VPN / proxy / DNS | Push, get the notice, connect through the rescue path, `scripts/deploy.sh --include-critical` |
| Undo the last change | `git revert HEAD && git push` (signed, like every commit) |
| Deploy a commit made on github.com | `scripts/deploy.sh --plan`, then `scripts/deploy.sh --approve <commit>` on the server |
| See what would happen | `scripts/deploy.sh --plan` on the server |
| Pause deployments | `sudo systemctl stop homelab-deploy.timer` |
