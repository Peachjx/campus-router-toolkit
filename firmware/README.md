# AX3600 LiBwrt 固件镜像

本目录保存从 `D:\Download\ax3600\ax3600` 原样复制的 Xiaomi AX3600（Qualcomm IPQ807x，aarch64_cortex-a53）LiBwrt 25.12-SNAPSHOT 编译产物。文件未经修改，SHA256 见 [CHECKSUMS.txt](CHECKSUMS.txt)。

> 这些都是**固件镜像**，不含校园网账号、密码、RSA 密文、queryString、CA 私钥、设备 MAC 或本机运行配置。真实凭据配置仍只在本地 `firmware_backup/`，不随仓库发布。

## 文件列表

| 文件 | 大小 | 用途 |
|---|---:|---|
| `ax3600/2026.11.23-12.54_Openwrt_PER_ROOTFS_libwrt-qualcommax-ipq807x-xiaomi_ax3600-squashfs-factory.ubi` | 63,569,920 B（60.6 MiB） | PER_ROOTFS 变体，factory / UBI 刷入镜像 |
| `ax3600/2026.11.23-12.54_Openwrt_PER_ROOTFS_libwrt-qualcommax-ipq807x-xiaomi_ax3600-squashfs-sysupgrade.bin` | 61,194,514 B（58.4 MiB） | PER_ROOTFS 变体，LiBwrt 内 sysupgrade 镜像 |
| `ax3600/2026.11.23-12.54_Openwrt_PER_ROOTFS_libwrt-qualcommax-ipq807x-xiaomi_ax3600-stock-squashfs-factory.ubi` | 63,569,920 B（60.6 MiB） | stock 变体，factory / UBI 刷入镜像 |
| `ax3600/2026.11.23-12.54_Openwrt_PER_ROOTFS_libwrt-qualcommax-ipq807x-xiaomi_ax3600-stock-squashfs-sysupgrade.bin` | 61,184,286 B（58.4 MiB） | stock 变体，sysupgrade 镜像 |
| `ax3600/honk/2026.12.13-00.21_Openwrt_PER_ROOTFS_libwrt-qualcommax-ipq807x-xiaomi_ax3600-stock-squashfs-sysupgrade.bin` | 50,401,566 B（48.1 MiB） | 2026-12-13 后续构建，stock 变体 sysupgrade 镜像 |

共 5 个文件，299,920,206 B（约 286.1 MiB）。

## 刷机提示

- 严格区分 `factory.ubi` 与 `sysupgrade.bin`：前者用于从原厂 / UBI 环境刷入，后者用于已在 LiBwrt / OpenWrt 时升级。
- `PER_ROOTFS` 与 `stock` 是不同 rootfs 布局变体；不要混用，刷错可能无法启动或丢失配置。
- 刷机前先在 `firmware/` 目录执行 `sha256sum -c CHECKSUMS.txt` 校验镜像完整性。
- 刷机前备份当前配置；本仓库的 `install.sh` 也会在路由器上自动备份。

## 与仓库脚本的关系

这些镜像是基础系统；`overlay/` 中的校园网认证、多拨、UA3F、反检测、本地 204 探测、DNS 故障转移等配置与脚本需另行安装，见根目录 README 第 5 节。
