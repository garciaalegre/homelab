# Backups

**Git is not a backup.** This repository holds what I write by hand
(compose, scripts, Frigate config). Application data — databases, WireGuard
keys, certificates, AdGuard settings, flows — lives in `$DATA_DIR` and is
backed up separately.

## How

[`scripts/backup.sh`](../scripts/backup.sh), nightly at ~03:30
(`homelab-backup.timer`), as root, with **restic** (encrypted, incremental,
deduplicated) to every repository in `BACKUP_REPOSITORIES`:

1. **Local second disk** — fast restores.
2. **Google Drive** through an rclone remote, with OAuth scope
   **`drive.file`**: rclone only sees the files it created, so a leaked token
   cannot read the rest of the account. Data is encrypted by restic before it
   leaves the server.

Retention: 7 daily, 4 weekly, 6 monthly. `restic check` every Sunday. The
result goes to an Uptime Kuma push monitor: a missed or failed night is an
alert.

## What

| Included | Excluded |
|---|---|
| `$DATA_DIR` (every container's data) | Node-RED `node_modules` |
| `$DATA_DIR/host-reference/` (host `/etc` copies, see below) | Frigate recordings (on the HDD, not in `$DATA_DIR`) |
| The repo's `.env` | AdGuard's downloaded filter lists and query log |
| | Deployment state |

**SQLite databases** (proxy, Uptime Kuma, Beszel, Frigate, wg-easy) are
dumped with `sqlite3 ".backup"` — consistent while the app keeps running —
and the live files are excluded. **Portainer** (BoltDB) is stopped for a few
seconds while its folder is copied.

## Host configuration

[`collect-host-config.sh`](../scripts/collect-host-config.sh) copies the
relevant `/etc` files of the server and of the rescue netbook (fstab, systemd
units, ser2net, dnsmasq, nftables, udev rules…) into
`$DATA_DIR/host-reference/`. They are **not** committed: they describe the
network and the firewall, and this repository is public. Run it by hand
after changing system configuration; the next backup picks them up.

## The password

`RESTIC_PASSWORD_FILE` (root only) **and** a copy in a password manager
outside the house. Without it, every backup is unreadable.

## Restore test

```bash
sudo restic -r <repo> --password-file /root/.restic-pass snapshots
sudo restic -r <repo> --password-file /root/.restic-pass restore latest \
     --target /tmp/restore --include "$DATA_DIR/nodered"
```
A backup that has never been restored is not a backup.
