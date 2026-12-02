# en7523-stock2ubi

Linux MTD 分区备份工具，内置 H3C HL202-DU-C 原厂固件到 OpenWrt UBI 的迁移支持。

## 使用

将工具手动上传到设备的 `/tmp`，在原厂 Telnet root shell（或其他 root shell）中执行：

```sh
chmod 700 /tmp/en7523-stock2ubi
/tmp/en7523-stock2ubi --check
/tmp/en7523-stock2ubi
```

打开 `http://<设备 IP>:3333/`。工具自动识别机型，无需指定参数：

- **通用 MTD 备份**：未匹配到迁移配置时，从 `/proc/mtd` 列出分区，可下载 `mtd-backup.tar` 或单个分区。不要求特定内核版本、SoC、分区名称或 NAND 几何；需要可读的 `/dev/mtdN` 和与设备 ABI 匹配的二进制。`--check` 检查分区节点能否只读打开。
- **HL202-DU-C 迁移**：设备树包含 `econet,en7523`，原厂厂商为 `H3CT`，型号为 `HL202-DU` 或 `HL202-DU-C` 时识别为 HL202，不限制内核或固件构建版本。刷写前仍检查 `reservearea` 标记和 NAND 布局；`--check` 检查最小刷写范围，上传后检查实际范围。`--backup-only` 禁止刷写，仍可导出校准数据。

### HL202-DU-C 迁移

1. 先点击「下载备份（TAR.GZ）」，再下载**本机的 `factory.bin`（512 KiB）**。完整备份命名为 `<SN>_<MAC>.tar.gz`（MAC 不含冒号），无法读取本机身份时命名为 `hl202-stock-backup.tar.gz`。`factory.bin` 从 `reservearea` 导出。
   已另行备份时，可在 2 秒内连点右侧「下载 factory.bin」5 次解锁，再点击下载。
2. 在页面上传同一套 **HL202-DU-C UBI** 引导镜像：`*bl1-preloader.bin`（上传上限 128 KiB）和 `*bl31-uboot.fip`（上传上限 1 MiB）。识别到可转换的原厂校准时，默认勾选「自动转换并写入 factory 卷」。工具在擦除前重新读取校准，按实际写入范围检查 NAND，先写入并校验 UBI 中的 `fip` 和 `factory`，最后写 BL1+BL2。原厂 `reservearea` 保持不变。刷写期间保持通电，成功后设备自动重启。
   选择 FIP 后，浏览器尝试在本地提取默认环境，并与已收录的 U-Boot `defenvs` 生成数据按长度及 SHA-256 匹配；其他构建显示候选。匹配的数据块不一定是 U-Boot 实际使用的环境，结果仅供查看；提取不支持的镜像不会影响上传或改写环境。
3. 电脑直连设备**千兆网口**，设为 `192.168.1.2/24`，打开 `http://192.168.1.1/`。若工具提示 `factory` 已写入且 U-Boot 能挂接 UBI，可直接上传匹配的 `*squashfs-sysupgrade.itb`。若未自动写入，先在 **UBI 管理 → 写入卷** 将本机 `factory.bin` 写入 `factory`，偏移和总大小留空。若无法挂接 UBI，通过 `/initramfs.html` 启动配套 RAM 安装器重新初始化，并在 RAM 阶段写入已备份的 `factory.bin`。
4. OpenWrt 启动后，将电脑切回 `192.168.2.2/24`，访问 `http://192.168.2.1/`。

仓库不包含引导镜像或 OpenWrt 固件。

## 构建

首次构建或修改前端后，使用 Node.js 22.13+、pnpm 11.10.0 和 Zig 0.17.1 运行：

```sh
pnpm install --frozen-lockfile
pnpm run build
zig build
```

默认生成的 `zig-out/bin/en7523-stock2ubi` 是 ARMv7 Linux 静态可执行文件（ReleaseSmall）。通用备份可用 `zig build -Dtarget=<Linux target>` 为其他 ABI 构建。`pnpm dev` 可启动只读预览，并选择本地 FIP 查看环境候选；预览模式不能刷写。`pnpm run check` 检查生成的网页是否与源码一致。

通用备份实现位于 `src/backup.zig`，HL202 的识别、校准格式及刷写布局位于 `src/hl202/`。

前端已知环境索引位于 `web/defenv-index.ts`。更新时运行 `node scripts/defenv-index.mjs /path/to/uboot-airoha-mediatek/defenvs`，将输出保存为该文件；生成规则对应 U-Boot 的 `filechk_defaultenv.h`。

## 致谢

- [pbs05/an758x-stock2ubi](https://github.com/pbs05/an758x-stock2ubi)：提供了从原厂 Telnet shell 启动工具、通过 Web 完成备份与引导刷写的流程参考。
- [luci-theme-fluent](https://github.com/LazuliKao/luci-theme-fluent)：同款 LuCI Fluent UI 主题。
