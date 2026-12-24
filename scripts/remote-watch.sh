#!/bin/bash
# EXTERNAL watcher: runs on another machine (e.g. another Raspberry Pi of yours) and sends an
# ntfy alert if the Pi stops answering over Tailscale. It covers the case where the Pi is
# completely down and therefore cannot report it itself.
#
# Settings in ~/.config/pi-watch.env (chmod 600):
#   WATCH_HOST=100.x.y.z        Tailscale IP of the Pi
#   WATCH_PORT=22               TCP port to probe
#   WATCH_NAME=Pi               name used in the alerts
#   NTFY_TOPIC=...              same topic the Pi uses
#   NTFY_URL=https://ntfy.sh
#   FAILS_TO_ALERT=3            failures in a row (one per minute) before alerting
#   PI_LANG=es                  alert language: es | en
# Schedule with cron:  * * * * * $HOME/bin/pi-watch.sh >/dev/null 2>&1
set -u

CONF="${PI_WATCH_CONF:-$HOME/.config/pi-watch.env}"
# shellcheck disable=SC1090
[ -f "$CONF" ] && . "$CONF"
tx() { if [ "${PI_LANG:-es}" = en ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }   # tx "español" "english"

HOST="${WATCH_HOST:?$(tx "falta WATCH_HOST" "WATCH_HOST is missing")}"
PORT="${WATCH_PORT:-22}"
TOPIC="${NTFY_TOPIC:?$(tx "falta NTFY_TOPIC" "NTFY_TOPIC is missing")}"
URL="${NTFY_URL:-https://ntfy.sh}"
NAME="${WATCH_NAME:-Pi}"
FAILS_TO_ALERT="${FAILS_TO_ALERT:-3}"

STATE="${XDG_STATE_HOME:-$HOME/.local/state}/pi-watch"
mkdir -p "$STATE"
FAILS="$STATE/fails"; SINCE="$STATE/since"; ALERTED="$STATE/alerted"

notify() {   # notify "title" "message" priority tags
    local payload
    payload=$(python3 - "$TOPIC" "$1" "$2" "${3:-3}" "${4:-}" <<'PY'
import json, sys
topic, title, msg, prio, tags = sys.argv[1:6]
p = {"topic": topic, "title": title, "message": msg, "priority": int(prio)}
if tags:
    p["tags"] = tags.split(",")
print(json.dumps(p))
PY
)
    curl -fsS -m 10 --retry 2 -H "Content-Type: application/json" -d "$payload" "$URL" >/dev/null
}

# Without internet on this machine nothing can be judged or reported: do nothing.
ping -c1 -W3 1.1.1.1 >/dev/null 2>&1 || ping -c1 -W3 8.8.8.8 >/dev/null 2>&1 || exit 0

if timeout 5 bash -c "exec 3<>/dev/tcp/$HOST/$PORT" 2>/dev/null; then
    if [ -f "$ALERTED" ]; then
        mins=$(( ( $(date +%s) - $(cat "$SINCE" 2>/dev/null || date +%s) ) / 60 ))
        notify "✅ $NAME $(tx "vuelve a responder" "is answering again")" "$(tx "Estuvo sin respuesta ~${mins} min." "It was unreachable for ~${mins} min.")" 3 white_check_mark && rm -f "$ALERTED"
    fi
    rm -f "$FAILS" "$SINCE"
    exit 0
fi

n=$(( $(cat "$FAILS" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$FAILS"
[ -f "$SINCE" ] || date +%s > "$SINCE"
if [ "$n" -ge "$FAILS_TO_ALERT" ] && [ ! -f "$ALERTED" ]; then
    notify "🔴 $NAME $(tx "no responde" "is not answering")" "$(tx "Sin respuesta por Tailscale en ${HOST}:${PORT} desde hace ~${n} min. Puede estar apagado, sin red o sin luz." "No answer over Tailscale at ${HOST}:${PORT} for ~${n} min. It may be off, offline or without power.")" 5 rotating_light && touch "$ALERTED"
fi
exit 0
