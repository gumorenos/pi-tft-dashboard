#!/bin/bash
# TFT dashboard installer. Usage: sudo ./install.sh [--lang es|en] [--backup] [--bootlog] [--watchdog] [--all]
#   (no options)    dashboard + service
#   --lang es|en    language of the screen and script messages (asked if not given; default es)
#   --backup        daily backup to /mnt/ssd/backups (systemd timer)
#   --bootlog       boot record in /var/lib/dashboard/boots.log
#   --watchdog      hardware watchdog through systemd (safe: no service checks)
#   --alerts        ntfy push alerts (monitor every minute; needs --bootlog to report reboots)
#   --journal       systemd journal on disk (/var/log is tmpfs on DietPi); active after a reboot
set -euo pipefail

tx() { if [ "${PI_LANG:-es}" = en ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }   # tx "español" "english"

[ "$(id -u)" -eq 0 ] || { echo "Ejecuta como root / Run as root: sudo $0" >&2; exit 1; }
cd "$(dirname "$0")"

BACKUP=0; BOOTLOG=0; WATCHDOG=0; ALERTS=0; JOURNAL=0; LANG_ARG=""
while [ $# -gt 0 ]; do
    case "$1" in
        --lang) LANG_ARG="${2:-}"; [ $# -gt 1 ] && shift ;;
        --lang=*) LANG_ARG="${1#--lang=}" ;;
        --backup) BACKUP=1 ;;
        --bootlog) BOOTLOG=1 ;;
        --watchdog) WATCHDOG=1 ;;
        --alerts) ALERTS=1 ;;
        --journal) JOURNAL=1 ;;
        --all) BACKUP=1; BOOTLOG=1; WATCHDOG=1; ALERTS=1; JOURNAL=1 ;;
        *) echo "Opción desconocida / Unknown option: $1" >&2; exit 1 ;;
    esac
    shift
done

# Language: --lang, else the one already saved, else ask (only on a terminal), else Spanish
if [ -z "$LANG_ARG" ] && [ -f /etc/pi-lang.env ]; then
    . /etc/pi-lang.env
    LANG_ARG="${PI_LANG:-}"
fi
if [ -z "$LANG_ARG" ] && [ -t 0 ]; then
    read -rp "Idioma / Language [es/en] (es): " LANG_ARG
fi
case "${LANG_ARG:-es}" in
    es|en) PI_LANG="${LANG_ARG:-es}" ;;
    *) echo "Idioma no válido / Invalid language: $LANG_ARG (es | en)" >&2; exit 1 ;;
esac
export PI_LANG
printf 'PI_LANG=%s\n' "$PI_LANG" > /etc/pi-lang.env
chmod 644 /etc/pi-lang.env

echo "== $(tx "Dependencias" "Dependencies")"
apt-get install -y python3-pil python3-psutil python3-evdev python3-numpy fonts-dejavu-core

echo "== Dashboard"
install -m 755 dashboard.py /root/dashboard.py
if [ ! -f /etc/dashboard.env ]; then
    install -m 600 -o root -g root dashboard.env.example /etc/dashboard.env
    echo "   $(tx "Creado /etc/dashboard.env: edítalo con tus claves y luego: systemctl restart dashboard" "Created /etc/dashboard.env: add your keys, then: systemctl restart dashboard")"
fi
install -m 644 dashboard.service.example /etc/systemd/system/dashboard.service

if [ "$BOOTLOG" -eq 1 ]; then
    echo "== $(tx "Registro de arranques" "Boot record")"
    install -m 755 scripts/pi-bootlog.sh /usr/local/bin/pi-bootlog.sh
    install -m 644 systemd/pi-bootlog.service /etc/systemd/system/pi-bootlog.service
    systemctl daemon-reload
    systemctl enable pi-bootlog.service
fi

if [ "$BACKUP" -eq 1 ]; then
    echo "== $(tx "Respaldo diario" "Daily backup")"
    apt-get install -y age git
    # pi-backup-push.sh does nothing until /etc/pi-backup.env exists
    install -m 755 scripts/pi-backup.sh scripts/pi-backup-push.sh scripts/pi-notify.sh /usr/local/bin/
    install -m 644 systemd/pi-backup.service systemd/pi-backup.timer /etc/systemd/system/
    systemctl daemon-reload
    systemctl enable --now pi-backup.timer
fi

if [ "$ALERTS" -eq 1 ]; then
    echo "== $(tx "Alertas ntfy" "ntfy alerts")"
    apt-get install -y bind9-dnsutils curl iputils-ping cron
    install -m 755 scripts/pi-notify.sh scripts/pi-monitor.sh scripts/pi-resilience.sh scripts/pi-ssh-notify.sh /usr/local/bin/
    # Restarts failed services every 2 minutes (skipped if root's crontab already runs it)
    crontab -l 2>/dev/null | grep -q pi-resilience || \
        echo '*/2 * * * * root /usr/local/bin/pi-resilience.sh' > /etc/cron.d/pi-resilience
    install -m 644 systemd/pi-monitor.service systemd/pi-monitor.timer /etc/systemd/system/
    if [ ! -f /etc/pi-alert.env ]; then
        install -m 600 -o root -g root pi-alert.env.example /etc/pi-alert.env
        sed -i "s/^NTFY_TOPIC=.*/NTFY_TOPIC=pi-alert-$(openssl rand -hex 12)/" /etc/pi-alert.env
        echo "   $(tx "Tema generado en /etc/pi-alert.env. Suscríbete a él en la app ntfy:" "Topic generated in /etc/pi-alert.env. Subscribe to it in the ntfy app:")"
        grep '^NTFY_TOPIC=' /etc/pi-alert.env
    fi
    systemctl daemon-reload
    systemctl enable --now pi-monitor.timer
    /usr/local/bin/pi-notify.sh "$(tx "Alertas activadas" "Alerts enabled")" "$(tx "El monitor del Pi está funcionando." "The Pi monitor is running.")" default white_check_mark \
        || echo "   $(tx "(no se pudo enviar el aviso de prueba)" "(the test alert could not be sent)")"
    echo "   $(tx "Aviso de sesiones SSH (opcional): añade a /etc/pam.d/sshd la línea" "SSH login alerts (optional): add this line to /etc/pam.d/sshd"):"
    echo "   session optional pam_exec.so quiet /usr/local/bin/pi-ssh-notify.sh"
fi

if [ "$JOURNAL" -eq 1 ]; then
    echo "== $(tx "Journal persistente" "Persistent journal")"
    # /var/log is tmpfs on DietPi: the journal lives in /var/lib/journal-disk and /var/log/journal is
    # a symlink to it. Not a bind mount: DietPi's hourly log clearing empties every file under
    # /var/log, mounts included, but it does not follow symlinks.
    mkdir -p /var/lib/journal-disk /etc/systemd/journald.conf.d
    install -m 644 systemd/journald-persistente.conf /etc/systemd/journald.conf.d/50-persistente.conf
    install -m 644 systemd/journal-disk-link.service /etc/systemd/system/journal-disk-link.service
    # Earlier versions used a bind mount: remove it
    sed -i '\# /var/log/journal #d' /etc/fstab
    systemctl daemon-reload
    systemctl enable journal-disk-link.service
    echo "   $(tx "Se activa en el próximo reinicio (journalctl --list-boots mostrará los arranques anteriores)." "Active after the next reboot (journalctl --list-boots will show previous boots).")"
fi

if [ "$WATCHDOG" -eq 1 ]; then
    echo "== $(tx "Watchdog de hardware (systemd)" "Hardware watchdog (systemd)")"
    grep -q '^dtparam=watchdog=on' /boot/firmware/config.txt 2>/dev/null || echo 'dtparam=watchdog=on' >> /boot/firmware/config.txt
    # Avoids two processes using /dev/watchdog
    systemctl disable --now watchdog.service 2>/dev/null || true
    mkdir -p /etc/systemd/system.conf.d
    install -m 644 systemd/watchdog.conf /etc/systemd/system.conf.d/watchdog.conf
    systemctl daemon-reexec
fi

systemctl daemon-reload
systemctl enable dashboard
echo "$(tx "Listo. Inicia con: systemctl restart dashboard   (logs: journalctl -u dashboard -f)" "Done. Start it with: systemctl restart dashboard   (logs: journalctl -u dashboard -f)")"
