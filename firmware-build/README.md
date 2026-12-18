# firmware-build

用于复现 AX3600 固件的编译配置与 ath11k 稳定性补丁。这些文件来自实际使用过的 fork，**不含账号、Token 或私钥**；GitHub Actions 中的 secrets 只以 `${{ secrets.* }}` 形式引用，需要自己在仓库设置中配置。

## 文件

| 文件 | 说明 |
|---|---|
| `ax3600.config` | ImmortalWrt / LiBwrt 的内核与软件包配置（目标：qualcommax/ipq807x，设备 AX3600） |
| `build.yml` | GitHub Actions 编译工作流示例 |
| `patches/A_ptk_replace.patch` | PTK 替换相关 ath11k 修复 |
| `patches/B_rx_uaf.patch` | RX use-after-free 修复 |
| `patches/C_firmware_recovery.patch` | firmware 崩溃恢复修复 |
| `v2_patches/950-ce-irq-ahb.patch` | CE IRQ AHB 相关修复 |
| `v2_patches/951-crash-irq.patch` | 崩溃时 IRQ 处理修复 |
| `v2_patches/955-shrink-rings.patch` | 缩小 ring 大小以降低内存占用 |
| `v2_patches/992-ptk.patch` | PTK 修复的后续版本 |

## 使用

1. 以对应版本的 OpenWrt / ImmortalWrt 源码建立 fork。
2. 把补丁放到 `target/linux/qualcommax/patches-6.x/`（版本号按源码树调整），确认 hunk 可以干净应用。
3. 用 `ax3600.config` 作为 `.config` 基线，`make defconfig` 后再按需裁剪。
4. 把 `build.yml` 放入 `.github/workflows/`，在仓库设置里配置所需 secrets。
5. 编译产物中的 `sysupgrade.bin` 用于升级；首次升级务必保留 config 分区备份。

> 补丁与内核版本强相关。不同内核（5.4 / 6.6 / 6.12）不能直接混用，请先 `patch --dry-run` 验证。

> 本项目刻意**不修改** CE 描述符数量、CPU 亲和性或 IRQ 绑定，相关上游补丁请谨慎评估后再启用。
