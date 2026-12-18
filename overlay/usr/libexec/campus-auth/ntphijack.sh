#!/bin/sh
# CAMPUS_NTP: redirect LAN clients' UDP/123 to the router's local ntpd.
# Eliminates the multi-device NTP fingerprint (many distinct public NTP servers
# seen from one public IP). Independent nft table so firewall4 reload / UA3F
# reload cannot wipe it. Never touches ip rule / routes / vdial / CE affinity.
# uci switch: campus_auth.antishare.ntp_enabled (1=on, 0=off)

TABLE=inet\ CAMPUS_NTP
LOG=/tmp/ntphijack.log
ROUTER_LAN=172.31.255.1

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null; }

enabled() {
    [ "$(uci -q get campus_auth.antishare.ntp_enabled 2>/dev/null)" = "1" ]
}

apply_on() {
    # Idempotent: delete then create atomically-ish. Only our own table.
    if nft list table inet CAMPUS_NTP >/dev/null 2>&1; then
        # already present, verify rule, no-op
        return 0
    fi
    nft -c -f - >/dev/null 2>&1 <<'NFT' && nft -f - <<'NFT2'
table inet CAMPUS_NTP {
    chain prerouting {
        type nat hook prerouting priority -110; policy accept;
        # LAN clients only; skip anything already addressed to the router
        iifname "br-lan" udp dport 123 ip daddr != 172.31.255.1 \
            counter dnat to 172.31.255.1:123
    }
}
NFT
table inet CAMPUS_NTP {
    chain prerouting {
        type nat hook prerouting priority -110; policy accept;
        iifname "br-lan" udp dport 123 ip daddr != 172.31.255.1 \
            counter dnat to 172.31.255.1:123
    }
}
NFT2
    log "NTP hijack ENABLED (LAN UDP/123 -> $ROUTER_LAN:123)"
}

apply_off() {
    if nft list table inet CAMPUS_NTP >/dev/null 2>&1; then
        nft delete table inet CAMPUS_NTP 2>/dev/null && log "NTP hijack DISABLED"
    fi
}

case "${1:-ensure}" in
    ensure)
        if enabled; then apply_on; else apply_off; fi
        ;;
    on)  apply_on ;;
    off) apply_off ;;
    status)
        if nft list table inet CAMPUS_NTP >/dev/null 2>&1; then
            echo "NTP_HIJACK=ON"
            nft list table inet CAMPUS_NTP 2>/dev/null | grep -E 'counter|dnat|priority' | head -6
            nft list chain inet CAMPUS_NTP prerouting 2>/dev/null | grep -oE 'pkts [0-9]+ bytes [0-9]+' | head -1
        else
            echo "NTP_HIJACK=OFF"
        fi
        echo "uci ntp_enabled=$(uci -q get campus_auth.antishare.ntp_enabled 2>/dev/null)"
        ;;
    *) echo "usage: $0 {ensure|on|off|status}"; exit 1 ;;
esac
exit 0
