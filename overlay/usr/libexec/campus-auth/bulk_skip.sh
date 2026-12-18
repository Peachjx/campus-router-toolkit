#!/bin/sh
# /usr/libexec/campus-auth/bulk_skip.sh
#
# Auto-expand UA3F_SKIP_IPSET with high-volume download destinations detected
# from conntrack. Bulk download traffic (Steam / game updates / CDN) then
# bypasses UA3F userspace rewriting entirely, cutting CPU and avoiding the
# long-connection reset risk under load.
#
# CRITICAL INVARIANTS:
#   * This script ONLY adds elements to the ua3f-owned UA3F_SKIP_IPSET.
#     It never touches ip rule / routing tables / vdial / firewall chains.
#     Egress allocation is driven purely by "ip rule from <LAN-IP> lookup <table>",
#     which keys on SOURCE IP and is independent of UA3F's REDIRECT decision.
#   * Private / reserved / campus-auth LAN ranges are NEVER added.
#   * Elements are added with the set's built-in 1h timeout, so stale entries
#     self-expire with no manual cleanup.
#
# Invoked by cron every minute. Safe to run concurrently (flock).

SET=UA3F_SKIP_IPSET
TABLE=inet\ UA3F
LOCK=/tmp/multidial/bulk_skip.lock
MIN_BYTES=${BULK_SKIP_MIN_BYTES:-8388608}      # 8 MiB aggregate download per dst IP
MIN_CONNS=${BULK_SKIP_MIN_CONNS:-3}            # >=3 concurrent conns => download, not a single fetch
MAX_ENTRIES=${BULK_SKIP_MAX_ENTRIES:-64}       # safety cap per run
LOG=/tmp/bulk_skip.log

# Guard: ua3f must be running and own the set.
pidof ua3f >/dev/null 2>&1 || exit 0
nft list set inet UA3F "$SET" >/dev/null 2>&1 || exit 0

# Serialize (flock if available).
if command -v flock >/dev/null 2>&1; then
    exec 9>"$LOCK"
    flock -n 9 || exit 0
fi

# Aggregate reply-direction bytes (field 16) + conn count per ORIGINAL dst (field 6).
# conntrack -L layout for redirected TCP:
#   src=<LAN client> dst=<real public IP> ... packets/bytes(up) src=<router> dst=<client> ... packets/bytes(down)
# For non-redirected (already skipped) flows the reply source is the real CDN,
# but dst (field 6) and reply-bytes (field 16) remain valid in both cases.
CAND=$(conntrack -L 2>/dev/null | awk -v min="$MIN_BYTES" -v mc="$MIN_CONNS" '
  $1=="tcp" && $4=="ESTABLISHED" {
    dst=$6;  sub(/^dst=/,"",dst)
    down=$16; sub(/^bytes=/,"",down)
    # only public IPv4; exclude private/loopback/link-local/carrier/CGNAT/multicast/reserved
    if (dst ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ &&
        dst !~ /^(0\.|10\.|100\.64\.|127\.|169\.254\.|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.|198\.18\.|224\.|225\.|226\.|227\.|228\.|229\.|230\.|231\.|232\.|233\.|234\.|235\.|236\.|237\.|238\.|239\.|240\.|241\.|242\.|243\.|244\.|245\.|246\.|247\.|248\.|249\.|250\.|251\.|252\.|253\.|254\.|255\.)/) {
      sum[dst]+=down; cnt[dst]++
    }
  }
  END { for (ip in sum) if (sum[ip]>=min && cnt[ip]>=mc) print ip }
' | sort -u | head -n "$MAX_ENTRIES")

[ -z "$CAND" ] && exit 0

# Build a single nft element set. "add" refreshes timeout (idempotent).
ELEMS=""
for ip in $CAND; do
    if [ -z "$ELEMS" ]; then ELEMS="{ $ip"; else ELEMS="$ELEMS, $ip"; fi
done
ELEMS="$ELEMS }"

if nft add element inet UA3F "$SET" $ELEMS 2>>"$LOG"; then
    echo "$(date '+%F %T') added/refresh: $ELEMS" >> "$LOG"
fi

# Keep the log bounded.
[ -f "$LOG" ] && [ "$(wc -l < "$LOG")" -gt 200 ] && tail -100 "$LOG" > "$LOG.1" && mv "$LOG.1" "$LOG"
exit 0
