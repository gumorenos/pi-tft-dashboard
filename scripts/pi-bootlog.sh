#!/bin/bash
# Records every boot in /var/lib/dashboard/boots.log (on disk, survives reboots).
# /var/log is tmpfs on DietPi, so journalctl only sees the current boot.
# Format: epoch date wdt=<bootstatus> throttled=<flags>
# wdt other than 0 = the last reboot was caused by the hardware watchdog.
LOG=/var/lib/dashboard/boots.log
mkdir -p "$(dirname "$LOG")"
WDT=$(cat /sys/class/watchdog/watchdog0/bootstatus 2>/dev/null || echo "-")
THR=$(vcgencmd get_throttled 2>/dev/null | cut -d= -f2)
echo "$(date +%s) $(date '+%F_%T') wdt=${WDT} throttled=${THR:--}" >> "$LOG"
tail -n 200 "$LOG" > "$LOG.tmp" && mv -f "$LOG.tmp" "$LOG"
