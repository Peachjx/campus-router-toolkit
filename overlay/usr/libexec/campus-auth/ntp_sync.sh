#!/bin/sh
# Router self time-sync for a campus network that BLOCKS outbound UDP/123.
#
# Strategy: fetch an accurate wall-clock time from the HTTP "Date:" response
# header over TCP via a vdial egress (physical WAN HTTP is intercepted by the
# campus portal and has no Date header). Apply with `date -s` only when the
# offset exceeds a threshold. This is a one-shot sync; the sysntpd daemon
# remains responsible for continuous NTP serving to LAN (which our CAMPUS_NTP
# hijack redirects to). Does not touch ip rule / routes / vdial / CE affinity.
#
# Actions:  once   - sync now (one shot)
#           boot   - wait for network/DNS then sync (from hotplug, background)
#           cron   - periodic sync, rate-limited (hourly)
#           status - show last result

LOG=/tmp/ntp_sync.log
STATE=/tmp/ntp_sync.state
LOCK=/tmp/ntp_sync.lock

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null; }

# Pick a live vdial egress IP from the vdial interfaces (no hardcoded campus IP)
pick_egress() {
    for ifc in vdial6 vdial5 vdial4 vdial3 vdial2 vdial1; do
        addr=$(ip -4 -o addr show dev "$ifc" 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
        [ -n "$addr" ] && { echo "$addr"; return 0; }
    done
    return 1
}

# Get epoch seconds from an HTTP Date header via a vdial egress.
http_time() {
    eg=$1
    for host in www.qq.com www.baidu.com www.microsoft.com; do
        hdr=$(curl -sI --max-time 8 --interface "$eg" "http://$host" 2>/dev/null | grep -i '^Date:' | head -1)
        [ -n "$hdr" ] || continue
        date_str=$(echo "$hdr" | sed 's/^[Dd]ate:[[:space:]]*//' | tr -d '\r')
        ep=$(python3 -c '
import sys,email.utils,time
try:
    print(int(email.utils.parsedate_to_datetime(sys.argv[1]).timestamp()))
except Exception:
    sys.exit(1)
' "$date_str" 2>/dev/null) || continue
        [ -n "$ep" ] && { echo "$ep"; return 0; }
    done
    return 1
}

do_sync() {
    exec 9>"$LOCK"
    flock -n 9 || { log "skip (another sync running)"; return 0; }
    eg=$(pick_egress) || { log "FAIL: no vdial egress found"; return 1; }
    remote=$(http_time "$eg") || { log "FAIL: no HTTP Date via $eg"; return 1; }
    now=$(date '+%s')
    diff=$((remote - now))
    adiff=${diff#-}; [ -z "$adiff" ] && adiff=0
    if [ "$adiff" -le 2 ]; then
        echo "$(date '+%s') in-sync drift=${diff}s egress=$eg" > "$STATE"
        log "OK in-sync (drift ${diff}s) via $eg"
        return 0
    fi
    # Set clock: date -s @epoch. Retry to confirm.
    date -s "@$remote" >/dev/null 2>&1
    new=$(date '+%s')
    residual=$((remote - new))
    echo "$(date '+%s') SET drift=${diff}s residual=${residual}s egress=$eg" > "$STATE"
    log "SET clock drift=${diff}s -> residual=${residual}s via $eg"
    return 0
}

case "${1:-once}" in
    once) do_sync ;;
    boot)
        # Wait for WAN/LAN up AND a real ping to the internet THROUGH a vdial
        # egress before syncing. The physical WAN has no campus auth and drops
        # all external ICMP/HTTP (fake portal 200), so default-route pings/DNS
        # would falsely report "online". Only a successful vdial ping proves
        # the authenticated egress is usable -> no false time sync.
        i=0
        ready=0
        while [ $i -lt 36 ]; do   # up to ~3 min (3s interval)
            eg=$(pick_egress 2>/dev/null)
            if [ -n "$eg" ] && ping -c 1 -W 2 -I "$eg" 223.5.5.5 >/dev/null 2>&1; then
                ready=1; break
            fi
            i=$((i+1)); sleep 3
        done
        if [ "$ready" -ne 1 ]; then
            log "boot: no vdial egress reached internet (skip sync, will retry next hour)"
            exit 0
        fi
        do_sync
        ;;
    cron)
        last=0
        [ -f "$STATE" ] && last=$(awk '{print $1}' "$STATE" 2>/dev/null)
        now=$(date '+%s')
        if [ -n "$last" ] && [ $((now-last)) -lt 3300 ]; then exit 0; fi
        do_sync
        ;;
    status)
        echo "last: $(cat "$STATE" 2>/dev/null || echo never)"
        tail -5 "$LOG" 2>/dev/null
        ;;
    *) echo "usage: $0 {once|boot|cron|status}"; exit 1 ;;
esac
exit 0
