#!/bin/sh
# One-shot rollback for the conntrack event ring logger.
# Removes only what we added; touches no firewall/offload/DNS config.
set -e
/etc/init.d/campus-conntrack-ring stop 2>/dev/null || true
/etc/init.d/campus-conntrack-ring disable 2>/dev/null || true
rm -f /etc/init.d/campus-conntrack-ring
rm -f /usr/libexec/campus-auth/conntrack_ring.sh
# Ring logs are preserved by default for post-mortem. Uncomment to purge:
# rm -f /tmp/conntrack_ring.log /tmp/conntrack_ring.log.1 /tmp/conntrack_ring.log.2
uci -q delete campus_auth.ring_watch_ip 2>/dev/null || true
uci commit campus_auth 2>/dev/null || true
pkill -f 'conntrack_ring.sh' 2>/dev/null || true
echo "ROLLBACK_OK offloads=$(uci -q get ecm.general.disable_offloads) caps=$(nft list tables 2>/dev/null | grep -ci cap || true)"
