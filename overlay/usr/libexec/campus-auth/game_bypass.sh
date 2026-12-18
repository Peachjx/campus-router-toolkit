#!/bin/sh
# /usr/libexec/campus-auth/game_bypass.sh
# Keep game/HTTPS TCP ports OUT of the UA3F userspace proxy.
#
# Why: UA3F runs in REDIRECT mode (tcp dport !=22 -> :1080). Its only useful
# rewrite is plaintext HTTP User-Agent. Game (proprietary binary) and HTTPS
# (encrypted) traffic gain nothing but add latency / instability / reset risk.
# This script adds a named port set at the head of the UA3F PREROUTING chain
# so matching ports return before the redirect rule. Egress allocation is
# driven by "ip rule from <LAN-IP> lookup <table>" and is untouched.
#
# Idempotent + safe to run every minute from cron.

TABLE='inet UA3F'
CHAIN=PREROUTING
SET=UA3F_PASSTHRU_PORTS
LOG=/tmp/game_bypass.log

# Ports that must bypass UA3F:
#  443            HTTPS (encrypted, no UA to rewrite)
#  5222 5223      XMPP / QQ / game chat
#  5260 6644      Tencent (WeChat/QQ game) ports
#  5170 11111     王者荣耀 / game server ports seen in conntrack
#  20297          game server port
#  27000-27100    Steam / game UDP-ish TCP range
PORTS='{ 443, 5222, 5223, 5260, 6644, 5170, 11111, 20297, 27000-27100 }'

log() { echo "$(date '+%F %T') $*" >> "$LOG" 2>/dev/null; }

pidof ua3f >/dev/null 2>&1 || exit 0
nft list table $TABLE >/dev/null 2>&1 || exit 0

changed=0
# 1) ensure set exists with the desired ports
if ! nft list set $TABLE "$SET" >/dev/null 2>&1; then
    nft add set $TABLE "$SET" '{ type inet_service; flags interval; }' 2>>"$LOG" && changed=1
fi
# rebuild elements deterministically
nft flush set $TABLE "$SET" 2>/dev/null
nft add element $TABLE "$SET" "$PORTS" 2>>"$LOG" && changed=1

# 2) ensure chain-head bypass rule exists
if ! nft list chain $TABLE "$CHAIN" 2>/dev/null | grep -q "tcp dport @$SET return"; then
    nft insert rule $TABLE "$CHAIN" tcp dport "@$SET" return 2>>"$LOG" && changed=1
    log "inserted bypass rule tcp dport @$SET return"
fi

[ "$changed" -eq 1 ] && log "refreshed passthru ports: $PORTS"

# keep log bounded
[ -f "$LOG" ] && [ "$(wc -l < "$LOG" 2>/dev/null)" -gt 100 ] && tail -50 "$LOG" > "$LOG.1" && mv "$LOG.1" "$LOG"
exit 0
