#!/bin/bash
# Daily backup of the Pi's configuration to the SSD.
# Saves: Pi-hole teleporter, configuration files and package list.
# Optional variables: BACKUP_DIR (default /mnt/ssd/backups), BACKUP_KEEP (14).
# Message language: PI_LANG=es|en in /etc/pi-lang.env (default es).
set -u
if [ -z "${PI_LANG:-}" ] && [ -f /etc/pi-lang.env ]; then . /etc/pi-lang.env; fi
tx() { if [ "${PI_LANG:-es}" = en ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }   # tx "español" "english"

DEST_ROOT="${BACKUP_DIR:-/mnt/ssd/backups}"
KEEP="${BACKUP_KEEP:-14}"
LOG="$DEST_ROOT/backup.log"          # on the SSD: /var/log is tmpfs and is lost on reboot
STAMP="$(date +%Y%m%d-%H%M%S)"
DIR="$DEST_ROOT/$STAMP"

# With x-systemd.automount, `mountpoint` says yes even with the disk missing: try to mount it and
# require a real filesystem. backup.log lives on the SSD, so the failure is reported by ntfy.
ssd_mounted() {
    timeout 10 ls /mnt/ssd/ >/dev/null 2>&1 && awk '$2 == "/mnt/ssd" && $3 != "autofs" { f = 1 } END { exit !f }' /proc/mounts
}
if ! ssd_mounted; then
    echo "$(date '+%F %T') ERROR: $(tx "el SSD no está montado, se cancela" "the SSD is not mounted, aborting")" >&2
    [ -x /usr/local/bin/pi-notify.sh ] && /usr/local/bin/pi-notify.sh "⚠️ $(tx "Falló el respaldo" "Backup failed")" \
        "$(tx "El SSD no está montado: hoy no hay respaldo." "The SSD is not mounted: no backup today.")" high warning
    exit 1
fi

umask 077
mkdir -p "$DIR" || exit 1
log() { echo "$(date '+%F %T') $*" >> "$LOG"; }
if [ -f "$LOG" ] && [ "$(stat -c%s "$LOG")" -gt 200000 ]; then mv -f "$LOG" "$LOG.old"; fi

FAIL=0
# The word ERROR in a log line is read by the dashboard: keep it in both languages.

# 1) Pi-hole (settings, lists, DHCP, local DNS records)
if ! ( cd "$DIR" && pihole-FTL --teleporter >/dev/null 2>&1 ) || ! ls "$DIR"/*teleporter*.zip >/dev/null 2>&1; then
    log "ERROR: $(tx "teleporter de Pi-hole falló" "Pi-hole teleporter failed")"; FAIL=1
fi

# 2) System and service configuration (only what exists)
CANDIDATES=(
    /root/dashboard.py
    /etc/dashboard.env
    /etc/pi-lang.env
    /etc/pi-alert.env
    /etc/pi-backup.env
    /etc/pi-backup.age.pub
    /etc/nanobot-ui.env
    /etc/systemd/system/dashboard.service
    /etc/systemd/system/pi-monitor.service
    /etc/systemd/system/pi-monitor.timer
    /etc/systemd/system/pi-backup.service
    /etc/systemd/system/pi-backup.timer
    /etc/systemd/system/pi-bootlog.service
    /etc/systemd/system/journal-disk-link.service
    /etc/systemd/system.conf.d
    /etc/watchdog.conf
    /etc/rc.local
    /boot/firmware/config.txt
    /etc/minidlna.conf
    /etc/unbound/unbound.conf.d
    /etc/ssh/sshd_config.d
    /root/.ssh/authorized_keys
    /usr/local/bin
    /var/lib/dashboard
    /home/dietpi/.nanobot/config.json
    /home/dietpi/.nanobot/.env
    /home/dietpi/.nanobot/workspace
    /home/dietpi/nanobot-ui/main.py
    /home/dietpi/nanobot-ui/static
    /home/dietpi/pi-tools
    /mnt/dietpi_userdata/syncthing/config.xml
    /mnt/dietpi_userdata/syncthing/cert.pem
    /mnt/dietpi_userdata/syncthing/key.pem
)
REL=()
for f in "${CANDIDATES[@]}"; do [ -e "$f" ] && REL+=("${f#/}"); done
if ! tar -czf "$DIR/config.tar.gz" -C / "${REL[@]}" 2>>"$LOG"; then
    log "ERROR: $(tx "tar de configuración falló" "configuration tar failed")"; FAIL=1
fi

crontab -l > "$DIR/root.crontab" 2>/dev/null
dpkg --get-selections > "$DIR/paquetes.txt" 2>/dev/null
{ hostname; uname -a; pihole -v 2>/dev/null; ip -br addr; } > "$DIR/sistema.txt" 2>&1

# 3) Rotation: keep only the latest $KEEP copies
find "$DEST_ROOT" -mindepth 1 -maxdepth 1 -type d -name '20??????-??????' | sort | head -n -"$KEEP" | xargs -r rm -rf

if [ "$FAIL" -eq 0 ]; then
    log "OK $STAMP ($(du -sh "$DIR" | cut -f1))"
    # Encrypted off-site copy (optional: requires /etc/pi-backup.env)
    if [ -f /etc/pi-backup.env ] && [ -x /usr/local/bin/pi-backup-push.sh ]; then
        /usr/local/bin/pi-backup-push.sh || /usr/local/bin/pi-notify.sh "⚠️ $(tx "Respaldo no subido a GitHub" "Backup not uploaded to GitHub")" \
            "$(tx "El respaldo local está bien, pero falló la subida cifrada. Revisa $LOG." "The local backup is fine, but the encrypted upload failed. Check $LOG.")" high warning
    fi
    exit 0
fi
# Renamed so that neither the dashboard, the monitor, the upload nor the rotation count it
mv "$DIR" "$DIR.failed"
log "ERROR: $(tx "FALLÓ" "FAILED") $STAMP"
find "$DEST_ROOT" -mindepth 1 -maxdepth 1 -type d -name '20??????-??????.failed' | sort | head -n -3 | xargs -r rm -rf
[ -x /usr/local/bin/pi-notify.sh ] && /usr/local/bin/pi-notify.sh "⚠️ $(tx "Falló el respaldo" "Backup failed")" \
    "$(tx "El respaldo de hoy no se completó. Revisa $LOG." "Today's backup did not complete. Check $LOG.")" high warning
exit 1
