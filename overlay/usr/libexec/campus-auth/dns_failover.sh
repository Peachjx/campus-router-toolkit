#!/bin/sh
# dns_failover.sh — keep DNS resolution healthy across campus vdial egresses.
#
# Problem: campus blocks public UDP DNS (8.8.8.8 etc). Only the campus DNS
# 211.80.233.7 works, reachable via the physical WAN and every authenticated
# vdial egress. If the default route's DNS path fails (WAN down / not
# authenticated / captive), all clients lose name resolution even though
# vdial egresses are healthy.
#
# Strategy (idempotent, safe every minute from cron):
#  1. Ensure dnsmasq upstream server is exactly the healthy campus DNS
#     (overrides resolv.conf.auto which mixes in dead 8.8.8.8). allservers=0.
#  2. Probe DNS from the default path. If OK -> no mark rule (normal path).
#  3. If default fails, probe each online vdial egress (bind source IP) and
#     pick the first healthy one; steer router-originated DNS (udp dport 53)
#     to that egress via fwmark + ip rule. Re-evaluated every run.
#  4. Never touch egress allocation (ip rule from LAN-IP lookup table) or UA3F.

CAMPUS_DNS="${CAMPUS_DNS:-211.80.233.7}"
MARK=0x53
PREF=500
TABLE=""
STATE=/tmp/multidial/dns_failover.state
LOG=/tmp/dns_failover.log

log() { echo "$(date '+%F %T') $*" >> "$LOG" 2>/dev/null; }

# --- 1. ensure dnsmasq upstream = campus DNS only (no dead public servers) ---
DSEC=$(uci show dhcp 2>/dev/null | sed -n 's/^\(dhcp\.[^.]*\)=dnsmasq.*/\1/p' | head -1)
[ -n "$DSEC" ] || exit 0
_cur=$(uci get "$DSEC.server" 2>/dev/null | head -1)
if [ "$_cur" != "$CAMPUS_DNS" ]; then
    uci -q delete "$DSEC.server"
    uci add_list "$DSEC.server=$CAMPUS_DNS" 2>/dev/null
    uci set "$DSEC.allservers=0" 2>/dev/null
    uci commit dhcp 2>/dev/null
    /etc/init.d/dnsmasq restart >/dev/null 2>&1
    log "set dnsmasq server=$CAMPUS_DNS allservers=0"
fi

# --- probe helper: DNS query bound to optional source IP ---
probe_dns() {
    _src="$1"
    python3 - "$_src" "$CAMPUS_DNS" <<'PY' 2>/dev/null
import socket,sys
src=sys.argv[1]; dns=sys.argv[2]
pkt=b'\x12\x34\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00\x05baidu\x03com\x00\x00\x01\x00\x01'
try:
    s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); s.settimeout(2.5)
    if src!='0.0.0.0': s.bind((src,0))
    s.sendto(pkt,(dns,53)); d,_=s.recvfrom(2048); s.close()
    sys.exit(0 if len(d)>12 else 1)
except Exception:
    try:s.close()
    except:pass
    sys.exit(1)
PY
}

# --- clear any prior steering rule ---
clear_steer() {
    ip rule del fwmark "$MARK" lookup "$1" pref "$PREF" 2>/dev/null
    nft delete table inet DNS_FAILOVER 2>/dev/null
}

# --- 2. probe default path ---
if probe_dns 0.0.0.0; then
    # default healthy: ensure no stale steering
    if [ -f "$STATE" ] && [ -s "$STATE" ]; then
        clear_steer "$(cat "$STATE" 2>/dev/null)"
        : > "$STATE"
        log "default DNS healthy, cleared steering"
    fi
    exit 0
fi

# --- 3. default failed: find a healthy vdial egress ---
log "default DNS failed, probing vdial egresses"
OLD=$(cat "$STATE" 2>/dev/null)
[ -n "$OLD" ] && clear_steer "$OLD"

for i in 1 2 3 4 5 6; do
    VIP=$(ip -4 -o addr show dev "vdial$i" 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
    [ -z "$VIP" ] && continue
    TBL=$((230 + i))
    ip route show table "$TBL" 2>/dev/null | grep -q default || continue
    if probe_dns "$VIP"; then
        # steer router-originated DNS to this egress table
        nft add table inet DNS_FAILOVER 2>/dev/null
        nft add chain inet DNS_FAILOVER OUT '{ type route hook output priority -150; policy accept; }' 2>/dev/null
        nft flush chain inet DNS_FAILOVER OUT 2>/dev/null
        nft add rule inet DNS_FAILOVER OUT ip daddr "$CAMPUS_DNS" udp dport 53 meta mark set "$MARK" 2>/dev/null
        ip rule add fwmark "$MARK" lookup "$TBL" pref "$PREF" 2>/dev/null
        echo "$TBL" > "$STATE"
        log "DNS steered via vdial$i (table $TBL, src $VIP)"
        exit 0
    fi
done

# all egresses failed
: > "$STATE"
nft delete table inet DNS_FAILOVER 2>/dev/null
log "WARNING: no healthy DNS path found"
exit 1
