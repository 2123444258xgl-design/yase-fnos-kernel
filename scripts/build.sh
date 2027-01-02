#!/usr/bin/env bash
# 京东云亚瑟 JDCloud RE-SS-01 (IPQ6000) · 飞牛 fnOS 自编内核构建脚本 v4
# 用法: bash scripts/build.sh [KVER]
set -euo pipefail

KVER="${1:-6.18.71}"
TOP="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OWRT="${TOP}/owrt"
OUT="${TOP}/out"
KSRC="${TOP}/linux-${KVER}"
DTB="${TOP}/dts/ipq6000-re-ss-01.dtb"
CFG="${TOP}/configs/kernel-builtin.config"

export ARCH=arm64
export CROSS_COMPILE=aarch64-linux-gnu-
JOBS="$(nproc)"

mkdir -p "${OUT}"
cd "${TOP}"
: > "${OUT}/diag.txt"

echo "===== [1/8] 下载 Linux ${KVER} ====="
if [ ! -d "${KSRC}" ]; then
  curl -fL --retry 5 -o "linux-${KVER}.tar.xz" \
    "https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-${KVER}.tar.xz"
  tar -xf "linux-${KVER}.tar.xz"
fi
cd "${KSRC}"

echo "===== [2/8] 应用 OpenWrt 全量 6.18 补丁 (generic -> qualcommax) ====="
echo "OWRT tree: $(ls -d ${OWRT} 2>/dev/null || echo MISSING)" >> "${OUT}/diag.txt"
ls "${OWRT}/target/linux/" >> "${OUT}/diag.txt" 2>&1 || true

apply_patches() {
  local dir="$1" label="$2"
  local applied=0 failed=0
  : > "${OUT}/patch-${label}.err"
  for p in $(ls -1 "${dir}"/*.patch 2>/dev/null | sort); do
    if patch -p1 --batch --forward --no-backup-if-mismatch < "$p" >> "${OUT}/patch-${label}.err" 2>&1; then
      applied=$((applied + 1))
    else
      echo "$(basename "$p")" >> "${OUT}/patch-failed.txt"
      failed=$((failed + 1))
    fi
  done
  echo "${label}: applied=${applied} failed=${failed}" >> "${OUT}/diag.txt"
  echo "  ${label}: applied=${applied} failed=${failed}"
}

: > "${OUT}/patch-failed.txt"
apply_patches "${OWRT}/target/linux/generic/backport-6.18" "generic-backport"
apply_patches "${OWRT}/target/linux/generic/hack-6.18" "generic-hack"
apply_patches "${OWRT}/target/linux/generic/pending-6.18" "generic-pending"
apply_patches "${OWRT}/target/linux/qualcommax/patches-6.18" "qualcommax"

echo "===== [3/8] 叠加 OpenWrt 平台 files (DTS/board 数据) ====="
for d in "${OWRT}/target/linux/qualcommax/files" "${OWRT}/target/linux/generic/files"; do
  if [ -d "$d" ]; then cp -a "$d/." . ; fi
done

echo "===== [4/8] 补齐 arm64 unistd_64.h ====="
printf '#ifndef __ASM_UNISTD_64_H\n#define __ASM_UNISTD_64_H\n#include <asm-generic/unistd.h>\n#endif\n' > arch/arm64/include/asm/unistd_64.h
printf '#include <asm-generic/unistd.h>\n' > arch/arm64/include/uapi/asm/unistd_64.h

echo "===== [5/8] 生成 .config ====="
# OpenWrt 的 target/linux/qualcommax/config-6.18 只是平台差异片段，
# 当完整 .config 用会导致 CONFIG_NET/INET/NETDEVICES 全为 n（网络栈都不编）。
# 正确做法：用 target/linux/generic/config-6.18（接近完整的通用配置）打底，
# 再叠平台差异，最后叠我们的增量配置。
GEN=""
for cand in "${OWRT}/target/linux/generic/config-${KVER}" \
            "${OWRT}/target/linux/generic/config-6.18" \
            "${OWRT}/target/linux/generic/config-6.12" \
            "${OWRT}/target/linux/generic/config-6.6"; do
  if [ -f "$cand" ]; then GEN="$cand"; break; fi
done
PLAT=""
for cand in "${OWRT}/target/linux/qualcommax/config-${KVER}" \
            "${OWRT}/target/linux/qualcommax/config-6.18"; do
  if [ -f "$cand" ]; then PLAT="$cand"; break; fi
done

if [ -n "${GEN}" ]; then
  cp "${GEN}" .config
  echo "base = generic ${GEN}" >> "${OUT}/diag.txt"
else
  make -s defconfig
  echo "base = arm64 defconfig (generic config NOT FOUND)" >> "${OUT}/diag.txt"
fi
if [ -n "${PLAT}" ]; then
  cat "${PLAT}" >> .config
  echo "plat = ${PLAT}" >> "${OUT}/diag.txt"
else
  echo "plat = NOT FOUND" >> "${OUT}/diag.txt"
fi
cat "$CFG" >> .config
make -s olddefconfig
cat "$CFG" >> .config
make -s olddefconfig
{
  echo "config_lines=$(wc -l < .config)"
  for k in CONFIG_NET CONFIG_INET CONFIG_NETDEVICES CONFIG_PACKET CONFIG_UNIX CONFIG_ETHERNET CONFIG_IPV6; do
    echo "$k=$(grep -E "^$k=" .config | head -1 | cut -d= -f2 || echo NOTSET)"
  done
} >> "${OUT}/diag.txt" 2>&1 || true

echo "===== [6/8] 编译内核 ====="
make -j"${JOBS}" archheaders prepare
make -j"${JOBS}" Image

echo "===== [7/8] 编译并安装模块 ====="
make -j"${JOBS}" modules
rm -rf "${OUT}/modules"
make -j"${JOBS}" INSTALL_MOD_PATH="${OUT}/modules" INSTALL_MOD_STRIP=1 modules_install
depmod -b "${OUT}/modules" "${KVER}" || true
cp .config "${OUT}/kernel.config"
{
  echo "--- modules ---"
  echo "ko_count=$(find "${OUT}/modules" -name '*.ko' | wc -l)"
  echo "ko_total=$(du -sb "${OUT}/modules" 2>/dev/null | cut -f1)"
  find "${OUT}/modules" -name '*.ko' -printf '%f %s\n' 2>/dev/null | sort -k2 -nr | head -15
} >> "${OUT}/diag.txt" 2>&1 || true

echo "===== [8/8] 打包 FIT / 模块 / 报告 ====="
cp arch/arm64/boot/Image "${OUT}/Image"
gzip -9 -k -f "${OUT}/Image"
xz -9 -T0 -k -f "${OUT}/Image" || true
if [ -f "${DTB}" ]; then
  cp "${DTB}" "${OUT}/ipq6000-re-ss-01.dtb"
else
  echo "  [error] 缺少 dts/ipq6000-re-ss-01.dtb"
  exit 1
fi

KCONF="${KSRC}/.config"
{
  echo "KVER=${KVER}"
  echo "Image=$(stat -c%s "${OUT}/Image")"
  echo "Image.gz=$(stat -c%s "${OUT}/Image.gz")"
  [ -f "${OUT}/Image.xz" ] && echo "Image.xz=$(stat -c%s "${OUT}/Image.xz")"
  echo "dtb=$(stat -c%s "${OUT}/ipq6000-re-ss-01.dtb")"
  echo "p16_limit=6291456"
  echo "--- 启动/存储 关键项 ---"
  for k in CONFIG_MODULES CONFIG_MD CONFIG_BLK_DEV_MD CONFIG_MD_RAID1 CONFIG_F2FS_FS \
           CONFIG_SQUASHFS CONFIG_BLK_DEV_LOOP CONFIG_MMC_SDHCI_MSM CONFIG_CGROUPS \
           CONFIG_MEMCG CONFIG_NAMESPACES CONFIG_BLK_DEV_DM CONFIG_OVERLAY_FS \
           CONFIG_REGULATOR_QCOM_SMD_RPM CONFIG_QCOM_SMD_RPM CONFIG_QCOM_SCM \
           CONFIG_IPQ_GCC_6018 CONFIG_PINCTRL_IPQ6018 CONFIG_QCOM_GDSC \
           CONFIG_ARM_QCOM_CPUFREQ_HW CONFIG_RTC_DRV_PM8XXX; do
    echo "$k=$(grep -E "^$k=" "$KCONF" | head -1 | cut -d= -f2 || echo MISSING)"
  done
  echo "--- 根文件系统 / USB 网卡兜底 ---"
  for k in CONFIG_EXT4_FS CONFIG_JBD2 CONFIG_MBCACHE CONFIG_FUSE_FS CONFIG_ZRAM \
           CONFIG_USB_DWC3_QCOM CONFIG_PHY_QCOM_QUSB2 CONFIG_PHY_QCOM_QMP_USB \
           CONFIG_USB_USBNET CONFIG_USB_RTL8152 CONFIG_USB_NET_CDCETHER \
           CONFIG_USB_NET_AX88179_178A CONFIG_USB_NET_RNDIS_HOST; do
    echo "$k=$(grep -E "^$k=" "$KCONF" | head -1 | cut -d= -f2 || echo MISSING)"
  done
  echo "--- 无线 ---"
  for k in CONFIG_WLAN CONFIG_WLAN_VENDOR_ATH CONFIG_CFG80211 CONFIG_MAC80211 CONFIG_ATH11K \
           CONFIG_ATH11K_AHB CONFIG_QRTR CONFIG_QCOM_Q6V5_WCSS CONFIG_REMOTEPROC; do
    echo "$k=$(grep -E "^$k=" "$KCONF" | head -1 | cut -d= -f2 || echo MISSING)"
  done
  echo "--- 文件系统/共享 ---"
  for k in CONFIG_FUSE_FS CONFIG_CIFS CONFIG_NFSD CONFIG_SUNRPC CONFIG_NTFS3_FS \
           CONFIG_EXFAT_FS CONFIG_BTRFS_FS CONFIG_XFS_FS CONFIG_ZRAM CONFIG_CHR_DEV_SG \
           CONFIG_USB_UAS CONFIG_SND_USB_AUDIO CONFIG_USB_VIDEO_CLASS CONFIG_MEDIA_SUPPORT \
           CONFIG_USB_DWC3_QCOM CONFIG_PHY_QCOM_QUSB2 CONFIG_SMB_SERVER CONFIG_LEDS_GPIO \
           CONFIG_INET_DIAG CONFIG_EXTCON CONFIG_POWER_RESET_MSM CONFIG_NETFILTER_XTABLES; do
    echo "$k=$(grep -E "^$k=" "$KCONF" | head -1 | cut -d= -f2 || echo MISSING)"
  done
} > "${OUT}/report.txt" 2>&1 || true

cd "${OUT}"
cat > fit.its <<'ITS'
/dts-v1/;
/ {
	description = "fnOS kernel for JDCloud RE-SS-01 (IPQ6000)";
	#address-cells = <1>;
	images {
		kernel-1 {
			description = "Linux kernel";
			data = /incbin/("Image.gz");
			type = "kernel";
			arch = "arm64";
			os = "linux";
			compression = "gzip";
			load = <0x41000000>;
			entry = <0x41000000>;
			hash-1 { algo = "sha256"; };
		};
		fdt-1 {
			description = "ipq6000-re-ss-01";
			data = /incbin/("ipq6000-re-ss-01.dtb");
			type = "flat_dt";
			arch = "arm64";
			compression = "none";
			hash-1 { algo = "sha256"; };
		};
	};
	configurations {
		default = "config-1";
		config-1 {
			description = "fnOS";
			kernel = "kernel-1";
			fdt = "fdt-1";
			chosen {
				bootargs = "console=ttyMSM0,115200n8 root=/dev/mmcblk0p27 rw rootfstype=ext4 rootwait init=/sbin/yase-init";
			};
		};
	};
};
ITS
mkimage -f fit.its fit.itb >/dev/null

if [ -f Image.xz ]; then
  sed -e 's|Image\.gz|Image.xz|' -e 's|"gzip"|"lzma"|' fit.its > fit-lzma.its
  mkimage -f fit-lzma.its fit-lzma.itb >/dev/null || echo "  [warn] lzma FIT 打包失败"
fi

tar -czf "${OUT}/yase-kmods.tar.gz" -C "${OUT}/modules" lib

echo "fit.itb=$(stat -c%s "${OUT}/fit.itb")" >> "${OUT}/report.txt"
if [ -f "${OUT}/fit-lzma.itb" ]; then
  echo "fit-lzma.itb=$(stat -c%s "${OUT}/fit-lzma.itb")" >> "${OUT}/report.txt"
fi
if [ "$(stat -c%s "${OUT}/fit.itb")" -le 6291456 ]; then
  echo "VERDICT_GZIP=OK" >> "${OUT}/report.txt"
else
  echo "VERDICT_GZIP=TOO_BIG" >> "${OUT}/report.txt"
fi
if [ -f "${OUT}/fit-lzma.itb" ] && [ "$(stat -c%s "${OUT}/fit-lzma.itb")" -le 6291456 ]; then
  echo "VERDICT_LZMA=OK" >> "${OUT}/report.txt"
fi

cat "${OUT}/report.txt"
echo "===== diag ====="
cat "${OUT}/diag.txt"
echo "===== 构建完成 ====="
