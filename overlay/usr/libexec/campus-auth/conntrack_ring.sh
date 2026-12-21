#!/bin/sh
# Persistent conntrack EVENT ring logger (no packet capture, no NSS offload change).
#
# Why events, not packets: on this QSDK/NSS router AF_PACKET sees 0 packets and
# nft log requires permanently disabling hardware offload. `conntrack -E` is
# emitted by netfilter itself and is visible even with offload enabled, so it
# gives us connection-level evidence (NEW/DESTROY, transport state, vdial egress
# mapping, packets/bytes counters) at essentially zero cost.
#
# Output line format (local time + raw conntrack event with epoch timestamp):
#   2026-12-21T18:52:03+0800 [1797850785.515727] [DESTROY] tcp 6 60 CLOSE_WAIT ...
#
# Ring: append to /tmp/conntrack_ring.log; when it exceeds MAXKB, copytruncate
# into .1/.2. procd restarts us if conntrack -E dies (respawn in init script).
LOG=/tmp/conntrack_ring.log
KEEP=2
MAXKB=2048
FILTER_IP="$(uci -q get campus_auth.ring_watch_ip 2>/dev/null)"
[ -n "$FILTER_IP" ] || FILTER_IP="YOUR_WATCH_LAN_IP"

rotate() {
    sz=$(wc -c < "$LOG" 2>/dev/null || echo 0)
    case "$sz" in ''|*[!0-9]*) sz=0 ;; esac
    [ "$sz" -gt $(( MAXKB * 1024 )) ] || return 0
    i=$(( KEEP - 1 ))
    while [ "$i" -ge 1 ]; do
        [ -f "$LOG.$i" ] && mv -f "$LOG.$i" "$LOG.$((i + 1))"
        i=$(( i - 1 ))
    done
    cp "$LOG" "$LOG.1" 2>/dev/null || return 0
    : > "$LOG"
    logger -t conntrack-ring "rotated $LOG (${sz} bytes) -> $LOG.1"
}

n=0
# Filter happens BEFORE any fork: only watched-host events get a date + write.
# This keeps the cost proportional to one device's traffic, not all LAN traffic.
conntrack -E -e NEW,DESTROY -o timestamp 2>/dev/null | while IFS= read -r line; do
    case "$line" in
        *"$FILTER_IP"*)
            ts=$(date '+%Y-%m-%dT%H:%M:%S%z')
            printf '%s %s\n' "$ts" "$line" >> "$LOG"
            n=$(( n + 1 ))
            [ $(( n % 50 )) -eq 0 ] && rotate
            ;;
    esac
done
