#!/bin/sh
# Rollback ePortal-injection fix (A: apply_assign guard + B: WAN leak guard)
# Restores original multidial.sh and removes WAN-leak nft rule + firewall hook.
set -u
echo "[rollback] stopping WAN leak guard..."
/usr/libexec/campus-auth/wan_leak_guard.sh stop 2>/dev/null || true
echo "[rollback] removing firewall hook..."
python3 - <<'PYEOF'
p="/etc/firewall.campus-auth"
s=open(p,encoding="utf-8").read()
hook="\n# [2026-12-21] Block LAN->physical-WAN leak (ePortal injection guard)\n/usr/libexec/campus-auth/wan_leak_guard.sh start\n"
s=s.replace(hook,"")
open(p,"w",encoding="utf-8",newline="\n").write(s)
print("hook removed" if hook not in s else "hook still present")
PYEOF
echo "[rollback] restoring multidial.sh..."
if [ -f /usr/libexec/campus-auth/multidial.sh.bak-pre-eportal2 ]; then
  cp -f /usr/libexec/campus-auth/multidial.sh.bak-pre-eportal2 /usr/libexec/campus-auth/multidial.sh
  echo "restored from .bak-pre-eportal2"
elif [ -f /usr/libexec/campus-auth/multidial.sh.bak-eforeportal ]; then
  cp -f /usr/libexec/campus-auth/multidial.sh.bak-eforeportal /usr/libexec/campus-auth/multidial.sh
  echo "restored from .bak-eforeportal"
else
  echo "ERROR: no backup found" >&2
fi
sh -n /usr/libexec/campus-auth/multidial.sh && echo "syntax OK"
echo "[rollback] done. Reload firewall with: /etc/init.d/firewall reload"
