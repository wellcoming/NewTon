# Arch Linux bootc node image (Xray all-in-one: VLESS-Vision TCP:443 + Hysteria2 UDP:443 + Certbot 5.11.0+)
# Base: daily-tested Arch bootc image from bootcrew/mono

# Stage 1: Build AUR packages (paru-bin -> xray-bin + xray-assets-symlinks) in a throwaway stage
# so base-devel / build user / makepkg caches never bloat the final bootc OS image.
FROM docker.io/archlinux/archlinux:latest AS aur-builder

RUN pacman -Syu --noconfirm base-devel git sudo gettext && \
    useradd -m -G wheel builder && \
    echo '%wheel ALL=(ALL:ALL) NOPASSWD: ALL' > /etc/sudoers.d/builder

USER builder
WORKDIR /home/builder

# Bootstrap paru-bin
RUN git clone --depth=1 https://aur.archlinux.org/paru-bin.git && \
    cd paru-bin && \
    makepkg -si --noconfirm

# Build xray-bin and xray-assets-symlinks into standalone .pkg.tar.zst artifacts
RUN mkdir -p /home/builder/pkgs && \
    echo 'OPTIONS+=(!debug)' >> /home/builder/.makepkg.conf && \
    PKGDEST=/home/builder/pkgs paru -S --noconfirm --skipreview --needed \
        xray-bin xray-assets-symlinks && \
    ls -la /home/builder/pkgs

# Stage 2: Final bootable Arch bootc OS image
FROM ghcr.io/bootcrew/arch-bootc:latest

# System tools + Certbot + Caddy (h1/h2c fallback proxy) + GRUB 2.16 (BIOS blscfg) + official geoip/geosite data for Xray
RUN pacman -Syu --noconfirm --needed \
        nftables \
        gettext \
        util-linux \
        certbot \
        caddy \
        grub \
        v2ray-geoip \
        v2ray-domain-list-community && \
    pacman -Scc --noconfirm

# Install AUR packages built in Stage 1 (xray-bin + xray-assets-symlinks)
COPY --from=aur-builder /home/builder/pkgs/*.pkg.tar.zst /tmp/aur-pkgs/
RUN pacman -U --noconfirm /tmp/aur-pkgs/*.pkg.tar.zst && \
    rm -rf /tmp/aur-pkgs

# Install immutable templates, scripts, nftables rules, SSH hardening & systemd units
COPY rootfs/ /

RUN chmod 0755 /usr/bin/node-init /usr/bin/node-render /usr/lib/bootc/fedora-bootc-destructive-cleanup

# Enable services & timers in the image (node-specific units wait on /etc/node.env)
RUN systemctl enable \
        sshd.service \
        nftables.service \
        caddy.service \
        node-render.service \
        xray.service \
        certbot-renew.timer \
        bootc-fetch-apply-updates.timer

# Include ostree dracut module alongside bootc so both UEFI (composefs) and Legacy BIOS (ostree+GRUB) boot cleanly
RUN printf 'add_dracutmodules+=" ostree "\n' > /usr/lib/dracut/dracut.conf.d/35-ostree-bios.conf && \
    KVER=$(basename "$(find /usr/lib/modules -mindepth 1 -maxdepth 1 -type d | head -n 1)") && \
    dracut --force "/usr/lib/modules/${KVER}/initramfs.img" "${KVER}"

# Validate bootc filesystem layout compliance
RUN bootc container lint --no-truncate

