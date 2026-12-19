#!/usr/bin/env bash
# Convert an existing Debian/Ubuntu VPS (both UEFI and Legacy BIOS) in-place to the Arch bootc image.
# Usage (run as root on Debian/Ubuntu):
#   curl -fsSL https://raw.githubusercontent.com/wellcoming/NewTon/main/scripts/convert-from-debian.sh | bash -s -- ghcr.io/wellcoming/arch-node:latest
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "请使用 root 权限运行" >&2; exit 1; }

IMAGE="${1:-}"
[[ -n "$IMAGE" ]] || { echo "用法: $0 <ghcr.io/wellcoming/arch-node:latest>" >&2; exit 1; }

ROOT_DEV=$(findmnt -no SOURCE /)
ROOT_FSTYPE=$(findmnt -no FSTYPE /)
ROOT_DISK=$(lsblk -no PKNAME "$ROOT_DEV" | head -n1)
BOOT_DEV=$(findmnt -no SOURCE /boot 2>/dev/null || true)

if [[ -d /sys/firmware/efi ]]; then
    FIRMWARE="UEFI"
else
    FIRMWARE="BIOS"
fi

echo "=== 转换前检查 ==="
echo "引导模式: $FIRMWARE"
echo "目标镜像: $IMAGE"
echo "根分区:   $ROOT_DEV ($ROOT_FSTYPE) @ /dev/${ROOT_DISK}"
[[ -n "$BOOT_DEV" ]] && echo "独立/boot: $BOOT_DEV"

# 1. 安装 podman（UEFI 额外装 efibootmgr / e2fsprogs）
apt-get update
if [[ "$FIRMWARE" == "UEFI" ]]; then
    apt-get install -y podman efibootmgr e2fsprogs
else
    apt-get install -y podman
fi

# 2. 拉取目标 bootc 镜像
podman pull "$IMAGE"

if [[ "$FIRMWARE" == "UEFI" ]]; then
    # --- UEFI 路线：composefs-native + systemd-boot ---
    ESP_DEV=$(findmnt -no SOURCE /boot/efi 2>/dev/null || findmnt -no SOURCE /efi 2>/dev/null || true)

    if [[ "$ROOT_FSTYPE" == "ext4" ]]; then
        if ! dumpe2fs -h "$ROOT_DEV" 2>/dev/null | grep -q "verity"; then
            echo "正在为 ext4 根分区开启 fs-verity..."
            tune2fs -O verity "$ROOT_DEV"
        fi
    fi

    umount /boot/efi 2>/dev/null || true
    umount /efi 2>/dev/null || true
    umount /boot 2>/dev/null || true

    podman run --rm --privileged --pid=host --ipc=host --network=host \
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
else
    # --- Legacy BIOS (SeaBIOS) 路线：ostree 后端 + 镜像内 GRUB 2.16 原生 blscfg ---
    [[ -n "$ROOT_DISK" ]] || { echo "错误: 无法识别根磁盘设备" >&2; exit 1; }

    # 1) bootc 原地部署 ostree（--bootloader=none，避免强依赖 bootupd）
    podman run --rm --privileged --pid=host --ipc=host --network=host \
        -v /dev:/dev \
        -v /var/lib/containers:/var/lib/containers \
        -v /:/target \
        "$IMAGE" \
        bootc install to-existing-root \
            --acknowledge-destructive \
            --skip-fetch-check \
            --bootloader none \
            --cleanup \
            /target

    # 2) 用镜像内置的 GRUB 2.16（带原生 blsuki/blscfg 模块）写入宿主机 MBR
    #    通过新挂载点挂出根分区（或独立 /boot），绕开 bootc 刚刚创建的只读挂载状态
    GRUB_MNT=$(mktemp -d)
    trap 'umount -R "$GRUB_MNT" 2>/dev/null || true; rmdir "$GRUB_MNT" 2>/dev/null || true' EXIT
    if [[ -n "$BOOT_DEV" ]]; then
        mount "$BOOT_DEV" "$GRUB_MNT"
        BOOT_DIR_IN_CONTAINER="/grubtarget"
        BLS_PATH="/loader/entries"
    else
        mount "$ROOT_DEV" "$GRUB_MNT"
        BOOT_DIR_IN_CONTAINER="/grubtarget/boot"
        BLS_PATH="/boot/loader/entries"
    fi

    podman run --rm --privileged --pid=host --network=none \
        -v /dev:/dev \
        -v "${GRUB_MNT}:/grubtarget" \
        "$IMAGE" \
        grub-install --target=i386-pc --boot-directory="$BOOT_DIR_IN_CONTAINER" "/dev/${ROOT_DISK}"

    cat > "${GRUB_MNT}${BOOT_DIR_IN_CONTAINER#/grubtarget}/grub/grub.cfg" <<EOF
set timeout=3
set default=0
insmod all_video
insmod part_msdos
insmod part_gpt
insmod ext2
insmod btrfs
insmod xfs
insmod blsuki
blscfg --path ${BLS_PATH} --enable-fallback
EOF

    umount -R "$GRUB_MNT"
    rmdir "$GRUB_MNT"
    trap - EXIT
fi

echo ""
echo "================================================================"
echo "转换完成 (${FIRMWARE})！执行 reboot 重启后即进入 Arch bootc 系统。"
echo "重启后请用你的 id_mldsa44_ed25519 密钥 SSH 登录 root，运行 node-init 完成初始化。"
echo "================================================================"
