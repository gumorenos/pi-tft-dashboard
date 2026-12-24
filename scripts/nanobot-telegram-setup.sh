#!/bin/bash
# Sets up nanobot's Telegram channel without leaving the token in the shell history or the chat.
# Usage: sudo nanobot-telegram-setup
# Needs: the bot token (from @BotFather) and the numeric IDs of the people allowed to talk to it
# (each person can get theirs by messaging @userinfobot).
# Message language: PI_LANG=es|en in /etc/pi-lang.env (default es).
set -euo pipefail
if [ -z "${PI_LANG:-}" ] && [ -f /etc/pi-lang.env ]; then . /etc/pi-lang.env; fi
tx() { if [ "${PI_LANG:-es}" = en ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }   # tx "español" "english"
export PI_LANG="${PI_LANG:-es}"
[ "$(id -u)" -eq 0 ] || { echo "$(tx "Ejecuta con sudo" "Run with sudo"): sudo $0" >&2; exit 1; }

ENVF=/home/dietpi/.nanobot/.env
CFG=/home/dietpi/.nanobot/config.json

read -rsp "$(tx "Token del bot (no se muestra)" "Bot token (hidden)"): " TOKEN; echo
[[ "$TOKEN" =~ ^[0-9]+:[A-Za-z0-9_-]{30,}$ ]] || { echo "$(tx "Formato de token no válido" "Invalid token format")" >&2; exit 1; }
ME=$(curl -fsS -m 10 "https://api.telegram.org/bot${TOKEN}/getMe") || { echo "$(tx "Telegram rechazó el token" "Telegram rejected the token")" >&2; exit 1; }
echo "$(tx "Bot verificado" "Bot verified"): @$(echo "$ME" | python3 -c 'import sys,json;print(json.load(sys.stdin)["result"]["username"])')"

read -rp "$(tx "IDs numéricos autorizados, separados por coma" "Allowed numeric IDs, comma-separated"): " IDS
[[ "$IDS" =~ ^[0-9]+(,[0-9]+)*$ ]] || { echo "$(tx "IDs no válidos (solo números separados por coma)" "Invalid IDs (comma-separated numbers only)")" >&2; exit 1; }

cp -a "$CFG" "$CFG.bak.telegram"
{ grep -v '^TELEGRAM_BOT_TOKEN=' "$ENVF" || true; printf 'TELEGRAM_BOT_TOKEN=%s\n' "$TOKEN"; } > "$ENVF.tmp"
install -m 600 -o dietpi -g dietpi "$ENVF.tmp" "$ENVF"
rm -f "$ENVF.tmp"

IDS="$IDS" python3 - <<'PY'
import json, os
p = "/home/dietpi/.nanobot/config.json"
c = json.load(open(p))
c.setdefault("channels", {})["telegram"] = {
    "enabled": True,
    "token": "${TELEGRAM_BOT_TOKEN}",
    "allow_from": os.environ["IDS"].split(","),
    "group_policy": "mention",
}
json.dump(c, open(p, "w"), indent=2, ensure_ascii=False)
PY
chown dietpi:dietpi "$CFG"
chmod 600 "$CFG"

systemctl restart nanobot
sleep 15
systemctl is-active nanobot
journalctl -u nanobot -n 40 --no-pager | grep -i telegram | tail -3 || true
echo "$(tx "Listo. Escríbele al bot desde una cuenta autorizada." "Done. Message the bot from an allowed account.")"
echo "$(tx "Para revertir" "To revert"): cp $CFG.bak.telegram $CFG && systemctl restart nanobot"
