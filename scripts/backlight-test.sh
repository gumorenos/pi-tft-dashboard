#!/bin/bash
# Guided test to find which control physically turns off the TFT backlight.
# Usage (with the screen in sight):  sudo backlight-test
# Each stage lasts 12 s and says what is being turned off; everything is restored at the end.
#   1) GPIO18 low (the one the dashboard used)
#   2) kernel backlight (/sys/class/backlight, GPIO22 on this screen)
#   3) both
# Message language: PI_LANG=es|en in /etc/pi-lang.env (default es).
if [ -z "${PI_LANG:-}" ] && [ -f /etc/pi-lang.env ]; then . /etc/pi-lang.env; fi
tx() { if [ "${PI_LANG:-es}" = en ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }   # tx "español" "english"
[ "$(id -u)" -eq 0 ] || { echo "$(tx "Ejecuta con sudo" "Run with sudo")" >&2; exit 1; }

BL=/sys/class/backlight/fb_ili9486/bl_power

restore() {
    pinctrl set 18 op dh 2>/dev/null
    [ -w "$BL" ] && echo 0 > "$BL"
}
trap restore EXIT

stage() {   # stage number "title" command_that_turns_off
    echo
    echo "[$(date +%T)] $(tx "ETAPA $1: $2 -> mira la pantalla (12 s)" "STAGE $1: $2 -> watch the screen (12 s)")"
    eval "$3"
    sleep 12
    restore
    echo "[$(date +%T)] $(tx "restaurado (5 s de pausa)" "restored (5 s pause)")"
    sleep 5
}

echo "$(tx "Preparado. Todo debería estar ENCENDIDO ahora." "Ready. Everything should be ON now.")"
restore
sleep 4
stage 1 "$(tx "GPIO18 en BAJO" "GPIO18 LOW")"                                              "pinctrl set 18 op dl"
stage 2 "$(tx "backlight del kernel APAGADO (bl_power)" "kernel backlight OFF (bl_power)")" "echo 4 > $BL"
stage 3 "$(tx "AMBOS apagados" "BOTH off")"                                                "pinctrl set 18 op dl; echo 4 > $BL"
echo
echo "$(tx "Fin. Dime en qué etapa(s) se apagó la pantalla: 1, 2, 3 o ninguna." "Done. Note in which stage(s) the screen turned off: 1, 2, 3 or none.")"
