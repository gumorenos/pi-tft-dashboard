#!/bin/bash
# Lightweight monitor (runs every minute from pi-monitor.timer).
# Sends an ntfy alert when something goes down (after 2 failures in a row) and when it recovers.
# If the alert could not be delivered (e.g. no internet), it reports once the problem is over.
# Message language: PI_LANG=es|en in /etc/pi-lang.env (default es).
if [ -z "${PI_LANG:-}" ] && [ -f /etc/pi-lang.env ]; then . /etc/pi-lang.env; fi
tx() { if [ "${PI_LANG:-es}" = en ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }   # tx "español" "english"

STATE=/run/pi-monitor
BOOTS=/var/lib/dashboard/boots.log
BOOT_MARK=/var/lib/dashboard/boot_notified
HEALTH=/var/lib/dashboard/health.log
NOTIFY=/usr/local/bin/pi-notify.sh
FAILS_TO_ALERT=2
TEMP_MAX=75
DISK_MAX=90

# Last-resort reboot: if local DNS has been down for RESCUE_AFTER seconds (and the fault is the
# Pi's, not the ISP's), reboot. Protections against reboot loops: a minimum uptime and a single
# rescue reboot every RESCUE_COOLDOWN seconds.
PIHOLE_DNS="${PIHOLE_DNS:-127.0.0.1}"
RESCUE_AFTER="${RESCUE_AFTER:-900}"             # 15 min
RESCUE_MIN_UPTIME="${RESCUE_MIN_UPTIME:-1800}"  # 30 min
RESCUE_COOLDOWN="${RESCUE_COOLDOWN:-21600}"     # 6 h
RESCUE_MARK=/var/lib/dashboard/rescue_reboot
RESCUE_REASON=/var/lib/dashboard/rescue_reason

mkdir -p "$STATE"

# check <id> <ok:1|0> <title> <detail>
check() {
    local id="$1" ok="$2" title="$3" detail="$4"
    local fails="$STATE/$id.fails" alerted="$STATE/$id.alerted" since="$STATE/$id.since"
    local n mins
    if [ "$ok" = 1 ]; then
        n=$(cat "$fails" 2>/dev/null || echo 0)
        mins=$(( ( $(date +%s) - $(cat "$since" 2>/dev/null || date +%s) ) / 60 ))
        if [ -f "$alerted" ]; then
            "$NOTIFY" "✅ $(tx "Recuperado" "Recovered"): $title" "$(tx "Volvió a la normalidad tras ~${mins} min." "Back to normal after ~${mins} min.")" default white_check_mark && rm -f "$alerted"
        elif [ "$n" -ge "$FAILS_TO_ALERT" ]; then
            "$NOTIFY" "ℹ️ $(tx "Ya resuelto" "Already solved"): $title" "$(tx "Duró ~${mins} min y no se pudo avisar antes." "It lasted ~${mins} min and could not be reported earlier.")" low information_source
        fi
        rm -f "$fails" "$since"
        return
    fi
    n=$(( $(cat "$fails" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$fails"
    [ -f "$since" ] || date +%s > "$since"
    if [ "$n" -ge "$FAILS_TO_ALERT" ] && [ ! -f "$alerted" ]; then
        "$NOTIFY" "⚠️ $title" "$detail" high warning && touch "$alerted"
    fi
}

installed() { systemctl cat "$1" >/dev/null 2>&1; }
# DNS checks (and the rescue reboot) need both Pi-hole and dig: without them they are skipped
dns_checks=0; installed pihole-FTL && command -v dig >/dev/null 2>&1 && dns_checks=1

# --- Network and DNS ---------------------------------------------------------
# dig +short prints timeout errors on stdout: lines starting with ";" are discarded
dns_ok=1
if [ "$dns_checks" = 1 ]; then
    ok=0; dig +short +time=2 +tries=1 google.com @"$PIHOLE_DNS" 2>/dev/null | grep -v '^;' | grep -q . && ok=1
    dns_ok=$ok
    check dns "$ok" "$(tx "Pi-hole no resuelve DNS" "Pi-hole is not resolving DNS")" "$(tx "El DNS local ($PIHOLE_DNS) no responde. Los equipos de la casa pueden quedarse sin internet." "Local DNS ($PIHOLE_DNS) is not responding. Devices at home may lose internet access.")"
fi

ok=0; { ping -c1 -W2 1.1.1.1 >/dev/null 2>&1 || ping -c1 -W2 8.8.8.8 >/dev/null 2>&1; } && ok=1
inet_ok=$ok
check internet "$ok" "$(tx "Sin internet" "No internet")" "$(tx "El Pi no alcanza 1.1.1.1 ni 8.8.8.8. Revisa el módem o el proveedor." "The Pi cannot reach 1.1.1.1 or 8.8.8.8. Check the modem or the ISP.")"

# --- Last-resort reboot ------------------------------------------------------
# Problem = Pi-hole does not answer at all (timeout) or does not resolve although there is internet.
# If the ISP is down (no internet) it does NOT reboot: not the Pi's fault.
problem=0
if [ "$dns_checks" = 0 ]; then
    :
elif ! dig +time=2 +tries=1 pi.hole @"$PIHOLE_DNS" 2>/dev/null | grep -q "status:"; then
    problem=1; why="$(tx "Pi-hole no contesta consultas" "Pi-hole does not answer queries")"
elif [ "$dns_ok" = 0 ] && [ "$inet_ok" = 1 ]; then
    problem=1; why="$(tx "Pi-hole no resuelve nombres aunque hay internet" "Pi-hole does not resolve names although there is internet")"
fi
rescue_since="$STATE/rescue.since"
if [ "$problem" = 0 ]; then
    rm -f "$rescue_since"
else
    [ -f "$rescue_since" ] || date +%s > "$rescue_since"
    now=$(date +%s)
    up=$(cut -d. -f1 /proc/uptime)
    last=$(cat "$RESCUE_MARK" 2>/dev/null || echo 0)
    if [ $((now - $(cat "$rescue_since"))) -ge "$RESCUE_AFTER" ] \
        && [ "$up" -ge "$RESCUE_MIN_UPTIME" ] \
        && [ $((now - last)) -ge "$RESCUE_COOLDOWN" ]; then
        echo "$now" > "$RESCUE_MARK"
        why="$why $(tx "durante más de $((RESCUE_AFTER / 60)) min" "for more than $((RESCUE_AFTER / 60)) min")"
        echo "$why" > "$RESCUE_REASON"
        if [ -n "${RESCUE_DRYRUN:-}" ]; then
            "$NOTIFY" "🧪 $(tx "(simulacro) Reiniciaría el Pi" "(dry run) Would reboot the Pi")" "$why. $(tx "No se reinicia: modo simulacro." "Not rebooting: dry-run mode.")" low test_tube
            rm -f "$RESCUE_MARK" "$RESCUE_REASON" "$rescue_since"
        else
            "$NOTIFY" "🚨 $(tx "Reiniciando el Pi (último recurso)" "Rebooting the Pi (last resort)")" "$why $(tx "y reiniciar servicios no bastó." "and restarting services was not enough.")" urgent rotating_light
            sync
            systemctl reboot
        fi
    fi
fi

# --- Services ----------------------------------------------------------------
for s in pihole-FTL unbound tailscaled syncthing dashboard; do
    installed "$s" || continue
    ok=0; systemctl is-active --quiet "$s" && ok=1
    check "svc-$s" "$ok" "$(tx "Servicio caído" "Service down"): $s" "$(tx "El servicio $s no está activo (el script de resiliencia intenta reiniciarlo)." "Service $s is not active (the resilience script tries to restart it).")"
done

# A dashboard that hangs and is killed by its watchdog looks "active" most of the time, so the
# restarts are counted too: 3 or more automatic restarts within 10 minutes is a loop.
if installed dashboard; then
    now=$(date +%s); hist="$STATE/dashboard.restarts"
    n=$(systemctl show dashboard -p NRestarts --value 2>/dev/null)
    echo "$now ${n:-0}" >> "$hist"
    awk -v min=$((now - 600)) '$1 >= min' "$hist" > "$hist.tmp" && mv -f "$hist.tmp" "$hist"
    first=$(head -n1 "$hist" | cut -d' ' -f2)
    ok=1; [ $(( ${n:-0} - ${first:-0} )) -ge 3 ] && ok=0
    check loop-dashboard "$ok" "$(tx "Dashboard reiniciándose en bucle" "Dashboard in a restart loop")" "$(tx "El dashboard se reinició 3 o más veces en 10 min. Ver: journalctl -u dashboard" "The dashboard restarted 3 or more times in 10 min. See: journalctl -u dashboard")"
fi

# --- Hardware ----------------------------------------------------------------
t=$(( $(cat /sys/class/thermal/thermal_zone0/temp 2>/dev/null || echo 0) / 1000 ))
ok=1; [ "$t" -ge "$TEMP_MAX" ] && ok=0
check temp "$ok" "$(tx "Temperatura alta" "High temperature")" "$(tx "CPU a ${t} °C (límite ${TEMP_MAX} °C). Revisa ventilación." "CPU at ${t} °C (limit ${TEMP_MAX} °C). Check ventilation.")"

# Undervoltage (vcgencmd get_throttled): bits 0/16 = low voltage now / since boot. The "since
# boot" bit stays set until a reboot, so the alert fires once per boot.
# Temperature throttling (bits 1/17/3/19) is normal on a 3B+ and does not alert.
thr=$(vcgencmd get_throttled 2>/dev/null | cut -d= -f2)
if [ -n "$thr" ]; then
    ok=1; [ $(( thr & 0x10001 )) -ne 0 ] && ok=0
    check undervolt "$ok" "$(tx "Voltaje bajo en la alimentación" "Low power supply voltage")" "$(tx "El Pi detectó subtensión (get_throttled=$thr). Revisa la fuente y el cable USB: es una causa típica de reinicios sin explicación." "The Pi detected undervoltage (get_throttled=$thr). Check the power supply and USB cable: a typical cause of unexplained reboots.")"
    # History on disk (survives reboots). The temperature bits toggle every few minutes, so a line
    # is added only when undervoltage (bit 0) or a "since boot" bit (16-19) changes.
    key=$(( thr & 0xF0001 ))
    if [ "$key" != "$(cat "$STATE/throttled.last" 2>/dev/null)" ]; then
        echo "$(date '+%F_%T') throttled=$thr temp=${t}C" >> "$HEALTH"
        echo "$key" > "$STATE/throttled.last"
        tail -n 200 "$HEALTH" > "$HEALTH.tmp" && mv -f "$HEALTH.tmp" "$HEALTH"
    fi
fi

pct=$(df --output=pcent / | tail -1 | tr -dc '0-9')
ok=1; [ "${pct:-0}" -ge "$DISK_MAX" ] && ok=0
check disk-root "$ok" "$(tx "Tarjeta SD casi llena" "SD card almost full")" "$(tx "La partición raíz está al ${pct}%." "The root partition is at ${pct}%.")"

backups=0; systemctl is-enabled --quiet pi-backup.timer 2>/dev/null && backups=1
# With x-systemd.automount, `mountpoint` says yes even with the disk missing, and then df hangs
# until the service timeout kills the run. So: try to mount it (with a limit) and require a real
# filesystem, not just the automount one.
ssd_mounted() {
    timeout 10 ls /mnt/ssd/ >/dev/null 2>&1 && awk '$2 == "/mnt/ssd" && $3 != "autofs" { f = 1 } END { exit !f }' /proc/mounts
}
SD_BACKUPS=/var/lib/pi-backup     # pi-backup.sh writes here while the SSD is not available
dated() { find "$@" -mindepth 1 -maxdepth 1 -type d -name '20??????-??????' 2>/dev/null; }
ssd_ok=0
if ssd_mounted; then
    ssd_ok=1
    [ -n "$(dated "$SD_BACKUPS")" ] && timeout 30 /usr/local/bin/pi-backup.sh --move
    pct=$(df --output=pcent /mnt/ssd | tail -1 | tr -dc '0-9')
    ok=1; [ "${pct:-0}" -ge "$DISK_MAX" ] && ok=0
    check disk-ssd "$ok" "$(tx "SSD casi lleno" "SSD almost full")" "$(tx "El SSD está al ${pct}%." "The SSD is at ${pct}%.")"
elif [ "$backups" = 1 ] || grep -qs "[[:space:]]/mnt/ssd[[:space:]]" /etc/fstab; then
    check disk-ssd 0 "$(tx "SSD no montado" "SSD not mounted")" "$(tx "/mnt/ssd no está montado." "/mnt/ssd is not mounted.")"
fi

if [ "$backups" = 1 ]; then
    roots=("$SD_BACKUPS"); [ "$ssd_ok" = 1 ] && roots+=(/mnt/ssd/backups)
    ok=0; [ -n "$(find "${roots[@]}" -mindepth 1 -maxdepth 1 -type d -name '20??????-??????' -mmin -3000 2>/dev/null)" ] && ok=1
    # With no copy to look at: only required with the SSD present and after 2 days of uptime
    if [ "$ok" = 0 ] && [ -z "$(dated "${roots[@]}")" ]; then
        { [ "$ssd_ok" = 0 ] || [ "$(cut -d. -f1 /proc/uptime)" -lt 172800 ]; } && ok=1
    fi
    check backup "$ok" "$(tx "Respaldo atrasado" "Backup overdue")" "$(tx "No hay un respaldo de las últimas 50 horas." "There is no backup from the last 50 hours.")"
fi

# --- Reboot detected ---------------------------------------------------------
# pi-bootlog runs before the clock is synced (no RTC: it starts from the last saved hour), so the
# boot time is recalculated here, once there is internet and therefore time sync.
if [ -s "$BOOTS" ] && [ "$inet_ok" = 1 ] && [ "$(cut -d. -f1 /proc/uptime)" -ge 180 ]; then
    last=$(tail -n1 "$BOOTS")
    ep=${last%% *}
    done_ep=$(cat "$BOOT_MARK" 2>/dev/null)
    if [ -z "$done_ep" ]; then
        echo "$ep" > "$BOOT_MARK"          # first run: just record it
    elif [ "$ep" != "$done_ep" ]; then
        real_ep=$(( $(date +%s) - $(cut -d. -f1 /proc/uptime) ))
        if [ $((real_ep - ep)) -gt 60 ]; then
            ep=$real_ep
            sed -i "\$s/^[0-9]* [^ ]*/$ep $(date -d "@$ep" '+%F_%T')/" "$BOOTS"
            last=$(tail -n1 "$BOOTS")
        fi
        boot_time=$(date -d "@$ep" '+%H:%M')
        cause="$(tx "corte de luz, reinicio manual o botón" "power cut, manual reboot or button")"
        case "$last" in *"wdt=0 "*) ;; *"wdt=-"*) ;; *) cause="$(tx "reinicio forzado por el watchdog de hardware" "forced reboot by the hardware watchdog")" ;; esac
        if [ -s "$RESCUE_REASON" ]; then
            cause="$(tx "reinicio de rescate automático" "automatic rescue reboot") ($(cat "$RESCUE_REASON"))"
            rm -f "$RESCUE_REASON"
        fi
        "$NOTIFY" "🔄 $(tx "El Pi se reinició" "The Pi rebooted")" "$(tx "Arrancó a las ${boot_time}. Causa probable: ${cause}. Detalle" "Booted at ${boot_time}. Likely cause: ${cause}. Detail"): ${last#* }" default arrows_counterclockwise && echo "$ep" > "$BOOT_MARK"
    fi
fi
exit 0
