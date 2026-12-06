#!/usr/bin/env bash
# check-compose.sh — Checks docker-compose.yml against the homelab rules.
# Run by CI on every push; can also be run by hand: ci/check-compose.sh
#
#   1. The compose file validates (docker compose config).
#   2. Every image is pinned by digest (@sha256:...). Services with build:
#      are checked separately (FROM must carry a version, never :latest).
#   3. Only the ports in ci/allowed-ports.txt may listen on all interfaces;
#      everything else must bind to 127.0.0.1.
#   4. Only the services in ci/allowed-docker-socket.txt mount docker.sock.
#   5. Only the services in ci/allowed-host-network.txt use network_mode: host.
#   6. No environment value looks like a hard-coded secret.
#   7. Every variable used by the compose file is documented in .env.example.

set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

failures=0
bad()  { printf '❌ %s\n' "$*"; failures=$((failures+1)); }
good() { printf '✅ %s\n' "$*"; }
list() { grep -vE '^\s*(#|$)' "$1" | sed 's/[[:space:]]*#.*//' ; }

# CI has no real .env: validate with the documented example values.
created_env=0
if [[ ! -f .env ]]; then cp .env.example .env; created_env=1; fi
trap '[[ $created_env == 1 ]] && rm -f .env' EXIT

if ! JSON=$(docker compose config --format json 2>/tmp/compose-err); then
  bad "docker compose config fails:"; cat /tmp/compose-err; exit 1
fi
good "docker compose config validates"

# 2. Digests
unpinned=$(jq -r '.services | to_entries[] | select(.value.build == null)
  | select((.value.image // "") | contains("@sha256:") | not) | .key' <<<"$JSON")
if [[ -n "$unpinned" ]]; then bad "images without digest: ${unpinned//$'\n'/ }"; else good "every image pinned by digest"; fi

while IFS= read -r df; do
  if grep -qiE '^FROM\s+\S+:latest(\s|$)|^FROM\s+[^:@[:space:]]+(\s|$)' "$df"; then
    bad "$df uses an unversioned or :latest base image"
  else
    good "$df has a versioned base image"
  fi
done < <(find . -name Dockerfile -not -path './.git/*')

# 3. Ports
ALLOWED=$(list ci/allowed-ports.txt)
while IFS=$'\t' read -r svc ip pub proto; do
  [[ -z "$svc" ]] && continue
  if [[ "$ip" == "127.0.0.1" || "$ip" == "::1" ]]; then continue; fi
  if grep -qxF "$svc $pub/$proto" <<<"$ALLOWED"; then continue; fi
  bad "$svc publishes $pub/$proto on ${ip/\*/all interfaces}. Bind it to 127.0.0.1 or add it (deliberately) to ci/allowed-ports.txt"
done < <(jq -r '.services | to_entries[] | .key as $s | (.value.ports // [])[]
  | [$s, (.host_ip // "*"), (.published // "?"), (.protocol // "tcp")] | @tsv' <<<"$JSON")
good "ports checked"

# 4. Docker socket
SOCK_OK=$(list ci/allowed-docker-socket.txt | awk '{print $1}')
for svc in $(jq -r '.services | to_entries[]
  | select([(.value.volumes // [])[] | (.source // "")] | any(test("docker\\.sock$")))
  | .key' <<<"$JSON"); do
  grep -qxF "$svc" <<<"$SOCK_OK" || bad "$svc mounts docker.sock and is not in ci/allowed-docker-socket.txt"
done
good "docker.sock access checked"

# 5. Host network
HOST_OK=$(list ci/allowed-host-network.txt)
for svc in $(jq -r '.services | to_entries[] | select(.value.network_mode == "host") | .key' <<<"$JSON"); do
  grep -qxF "$svc" <<<"$HOST_OK" || bad "$svc uses network_mode: host and is not in ci/allowed-host-network.txt"
done
good "network_mode host checked"

# 6. Hard-coded secrets (on the raw file, before interpolation)
if grep -nEi '^\s*-?\s*[A-Z0-9_]*(PASS(WORD)?|TOKEN|SECRET|KEY|HASH)[A-Z0-9_]*\s*[:=]\s*["'"'"']?[^$"'"'"'[:space:]]' docker-compose.yml; then
  bad "possible hard-coded secrets in docker-compose.yml (lines above): use \${VARIABLE} and .env"
else
  good "no obvious secrets in docker-compose.yml"
fi

# 7. Variables documented in .env.example
missing=""
for v in $(grep -vE '^\s*#' docker-compose.yml | grep -oE '\$\{[A-Za-z_][A-Za-z0-9_]*' | cut -c3- | sort -u); do
  grep -qE "^$v=" .env.example || missing+="$v "
done
if [[ -n "$missing" ]]; then bad "variables used by the compose file but missing from .env.example: $missing"; else good ".env.example complete"; fi

echo
if (( failures )); then echo "$failures rule(s) broken."; exit 1; fi
echo "All good."
