# Replicate it

From a blank Debian box to this stack. Adapt names, IPs and cameras to your
house; everything host-specific lives in `.env`.

## 1. Host

- Debian 13, Docker Engine + Compose plugin from Docker's repository.
- An unprivileged user in the `docker` group (`HOMELAB_USER`).
- A second disk for recordings and the local backup, mounted with
  `nofail,x-systemd.device-timeout=10`.
- `sudo apt install restic rclone sqlite3 jq`.
- BIOS: power on after AC loss; Wake-on-LAN.

## 2. Clone and configure

```bash
sudo git clone https://github.com/<you>/homelab.git /opt/homelab
sudo chown -R <user>: /opt/homelab && cd /opt/homelab
cp .env.example .env && chmod 600 .env && $EDITOR .env
ci/check-compose.sh            # the same checks CI runs (needs jq)
```

Create the data folders (`$DATA_DIR/<service>`), and for Node-RED:
`sudo chown -R 1000:1000 $DATA_DIR/nodered` (the image runs as UID 1000).

## 3. Network

- Router: forward **only** `51820/udp` to the server. Nothing else.
- DuckDNS account + subdomain; token in `.env`.
- Bring the stack up: `docker compose up -d`.
- wg-easy (via SSH tunnel to `127.0.0.1:51821`): create the admin user, set
  host = your DuckDNS name, DNS = AdGuard, allowed IPs = your LAN + VPN.
- Nginx Proxy Manager (tunnel to `:81`): certificates with the **DNS-01
  DuckDNS** challenge (propagation 120 s), one proxy host per service, an
  access list allowing only LAN + VPN (+ the Docker subnet the VPN traffic is
  masqueraded from).
- AdGuard (tunnel to `:3000`): rewrite `*.<subdomain>.duckdns.org` to the
  server's LAN IP; add every Docker network, loopback and Tailscale to
  `allowed_clients`.

## 4. Rescue path

A second always-on box with Tailscale as a **subnet router** for the LAN
(key expiry disabled, IP forwarding on). Test it with the server powered
off. Without this, a bad VPN update means a trip home.

## 5. Monitoring

- Uptime Kuma: Docker host `tcp://docker-socket-proxy:2375`; HTTPS monitors
  for every proxy host; **Push** monitors for the Frigate watchdog and the
  backup (tokens into `.env`); Telegram notifications.
- Beszel: add the agent's key/token to `.env`.

## 6. Backups

```bash
sudo sh -c 'umask 077; openssl rand -base64 32 > /root/.restic-pass'   # copy it OFF the server
sudo rclone config        # remote "gdrive", type drive, scope drive.file, headless auth
sudo scripts/backup.sh init
sudo scripts/backup.sh    # first run; then restore something to prove it works
```

## 7. Host units and GitOps

```bash
sudo scripts/install-units.sh      # deploy, backup, frigate watchdog, camera clock
git switch -c deploy --track origin/deploy
scripts/deploy.sh --plan
```

From then on, change things through Git only. Fork the repo first and point
the clone at your fork, or the server will deploy mine.
