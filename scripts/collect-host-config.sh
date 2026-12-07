#!/usr/bin/env bash
# collect-host-config.sh — Gathers host configuration that is spread around
# the system, so it ends up in the nightly backup (see docs/backups.md).
#
#   scripts/collect-host-config.sh             # this server + the rescue box
#   scripts/collect-host-config.sh --no-rescue # this server only
#
# - Copies /etc files of this server (needs sudo) and of the rescue box
#   (over SSH) to $DATA_DIR/host-reference/. That folder is OUTSIDE the repo:
#   these files describe the network, disks and firewall, and the repo is
#   public. It is inside $DATA_DIR, so backup.sh picks it up.
# - Copies Frigate's config.yml into config/frigate/ (in the repo).
# - Checks that .env.example documents every variable used in .env.
#
# Run it by hand after changing system configuration. It never modifies
# anything outside the repo and $DATA_DIR/host-reference/, and pushes nothing.

set -euo pipefail
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/lib.sh
source "$REPO_DIR/scripts/lib.sh"

DATA_DIR=$(env_get DATA_DIR)
[[ -n "$DATA_DIR" ]] || { echo "DATA_DIR missing in .env" >&2; exit 2; }
REF="${REF:-$DATA_DIR/host-reference}"
RESCUE_HOST=$(env_get RESCUE_HOST)          # e.g. user@192.168.1.7 (optional)
WITH_RESCUE=1
[[ "${1:-}" == "--no-rescue" || -z "$RESCUE_HOST" ]] && WITH_RESCUE=0

cd "$REPO_DIR"
warnings=()
warn() { warnings+=("$*"); printf '  ⚠️  %s\n' "$*"; }
ok()   { printf '  ✅ %s\n' "$*"; }

echo "== 1. Frigate config → config/frigate/config.yml"
mkdir -p config/frigate
if [[ -f "$DATA_DIR/frigate/config/config.yml" ]]; then
  cp -p "$DATA_DIR/frigate/config/config.yml" config/frigate/config.yml
  ok "copied"
  if grep -nE 'rtsp://[^/{ ]+:[^@{ ]+@' config/frigate/config.yml >/dev/null; then
    warn "config.yml contains plain-text RTSP passwords. Use {FRIGATE_*} variables before committing."
  fi
else
  warn "$DATA_DIR/frigate/config/config.yml not found"
fi

echo "== 2. .env.example documents every variable of .env"
if [[ -f .env ]]; then
  missing=""
  for v in $(grep -oE '^[A-Za-z_][A-Za-z0-9_]*=' .env | tr -d '=' | sort -u); do
    grep -qE "^$v=" .env.example || missing+="$v "
  done
  if [[ -n "$missing" ]]; then warn "missing in .env.example: $missing"; else ok "complete"; fi
  dups=$(grep -oE '^[A-Za-z_][A-Za-z0-9_]*=' .env | sort | uniq -d | tr -d '=' | tr '\n' ' ')
  [[ -n "$dups" ]] && warn ".env defines some variables twice ($dups): Compose uses the last one."
  perms=$(stat -c '%a' .env)
  [[ "$perms" == "600" ]] || warn ".env has mode $perms (should be 600): chmod 600 .env"
else
  warn "no .env in $REPO_DIR"
fi

echo "== 3. This server's /etc → $REF/server/ (sudo)"
SERVER_ETC=(
  etc/fstab etc/default/grub etc/docker/daemon.json
  etc/apt/apt.conf.d/50unattended-upgrades etc/apt/apt.conf.d/20auto-upgrades
  etc/systemd/journald.conf.d etc/systemd/system.conf.d
  etc/iptables/rules.v4 etc/iptables/rules.v6 etc/nftables.conf
  etc/ssh/sshd_config.d etc/modules-load.d etc/watchdog.conf
)
mkdir -p "$REF/server"
mapfile -t UNITS < <(find /etc/systemd/system -maxdepth 1 -type f \( -name '*.service' -o -name '*.timer' \) -printf 'etc/systemd/system/%f\n' 2>/dev/null || true)
mapfile -t DROPINS < <(find /etc/systemd/system -mindepth 1 -maxdepth 1 -type d -name '*.d' -printf 'etc/systemd/system/%f\n' 2>/dev/null || true)
sudo tar --ignore-failed-read -C / -cf - "${SERVER_ETC[@]}" "${UNITS[@]}" "${DROPINS[@]}" 2>/dev/null \
  | tar -C "$REF/server" -xf -
ok "$(find "$REF/server" -type f | wc -l) files"

if (( WITH_RESCUE )); then
  echo "== 4. Rescue box /etc → $REF/rescue/ (SSH to $RESCUE_HOST)"
  RESCUE_ETC=(
    etc/ser2net.yaml etc/systemd/system/ser2net.service.d etc/systemd/system/wol-enp4s0.service
    etc/systemd/logind.conf.d etc/UPower/UPower.conf etc/dnsmasq.d
    etc/udev/rules.d/99-plc.rules etc/nftables.conf etc/fstab etc/default/grub etc/sysctl.d
    etc/cron.d/heartbeat
  )
  mkdir -p "$REF/rescue"
  if ssh -o BatchMode=yes -o ConnectTimeout=5 "$RESCUE_HOST" \
       "tar --ignore-failed-read -C / -cf - ${RESCUE_ETC[*]} 2>/dev/null" | tar -C "$REF/rescue" -xf -; then
    ok "$(find "$REF/rescue" -type f | wc -l) files"
  else
    warn "could not SSH into $RESCUE_HOST (first time? run 'ssh $RESCUE_HOST true' once to accept its key)"
  fi
fi

echo "== 5. Checks"
[[ -d host || -d host-reference || -d referencia-host ]] && warn "a host config folder exists INSIDE the repo: move it out, the repo is public."
if grep -rlE -- '-----BEGIN ([A-Z]+ )?PRIVATE KEY-----' --exclude-dir=.git . 2>/dev/null; then
  warn "private keys found in the files above: do NOT commit."
fi

echo
if (( ${#warnings[@]} )); then
  echo "== ${#warnings[@]} warning(s):"; printf '  - %s\n' "${warnings[@]}"
else
  echo "== No warnings."
fi
