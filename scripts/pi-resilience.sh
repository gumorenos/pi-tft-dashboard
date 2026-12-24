#!/bin/bash
# Restarts critical services that are down. Log language: PI_LANG=es|en in /etc/pi-lang.env.
if [ -z "${PI_LANG:-}" ] && [ -f /etc/pi-lang.env ]; then . /etc/pi-lang.env; fi
tx() { if [ "${PI_LANG:-es}" = en ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }   # tx "español" "english"

LOG="/var/log/pi-resilience.log"
MAX_LOG=500000

rotate_log() {
    if [ -f "$LOG" ] && [ $(stat -c%s "$LOG") -gt $MAX_LOG ]; then
        mv "$LOG" "${LOG}.bak"
    fi
}

check_and_restart() {
    SERVICE=$1
    systemctl cat "$SERVICE" >/dev/null 2>&1 || return 0
    if ! systemctl is-active --quiet "$SERVICE"; then
        echo "$(date): $SERVICE $(tx "caído, reiniciando..." "is down, restarting...")" >> $LOG
        systemctl restart "$SERVICE"
        sleep 3
        if systemctl is-active --quiet "$SERVICE"; then
            echo "$(date): $SERVICE $(tx "recuperado OK" "recovered OK")" >> $LOG
        else
            echo "$(date): $SERVICE $(tx "no se pudo recuperar" "could not be recovered")" >> $LOG
        fi
    fi
}

rotate_log

# Critical services — in dependency order
check_and_restart pihole-FTL
check_and_restart unbound
check_and_restart tailscaled

# Check that Pi-hole answers DNS
if command -v dig >/dev/null 2>&1 && systemctl cat pihole-FTL >/dev/null 2>&1 \
    && ! dig +short +time=2 google.com @127.0.0.1 > /dev/null 2>&1; then
    echo "$(date): $(tx "DNS no responde, reiniciando pihole-FTL..." "DNS is not responding, restarting pihole-FTL...")" >> $LOG
    systemctl restart pihole-FTL
fi

# DHCP: if pihole-FTL is active, DHCP is active
# No further action needed
