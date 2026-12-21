#!/bin/sh
# wan_leak_guard.sh -- block LAN clients leaking onto the unauthenticated
# physical WAN (YOUR_PHYSICAL_WAN_IP), which makes the campus ePortal inject an
# HTTP-200 redirect page into HTTPS API responses (douyin "loading failed").
#
# Safe by design:
#   * Normal LAN traffic ALWAYS uses vdial1-5 (srcnat_vdial) or the local
#     UA3F proxy (172.31.255.1:1080). 0/1019 live LAN flows used physical WAN.
#   * Only matches iifname br-lan + oifname wan (the physical WAN). vdialN are
#     macvlan children with their own ifnames, so they are NOT affected.
#   * Only drops ct state NEW; already-established flows are untouched.
#   * Router's own outbound traffic (DNS/NTP/auth) is OUTPUT, not FORWARD.
#
# How it installs the rule:
#   fw4's accept_to_wan chain starts with an "invalid drop" rule.  We insert
#   our guard as rule 1 (or 2, ahead of the "accept wan" rule), idempotently.
#   Persistence: registered as a firewall 'script' include that fw4 runs on
#   every reload (firewall.campus_auth already does this pattern).
CHAIN="inet fw4 accept_to_wan"
COMMENT="campus-wan-leak-guard"

del_all() {
    # delete any prior instance (idempotent), one handle at a time
    _h=$(nft -a list chain $CHAIN 2>/dev/null | \
        awk -v c="$COMMENT" '$0 ~ c {for(i=1;i<=NF;i++) if($i=="handle") {print $(i+1); exit}}')
    while [ -n "$_h" ]; do
        nft delete rule $CHAIN handle "$_h" 2>/dev/null
        _h=$(nft -a list chain $CHAIN 2>/dev/null | \
            awk -v c="$COMMENT" '$0 ~ c {for(i=1;i<=NF;i++) if($i=="handle") {print $(i+1); exit}}')
    done
}

install_rule() {
    del_all
    nft insert rule $CHAIN position 0 \
        iifname "br-lan" oifname "wan" meta nfproto ipv4 ct state new \
        counter drop comment "$COMMENT" && echo "wan_leak_guard: installed" || \
        echo "wan_leak_guard: INSTALL FAILED"
}

case "${1:-}" in
    start|apply) install_rule ;;
    stop|remove)
        del_all
        echo "wan_leak_guard: removed"
        ;;
    status)
        nft -a list chain $CHAIN 2>/dev/null | grep -c "$COMMENT" | sed 's/^/rules=/'
        ;;
    *) echo "usage: $0 {start|stop|status}" ;;
esac
