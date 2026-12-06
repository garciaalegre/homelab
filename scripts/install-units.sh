#!/usr/bin/env bash
# install-units.sh — Render the systemd units in systemd/ with the values of
# .env (REPO_DIR, HOMELAB_USER), install them in /etc/systemd/system and
# enable their timers.
#
#   sudo scripts/install-units.sh                      # all units
#   sudo scripts/install-units.sh camera-time backup   # only those (name prefix)
#
# Re-run it whenever a unit file changes in the repo (units are NOT updated
# by deploy.sh: a broken unit could stop the deployment itself).

set -euo pipefail
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/lib.sh
source "$REPO_DIR/scripts/lib.sh"
[[ $EUID -eq 0 ]] || { echo "Run with sudo" >&2; exit 2; }

user=$(env_get HOMELAB_USER)
[[ -n "$user" ]] || { echo "HOMELAB_USER missing in .env" >&2; exit 2; }
[[ "$(env_get REPO_DIR)" == "$REPO_DIR" ]] || echo "warning: REPO_DIR in .env differs from $REPO_DIR; using $REPO_DIR" >&2

filters=("$@")
installed=()
for unit in "$REPO_DIR"/systemd/*.service "$REPO_DIR"/systemd/*.timer; do
  name=$(basename "$unit")
  if (( ${#filters[@]} )); then
    match=0; for f in "${filters[@]}"; do [[ "$name" == *"$f"* ]] && match=1; done
    (( match )) || continue
  fi
  sed -e "s#@REPO_DIR@#$REPO_DIR#g" -e "s#@HOMELAB_USER@#$user#g" "$unit" > "/etc/systemd/system/$name"
  installed+=("$name")
done
systemctl daemon-reload
for name in "${installed[@]}"; do
  if [[ "$name" == *.timer ]]; then systemctl enable --now "$name"; fi
done
printf 'installed: %s\n' "${installed[@]}"
systemctl list-timers --no-pager | grep -E "$(printf '%s|' "${installed[@]}" | sed 's/|$//')" || true
