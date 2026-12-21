#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Post-mortem analyzer for /tmp/conntrack_ring.log.

Usage (on router or local copy):
  python3 conntrack_ring_analyze.py [ring.log] [minutes]

Sums conntrack events for the watched device over the last N minutes (default
30), and flags the signatures that correlate with "video stalls then recovers":
  - NEW with UNREPLIED / SYN_SENT      -> connection never established
  - DESTROY in SYN_SENT                -> timed out before reply (DNS/TCP fail)
  - DESTROY in CLOSE_WAIT / LAST_ACK   -> peer closed first (CDN RST/recycle)
  - short-lived DESTROY (low pkts)     -> connection churn
Also reports busiest public destinations and ports seen on the watched host's
conntrack. Note: with UA3F redir the reply tuple shows YOUR_ROUTER_LAN_IP:1080, not a
vdial egress IP - egress IPs live in a separate conntrack entry without the LAN
IP, so they are intentionally not reported here.
"""
import os
import re
import sys
import time
from datetime import datetime
from collections import Counter

DEFAULT = "/tmp/conntrack_ring.log"
LOG = sys.argv[1] if len(sys.argv) > 1 else DEFAULT
MINUTES = int(sys.argv[2]) if len(sys.argv) > 2 else 30
WATCH = os.environ.get("RING_WATCH_IP", "YOUR_WATCH_LAN_IP")

cutoff = time.time() - MINUTES * 60
lines = []
try:
    with open(LOG, encoding="utf-8", errors="replace") as f:
        for ln in f:
            # timestamp prefix: 2026-12-21T18:52:03+0800
            m = re.match(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d{4})", ln)
            if not m:
                continue
            try:
                t = datetime.strptime(m.group(1), "%Y-%m-%dT%H:%M:%S%z").timestamp()
            except Exception:
                continue
            if t >= cutoff:
                lines.append(ln.rstrip())
except FileNotFoundError:
    print("NO LOG:", LOG)
    sys.exit(1)

print("window: last %d min, events: %d" % (MINUTES, len(lines)))
if not lines:
    sys.exit(0)

kinds = Counter()
states = Counter()
remote = Counter()
unreplied = 0
short = 0
for ln in lines:
    km = re.search(r"\[(NEW|DESTROY|UPDATE)\]", ln)
    kind = km.group(1) if km else "?"
    kinds[kind] += 1
    sm = re.search(r"\b(SYN_SENT|ESTABLISHED|CLOSE_WAIT|LAST_ACK|TIME_WAIT|FIN_WAIT|UNREPLIED|ASSURED)\b", ln)
    if sm:
        states[sm.group(1)] += 1
    if "UNREPLIED" in ln:
        unreplied += 1
    # orig tuple: src=<watched> dst=<real public IP> sport=<lan> dport=<real port>
    # (UA3F redir only rewrites the reply tuple to YOUR_ROUTER_LAN_IP:1080;
    #  the orig dst is the actual CDN/remote endpoint the phone targeted)
    om = re.search(r"src=" + re.escape(WATCH) + r" dst=([0-9.]+) sport=\d+ dport=(\d+)", ln)
    if om:
        remote[om.group(1) + ":" + om.group(2)] += 1
    # short-lived: DESTROY with packets= small
    if kind == "DESTROY":
        pm = re.search(r"packets=(\d+)", ln)
        if pm and int(pm.group(1)) <= 3:
            short += 1

print("kinds:", dict(kinds))
print("states:", dict(states))
print("UNREPLIED events:", unreplied, " short DESTROY(<=3 pkts):", short)
print("top public dst:port:", remote.most_common(10))
print("\n-- NEW/DESTROY timeline (last 40) --")
for ln in lines[-40:]:
    print(ln)
