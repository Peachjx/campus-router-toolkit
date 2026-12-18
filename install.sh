#!/bin/sh
# campus-router-toolkit installer for OpenWrt / LiBwrt
# Usage:
#   sh install.sh [--check] [--force] [--no-restart] [--restore DIR]
#
# All files are copied from ./overlay to /. A backup of the existing
# configuration is created before anything is overwritten.
set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
OVERLAY="$SCRIPT_DIR/overlay"
TS=$(date +%Y%m%d-%H%M%S)
BACKUP="/root/campus-router-toolkit-backup-$TS"
CHECK_ONLY=0
FORCE=0
NO_RESTART=0
RESTORE_DIR=""

die() { echo "ERROR: $*" >&2; exit 1; }
info() { echo "[install] $*"; }

while [ $# -gt 0 ]; do
    case "$1" in
        --check) CHECK_ONLY=1; shift ;;
        --force) FORCE=1; shift ;;
        --no-restart) NO_RESTART=1; shift ;;
        --restore)
            [ $# -ge 2 ] || die "--restore needs a backup directory"
            RESTORE_DIR=$2; shift 2 ;;
        -h|--help)
            echo "Usage: sh $0 [--check] [--force] [--no-restart] [--restore DIR]"
            exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done

# ---------------------------------------------------------------------------
# Restore mode: copy the saved config back, then restart services.
# ---------------------------------------------------------------------------
if [ -n "$RESTORE_DIR" ]; then
    [ -d "$RESTORE_DIR" ] || die "backup directory not found: $RESTORE_DIR"
    info "restoring from $RESTORE_DIR"
    (cd "$RESTORE_DIR" && tar cf - .) | (cd / && tar xf -) \
        || die "restore failed"
    info "restore done; restarting services"
    for s in campus-auth campus-multidial ua3f cron firewall rpcd uhttpd; do
        [ -x "/etc/init.d/$s" ] && /etc/init.d/"$s" restart >/dev/null 2>&1
    done
    exit 0
fi

[ -d "$OVERLAY" ] || die "overlay directory not found: $OVERLAY"

# ---------------------------------------------------------------------------
# Dependency check
# ---------------------------------------------------------------------------
missing=""
for bin in uci curl awk sed grep ip nft sh; do
    command -v "$bin" >/dev/null 2>&1 || missing="$missing $bin"
done
if [ -n "$missing" ]; then
    info "WARNING: missing commands:$missing"
    info "Install them with: apk add curl util-linux iproute2 nftables python3 (or opkg install ...)"
    [ "$FORCE" -eq 1 ] || die "missing required commands; use --force to continue anyway"
fi

command -v python3 >/dev/null 2>&1 || info "WARNING: python3 not found (needed for RSA / HTTP Date)"

# ---------------------------------------------------------------------------
# Placeholder check. Only the credentials required for portal login are fatal;
# optional values (MitM CA, DPI probe IPs) only produce a warning.
# ---------------------------------------------------------------------------
required_placeholders="YOUR_CAMPUS_USERNAME YOUR_CAMPUS_PASSWORD YOUR_RSA_ENCRYPTED_PASSWORD YOUR_CAPTURED_QUERY_STRING PORTAL_HOST YOUR_CAPTIVE_DOMAIN"
found_required=""
for ph in $required_placeholders; do
    if grep -rq "$ph" "$OVERLAY/etc/config" "$OVERLAY/usr/libexec" 2>/dev/null; then
        found_required="$found_required $ph"
    fi
done
if [ -n "$found_required" ]; then
    echo "WARNING: required placeholders still present:$found_required" >&2
    echo "Edit your local copy before installing (see README section 4)." >&2
    [ "$FORCE" -eq 1 ] || die "refusing to install with placeholder credentials"
fi

optional_count=$(grep -rl 'YOUR_' "$OVERLAY" 2>/dev/null | wc -l)
[ "$optional_count" -gt 0 ] && info "NOTE: $optional_count file(s) still contain optional YOUR_* placeholders"

if [ "$CHECK_ONLY" -eq 1 ]; then
    info "check complete; no files changed"
    exit 0
fi

# ---------------------------------------------------------------------------
# Backup
# ---------------------------------------------------------------------------
mkdir -p "$BACKUP" || die "cannot create backup directory"
for f in /etc/config/campus_auth /etc/config/ua3f /etc/firewall.campus-auth \
         /etc/crontabs/root /etc/config/argon /etc/config/bandix; do
    [ -e "$f" ] && cp -a "$f" "$BACKUP/" 2>/dev/null
done
info "backup saved to $BACKUP"

# ---------------------------------------------------------------------------
# Copy overlay
# ---------------------------------------------------------------------------
(cd "$OVERLAY" && tar cf - .) | (cd / && tar xf -) \
    || die "copy overlay failed"

chmod +x /etc/init.d/campus-* /etc/init.d/ua3f 2>/dev/null
chmod +x /etc/uci-defaults/9*-campus-* 2>/dev/null
chmod +x /etc/hotplug.d/iface/25-campus-ntp 2>/dev/null
chmod +x /usr/libexec/campus-auth/* /usr/bin/dnsquery_rotate.sh \
         /usr/bin/game_domains_update.sh /usr/bin/wifi_hs_watchdog.sh 2>/dev/null
chmod +x /usr/libexec/rpcd/luci.bandix 2>/dev/null

# ---------------------------------------------------------------------------
# First-boot registrations (uci-defaults are normally run once by procd,
# so execute them explicitly when installing over a live system).
# ---------------------------------------------------------------------------
for f in /etc/uci-defaults/91-campus-dns-log \
         /etc/uci-defaults/92-campus-dnsguard \
         /etc/uci-defaults/93-campus-bulkskip \
         /etc/uci-defaults/94-campus-ntp; do
    [ -x "$f" ] && "$f" >/dev/null 2>&1
done

# ---------------------------------------------------------------------------
# Restart services
# ---------------------------------------------------------------------------
if [ "$NO_RESTART" -eq 0 ]; then
    for s in campus-auth campus-multidial ua3f cron firewall rpcd uhttpd; do
        if [ -x "/etc/init.d/$s" ]; then
            info "restarting $s"
            /etc/init.d/"$s" restart >/dev/null 2>&1
        fi
    done
else
    info "skipping service restart (--no-restart)"
fi

info "installation complete"
info "verify with: /usr/libexec/campus-auth/ntp_sync.sh status"
info "rollback with: sh $0 --restore $BACKUP"
exit 0
