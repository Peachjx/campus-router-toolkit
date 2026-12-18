#!/bin/sh
# dnsmasq config guard — prevents "illegal repeated keyword" boot crashes.
#
# Background: on 2026-12-18 dnsmasq repeatedly FAILED to start with
#   "illegal repeated keyword at line 14 of /var/etc/dnsmasq.conf.cfg01411c"
# because log-facility was defined in BOTH /etc/dnsmasq.conf (conf-file) and
# the uci-generated config. The 91-campus-dns-log uci-default comments the
# global line, but uci-defaults only run once (firstboot); if /etc/dnsmasq.conf
# is ever regenerated (sysupgrade / config restore) the duplicate returns.
#
# This idempotent guard runs from cron every minute. It does nothing unless it
# finds an ACTIVE (uncommented) log-facility in /etc/dnsmasq.conf, in which case
# it comments it out and restarts dnsmasq once. Zero overhead in the normal case.

[ -f /etc/dnsmasq.conf ] || exit 0

# Active (non-comment) log-facility line in the global conf file?
if grep -qE '^[[:space:]]*log-facility=' /etc/dnsmasq.conf 2>/dev/null; then
    sed -i 's/^[[:space:]]*log-facility=/#log-facility=/' /etc/dnsmasq.conf
    # Make sure the uci side is the single source of truth.
    _dsec=$(uci show dhcp 2>/dev/null | sed -n 's/^\(dhcp\.[^.]*\)=dnsmasq.*/\1/p' | head -1)
    [ -n "$_dsec" ] && {
        uci -q set "${_dsec}.logfacility=/tmp/dnsquery.log"
        uci -q commit dhcp
    }
    /etc/init.d/dnsmasq restart >/dev/null 2>&1
    logger -t dnsguard "removed duplicate log-facility from /etc/dnsmasq.conf; restarted dnsmasq"
fi
exit 0
