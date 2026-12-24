#!/bin/bash
# Called by pam_exec when an SSH session opens. Sends an ntfy alert when any user logs in from
# an IP outside the LAN and Tailscale, or when one of the SSH_NOTIFY_USERS logs in
# (space-separated list in /etc/pi-alert.env, e.g. an automated agent).
# Enable with the line:  session optional pam_exec.so quiet /usr/local/bin/pi-ssh-notify.sh
# in /etc/pam.d/sshd (optional: if it fails, the login is not affected).
# Message language: PI_LANG=es|en in /etc/pi-lang.env (default es).
[ "${PAM_TYPE:-}" = "open_session" ] || exit 0
if [ -z "${PI_LANG:-}" ] && [ -f /etc/pi-lang.env ]; then . /etc/pi-lang.env; fi
tx() { if [ "${PI_LANG:-es}" = en ]; then printf '%s' "$2"; else printf '%s' "$1"; fi; }   # tx "español" "english"
# shellcheck disable=SC1091
[ -f /etc/pi-alert.env ] && . /etc/pi-alert.env
WHO="${PAM_USER:-?}"
FROM="${PAM_RHOST:-local}"

trusted=0
case "$FROM" in
    192.168.*|10.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*|127.*|100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*|local|"") trusted=1 ;;
esac
watched=0
case " ${SSH_NOTIFY_USERS:-} " in *" $WHO "*) watched=1 ;; esac

if [ "$watched" = 1 ] || [ "$trusted" = 0 ]; then
    [ "$FROM" = "127.0.0.1" ] && FROM="$(tx "Tailscale (llega como 127.0.0.1)" "Tailscale (shows up as 127.0.0.1)")"
    ( /usr/local/bin/pi-notify.sh "🔑 SSH: $WHO $(tx "desde" "from") $FROM" "$(tx "Sesión abierta en $(hostname) a las $(date +%H:%M)." "Session opened on $(hostname) at $(date +%H:%M).")" low key ) >/dev/null 2>&1 &
fi
exit 0
