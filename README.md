# 京东云亚瑟 (JDCloud RE-SS-01 / IPQ6000) 飞牛 fnOS 自编内核

给亚瑟上独立启动的飞牛 fnOS 补内核能力：**md / mdadm 建存储空间、cgroup（Docker）、fuse、cifs、nfsd、dm、ntfs3、exfat、btrfs/xfs、uas、sg、zram、snd-usb-audio、uvcvideo**。

## 为什么必须自编

1. 官方 OpenWrt 内核配置里 `# CONFIG_F2FS_FS is not set`，而 fnOS 根分区（p18 尾部 42G）就是 f2fs，官方内核起不了。
2. `md` 与 `cgroup` 是 Kconfig 菜单总开关，OpenWrt 在 EXPERT 模式下默认关，所以官方 kmod 装进去也报 `Unknown symbol bd_link_disk_holder`。
3. 引导链要求 `MMC_SDHCI_MSM / BLK_DEV_LOOP / F2FS_FS / SQUASHFS` 必须 `=y`，且内核与全套 kmod 必须同一次编译产物。

## 仓库结构

```
.github/workflows/build.yml      # GitHub Actions 云编译
scripts/build.sh                 # 构建脚本（8 步）
configs/kernel-builtin.config    # 增量配置（内建项 + 模块项）
dts/ipq6000-re-ss-01.dtb         # 设备当前实际使用的设备树（从 /sys/firmware/fdt 取回）
```

## 怎么用

1. 打开仓库 **Actions** → 左侧 `build-fnos-kernel` → 右侧 **Run workflow** → 版本选 `6.18.71` → 运行。
2. 约 20–30 分钟后，进该次运行页面底部下载 `yase-kernel-out` 压缩包。
3. 里面有 `fit.itb`、`Image`、`Image.gz`、`ipq6000-re-ss-01.dtb`、`yase-kmods.tar.gz`、`report.txt`。

## 产物说明

| 文件 | 用途 |
| --- | --- |
| `report.txt` | 先看这个：Image/FIT 体积、关键 CONFIG 是否真的生效、`VERDICT` 是否 OK |
| `fit.itb` | 可以直接写进 p16 的完整引导镜像（≤6291456 字节才能直接写） |
| `Image.gz` | 若 FIT 超限，改用 p24（87.5M ext4）放内核，u-boot 用 `ext4load` + `booti` 加载 |
| `yase-kmods.tar.gz` | 解压到设备 `/lib/modules/<版本>/`，含 `modules.dep`，之后 `modprobe` 可用 |

## 刷入（安全做法）

- 原始 p16 FIT 备份在设备 `/root/backup/` 与电脑 `亚瑟整机备份/`，出问题可回滚。
- 先写 **p17**（同为 6MB 备用槽）验证能启动，再决定是否覆盖 p16。
- u-boot 环境变量在 p12，当前 `init=/sbin/fnos-init` 即存于此。

## 已知限制

- 新内核的模块路径是 `/lib/modules/6.18.71/`，`/sbin/fnos-init` 里写死的 `/lib/modules/6.18.60` 需要同步改。
- OpenWrt 平台层补丁中 `remoteproc wcss-sec` 相关 5 个补丁无法完全应用（与本机 ath11k AHB 路径无关）。
