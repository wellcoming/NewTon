# NewTon — Arch bootc Node Image (Xray All-in-One: VLESS + Hysteria2 + Certbot)

基于 `ghcr.io/bootcrew/arch-bootc:latest` 的不可变 Arch Linux `bootc` 节点镜像，通过 AUR (`paru-bin`) 安装 `xray-bin` + `xray-assets-symlinks`，单进程 Xray 同时提供 **VLESS-Vision (TCP 443)** 与 **Hysteria2 (UDP 443)** 服务，证书由 **Certbot** 签发与自动续期，并通过 GitHub Actions 推送至 `ghcr.io/wellcoming/arch-node:latest`。

## 架构要点

- **不可变系统层（OCI 镜像）**：Arch Linux + `xray-bin`（原生 VLESS-Vision + Hysteria2 入站，`curvePreferences: ["X25519MLKEM768"]`）+ `certbot` + `v2ray-geoip` / `v2ray-domain-list-community` + `nftables`（UDP 20000–50000 → 443 端口跳跃）。
- **节点持久配置层（`/etc/node.env` 与 `/etc/letsencrypt/`）**：保存每台机器不变的属性（`HOST_WORD`、`DOMAIN_SUFFIX`、`ACME_EMAIL`、`UP_MBPS`、`DOWN_MBPS`、`UUID`）及 Certbot 证书。`bootc` 升级时通过 `/etc` 三方合并自动保留。
- **运行时配置（`/run/node/xray.json`）**：每次开机由 `node-render.service` 将镜像最新模板 + `/etc/node.env` 渲染到 `/run/node/xray.json`。

## 首次部署到 VPS（二选一）

### 方式 A：从现有 Debian / Ubuntu 一键原地转换（自动识别 UEFI / Legacy BIOS）
```bash
curl -fsSL https://raw.githubusercontent.com/wellcoming/NewTon/main/scripts/convert-from-debian.sh | bash -s -- ghcr.io/wellcoming/arch-node:latest
reboot
```

### 方式 B：Rescue 模式刷盘（适用于非 UEFI 或全新空盘）
1. 在 GitHub Actions 手动运行 **Build Bootable Disk Image (raw.zst)**，从 Releases 页面获取 `arch-node.raw.zst` 下载链接。
2. 在 VPS Rescue 模式执行：
   ```bash
   curl -sL <arch-node.raw.zst 链接> | zstd -d | dd of=/dev/vda bs=4M status=progress
   reboot
   ```

## 初始化节点
重启后用 `id_mldsa44_ed25519` 密钥 SSH 登录 root，运行：
```bash
node-init
```
按提示输入 `HOST_WORD`（如 `megan`/`gaemi`/`hilary`）、上下行带宽与 UUID，即写入 `/etc/node.env`、调用 Certbot（`:80` HTTP-01）签发证书、启动 Xray 并打印分享链接。

## 日常更新与回滚
- 修改 `Containerfile` 或 `rootfs/` 并 `git push main`，Actions 自动构建并推送 `ghcr.io/wellcoming/arch-node:latest`。
- 节点启用 `bootc-fetch-apply-updates.timer` 自动拉取并原子升级；也可随时手动执行：`bootc upgrade --apply`。
- 异常回滚：`bootc rollback && reboot`。
