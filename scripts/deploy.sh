#!/usr/bin/env bash
# deploy.sh — Pull-based GitOps for the homelab (see docs/gitops.md).
#
# A systemd timer runs this every 15 minutes. The server opens no port: it
# only fetches the `deploy` branch from GitHub. That branch is moved by CI
# only when `main` passes all checks (.github/workflows/ci.yml).
#
#   1. Nothing new on origin/deploy → exit.
#   2. Refuse (and notify) when:
#        - there are uncommitted local changes on the server,
#        - history does not move forward linearly (force push),
#        - some new commit is not signed by a key listed in ALLOWED_SIGNERS
#          (a file on the server, outside the repo: a stolen GitHub account
#          cannot add its own key). Override for one commit with --approve,
#          which needs an SSH session on the server,
#        - some container is already unhealthy before starting,
#        - the change touches a CRITICAL service (wg-easy, nginx-proxy,
#          adguard): those are applied by hand with --include-critical,
#        - a managed file was edited on the server (e.g. Frigate's UI).
#   3. Apply: move to the new commit, copy managed files, build if the
#      Dockerfile changed, pull, up -d.
#   4. Wait until everything is healthy. Otherwise ROLL BACK to the previous
#      commit and notify. That commit is not retried until a newer one arrives.
#
# Manual use:
#   scripts/deploy.sh --plan                # show what would happen, change nothing
#   scripts/deploy.sh                       # same as the timer
#   scripts/deploy.sh --include-critical    # allow critical services
#                                           # (connect through the rescue path first!)
#   scripts/deploy.sh --approve <commit>    # deploy that exact commit even if some
#                                           # commit is unsigned (review --plan first)

set -euo pipefail

# This script lives in the repo and the deployment overwrites it: always run
# from a temporary copy so bash never reads a half-replaced file.
if [[ -z "${DEPLOY_COPY:-}" ]]; then
  REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
  copy=$(mktemp /tmp/homelab-deploy.XXXXXX)
  cp "$0" "$copy"
  REPO_DIR="$REPO_DIR" DEPLOY_COPY="$copy" exec bash "$copy" "$@"
fi
trap 'rm -f "$DEPLOY_COPY"' EXIT

# shellcheck source=scripts/lib.sh
source "$REPO_DIR/scripts/lib.sh"

BRANCH="${BRANCH:-deploy}"
CRITICAL="${CRITICAL:-wg-easy nginx-proxy adguard}"
HEALTH_WAIT="${HEALTH_WAIT:-300}"           # seconds
ALLOWED_SIGNERS="${ALLOWED_SIGNERS:-/etc/homelab/allowed_signers}"
DATA_DIR=$(env_get DATA_DIR)
STATE="${STATE:-$DATA_DIR/.deploy}"
MANAGED="scripts/managed-files.txt"

PLAN=0; WITH_CRITICAL=0; APPROVE=""
while (( $# )); do
  case "$1" in
    --plan) PLAN=1 ;;
    --include-critical) WITH_CRITICAL=1 ;;
    --approve) APPROVE="${2:?--approve needs a commit}"; shift ;;
    -h|--help) sed -n '2,/^$/p' "$REPO_DIR/scripts/deploy.sh"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

cd "$REPO_DIR"
[[ -n "$DATA_DIR" ]] || { echo "DATA_DIR missing in .env" >&2; exit 2; }
mkdir -p "$STATE"
exec 9>"$STATE/lock"
flock -n 9 || { echo "Another deployment is running"; exit 0; }

log() { echo "[deploy] $*"; }
notify() {
  log "$*"
  (( PLAN )) || telegram "🏠 homelab-deploy: $*"
}
# Notify once per commit (the timer runs every 15 min).
notify_once() {
  local key="$1"; shift
  if [[ "$(cat "$STATE/last_notice" 2>/dev/null)" != "$key" ]]; then
    notify "$*"
    if (( ! PLAN )); then echo "$key" > "$STATE/last_notice"; fi
  else
    log "(already notified) $*"
  fi
}

# Services that are not healthy: not running, unhealthy or still starting.
unhealthy() {
  docker compose ps -a --format '{{.Service}} {{.State}} {{.Health}}' \
    | awk '$2!="running" || $3=="unhealthy" || $3=="starting" {print $1" ("$2" "$3")"}'
}

wait_healthy() {
  local deadline=$((SECONDS + HEALTH_WAIT)) bad=""
  sleep "${INITIAL_PAUSE:-15}"
  while (( SECONDS < deadline )); do
    bad=$(unhealthy)
    [[ -z "$bad" ]] && return 0
    sleep 10
  done
  echo "$bad"
  return 1
}

# Per-service config hash for a given compose file.
hashes() {
  docker compose --project-directory "$REPO_DIR" -f "$1" config --hash '*' 2>/dev/null | sort
}

# managed-files.txt lines: repo_path|server_path|service  ($DATA_DIR is expanded)
managed_lines() {
  [[ -f "$MANAGED" ]] || return 0
  local repo_f dest svc
  while IFS='|' read -r repo_f dest svc; do
    [[ -z "$repo_f" || "$repo_f" == \#* ]] && continue
    echo "$repo_f|${dest//\$DATA_DIR/$DATA_DIR}|$svc"
  done < "$MANAGED"
}

install_managed() {  # $1 = commit
  local commit="$1" repo_f dest svc
  while IFS='|' read -r repo_f dest svc; do
    if git cat-file -e "$commit:$repo_f" 2>/dev/null; then
      git show "$commit:$repo_f" > "$dest.deploy-tmp"
      chmod --reference="$dest" "$dest.deploy-tmp" 2>/dev/null || chmod 644 "$dest.deploy-tmp"
      mv -f "$dest.deploy-tmp" "$dest"
    fi
  done < <(managed_lines)
}

# ---------------------------------------------------------------------------
git fetch --quiet origin "$BRANCH"
OLD=$(git rev-parse HEAD)
NEW=$(git rev-parse "origin/$BRANCH")

if [[ "$OLD" == "$NEW" ]]; then
  log "Nothing new ($OLD)."; exit 0
fi
if [[ "$(cat "$STATE/failed" 2>/dev/null)" == "$NEW" && $WITH_CRITICAL -eq 0 ]]; then
  log "$NEW already failed and was rolled back; waiting for a newer commit."; exit 0
fi
SHORT="${NEW:0:7}"
SUMMARY=$(git log --format='%h %s' "$OLD..$NEW" | head -5)
log "New commits:"; echo "$SUMMARY"

# --- Pre-flight checks ------------------------------------------------------
if ! git diff --quiet || ! git diff --cached --quiet; then
  notify_once "local-$NEW" "NOT deploying $SHORT: uncommitted changes on the server. Commit them through GitHub or discard them (git status)."
  exit 1
fi
if ! git merge-base --is-ancestor "$OLD" "$NEW"; then
  notify_once "ff-$NEW" "NOT deploying $SHORT: branch $BRANCH does not move forward linearly from ${OLD:0:7} (force push?). Check by hand."
  exit 1
fi

# --- Signatures -------------------------------------------------------------
# Every commit between OLD and NEW must carry a good signature (%G? = G) from
# a key in ALLOWED_SIGNERS. Checking all of them, not only the tip, also
# catches a foreign commit that got pulled and built upon by mistake.
unsigned=""
if [[ ! -r "$ALLOWED_SIGNERS" ]]; then
  unsigned="(cannot read $ALLOWED_SIGNERS) "
else
  while IFS='|' read -r c st who; do
    [[ "$st" == G ]] || unsigned+="${c:0:7}[$st${who:+ $who}] "
  done < <(git -c gpg.ssh.program=ssh-keygen -c gpg.ssh.allowedSignersFile="$ALLOWED_SIGNERS" \
             log --format='%H|%G?|%GS' "$OLD..$NEW")
fi
APPROVED=0
if [[ -n "$APPROVE" ]]; then
  if [[ "$(git rev-parse --verify --quiet "$APPROVE^{commit}")" != "$NEW" ]]; then
    echo "--approve $APPROVE is not the commit waiting to be deployed ($SHORT)" >&2; exit 2
  fi
  APPROVED=1
fi
if [[ -z "$unsigned" ]]; then
  log "Signatures OK ($(git rev-list --count "$OLD..$NEW") commits)."
elif (( APPROVED )); then
  log "Commits without a valid signature, approved by hand: $unsigned"
elif (( PLAN )); then
  log "Would REFUSE: commits without a valid signature: $unsigned"
else
  notify_once "sig-$NEW" "🔐 NOT deploying $SHORT: commits without a valid signature: $unsigned
If you made them (e.g. on github.com), review on the server with 'scripts/deploy.sh --plan' and run 'scripts/deploy.sh --approve $SHORT'. If you did not: someone else pushed to the repository."
  exit 1
fi
bad=$(unhealthy)
if [[ -n "$bad" ]]; then
  notify_once "health-$NEW" "NOT deploying $SHORT: the system was already unhealthy before starting: $bad"
  exit 1
fi
while IFS='|' read -r repo_f dest svc; do
  if git cat-file -e "$OLD:$repo_f" 2>/dev/null && [[ -f "$dest" ]]; then
    if ! git show "$OLD:$repo_f" | cmp -s - "$dest"; then
      notify_once "drift-$NEW" "NOT deploying $SHORT: $dest was modified on the server (from the $svc UI?). Copy the change to $repo_f in the repo, or discard it."
      exit 1
    fi
  fi
done < <(managed_lines)

TMP=$(mktemp -d); trap 'rm -rf "$TMP" "$DEPLOY_COPY"' EXIT
git show "$NEW:docker-compose.yml" > "$TMP/docker-compose.yml"
if ! docker compose --project-directory "$REPO_DIR" -f "$TMP/docker-compose.yml" config -q; then
  notify_once "config-$NEW" "NOT deploying $SHORT: the new docker-compose.yml does not validate on the server (missing variable in .env?)."
  exit 1
fi
CHANGED=$( { diff <(hashes docker-compose.yml) <(hashes "$TMP/docker-compose.yml") || true; } \
           | awk '/^[<>]/ {print $2}' | sort -u | tr '\n' ' ')
FILES=$(git diff --name-only "$OLD" "$NEW")

BUILD=0
if grep -qE '(^|/)Dockerfile$' <<<"$FILES"; then BUILD=1; fi

RESTART=""
while IFS='|' read -r repo_f dest svc; do
  if grep -qxF "$repo_f" <<<"$FILES"; then RESTART+="$svc "; fi
done < <(managed_lines)

TOUCHES_CRITICAL=""
for c in $CRITICAL; do
  if [[ " $CHANGED $RESTART " == *" $c "* ]]; then TOUCHES_CRITICAL+="$c "; fi
done

log "Services with changed config: ${CHANGED:-none}"
log "Rebuild local image: $([[ $BUILD == 1 ]] && echo yes || echo no)"
log "Restart because of managed files: ${RESTART:-none}"
log "Critical services affected: ${TOUCHES_CRITICAL:-none}"

if [[ -n "$TOUCHES_CRITICAL" && $WITH_CRITICAL -eq 0 ]]; then
  notify_once "crit-$NEW" "Commit $SHORT touches critical services ($TOUCHES_CRITICAL). Not applying it automatically. Connect through the rescue path and run: cd $REPO_DIR && scripts/deploy.sh --include-critical"
  exit 0
fi

if (( PLAN )); then
  log "--plan: nothing applied."; exit 0
fi

# --- Apply --------------------------------------------------------------------
apply() {  # $1 = commit
  # Clean tree and linear history were checked above: reset --hard moves
  # forward to NEW and also back to OLD on rollback.
  git reset --quiet --hard "$1"
  install_managed "$1"
  if (( BUILD )); then docker compose build --pull; fi
  docker compose pull --quiet --ignore-buildable
  docker compose up -d --remove-orphans
  # `up -d` does not restart a container when only a mounted file changed
  # shellcheck disable=SC2086  # space-separated service list
  if [[ -n "$RESTART" ]]; then docker compose restart $RESTART; fi
  return 0
}

log "Applying $SHORT…"
if apply "$NEW" && bad=$(wait_healthy); then
  rm -f "$STATE/failed"
  notify "✅ Deployed $SHORT. Changed: ${CHANGED:-—} ${RESTART:+(restarted: $RESTART)}
$SUMMARY"
  exit 0
fi

# --- Rollback -------------------------------------------------------------------
log "Deployment of $SHORT failed. Unhealthy: ${bad:-?}. Rolling back to ${OLD:0:7}…"
echo "$NEW" > "$STATE/failed"
if apply "$OLD" && wait_healthy >/dev/null; then
  notify "❌ $SHORT failed (${bad:-?}) and was ROLLED BACK to ${OLD:0:7}. Everything is healthy again. Fix it with a new commit."
else
  notify "🚨 $SHORT failed and the ROLLBACK to ${OLD:0:7} is not healthy either: $(unhealthy). Connect through the rescue path."
fi
exit 1
