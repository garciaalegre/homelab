#!/usr/bin/env bash
# frigate-watchdog.sh — Tells an Uptime Kuma Push monitor whether Frigate can
# record. Run by frigate-watchdog.timer every 10 minutes, as root.
#
# Born from a real incident: the recordings disk got unmounted and Frigate
# silently stopped recording for days. Checks:
#   - the recordings disk is mounted and writable,
#   - the frigate container is healthy,
#   - every camera delivers frames (camera_fps from Frigate's API),
#   - at least one recording in the last 48 h (motion-only recording means
#     there may legitimately be none for hours).
# Sends "up", or "down" with the reason. If this script or the server dies,
# Uptime Kuma notices the silence. It restarts nothing (autoheal does that).

set -u
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/lib.sh
source "$REPO_DIR/scripts/lib.sh"

TOKEN=$(env_get FRIGATE_WATCHDOG_PUSH_TOKEN)
STORAGE_DIR=$(env_get STORAGE_DIR)
MEDIA="$STORAGE_DIR/frigate_media"

fail() { kuma_push "$TOKEN" down "$1"; echo "DOWN: $1"; exit 1; }

[[ -n "$TOKEN" ]] || { echo "FRIGATE_WATCHDOG_PUSH_TOKEN missing in .env" >&2; exit 2; }
mountpoint -q "$STORAGE_DIR" || fail "recordings disk not mounted"
probe="$MEDIA/.frigate-watchdog"
{ touch "$probe" && rm -f "$probe"; } 2>/dev/null || fail "recordings disk read-only or not writable"
[[ "$(docker inspect -f '{{.State.Health.Status}}' frigate 2>/dev/null)" == healthy ]] || fail "frigate container is not healthy"
blind=$(docker exec frigate curl -fsS -m 10 http://127.0.0.1:5000/api/stats 2>/dev/null | python3 -c '
import sys, json
s = json.load(sys.stdin)
print(" ".join(c for c, v in s["cameras"].items() if v.get("camera_fps", 0) < 1))') || fail "Frigate API not responding"
[[ -z "$blind" ]] || fail "cameras without frames: $blind"
[[ -n "$(find "$MEDIA/recordings" -name '*.mp4' -mmin -2880 -print -quit 2>/dev/null)" ]] || fail "no recording in 48 h"

kuma_push "$TOKEN" up OK
echo "UP"
