#!/usr/bin/env bash
# backup.sh — Nightly encrypted backup with restic (see docs/backups.md).
#
#   scripts/backup.sh init      # create the restic repositories (once)
#   scripts/backup.sh           # back up to every repository (the timer)
#   scripts/backup.sh snapshots # list snapshots in every repository
#   scripts/backup.sh check     # verify the repositories
#
# Runs as root (container data is owned by several users). Configuration
# comes from .env: BACKUP_REPOSITORIES (space-separated: local path and/or
# rclone:<remote>:<path>), RESTIC_PASSWORD_FILE, BACKUP_PUSH_TOKEN.
#
# What is backed up:
#   - $DATA_DIR (all container data, plus host-reference/),
#   - the repo's .env (the only file of the repo that is not on GitHub).
# SQLite databases are dumped with `sqlite3 .backup` (consistent while the
# app is running) and the live files are excluded. Portainer (BoltDB) is
# stopped for a few seconds while its folder is copied.
# Excluded: Node-RED node_modules, Frigate recordings (they are on
# $STORAGE_DIR, not in $DATA_DIR), AdGuard's downloaded filter lists and
# query log (re-downloadable / disposable), deploy state.

set -euo pipefail
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/lib.sh
source "$REPO_DIR/scripts/lib.sh"

DATA_DIR=$(env_get DATA_DIR)
read -r -a REPOS <<<"$(env_get BACKUP_REPOSITORIES)"
RESTIC_PASSWORD_FILE=$(env_get RESTIC_PASSWORD_FILE /root/.restic-pass)
export RESTIC_PASSWORD_FILE
TOKEN=$(env_get BACKUP_PUSH_TOKEN)
KEEP=(--keep-daily 7 --keep-weekly 4 --keep-monthly 6)
STAGING="$DATA_DIR/.backup-staging"
CMD="${1:-backup}"

[[ $EUID -eq 0 ]] || { echo "Run as root" >&2; exit 2; }
[[ -n "$DATA_DIR" && -d "$DATA_DIR" ]] || { echo "DATA_DIR missing or not a directory" >&2; exit 2; }
(( ${#REPOS[@]} )) || { echo "BACKUP_REPOSITORIES missing in .env" >&2; exit 2; }
[[ -r "$RESTIC_PASSWORD_FILE" ]] || { echo "Cannot read $RESTIC_PASSWORD_FILE" >&2; exit 2; }
command -v restic >/dev/null || { echo "restic not installed" >&2; exit 2; }

case "$CMD" in
  init)
    for r in "${REPOS[@]}"; do
      if restic -r "$r" cat config >/dev/null 2>&1; then echo "$r: already initialised"
      else [[ "$r" == rclone:* ]] || mkdir -p "$r"; restic -r "$r" init; fi
    done
    exit 0 ;;
  snapshots|check)
    for r in "${REPOS[@]}"; do echo "== $r"; restic -r "$r" "$CMD"; done
    exit 0 ;;
  backup) ;;
  *) echo "Unknown command: $CMD" >&2; exit 2 ;;
esac

command -v sqlite3 >/dev/null || { kuma_push "$TOKEN" down "sqlite3 not installed"; echo "sqlite3 not installed" >&2; exit 2; }

portainer_stopped=0
cleanup() {
  if (( portainer_stopped )); then docker start portainer >/dev/null 2>&1 || true; fi
  rm -rf "$STAGING"
}
trap cleanup EXIT

# --- 1. Consistent copies into the staging area -----------------------------
rm -rf "$STAGING"; mkdir -p "$STAGING/sqlite"
EXCLUDES="$STAGING/excludes.txt"
cat > "$EXCLUDES" <<EOF
$DATA_DIR/nodered/node_modules
$DATA_DIR/.deploy
$DATA_DIR/frigate/config/model_cache
$DATA_DIR/adguard/work/data/filters
$DATA_DIR/adguard/work/data/querylog.json*
EOF

while IFS= read -r -d '' db; do
  # Only real SQLite files (some apps use .db for other formats)
  [[ "$(head -c 15 "$db" 2>/dev/null | tr -d '\0')" == "SQLite format 3" ]] || continue
  rel=${db#"$DATA_DIR"/}
  mkdir -p "$STAGING/sqlite/$(dirname "$rel")"
  if sqlite3 "$db" ".backup '$STAGING/sqlite/$rel'"; then
    printf '%s\n%s-wal\n%s-shm\n%s-journal\n' "$db" "$db" "$db" "$db" >> "$EXCLUDES"
  else
    echo "warning: could not dump $rel, backing up the live file" >&2
  fi
done < <(find "$DATA_DIR" \( -path "$DATA_DIR/nodered/node_modules" -o -path "$STAGING" \) -prune \
              -o -type f \( -name '*.db' -o -name '*.sqlite' -o -name '*.sqlite3' \) -print0)

if [[ -d "$DATA_DIR/portainer" ]] && docker inspect portainer >/dev/null 2>&1; then
  docker stop -t 10 portainer >/dev/null && portainer_stopped=1
  cp -a "$DATA_DIR/portainer" "$STAGING/portainer"
  docker start portainer >/dev/null && portainer_stopped=0
  echo "$DATA_DIR/portainer" >> "$EXCLUDES"
fi

cp -p "$REPO_DIR/.env" "$STAGING/repo.env"

# --- 2. Back up to every repository ---------------------------------------------
errors=(); summary=()
for r in "${REPOS[@]}"; do
  echo "== $r"
  if out=$(restic -r "$r" backup --tag nightly --exclude-file "$EXCLUDES" --exclude-caches \
             "$DATA_DIR" 2>&1) \
     && restic -r "$r" forget --tag nightly "${KEEP[@]}" --prune >/dev/null 2>&1; then
    echo "$out" | tail -4
    added=$(grep -oE 'Added to the repository: [^(]+' <<<"$out" | cut -d: -f2 | xargs || true)
    summary+=("${r##*/}: +${added:-?}")
    if [[ "$(date +%u)" == 7 ]]; then
      restic -r "$r" check >/dev/null 2>&1 || errors+=("$r: check failed")
    fi
  else
    echo "$out" | tail -10 >&2
    errors+=("$r: backup failed")
  fi
done

if (( ${#errors[@]} )); then
  kuma_push "$TOKEN" down "${errors[*]}"
  exit 1
fi
kuma_push "$TOKEN" up "OK ${summary[*]}"
