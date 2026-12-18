#!/bin/sh
# watchdog v2: ensure fake IP, nft rule and a WORKING local 204 responder.
FAKEIP=172.31.255.254
PORT=18080
LOG=/tmp/captive_watch.log
ip addr show br-lan | grep -q "$FAKEIP" || ip addr add "$FAKEIP/32" dev br-lan 2>/dev/null
nft list table inet CAMPUS_CAPTIVE >/dev/null 2>&1 || {
    nft add table inet CAMPUS_CAPTIVE
    nft add chain inet CAMPUS_CAPTIVE PREROUTING "{ type nat hook prerouting priority -110; policy accept; }"
}
nft -a list chain inet CAMPUS_CAPTIVE PREROUTING 2>/dev/null | grep -q captive204 || \
    nft insert rule inet CAMPUS_CAPTIVE PREROUTING position 0 \
        ip daddr "$FAKEIP" tcp dport 80 counter redirect to :"$PORT" comment captive204 2>/dev/null
# real health check: must return 204, not just "process exists"
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "http://127.0.0.1:$PORT/generate_204" 2>/dev/null)
if [ "$code" != "204" ]; then
    echo "$(date '+%F %T') 204 health FAIL (code=$code), restarting" >> "$LOG"
    /etc/init.d/captive_portal restart >/dev/null 2>&1
fi
[ -f "$LOG" ] && [ $(wc -l < "$LOG") -gt 50 ] && tail -30 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
exit 0
