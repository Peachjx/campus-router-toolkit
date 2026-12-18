#!/bin/sh
# Ensure vdial egresses have masquerade SNAT so traffic that bypasses UA3F
# (game_bypass: 443/game ports) can reach the internet with a routable source.
nft list chain inet fw4 srcnat_vdial >/dev/null 2>&1 || nft add chain inet fw4 srcnat_vdial
nft -a list chain inet fw4 srcnat 2>/dev/null | grep -q srcnat_vdial || \
  nft add rule inet fw4 srcnat jump srcnat_vdial comment 'campus-vdial-snat'
for i in 1 2 3 4 5 6; do
  ip link show vdial$i >/dev/null 2>&1 || continue
  nft -a list chain inet fw4 srcnat_vdial 2>/dev/null | grep -q "vdial$i-snat" || \
    nft add rule inet fw4 srcnat_vdial oifname "vdial$i" meta nfproto ipv4 masquerade comment "vdial$i-snat"
done
exit 0
