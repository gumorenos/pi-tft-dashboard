#!/bin/bash
# Adds OpenCode Zen to nanobot using ONLY free models (ids ending in -free).
# Usage: sudo nanobot-opencode-setup
# - Asks for the API key (hidden) and tests each free model, showing why it fails.
# - If any answers: it becomes the main model (fallback: other free ones + Gemini Flash).
# - If none answers (e.g. they are down right now): leaves the provider and presets ready
#   (/model oc-...), but keeps Gemini as the main model so the bot does not break.
# In Telegram, switch models with /model PRESET_NAME (only affects that conversation).
# Message language: PI_LANG=es|en in /etc/pi-lang.env (default es).
set -euo pipefail
if [ -z "${PI_LANG:-}" ] && [ -f /etc/pi-lang.env ]; then . /etc/pi-lang.env; fi
tx() { if [ "${PI_LANG:-es}" = en ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }   # tx "español" "english"
export PI_LANG="${PI_LANG:-es}"
[ "$(id -u)" -eq 0 ] || { echo "$(tx "Ejecuta con sudo" "Run with sudo"): sudo $0" >&2; exit 1; }

ENVF=/home/dietpi/.nanobot/.env
CFG=/home/dietpi/.nanobot/config.json
BASE=https://opencode.ai/zen/v1
# Only models OpenCode serves through /chat/completions (jev-* uses /systemone and muse-spark-* uses
# /responses: nanobot does not support them with this provider). big-pickle is free but has no -free suffix.
PREFERRED="nemotron-3-ultra-free mimo-v2.6-flash-free nemotron-3.5-lightning-free big-pickle mimo-v2.5-free space-bunny-free longcat-2.5-preview-free ling-3.0-flash-fin-free"
# Note: OpenCode is moving from API keys (sk-...) to a console OAuth login. Existing sk- keys keep
# working; new accounts may not be able to create one.

read -rsp "$(tx "API key de OpenCode Zen (no se muestra)" "OpenCode Zen API key (hidden)"): " KEY; echo
[ -n "$KEY" ] || { echo "$(tx "Clave vacía" "Empty key")" >&2; exit 1; }

# The model list is public: it does not validate the key. The first call is the real check.
FREE=$(curl -fsS -m 15 "$BASE/models" | python3 -c "import sys,json;print(' '.join(m['id'] for m in json.load(sys.stdin)['data'] if m['id'].endswith('-free')))") \
    || { echo "$(tx "No se pudo leer el catálogo de OpenCode" "Could not read the OpenCode catalogue")" >&2; exit 1; }
[ -n "$FREE" ] || { echo "$(tx "No hay modelos gratuitos en el catálogo" "There are no free models in the catalogue")" >&2; exit 1; }

ORDERED=""
ALL=$(curl -fsS -m 15 "$BASE/models" | python3 -c "import sys,json;print(' '.join(m['id'] for m in json.load(sys.stdin)['data']))")
for m in $PREFERRED; do case " $ALL " in *" $m "*) ORDERED="$ORDERED $m" ;; esac; done

probe() {   # probe MODEL -> prints "OK" or "ERR: reason"; leaves the HTTP status in $CODE
    local resp body
    resp=$(curl -s -m 45 -w '\n%{http_code}' "$BASE/chat/completions" \
        -H "Authorization: Bearer $KEY" -H "Content-Type: application/json" \
        -d "{\"model\":\"$1\",\"messages\":[{\"role\":\"user\",\"content\":\"$(tx "Responde solo: hola" "Reply only: hello")\"}],\"max_tokens\":256}" || true)
    CODE=$(echo "$resp" | tail -1)
    body=$(echo "$resp" | head -n -1)
    BODY="$body" CODE_="$CODE" python3 - <<'PY'
import json, os
code, body = os.environ["CODE_"], os.environ["BODY"]
try:
    d = json.loads(body)
    m = d["choices"][0]["message"]
    print("OK" if (m.get("content") or m.get("reasoning_content") or m.get("reasoning")) else "ERR: " + ("empty reply" if os.environ["PI_LANG"] == "en" else "respuesta vacía"))
except Exception:
    try:
        e = json.loads(body).get("error", {})
        msg = e.get("message", body) if isinstance(e, dict) else str(e)
    except Exception:
        msg = body
    print(f"ERR: HTTP {code} {str(msg)[:110]}")
PY
}

echo "$(tx "Modelos gratuitos (probando):" "Free models (testing):")"
WORKING=""
for m in $ORDERED; do
    CODE=""
    R=$(probe "$m")
    if [ "$CODE" = "401" ]; then
        echo "$(tx "La clave fue rechazada por OpenCode (401). Revisa que la copiaste completa." "OpenCode rejected the key (401). Check that you copied all of it.")" >&2
        exit 1
    fi
    if [ "$R" = "OK" ]; then echo "  OK    $m"; WORKING="$WORKING $m"; else echo "  $(tx "falla" "fail ") $m -> ${R#ERR: }"; fi
done

cp -a "$CFG" "$CFG.bak.opencode"
{ grep -v '^OPENCODE_API_KEY=' "$ENVF" || true; printf 'OPENCODE_API_KEY=%s\n' "$KEY"; } > "$ENVF.tmp"
install -m 600 -o dietpi -g dietpi "$ENVF.tmp" "$ENVF"
rm -f "$ENVF.tmp"

WORKING="$WORKING" ORDERED="$ORDERED" python3 - <<'PY'
import json, os, re
p = "/home/dietpi/.nanobot/config.json"
c = json.load(open(p))
working = os.environ["WORKING"].split()
ordered = os.environ["ORDERED"].split()
c.setdefault("providers", {})["opencode"] = {"api_key": "${OPENCODE_API_KEY}"}

# Presets for /model (working or not, so they can be tried from Telegram)
presets = c.setdefault("model_presets", {})
for m in (working or ordered[:4]):
    name = "oc-" + re.sub(r"-free$", "", re.sub(r"[^a-z0-9]+", "-", m.lower())).strip("-")
    presets[name] = {"model": m, "provider": "opencode", "max_tokens": 8192,
                     "context_window_tokens": 128000, "temperature": 0.1}

d = c["agents"]["defaults"]
if working:
    d["model"], d["provider"] = working[0], "opencode"
    fb = [{"model": m, "provider": "opencode"} for m in working[1:3]]
    fb.append({"model": "models/gemini-3.8-flash", "provider": "gemini"})
    d["fallback_models"] = fb
    en = os.environ["PI_LANG"] == "en"
    print("Main:" if en else "Principal:", d["model"], "| fallback:" if en else "| respaldo:", [f["model"] for f in fb])
else:
    print("No model answered: Gemini stays as main; presets created:" if os.environ["PI_LANG"] == "en"
          else "Ningún modelo respondió: Gemini sigue como principal; presets creados:", [n for n in presets if n.startswith("oc-")])
json.dump(c, open(p, "w"), indent=2, ensure_ascii=False)
PY
chown dietpi:dietpi "$CFG"
chmod 600 "$CFG"

systemctl restart nanobot
sleep 20
systemctl is-active nanobot
echo "$(tx "Listo. En Telegram: /model muestra los presets y /model NOMBRE cambia el modelo de esa conversación." "Done. In Telegram: /model lists the presets and /model NAME switches the model for that conversation.")"
echo "$(tx "Nota: los modelos gratuitos de OpenCode pueden usar tus conversaciones para mejorar sus modelos." "Note: OpenCode free models may use your conversations to improve their models.")"
echo "$(tx "Para revertir" "To revert"): cp $CFG.bak.opencode $CFG && systemctl restart nanobot"
