# en7523-stock2ubi

H3C HL202-DU-C 从原厂固件迁移到 OpenWrt UBI 的一次性工具。工具在原厂系统中运行，提供分区备份、`factory.bin` 导出和 U-Boot 引导刷写；OpenWrt 固件在 U-Boot 恢复页安装。

## 使用

1. 将工具手动上传到原厂设备的 `/tmp`，在 Telnet root shell 中执行：

   ```sh
   chmod 700 /tmp/en7523-stock2ubi
   /tmp/en7523-stock2ubi --check
   /tmp/en7523-stock2ubi
   ```

   `--check` 只检查原厂布局和最小引导区，不写入；上传后会检查实际写入范围。只需备份时可用 `--backup-only` 启动。
2. 打开 `http://<原厂设备 IP>:3333/`，下载完整分区备份及**本机的 `factory.bin`（512 KiB）**。备份列表来自设备的 `/proc/mtd`，`factory.bin` 从实际 `reservearea` 导出，包含 MAC、GPON 序列号和校准数据。
3. 在页面上传同一套 **HL202-DU-C UBI** 引导镜像：`*bl1-preloader.bin`（上传上限 128 KiB）和 `*bl31-uboot.fip`（上传上限 1 MiB）。工具按实际 MTD 偏移和几何检查引导写入范围。刷写期间保持通电，成功后设备自动重启。
4. 电脑直连设备**千兆网口**，设为 `192.168.1.2/24`，打开 `http://192.168.1.1/`。在 **UBI 管理 → 写入卷** 选择 `factory`，上传本机的 `factory.bin`，偏移和总大小留空。写入成功后，再上传匹配的 `*squashfs-sysupgrade.itb`。若无法挂接 UBI，先通过 `/initramfs.html` 启动配套 RAM 安装器初始化 UBI，并在该阶段写入同一份 `factory.bin`。
5. OpenWrt 启动后，将电脑切回 `192.168.2.2/24`，访问 `http://192.168.2.1/`。

仓库不包含引导镜像或 OpenWrt 固件。

## 构建

使用 Zig 0.17.1 执行 `zig build`，生成 `zig-out/bin/en7523-stock2ubi`（ARMv7 Linux 静态可执行文件，ReleaseSmall）。仓库已包含内嵌网页，直接构建无需 Node.js。

修改前端后，使用 Node.js 22.13+ 和 pnpm 11.10.0 运行：

```sh
pnpm install --frozen-lockfile
pnpm run build
zig build
```

`pnpm dev` 可启动只读预览，`pnpm run check` 检查生成的网页是否与源码一致。

## 致谢

- [pbs05/an758x-stock2ubi](https://github.com/pbs05/an758x-stock2ubi)：提供了从原厂 Telnet shell 启动工具、通过 Web 完成备份与引导刷写的流程参考。
- [luci-theme-fluent](https://github.com/LazuliKao/luci-theme-fluent)：同款 LuCI Fluent UI 主题。
