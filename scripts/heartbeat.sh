#!/usr/bin/env bash
# heartbeat.sh — Dead man's switch with an EXTERNAL service (healthchecks.io).
# Run by heartbeat.timer every 5 minutes.
#
# Uptime Kuma runs on this same server, so it cannot tell anyone that the
# server, the power or the internet line is down. This script pings an
# outside service instead: when the pings stop, that service alerts.
# It also reports a failure when the monitoring itself is broken (Docker not
# answering, Uptime Kuma not running), the one case Uptime Kuma cannot
# report about itself.
#
# Configuration in .env: HEALTHCHECKS_PING_URL (e.g. https://hc-ping.com/<uuid>).
# Empty → do nothing.
set -euo pipefail
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=scripts/lib.sh
source "$REPO_DIR/scripts/lib.sh"

URL=$(env_get HEALTHCHECKS_PING_URL)
[[ -n "$URL" ]] || exit 0

problems=()
if ! docker info >/dev/null 2>&1; then
  problems+=("docker daemon not answering")
else
  state=$(docker inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' uptime-kuma 2>/dev/null || echo "missing")
  [[ "$state" == running* && "$state" != *unhealthy* ]] || problems+=("uptime-kuma: $state")
fi
read -r load _ < /proc/loadavg
msg="load $load, up $(uptime -p | sed 's/^up //')"

if (( ${#problems[@]} )); then
  curl -fsS -m 10 --retry 3 --data-raw "${problems[*]} | $msg" "$URL/fail" >/dev/null
else
  curl -fsS -m 10 --retry 3 --data-raw "$msg" "$URL" >/dev/null
fi
