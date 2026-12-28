#!/bin/bash
# Daily backup of the Pi's configuration to the SSD (to the SD card while the SSD is not available).
# Saves: Pi-hole teleporter, configuration files and package list.
# Optional variables: BACKUP_DIR (default /mnt/ssd/backups), BACKUP_SD_DIR (/var/lib/pi-backup),
# BACKUP_KEEP (14). `pi-backup.sh --move` only moves pending SD copies to the SSD.
# Message language: PI_LANG=es|en in /etc/pi-lang.env (default es).
set -u
if [ -z "${PI_LANG:-}" ] && [ -f /etc/pi-lang.env ]; then . /etc/pi-lang.env; fi
tx() { if [ "${PI_LANG:-es}" = en ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }   # tx "español" "english"

SSD_MOUNT="${BACKUP_SSD_MOUNT:-/mnt/ssd}"
SSD_ROOT="${BACKUP_DIR:-$SSD_MOUNT/backups}"
SD_ROOT="${BACKUP_SD_DIR:-/var/lib/pi-backup}"      # used while the SSD is not available
NOTIFY="${BACKUP_NOTIFY:-/usr/local/bin/pi-notify.sh}"
PUSH="${BACKUP_PUSH:-/usr/local/bin/pi-backup-push.sh}"
KEEP="${BACKUP_KEEP:-14}"
STAMP="$(date +%Y%m%d-%H%M%S)"

# With x-systemd.automount, `mountpoint` says yes even with the disk missing: try to mount it and
# require a real filesystem (and that it can be written).
ssd_usable() {
    timeout 10 ls "$SSD_MOUNT/" >/dev/null 2>&1 \
        && awk -v m="$SSD_MOUNT" '$2 == m && $3 != "autofs" { f = 1 } END { exit !f }' /proc/mounts \
        && mkdir -p "$SSD_ROOT" 2>/dev/null && touch "$SSD_ROOT/.write-test" 2>/dev/null
}
rotate() {
    find "$1" -mindepth 1 -maxdepth 1 -type d -name '20??????-??????' | sort | head -n -"$KEEP" | xargs -r rm -rf
}
# Moves to the SSD the backups that had to be left on the SD card
move_pending() {
    local d name moved=0
    for d in "$SD_ROOT"/20??????-??????; do
        [ -d "$d" ] || continue
        name=$(basename "$d")
        rm -rf "$SSD_ROOT/.moving"
        cp -a "$d" "$SSD_ROOT/.moving" && mv "$SSD_ROOT/.moving" "$SSD_ROOT/$name" && rm -rf "$d" && moved=$((moved + 1))
    done
    [ "$moved" -gt 0 ] || return 0
    [ -f "$SD_ROOT/backup.log" ] && cat "$SD_ROOT/backup.log" >> "$SSD_ROOT/backup.log" && rm -f "$SD_ROOT/backup.log"
    echo "$(date '+%F %T') $(tx "$moved respaldo(s) movido(s) de la SD al SSD" "$moved backup(s) moved from the SD card to the SSD")" >> "$SSD_ROOT/backup.log"
    rotate "$SSD_ROOT"
}

umask 077
exec 9>"${BACKUP_LOCK:-/run/pi-backup.lock}"
if [ "${1:-}" = --move ]; then          # called by pi-monitor.sh when the SSD is back
    flock -n 9 || exit 0
    ssd_usable && move_pending
    exit 0
fi
flock -w 300 9 || exit 1

if ssd_usable; then
    DEST_ROOT="$SSD_ROOT"
    move_pending
else
    DEST_ROOT="$SD_ROOT"
    mkdir -p "$DEST_ROOT" || exit 1
fi
LOG="$DEST_ROOT/backup.log"          # not in /var/log: it is tmpfs and is lost on reboot
DIR="$DEST_ROOT/$STAMP"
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
    /etc/systemd/system/otterwiki.service
    /etc/lighttpd/conf-enabled/50-wiki.conf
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

# Otterwiki, if installed with its data in /var/lib/otterwiki: pages and settings, plus a consistent
# copy of the database (users) taken through SQLite's backup API
WIKI="${BACKUP_WIKI_DIR:-/var/lib/otterwiki}"
if [ -d "$WIKI" ]; then
    if ! tar -czf "$DIR/wiki.tar.gz" -C "$WIKI" --exclude=./otterwiki.sqlite --exclude=./.gunicorn . 2>>"$LOG"; then
        log "ERROR: $(tx "tar de la wiki falló" "wiki tar failed")"; FAIL=1
    fi
    if [ -f "$WIKI/otterwiki.sqlite" ] && ! python3 -c 'import sqlite3, sys
src = sqlite3.connect("file:%s?mode=ro" % sys.argv[1], uri=True)
dst = sqlite3.connect(sys.argv[2])
src.backup(dst)' "$WIKI/otterwiki.sqlite" "$DIR/wiki.sqlite" 2>>"$LOG"; then
        log "ERROR: $(tx "copia de la base de la wiki falló" "wiki database copy failed")"; FAIL=1
    fi
fi

crontab -l > "$DIR/root.crontab" 2>/dev/null
dpkg --get-selections > "$DIR/paquetes.txt" 2>/dev/null
{ hostname; uname -a; pihole -v 2>/dev/null; ip -br addr; } > "$DIR/sistema.txt" 2>&1

# 3) Rotation: keep only the latest $KEEP copies
rotate "$DEST_ROOT"

if [ "$FAIL" -eq 0 ]; then
    log "OK $STAMP ($(du -sh "$DIR" | cut -f1))"
    # Encrypted off-site copy (optional: requires /etc/pi-backup.env)
    if [ "$DEST_ROOT" = "$SD_ROOT" ] && [ -x "$NOTIFY" ]; then
        "$NOTIFY" "ℹ️ $(tx "Respaldo guardado en la SD" "Backup saved on the SD card")" \
            "$(tx "El SSD no está disponible; se moverá a él cuando vuelva." "The SSD is not available; it will be moved there when it is back.")" default floppy_disk
    fi
    if { [ -f /etc/pi-backup.env ] || [ -n "${BACKUP_PUSH:-}" ]; } && [ -x "$PUSH" ]; then
        BACKUP_DIR="$DEST_ROOT" "$PUSH" || "$NOTIFY" "⚠️ $(tx "Respaldo no subido a GitHub" "Backup not uploaded to GitHub")" \
            "$(tx "El respaldo local está bien, pero falló la subida cifrada. Revisa $LOG." "The local backup is fine, but the encrypted upload failed. Check $LOG.")" high warning
    fi
    exit 0
fi
# Renamed so that neither the dashboard, the monitor, the upload nor the rotation count it
mv "$DIR" "$DIR.failed"
log "ERROR: $(tx "FALLÓ" "FAILED") $STAMP"
find "$DEST_ROOT" -mindepth 1 -maxdepth 1 -type d -name '20??????-??????.failed' | sort | head -n -3 | xargs -r rm -rf
[ -x "$NOTIFY" ] && "$NOTIFY" "⚠️ $(tx "Falló el respaldo" "Backup failed")" \
    "$(tx "El respaldo de hoy no se completó. Revisa $LOG." "Today's backup did not complete. Check $LOG.")" high warning
exit 1
