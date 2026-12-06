# shellcheck shell=bash
# Helpers shared by the host scripts. Source it after setting REPO_DIR.
#
# .env is read with grep instead of `source`: Compose-style values (e.g. a
# bcrypt hash with $$) break a shell `source`.

env_get() {  # env_get VAR [default]
  local v
  v=$(grep -E "^$1=" "$REPO_DIR/.env" 2>/dev/null | tail -1 | cut -d= -f2-) || true
  v=${v#\"}; v=${v%\"}; v=${v#\'}; v=${v%\'}
  printf '%s' "${v:-${2:-}}"
}

urlencode() {
  python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$1"
}

# Uptime Kuma Push monitor, called from inside the uptime-kuma container:
# no DNS, no proxy, no TLS involved, so it works even if the internet is down.
kuma_push() {  # kuma_push TOKEN up|down "message"
  local token=$1 status=$2 msg
  [[ -z "$token" ]] && return 0
  msg=$(urlencode "$3")
  docker exec uptime-kuma curl -fsS -m 10 \
    "http://uptime-kuma:3001/api/push/${token}?status=${status}&msg=${msg}" >/dev/null || true
}

telegram() {  # telegram "message"
  local tok chat
  tok=$(env_get TELEGRAM_TOKEN); chat=$(env_get TELEGRAM_CHATID)
  [[ -z "$tok" || -z "$chat" ]] && return 0
  curl -fsS -m 10 "https://api.telegram.org/bot${tok}/sendMessage" \
    --data-urlencode "chat_id=${chat}" --data-urlencode "text=$1" >/dev/null || true
}
