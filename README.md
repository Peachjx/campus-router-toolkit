# campus-router-toolkit

校园网路由器的一整套可复用配置与脚本：把一台 OpenWrt / LiBwrt 路由器变成“单线多拨 + 统一 UA + 反多设备检测 + 自动认证”的透明网关。

> **重要**：本仓库是**脱敏公开版**。账号、密码、RSA 密文、抓包 queryString、CA 私钥、设备 MAC 以及本校专属的探测 IP 均已替换为 `YOUR_*` 占位符。真实配置仅保存在本地备份中，**从未上传**。使用前必须替换占位符，否则多拨认证不会成功。

---

## 1. 它解决什么问题

校园网常见限制：单账号单终端、检测多设备共享（UA / TTL / IPID / NTP / TCP 时间戳）、出站 UDP/123 被拦导致时钟漂移、大流量下载被限速或断流。

本项目的做法：

- **物理 WAN 不认证、不承载客户端流量**。WAN 只作为 macvlan 的底层接口。
- 在 WAN 上建立 `vdial2 … vdialN`  macvlan 虚拟网卡，**每个出口独立 ePortal 认证**，拥有独立的校园网出口 IP。
- 内网客户端（`172.31.255.0/24`）通过 `ip rule` 按源地址进入 `231…236` 路由表，从对应 vdial 出口 NAT 出去。
- **UA3F** 以 `REDIRECT + RULE + SRC-IP` 单实例运行，把每台设备的 HTTP UA 收敛为统一指纹；大流量连接自动加入 `SKIP_IPSET` 绕过 UA3F，但**不影响出口分配**（路由表与 ip rule 不变）。
- **反检测**由独立 nft 表实现：TTL / MSS / IPID / TCP timestamps / flash / discovery / NTP 劫持。
- **NTP 劫持**：客户端 UDP/123 统一 DNAT 到路由器本地 ntpd，消除“一个出口 IP 访问多个公网 NTP 服务器”的指纹。
- **校时**：校园网拦截出站 UDP/123，因此路由器通过 vdial 出口读取 HTTP `Date:` 头校时；启动后须等 vdial 真正 ping 通外网才校时，运行时每小时一次。
- **游戏 / HTTPS 端口绕过 UA3F**：UA3F 的 REDIRECT 默认把几乎所有 TCP 塞进 1080 用户态代理，但它只对明文 HTTP 的 UA 有改写价值；游戏私有协议（王者荣耀等）与 HTTPS 加密流量经它只会增加延迟和不稳定。`game_bypass.sh` 由 cron 每分钟自愈，在 UA3F 链首插入 `tcp dport @UA3F_PASSTHRU_PORTS return`，让 443、腾讯/游戏端口、Steam 段径直转发，**不影响按源地址的出口分配**。
- **游戏出口冻结**：识别到游戏/语音域名的设备会被钉在当前出口 `game_ttl` 秒（默认配置 1800s），避免 rebalance 在对局中迁移出口导致掉线。
- **vdial 出口 SNAT**：为 vdial1–6 补 `masquerade`，使绕过 UA3F 的流量（443 / 游戏端口直连）能用可路由的源地址出站。没有它，绕过 UA3F 的 HTTPS 会因私网源 IP 无回包而全部超时（`vdial_snat.sh` 每分钟自愈）。
- **本地 204 探测应答**：把操作系统联网探测域名（`connectivitycheck.gstatic.com` / `captive.apple.com` / `www.msftconnecttest.com` 等）经 dnsmasq 指向假 IP `172.31.255.254`，由 nft 在 PREROUTING 重定向到本地轻量 HTTP 服务，统一回标准 204 / Success，杜绝手机“网络连接受限 / 需登录”误判（`captive_portal.py` + watchdog 自愈，附一键回滚脚本）。
- **DNS 出口故障转移**：校园网封锁公网 UDP DNS，仅校内 DNS `211.80.233.7` 可用。`dns_failover.sh` 保证 dnsmasq 上游只保留该健康服务器（剔除 `resolv.conf.auto` 混入的 `8.8.8.8`）；当默认路径 DNS 失败时，逐个探测在线 vdial 出口并用 `fwmark` 把本机 DNS 查询切到健康出口，恢复后自动撤销，**不影响出口分配**。
- **常驻 conntrack 事件环形日志**：用于事后回溯"刷着刷着加载不出来"这类间歇性故障。`/etc/init.d/campus-conntrack-ring` 用 `conntrack -E` 只记录指定设备的 NEW/DESTROY 事件到 `/tmp/conntrack_ring.log`（2 MiB 滚动，保留 2 份），能看到 SYN_SENT→UNREPLIED 超时、CLOSE_WAIT 服务端先关、真实公网目标 IP/端口与 packets/bytes 计数。**不抓包、不改 NSS 硬件卸载、不加防火墙规则**，对路由性能几乎无影响（这是相比 nft 逐包日志的关键取舍）。被观察设备 IP 由 `campus_auth.ring_watch_ip` 配置；`conntrack_ring_analyze.py` 汇总最近 N 分钟的异常特征。附一键回滚脚本。
- **ePortal 注入防护（A+B）**：修复"刷着刷着加载不出来"。根因是客户端分配表瞬时抖动（DHCP hotplug 触发 `apply_assign` 删光重建 ip rule）时，UA3F 上游 socket 漏绑 egress 源 IP，fallback 到**未认证的物理 WAN**，锐捷对 HTTPS 注入 ePortal 重定向页（TLS 封装后约 867 字节），App 收到 HTML 而非 JSON。**A 治本**：`apply_assign` 加 flock 串行锁 + 客户端数骤降/清空保护（保留上次规则，不删光重建）。**B 兜底**：`wan_leak_guard.sh` 在 fw4 `accept_to_wan` 链顶部插 `iifname br-lan oifname wan ct state new drop`，由 `/etc/firewall.campus-auth` 在每次 fw4 reload 后自动重装，阻止 LAN 流量泄漏到未认证物理 WAN（不影响本机管理/认证流量与 vdial）。附 `eportal_fix_rollback.sh` 一键回滚。
- **LuCI 页面**：校园网认证 / 多拨 / 反检测 / 域名库可视化管理；Argon 主题按钮联动已修复。
- **Bandix** 流量统计通过 rpcd 桥接暴露，页面可用。

---

## 2. 目录结构

```text
campus-router-toolkit/
├── README.md                 本文档
├── firmware/                 LiBwrt AX3600 固件镜像与 SHA256 校验文件
├── install.sh                一键安装 / 检查 / 回滚脚本
├── overlay/                  直接覆盖到路由器根目录的文件树
│   ├── etc/
│   │   ├── config/           campus_auth / ua3f / argon / bandix 等 UCI 配置（脱敏）
│   │   ├── firewall.campus-auth   fw4 include，反检测规则重载钩子
│   │   ├── hotplug.d/iface/25-campus-ntp
│   │   ├── init.d/           campus-auth / multidial / ua3f / dpi / api / agg / conntrack-ring
│   │   └── uci-defaults/     91 DNS 日志、92 DNS 守护、93 大流量绕过、94 NTP
│   └── usr/
│       ├── bin/              DNS 轮转、域名库更新、WiFi 看门狗
│       ├── lib/lua/luci/     LuCI controller / CBI / view
│       ├── libexec/campus-auth/  所有核心 shell / python 脚本
│       ├── libexec/rpcd/     Bandix rpcd 桥接
│       └── share/rpcd/acl.d/ Bandix ACL
```

`overlay/` 中的路径与路由器根目录一一对应，例如 `overlay/etc/config/campus_auth` → `/etc/config/campus_auth`。

---

## 3. 依赖

安装前请确认路由器已安装（按固件包管理器选择 `apk add` 或 `opkg install`）：

| 依赖 | 用途 | 必需 |
|---|---|---|
| `ua3f`（定制版） | 支持 REDIRECT / RULE / SRC-IP / `gomemlimit` 的单实例 UA 改写 | 是 |
| `curl` | ePortal 登录、HTTP Date 校时 | 是 |
| `python3` | RSA 加密、HTTP Date 解析、域名库脚本 | 是 |
| `flock`（util-linux） | 多拨 JSON 写入与校时并发保护 | 是 |
| `nftables` / firewall4 | 反检测表、NTP 劫持表 | 是 |
| `iproute2`（`ip`） | macvlan / 路由表 / ip rule | 是 |
| `dnsmasq` | DNS 与查询日志 | 是 |
| `rpcd` + `luci` + `uhttpd` | LuCI 页面与 ubus 接口 | 是 |
| `bandix` / `luci-app-bandix` | 流量统计（可选） | 否 |

> **注意**：不要修改 CE 描述符、CPU 亲和性或 IRQ 绑定。这些是wifi驱动稳定性相关配置，与本项目的网络分流无关，改动可能导致 ath11k 崩溃。

---

## 4. 使用前必须替换的占位符

在**电脑上的副本**里替换，不要把真实凭据提交到 Git。

```bash
grep -rl 'YOUR_' overlay/ etc/ 2>/dev/null
```

| 占位符 | 含义 | 获取方式 |
|---|---|---|
| `YOUR_CAMPUS_USERNAME` | 校园网账号 | 校园网自服务 |
| `YOUR_CAMPUS_PASSWORD` | 明文密码 | LuCI 页面填写后本地加密 |
| `YOUR_RSA_ENCRYPTED_PASSWORD` | ePortal 登录所需的 RSA 密文 | 浏览器登录抓包，或由明文密码本地生成 |
| `YOUR_CAPTURED_QUERY_STRING` | ePortal `queryString` | 浏览器登录抓包 `InterFace.do?method=login` |
| `PORTAL_HOST` | 认证服务器地址 | 抓包 Host |
| `YOUR_CAPTIVE_DOMAIN` | 强制门户域名 | 未登录时跳转的域名 |
| `YOUR_PROBE_DOMAIN` | 健康探测域名 | 自选稳定可达域名 |
| `YOUR_STATIC_PIN_DOMAIN` / `YOUR_STATIC_PIN_IP1` / `YOUR_STATIC_PIN_IP2` | 固定解析的探测域名与 IP | 按本校 DNS 解析结果填写 |
| `YOUR_DPI_BYPASS_CIDR1..3` | 校园网 DPI 探测网段，需绕开 UA3F | 抓包分析 |
| `YOUR_DPI_PROBE_IP1` / `YOUR_DPI_PROBE_IP2` | DPI 探测种子 IP | 抓包分析 |
| `YOUR_DPI_DEAD_IP1..3` | 已失效探测 IP 黑名单 | 观测结果 |
| `YOUR_MITM_CA_P12_BASE64` / `YOUR_MITM_CA_PUB_P12_BASE64` | TLS MitM 的 CA 证书 | **仅在启用 MitM 时**由 `mitm_setup.sh` 生成 |
| `YOUR_NEW_ROOT_PASSWORD` | root 密码 | 自行设置 |
| `02:67:0b:ad:78:` / `00:11:22:33:44:55` | macvlan MAC 前缀与示例 MAC | 按实际规划替换 |
| `172.31.255.1` / `192.168.30.1` | LAN 网关地址示例 | 按实际 LAN 配置替换 |
| `10.60.225.*` | 脚本注释中的出口地址示例 | 忽略即可；校时脚本已改为按 vdial 接口动态取 IP |

> MitM 当前**默认关闭**（`ua3f.main.mitm_enabled=0`），因此 CA 占位符不影响日常使用。启用前需在 LuCI「校园网认证 → MitM」生成 CA 并让所有客户端安装证书。

---

## 5. 安装

### 5.1 准备

1. 在电脑上 `git clone` 本仓库。
2. 按第 4 节替换全部占位符。
3. 备份路由器现有配置（安装脚本也会自动备份）。

### 5.2 一键安装

```bash
scp -r overlay install.sh root@<路由器IP>:/tmp/campus-router-toolkit/
ssh root@<路由器IP>
cd /tmp/campus-router-toolkit
sh install.sh            # 安装并重启相关服务
```

只读检查（不写文件）：

```bash
sh install.sh --check
```

跳过占位符检查（用于调试，不推荐）：

```bash
sh install.sh --force
```

安装脚本会：

- 检查依赖与占位符；
- 把当前 `/etc/config/campus_auth`、`/etc/config/ua3f`、`/etc/firewall.campus-auth`、`/etc/crontabs/root` 备份到 `/root/campus-router-toolkit-backup-<时间戳>/`；
- 将 `overlay/` 复制到根目录并设置可执行权限；
- 执行 `uci-defaults` 注册 cron / hotplug；
- 重启 `campus-auth`、`campus-multidial`、`ua3f`、`cron`、`firewall`、`rpcd`、`uhttpd`。

回滚：

```bash
sh install.sh --restore /root/campus-router-toolkit-backup-<时间戳>
```

### 5.3 编译进固件（可选）

把 `overlay/` 整体作为 OpenWrt image builder / 自定义固件的 `files/` 目录即可，所有 `uci-defaults` 会在首次启动时自动执行一次。

### 5.4 随仓库提供的固件镜像

`firmware/ax3600/` 内为 LiBwrt 25.12-SNAPSHOT（内核 6.12，ipq807x，Xiaomi AX3600）的编译产物，包含 2026-11-23 与 2026-12-13（`honk/`）两组镜像：

| 文件类型 | 用途 |
|---|---|
| `*-squashfs-factory.ubi` | 从原厂 / UBI 环境刷入的 factory 镜像 |
| `*-squashfs-sysupgrade.bin` | 已在 LiBwrt / OpenWrt 时使用的 sysupgrade 镜像 |
| `honk/*-stock-squashfs-sysupgrade.bin` | 2026-12-13 后续构建的 stock 变体 sysupgrade 镜像 |

刷机前请执行 `cd firmware && sha256sum -c CHECKSUMS.txt` 校验，并严格区分 factory / sysupgrade、PER_ROOTFS / stock 变体；错误镜像会导致无法启动或配置丢失。`overlay/` 中的校园网脚本仍需按第 5.2 节单独安装。

---

## 6. 验证

```bash
# 出口与路由
ip addr show | grep vdial
ip rule | grep '172.31.255'
nft list ruleset | grep -E 'CAMPUS_NTP|UA3F|anti'

# 服务
/etc/init.d/campus-auth status
/etc/init.d/campus-multidial status
/etc/init.d/ua3f status

# 校时
/usr/libexec/campus-auth/ntp_sync.sh status
/usr/libexec/campus-auth/ntphijack.sh status

# 大流量绕过
ipset list UA3F_SKIP_IPSET | head

# 页面
# http://<路由器IP>/cgi-bin/luci/admin/services/campus_auth/status
```

判断标准：

- `vdial2…vdialN` 均拿到校园网 IP 且能 `ping -I <vdialIP> 223.5.5.5`；
- 内网设备流量从 vdial 出口 SNAT 出去，物理 WAN 无客户端会话；
- `ntphijack.sh status` 显示 `NTP_HIJACK=ON`；
- 日志 `/tmp/ntp_sync.log` 显示 `OK in-sync` 或 `SET clock`；
- 大流量下载时 UA3F 不重启、内核无 reset 日志。

---

## 7. 运维常用命令

```bash
# 手动认证 / 重拨
/usr/libexec/campus-auth/autologin.sh
/usr/libexec/campus-auth/multidial.sh tick

# 查看出口与设备绑定
/usr/libexec/campus-auth/multidial.sh status

# 反检测规则重载
/usr/libexec/campus-auth/antishare.sh apply

# DNS 守护 / 日志
/usr/libexec/campus-auth/dnsguard.sh ensure
tail -f /tmp/dnsquery.log

# 域名库更新
/usr/bin/game_domains_update.sh

# 立即校时
/usr/libexec/campus-auth/ntp_sync.sh once
```

Cron 由脚本自动维护，包含：

- 每分钟：校园网保活、多拨 tick、DNS 守护、NTP 劫持自愈、大流量 SKIP 守护；
- 每小时第 15 分：HTTP Date 校时。

---

## 8. 已知限制与踩坑

1. **物理 WAN 不认证**：不要把默认路由指到 WAN，也不要让客户端走 WAN；否则会被门户拦截。
2. **UA3F 只能单实例**：多实例会互相抢占 REDIRECT 规则。大流量绕过通过 `SKIP_IPSET` 实现，不动分流规则。
3. **旧 iptables 脚本在 nftables 下无效**：本项目全部使用 nft，勿混用 `iptables` 规则。
4. **MitM 需客户端装 CA**：不建议长期开启，除非确实需要收敛 TLS 指纹。
5. **校时依赖 vdial 出口**：所有 vdial 掉线 or 未认证时不会校时，这是刻意设计，避免“假在线”误校准。
6. **不要动 CE / CPU 亲和 / IRQ 绑定**：这属于 ath11k 驱动稳定性范畴，改了可能引发 WiFi 崩溃。
7. **“网络连接受限 / 游戏无互联网”真因是状态缓存，不是证书**：adb 抓包证明游戏下载本身带宽正常（~29Mbps、零丢包、无 RST），网络层完全没问题。真正原因是——**本地 204 服务曾异常（崩溃/重启）期间，Android 把 WiFi 判定为 `CAPTIVE_PORTAL` 并缓存了这一状态；服务恢复后 Android 不会主动重验，于是状态一直卡在“需登录/受限”，游戏 UI 据此判“无互联网连接”并拒绝或限速更新。**

   **验证过的结论（多轮受控实验）**：
   - 本地 204 **只接管 HTTP(80) 就够了**，无需接管 443、无需 HTTPS 探测成功。移除 443 重定向后设备依然能 `VALIDATED`。
   - **不需要给客户端装任何 CA、不需要改 `captive_portal_mode`**：把手机设回默认探测（`settings delete global captive_portal_mode`）并**重连一次 WiFi** 触发重新验证，网络立刻恢复 `VALIDATED` 且长期稳定。
   - 因此装自签/私有 CA、给 443 套 TLS 应答都是不必要的弯路。

   **零设备改动的治本做法**：保证 204 服务长期稳定，从源头避免再次被判受限。本项目已有两层自愈：
   - `procd` 崩溃自动重启（`respawn 3600 5 0`）；
   - cron 每 2 分钟跑 `captive_portal_watch.sh`：检查假 IP、nft 80 重定向，并**发真实请求验证返回 204**（不是只看进程是否存在），失败即重启服务。

   若某台设备已卡在受限状态，**只需重连一次 WiFi**（关开 WiFi 或忘记后重连）即可触发重验恢复——这是设备侧唯一需要的动作，且不修改任何设置或证书。

   **诊断命令**：
   ```sh
   # 看网络是否被判受限（应只有 VALIDATED，不应有 CAPTIVE_PORTAL）
   adb shell dumpsys connectivity | grep 'NetworkAgentInfo{network' | head -1
   ```

---

## 9. 隐私与安全

- 本仓库**不含**任何真实账号、密码、RSA 密文、queryString、CA 私钥、设备 MAC 或本校探测服务器 IP。
- 固件镜像（`firmware/ax3600/`）已随仓库发布；它们是 LiBwrt 编译输出，不含校园网账号、密码、RSA 密文、queryString、CA 私钥或设备 MAC。
- 含真实凭据的运行配置与完整本地备份仍仅保存在 `firmware_backup/`，**不随仓库发布**。
- 实际运行固件为 **LiBwrt 25.12-SNAPSHOT（内核 6.12，aarch64_cortex-a53，apk 包管理）**，不是 ImmortalWrt。此前误放的 ImmortalWrt 6.6 编译配置已从仓库移除。
- 本地备份目录 `firmware_backup/20261218-ax3600-libwrt/` 含：LiBwrt 固件镜像、apk 已安装包清单、定制二进制（ua3f/bandix）、自定义脚本、脱敏后的配置与网络状态快照。
- 若你在路由器上直接编辑配置，请勿把 `/etc/config/campus_auth`、`/etc/config/ua3f` 原样提交到任何公开仓库。

---

## 10. 许可

脚本按原样提供，仅供学习与个人网络环境使用。请遵守所在学校网络管理规定及当地法律法规。使用风险自负。
