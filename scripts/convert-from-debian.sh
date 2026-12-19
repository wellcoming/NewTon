#!/usr/bin/env bash
# Convert an existing UEFI Debian/Ubuntu VPS in-place to the Arch bootc image.
# Usage (run as root on Debian/Ubuntu):
#   curl -fsSL https://raw.githubusercontent.com/wellcoming/NewTon/main/scripts/convert-from-debian.sh | bash -s -- ghcr.io/wellcoming/arch-node:latest
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "请使用 root 权限运行" >&2; exit 1; }
[[ -d /sys/firmware/efi ]] || { echo "错误: 当前机器不是 UEFI 引导（缺少 /sys/firmware/efi），请改用 Rescue 模式 dd 刷盘。" >&2; exit 1; }

IMAGE="${1:-}"
[[ -n "$IMAGE" ]] || { echo "用法: $0 <ghcr.io/你的用户名/arch-node:latest>" >&2; exit 1; }

ROOT_DEV=$(findmnt -no SOURCE /)
ROOT_FSTYPE=$(findmnt -no FSTYPE /)
ESP_DEV=$(findmnt -no SOURCE /boot/efi 2>/dev/null || findmnt -no SOURCE /efi 2>/dev/null || true)

echo "=== 转换前检查 ==="
echo "目标镜像: $IMAGE"
echo "根分区:   $ROOT_DEV ($ROOT_FSTYPE)"
echo "ESP 分区: ${ESP_DEV:-未单独挂载}"

# 1. 安装 podman（及 efibootmgr / e2fsprogs）
apt-get update
apt-get install -y podman efibootmgr e2fsprogs

# 2. 如果根分区是 ext4，composefs 后端要求启用 fs-verity 特性（支持在线开启）
if [[ "$ROOT_FSTYPE" == "ext4" ]]; then
    if ! dumpe2fs -h "$ROOT_DEV" 2>/dev/null | grep -q "verity"; then
        echo "正在为 ext4 根分区开启 fs-verity..."
        tune2fs -O verity "$ROOT_DEV"
    fi
fi

# 3. 拉取目标 bootc 镜像
podman pull "$IMAGE"

# 4. 卸载 /boot/efi 与 /boot，让 bootc 接管并写入 systemd-boot
umount /boot/efi 2>/dev/null || true
umount /efi 2>/dev/null || true
umount /boot 2>/dev/null || true

# 5. 原地安装到当前根分区（重启后自动清理旧 Debian/Ubuntu 文件）
podman run --rm --privileged --pid=host --ipc=host \
    -v /dev:/dev \
    -v /var/lib/containers:/var/lib/containers \
    -v /:/target \
    "$IMAGE" \
    bootc install to-existing-root \
        --acknowledge-destructive \
        --skip-fetch-check \
        --composefs-backend \
        --allow-missing-verity \
        --bootloader systemd \
        --cleanup \
        /target

# 6. bootc 在容器内无法改主板 EFI 启动项，宿主机补建 systemd-boot EFI 项并置顶
if [[ -n "$ESP_DEV" ]]; then
    ESP_DISK=$(lsblk -no PKNAME "$ESP_DEV" | head -n1)
    ESP_PART=$(cat "/sys/class/block/$(basename "$ESP_DEV")/partition" 2>/dev/null || true)
    if [[ -n "$ESP_DISK" && -n "$ESP_PART" ]]; then
        efibootmgr --create \
            --disk "/dev/${ESP_DISK}" \
            --part "$ESP_PART" \
            --label "Arch bootc (systemd-boot)" \
            --loader '\EFI\systemd\systemd-bootx64.efi' || true
    fi
fi

echo ""
echo "================================================================"
echo "转换完成！执行 reboot 重启后即进入 Arch bootc 系统。"
echo "重启后请用你的 mldsa44-ed25519 密钥 SSH 登录 root，运行 node-init 完成初始化。"
echo "================================================================"
