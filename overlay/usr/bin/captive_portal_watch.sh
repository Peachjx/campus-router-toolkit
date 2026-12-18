#!/bin/sh
# watchdog: ensure fake IP, nft rule and service are alive.
FAKEIP=172.31.255.254
PORT=18080
ip addr show br-lan | grep -q "$FAKEIP" || ip addr add "$FAKEIP/32" dev br-lan 2>/dev/null
nft list table inet CAMPUS_CAPTIVE >/dev/null 2>&1 || {
    nft add table inet CAMPUS_CAPTIVE
    nft add chain inet CAMPUS_CAPTIVE PREROUTING "{ type nat hook prerouting priority -110; policy accept; }"
}
nft -a list chain inet CAMPUS_CAPTIVE PREROUTING 2>/dev/null | grep -q captive204 || \
    nft insert rule inet CAMPUS_CAPTIVE PREROUTING position 0 \
        ip daddr "$FAKEIP" tcp dport 80 counter redirect to :"$PORT" comment '"'"'captive204'"'"' 2>/dev/null
pidof python3 >/dev/null 2>&1 && pgrep -f captive_portal.py >/dev/null 2>&1 || \
    /etc/init.d/captive_portal restart >/dev/null 2>&1
