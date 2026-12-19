#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""拉取 GitHub hosts 源 -> 本地 HTTPS/SNI 测速 -> 生成候选 address= 映射。

仅输出到 /tmp/dnsmasq.candidate.conf，不写 UCI、不 reload dnsmasq。
可通过 argv[1] 覆盖出口 IP；否则自动识别 vdial1-6。
"""
import os
import re
import socket
import ssl
import subprocess
import sys
import time

try:
    import fcntl
except ImportError:  # 仅便于在非 Linux 环境做语法检查；路由器 Linux 上可用
    fcntl = None

TIMEOUT = 6
OUT = os.environ.get('DNS_MAP_CANDIDATE_OUT', '/tmp/dnsmasq.candidate.conf')
LOCK_PATH = '/tmp/dns_map_candidate.lock'
SOURCES = [
    ('ittuann', 'https://cdn.jsdelivr.net/gh/ittuann/GitHub-IP-hosts@main/hosts'),
    ('maxiaof', 'https://raw.githubusercontent.com/maxiaof/github-hosts/master/hosts'),
    ('caibingcheng', 'https://cdn.jsdelivr.net/gh/caibingcheng/hosts@main/dns/github'),
]
# 核心域名（当前有静态映射或高频使用）
CORE = [
    'github.com', 'api.github.com', 'codeload.github.com',
    'raw.githubusercontent.com', 'github.githubassets.com',
    'avatars.githubusercontent.com', 'objects.githubusercontent.com',
    'gist.github.com', 'github.io',
]


def acquire_lock():
    """避免定时任务与手工运行重叠；拿不到锁就跳过本次。"""
    fp = open(LOCK_PATH, 'w')
    if fcntl is None:
        return fp
    try:
        fcntl.flock(fp.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        fp.close()
        print('another dns_map_candidate run is active; skip')
        sys.exit(0)
    return fp


def pick_egress():
    """动态识别第一个可用的 vdial 出口 IP。"""
    for i in range(1, 7):
        dev = 'vdial%d' % i
        r = subprocess.run(
            ['ip', '-4', '-o', 'addr', 'show', 'dev', dev],
            capture_output=True, text=True, errors='replace',
        )
        if r.returncode != 0:
            continue
        m = re.search(r'\binet\s+(\d+(?:\.\d+){3})/\d+', r.stdout)
        if m:
            return m.group(1)
    return None


def curl(url, egress_ip, timeout=15):
    cmd = ['curl', '-sSL', '--max-time', str(timeout)]
    if egress_ip:
        cmd += ['--interface', egress_ip]
    cmd.append(url)
    r = subprocess.run(cmd, capture_output=True, text=True, errors='replace')
    return r.stdout if r.returncode == 0 else ''


def parse_hosts(text):
    """解析 hosts 文本为 {domain: [ip, ...]}。"""
    out = {}
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith('#'):
            continue
        parts = line.split()
        if len(parts) < 2:
            continue
        ip = parts[0]
        if not re.match(r'^\d{1,3}(\.\d{1,3}){3}$', ip):
            continue
        for dom in parts[1:]:
            dom = dom.split('#')[0].strip().lower()
            if not dom or dom.startswith('#'):
                continue
            out.setdefault(dom, []).append(ip)
    return out


def test_ip(domain, ip, egress_ip, timeout=TIMEOUT):
    """HTTPS + SNI 实测；不验签，仅测连通性和首包时延。"""
    t0 = time.time()
    try:
        ctx = ssl.create_default_context()
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
        addr = socket.getaddrinfo(
            ip, 443, socket.AF_INET, socket.SOCK_STREAM
        )[0][4]
        kwargs = {'timeout': timeout}
        if egress_ip:
            kwargs['source_address'] = (egress_ip, 0)
        s = socket.create_connection(addr, **kwargs)
        ss = ctx.wrap_socket(s, server_hostname=domain)
        ss.sendall(
            ('GET / HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n' % domain).encode()
        )
        data = ss.recv(256)
        ss.close()
        dt = time.time() - t0
        return (True, round(dt, 2), data[:20].decode('latin1', 'replace'))
    except Exception as e:
        return (False, round(time.time() - t0, 2), type(e).__name__)


def main():
    lock_fp = acquire_lock()
    egress_ip = sys.argv[1] if len(sys.argv) > 1 else pick_egress()
    if not egress_ip:
        print('NO VDIAL EGRESS; candidate generation skipped')
        sys.exit(1)

    print('EGRESS_IP=%s\n' % egress_ip)
    all_src = {}
    for name, url in SOURCES:
        txt = curl(url, egress_ip)
        if not txt:
            print('[%s] FETCH FAILED' % name)
            continue
        d = parse_hosts(txt)
        all_src[name] = d
        print('[%s] fetched %d domains, ok' % (name, len(d)))
    if not all_src:
        print('NO SOURCE AVAILABLE')
        sys.exit(1)

    print('\n=== 核心域名候选 IP 测速（HTTPS/SNI，不验签）===')
    results = {}
    for dom in CORE:
        cands = []
        for name, d in all_src.items():
            for ip in d.get(dom, []):
                if ip not in [c[0] for c in cands]:
                    cands.append((ip, name))
        if not cands:
            print('%-32s (no candidate)' % dom)
            continue
        tested = []
        for ip, src in cands:
            ok, dt, detail = test_ip(dom, ip, egress_ip)
            tested.append((ip, src, ok, dt, detail))
        tested.sort(key=lambda x: (not x[2], x[3]))
        results[dom] = tested
        best = next((t for t in tested if t[2]), None)
        line = ' | '.join(
            '%s(%s,%s,%ss)' % (ip, src, 'OK' if ok else 'FAIL', dt)
            for ip, src, ok, dt, _ in tested[:5]
        )
        print('%-32s %s' % (dom, line))
        print('%-32s -> BEST: %s' % ('', best[0] if best else 'NONE'))

    tmp_out = OUT + '.tmp'
    with open(tmp_out, 'w') as f:
        f.write('# 自动生成的候选映射 - 仅测试，未生效\n')
        f.write('# generated %s from jsdelivr/raw hosts sources\n' % time.strftime('%F %T'))
        f.write('# egress=%s\n' % egress_ip)
        for dom, tested in results.items():
            best = next((t for t in tested if t[2]), None)
            if best:
                f.write('address=/%s/%s\n' % (dom, best[0]))
    os.replace(tmp_out, OUT)

    print('\n候选文件已生成: %s（未 reload，未写入 UCI）' % OUT)
    print('内容:')
    with open(OUT) as f:
        print(f.read(), end='')
    del lock_fp


if __name__ == '__main__':
    main()
