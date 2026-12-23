# CMCC RAX3000Q / RAX3000QY OpenWrt 移植说明

本文档记录 CMCC RAX3000Q（含 RAX3000QY）的移植基线、硬件适配、关键问题处理、NSS/Wi-Fi 功能、DEFAULT 镜像组合及验证结果；2026-12-24 Linux 7.3.10 适配与回归记录位于独立测试分支 `rax3000q-kernel-7.3.10`（第 15 节），基于官方 Linux 7.3.11 stable 的回归位于独立测试分支 `rax3000q-kernel-7.3.11`（第 16 节），基于官方 Linux 7.4.0 mainline 的最新移植记录位于独立测试分支 `rax3000q-kernel-7.4`（第 17 节），均未合并到 `rax3000q-port`。

## 1. 硬件概要

| 项目 | 规格 |
|---|---|
| 型号 | CMCC RAX3000Q / RAX3000QY |
| SoC | Qualcomm IPQ5018（IPQ50xx） |
| 5 GHz 射频 | QCN6122（Q6，与 IPQ5018 组成双频） |
| 交换芯片 | QCA8337（1 WAN + 3 LAN） |
| 内存 | 256 MiB（实测 Linux MemTotal 约 172 MiB） |
| SPI-NAND | 128 MiB，2048 字节页，64 字节 OOB，128 KiB 擦除块 |
| 无线板型 | 2.4 GHz `board_id 0x24`；5 GHz QCN6122 `board_id 0x60` |
| LED | 红/绿状态灯、蓝色 WAN 灯 |
| 按键 | reset（GPIO23）、wps（GPIO38） |

已知 NAND 芯片变体：

| 芯片 | 厂商/设备 ID | 支持方式 |
|---|---|---|
| GigaDevice GD5F1GQ5REYIG | 0xC8 | 现有 `gigadevice.c` 的 GD5F1GQ5RExxG/RExxH 条目 |
| Dosilicon DS35M1GA | 0xE5 / 0x21，raw ID `e5 21 e5 21 00` | `0416-mtd-spinand-add-support-for-Dosilicon-DS35M1GA.patch` |
| Dosilicon DS35Q1GA | 0xE5 / 0x71 | 同一补丁中的 mainline Dosilicon 驱动 |

若日志出现 `unknown raw ID e521e52100` 且只有部分/没有 `qcom,smem-part` 分区，优先检查 `dmesg | grep spi-nand`，确认是否遇到新的 NAND 变体。

## 2. 软件基线与版本

- 分支：移植基线 `rax3000q-port`（基于 `c3po-tag-8021q`）；Linux 7.3.10 独立测试分支 `rax3000q-kernel-7.3.10`；Linux 7.3.11 独立测试分支 `rax3000q-kernel-7.3.11`；最新 Linux 7.4.0 独立测试分支 `rax3000q-kernel-7.4`
- OpenWrt：main（SNAPSHOT），Linux 6.18.67（2026-12-24 独立测试分支 `rax3000q-kernel-7.3.10` 启用 testing kernel 7.3.10、`rax3000q-kernel-7.3.11` 启用 7.3.11、`rax3000q-kernel-7.4` 启用 7.4.0；最新 7.4.0 记录见第 17 节，7.3.11 见第 16 节，7.3.10 见第 15 节）
- NSS 路径：上游 `stmmac` / `dwmac-ipq5018` + `qca-dwmac-nss` 胶水层
- NSS 固件：12.2-156，256 MB 板使用 NSS low profile
- DSA / 交换拓扑：`qca8k` QCA8337 + `tag_8021q`（`qca-8021q` tagger）+ `qca-dsa-nss`
- 256m 组配置：`CONFIG_ATH11K_NSS_MEM_PROFILE_256M=y`、`CONFIG_ATH11K_NSS_SUPPORT=y`、`CONFIG_NSS_MEM_PROFILE_LOW=y`、`CONFIG_NSS_FIRMWARE_VERSION_12_2=y`

## 3. 存储与启动布局

### 3.1 官方分区

DTS 使用 `qcom,smem-part`，从 bootloader SMEM 分区表读取 19 个 MTD 分区，关键分区如下：

| MTD 名称 | 大小 | 说明 |
|---|---|---|
| `0:art` | 1 MiB | 射频校准数据；起始 MAC 区域在这些设备上为空/擦除 |
| `rootfs` / `rootfs_1` | 各 48 MiB（`0x3000000`） | 官方 A/B 槽位；根据 BOOTCONFIG 活动槽位名称可能互换 |
| `tzparam` | 10 MiB（`0xa40000`） | 工厂参数 UBI 容器；MAC 文件所在 |
| `tzbak` | 10 MiB（`0xa40000`） | `tzparam` 的备份镜像 |

实测分区偏移示例（mtd15 `rootfs` 在 `0x3900000`，mtd16 `rootfs_1` 在 `0x900000`，mtd17 `tzparam` 在 `0x6900000`）。设备物理偏移与命名由 SMEM/U-Boot 槽位交换决定，不能只按固定偏移硬编码。

- 镜像大小检查限制为单个 48 MiB rootfs 槽位（`IMAGE_SIZE := 49152k`）。
- U-Boot `bootipq` 从活动槽位的 UBI `kernel` 卷读取 FIT kernel；`fsbootargs` 默认 `ubi.mtd=rootfs ...`，DT `bootargs-append` 添加 `root=/dev/ubiblock0_1 swiotlb=1 coherent_pool=512K`，最终由后出现的 `root=` 生效。
- `sysupgrade` 使用 `elecom_upgrade_prepare` 读取 BOOTCONFIG 当前槽位并映射到当前活动 `rootfs`，由 `nand_do_upgrade` 原位重写活动槽位。
- 当前不支持自动切换 A/B 槽位；升级重写当前活动槽位。升级前需保留 NAND 备份（本次移植已做全盘 mtd 备份）并确认 U-Boot 救援通道可用。

### 3.2 产物

- initramfs：`openwrt-qualcommax-ipq50xx-cmcc_rax3000q-initramfs-uImage.itb`
- factory UBI：`openwrt-qualcommax-ipq50xx-cmcc_rax3000q-squashfs-factory.ubi`
- sysupgrade：`openwrt-qualcommax-ipq50xx-cmcc_rax3000q-squashfs-sysupgrade.bin`（tar 内含 FIT kernel + squashfs rootfs）

## 4. DTS 与硬件适配

DTS：`target/linux/qualcommax/dts/ipq5018-rax3000q.dts`

关键配置：

- 设备树：`compatible = "cmcc,rax3000q", "qcom,ipq5018"`。
- 保留内存：`q6_region_qcn6122_1`（`0x4d200000`，大小 `0xd00000`）、`m3_dump_qcn6122_1`（`0x4df00000`，大小 `0x100000`）；`&nss_region` 调整为 8 MiB。
- 启动参数：`root=/dev/ubiblock0_1 swiotlb=1 coherent_pool=512K`。
- LED：红色状态 GPIO24、绿色状态 GPIO19、蓝色 WAN GPIO17；`boot/failsafe/upgrade` 用红灯，`running` 用绿灯。
- 按键：`reset`（GPIO23，KEY_RESTART）、`wps`（GPIO38，KEY_WPS_BUTTON）。
- QCA8337：MDIO 地址 17（`switch1: ethernet-switch@11`）：
  - port 6：SGMII CPU 口，连接 GMAC1（`gmac1`，DSA conduit `eth0`）
  - port 1：WAN（PHY 0）
  - port 2：lan1（PHY 1）
  - port 4：lan2（PHY 3）
  - port 5：lan3（PHY 4）
  - port 3 / PHY 2：SoC GE PHY 第二 CPU 链路，保持未使用
- `gmac1` 使用 SGMII fixed-link 1000full，`uniphy0` 提供 25 MHz。
- 重要修复：`&gmac1` 与 WAN 口不保留 `nvmem-cells`/`0:art` 引用。由于这些设备 `0:art` 起始无有效 MAC，且分区/SPI-NAND 探测未完成时 NVMEM 会永久返回 `-EPROBE_DEFER`，导致 GMAC 永远不 probe、系统无 `eth0`；移除后网络正常。
- 射频节点：
  - `wifi`（IPQ5018 2.4G）：`qcom,board_id = <0x24>`，`qcom,calibration-variant = "CMCC-RAX3000Q"`，`qcom,ath11k-fw-memory-mode = <2>`。
  - `wifi1`（QCN6122 5G）：`qcom,board_id = <0x60>`，同一校准变体，`memory-region` 指向 QCN6122 保留内存，`fw-memory-mode = <2>`。
  - QMI 在该板报告 `0xff`，通过 `package/kernel/mac80211/patches/ath11k/959-wifi-ath11k-allow-qcom-board-id-from-DT.patch` 允许从 DT 读取 board id。
  - 板级数据位于 `package/firmware/ipq-wifi/board-cmcc_rax3000q.*`，包名 `ipq-wifi-cmcc_rax3000q`。

## 5. NAND 支持细节

- 当前设备实际使用 Dosilicon DS35M1GA，原内核 spinand 无匹配项时探测失败，导致 MTD 分区不可用。
- `0416-mtd-spinand-add-support-for-Dosilicon-DS35M1GA.patch` 导入 mainline `dosilicon.c`，注册到 spinand core/Makefile，覆盖 DS35M1GA 与 DS35Q1GA。
- 验证结果：`dmesg` 中 `Dosilicon SPI NAND was found`，识别 128 MiB、128 KiB block、2048 page、64 OOB，并成功建立 19 个 `qcom,smem-part` 分区。
- 另一变体 GigaDevice GD5F1GQ5REYIG 使用现有驱动，无需额外补丁；后续遇到新的 `unknown raw ID` 应优先补充 spinand 驱动/ID 表。

## 6. MAC 地址读取与配置流程

RAX3000Q 不能依赖 `0:art` 偏移读取 MAC；`0:art` 起始区域为空，工厂 MAC 预期保存在 `tzparam` 分区 UBI 容器中的 `tzparam` UBIFS 卷（文本文件 `mac_address`，兼容 `mac`）。

### 6.1 早期读取

- `lib/preinit/09_mount_tzparam` 在最早期 `preinit_main` 阶段运行（脚本按 `09_` 命名，早于 failsafe/network/config_generate）：
  - 短暂等待 MTD 分区表与 `/dev/mtdN` 就绪；
  - 若 UBI 尚未挂接则主动 `ubiattach` 并带重试；
  - 手动创建 UBI 设备及卷节点；
  - 只读挂载 `tzparam` 卷，读取并校验 `mac_address`/`mac`，缓存到 `/tmp/tzparam_mac`；
  - 挂载或文件无效时尝试 RW 修复、从 `tzbak` 恢复，最终失败则回退默认流程，不阻塞启动。
- `lib/functions/tzparam.sh` 提供 MAC 合法性校验、读取与缓存查询。
- 当前测试机初始 `tzparam`/`tzbak` 均为空 UBI 容器（无用户卷、布局区全零），且全盘无 MAC 字符串；此时日志为 `tzparam: no valid MAC available, using default handling`，`eth0/br-lan` 使用每次启动随机 stmmac MAC，射频保留 ART 默认 `00:03:7f:12:34:56`。
- 已实测向 `tzparam` 写入 4 MiB UBIFS 卷及 `mac_address` 文件（内容 `7C:6A:60:36:1A:36`）后重启生效。生成镜像可用主机 `staging_dir/host/bin/mkfs.ubifs -m 2048 -e 126976 -c 32 -o ...`，设备端 `ubimkvol /dev/ubiX -N tzparam -s 4MiB` + `ubiupdatevol /dev/ubiX_0 image.ubifs`。

### 6.2 派生规则

以 label MAC 第四个字节为基准：

| 用途 | 偏移/规则 | 示例（label `7c:6a:60:36:1a:36`） |
|---|---|---|
| WAN / label | +0 | `7c:6a:60:36:1a:36` |
| LAN / eth0 / lan1 | 第四字节 +0x10 | `7c:6a:60:46:1a:36` |
| lan2 / lan3 | LAN +1 / +2 | `...:37` / `...:38` |
| 2.4 GHz | 第四字节 +0x20 | `7c:6a:60:56:1a:36` |
| 5 GHz | 第四字节 +0x30 | `7c:6a:60:66:1a:36` |

- `board.d/02_network` 设置 label、WAN/eth0/lan1-3 `network_device` MAC 默认值。
- `hotplug.d/firmware/11-ath11k-caldata` 从 `0:art` 提取 2.4G（`0x1000`，`0x20000`）与 5G（`0x26800`，`0x20000`）校准数据并 patch MAC。
- `uci-defaults/99_rax3000q_defaults` 固定 `br-lan` UCI 设备 MAC 为 LAN MAC（netifd 不通过 board.json `network_device` 的 `br-lan` key 设置桥 MAC）。
- `lib/preinit/81_rax3000q_mac`（`80_mount_root` 之后、`82_config_generate` 之前）在存在有效 tzparam MAC 时：
  - 若 `/etc/board-base.json` 不包含该 MAC，则删除重建，触发 board.d 重新生成；
  - 若已缓存 ath11k caldata 文件的 MAC 不匹配，则删除缓存让固件热插拔重新提取；
  - 更新 `br-lan` UCI MAC。
  这样即使设备首次启动时 tzparam 为空、之后才写入 MAC，单纯重启也能自动修正所有 MAC 相关缓存，无需手工删除缓存。

## 7. Wi-Fi 配置与漫游

### 7.1 默认配置

首次启动默认与前期移植版本保持一致：

- 2.4 GHz：`RAX3000Q-2G`，开放（`encryption='none'`），默认启用（`disabled='0'`）
- 5 GHz：`RAX3000Q-5G`，开放，默认启用
- 国家码：`CN`

实现方式：

- `board.d/04_defaults` 调用 `ucidef_set_country "CN"` 和 `ucidef_set_wireless 2g/5g ... none`，生成 `board-base.json` 的 `wlan.defaults.ssids`。国家码非空是 `mac80211.uc` 对 5 GHz 采用 defaults 的必要条件。
- `uci-defaults/99_rax3000q_defaults` 在首次启动时，如果 `/etc/config/wireless` 还没有 `radio0`，会预写入 `radio0/radio1` 与 `default_radio0/1` 配置。原因：启动早期 `wifi config` 运行时 ath11k phy 尚未注册，netifd 先以空无线配置启动；预置配置可让 netifd 在 phy 后续出现时通过 `network.wireless retry` 自动拉起已启用 AP。
- 实测全新 `sysupgrade -n` 首次启动及再次重启后，两个 AP 均自动 `AP-ENABLED`，无需人工执行 `wifi reload`/UCI 配置。

### 7.2 wpad 与 802.11k/v/r / usteer

- DEFAULT 镜像使用 `wpad-mbedtls`（完整 hostapd/wpa_supplicant）替换 `wpad-basic-mbedtls`，编译包含 802.11k RRM、802.11v WNM/BSS Transition、802.11r FT。
- UCI 选项 `ieee80211k`、`bss_transition`、`wnm_sleep_mode`、`ieee80211r`、`mobility_domain`、`ft_over_ds`、`ft_psk_generate_local` 会渲染进 hostapd 配置；例：`rrm_neighbor_report=1`、`rrm_beacon_report=1`、`bss_transition=1`、`wnm_sleep_mode=1`、`mobility_domain=7c6a`、`ft_over_ds=1`、`wpa_key_mgmt=WPA-PSK FT-PSK`（需 WPA2/更高加密；开放网络下 11r 不启用）。
- 已启用 `usteer` 和 `luci-app-usteer`；`ubus call usteer local_info` 可看到两个本地 BSS 及 `rrm_nr` 邻居报告信息。
- 256 MB 限制：ath11k 使用 `memory profile 256M`，`fw_memory_mode=2`，NSS 低内存配置；系统启动后约 46–50 MiB 可用内存（含 zram、LuCI、usteer 和双 AP）。

## 8. NSS 交换与加速

- DSA 拓扑：`qca-8021q` tagger，`qca-dsa-nss` 为每个独立端口/桥/VLAN 上层接口创建 firmware VLAN 节点。当前见 `wan`（vid 3073）和 `br-lan`（vid 3088，端口 lan1/lan2/lan3）。
- 关键模块：`kmod-qca-dwmac-nss`、`kmod-qca-nss-drv`、`kmod-qca-nss-ecm`、`kmod-qca-nss-drv-vlan-mgr`、`kmod-qca-nss-drv-pppoe`、`kmod-qca-dsa-nss`、`kmod-qca8337-nss`。
- `nss` 服务与 `nss-dwmac-up` 负责按顺序 arm GMAC、加载 NSS firmware、创建 DSA/VLAN 节点、加载 Wi-Fi offload、加载 ECM 与 PPPoE manager，并在启动后处理 PPPoE 接口重新拉起等逻辑。
- 已实测/验证：
  - `nss-status`：`OFFLOAD ACTIVE`，firmware `NSS.FW.12.2-156-MP.R`，`pppoe-mgr=1`，ECM loaded；
  - Wi-Fi offload：`wifili` 统计存在 IPQ5018 / QCN6122 数据路径计数；
  - LAN/有线：30 MiB SSH 流量经 NSS 传输，`drv_rx/tx_skb` 增长，无 alloc/queue/descriptor 错误；
  - VLAN：在 lan1 创建 VLAN 20 上层接口时生成 NSS VLAN node（`vid 20`），删除后正常回收；
  - NAT：firewall4 wan zone `masq=1`，生成 `masquerade` 规则；ECM 参数 `front_end_selection=1`；
  - PPPoE：`qca_nss_pppoe` 已加载，`ppp-mod-pppoe`/`pppd`/`pppoe.so` 存在。
- 受当前测试环境无 WAN 上联、无无线客户端限制，PPPoE/NAT 实际转发吞吐及 Wi-Fi STA 吞吐/漫游切换未做端到端实测；模块、ECM、PPPoE manager、NSS 节点和防火墙 NAT 规则均已确认加载。后续建议接入真实 PPPoE WAN 和无线 STA 做吞吐/掉线/漫游验证。

## 9. DEFAULT 功能集合

设备 `Device/cmcc_rax3000q` 在 OpenWrt 默认 router 包集合基础上额外启用：

- `luci`（包含 `luci-light`、`luci-app-firewall`、`luci-app-package-manager`、`uhttpd`、`rpcd`）
- `luci-app-nss` / `luci-app-usteer`
- `-wpad-basic-mbedtls wpad-mbedtls`
- `usteer`
- `nss-tools-dwmac`（提供 `/usr/sbin/nss-status` 及 NSS 启动脚本）、`nssinfo`
- `kmod-qca-nss-drv-pppoe`
- `zram-swap`（依赖 `kmod-zram`；256 MB 板默认创建 86 MiB zram0 swap，算法 lzo-rle）
- 原有 `ath11k-firmware-ipq5018-qcn6122`、`ipq-wifi-cmcc_rax3000q`、NSS DSA/ECM/VLAN/交换驱动包
- `nss-tools-dwmac` 自带 `98-nss-offload`、`99-nss-topology`，并保留 `99_rax3000q_defaults` 的时区/NTP、Wi-Fi 默认配置和 br-lan MAC 固定。

## 10. 构建与当前产物

常用命令（项目根目录）：

```sh
make defconfig
make -j$(nproc)
```

当前 DEFAULT 测试固件产物（SHA256，2026-12-24 基于官方 Linux 7.4.0 mainline 的版本，revision `r0+40359-3abb85f3ce`，kernel 7.4.0）：

| 文件 | SHA256 |
|---|---|
| `openwrt-qualcommax-ipq50xx-cmcc_rax3000q-initramfs-uImage.itb` | `ce03f37d4428ab12cb21614cbbb55adc50e4bca6690d1904984e2fb6840641c7` |
| `openwrt-qualcommax-ipq50xx-cmcc_rax3000q-squashfs-factory.ubi` | `4c0b2c9909dca6be33e63d24f34a2fc649d7ae125fe6b6b169a00e988e7bd4d3` |
| `openwrt-qualcommax-ipq50xx-cmcc_rax3000q-squashfs-sysupgrade.bin` | `a5a13fe8d99f8160cb48d8ecf6b7ad26ab74212176781b8956723a1b05a97ece` |

> 上表为 2026-12-24 Linux 7.4.0 testing kernel（官方 kernel.org mainline，尚无 7.4.x stable 点版本）适配后的最新测试版本（测试分支 `rax3000q-kernel-7.4`，kernel 7.4.0），已刷入测试设备 `192.168.1.1` 并通过回归。最终使用 `.config-rax3000q-packages` 执行 `make world` 生成软件包仓库时会覆盖 `bin/targets/` 中的镜像产物，测试通过的 DEFAULT 固件及 packages 以 `~/RAX3000QY_FIRMWARES/RAX3000QY_20261224-7.4.0.zip` 与 `.claude/firmware-7.4.0/` 归档为准；7.3.11/7.3.10 版本保留在 `~/RAX3000QY_FIRMWARES/` 对应压缩包与 `.claude/firmware-7.3.11/`、`.claude/firmware-7.3.10/`，详见第 17、16、15 节。

验证流程：通过已有可启动 ramdisk/固件 SSH 到 `192.168.1.1`，`sha256sum` 校验后 `sysupgrade -n -v /tmp/sysupgrade.bin` 写入 NAND 活动槽位，重启验证；本次 DEFAULT 固件已验证 `sysupgrade -n`、重复重启、MAC 派生、默认 Wi-Fi 自动开启、LuCI、zram、usteer、NSS/ECM/VLAN/PPPoE 模块。

## 11. 关键文件索引

| 路径 | 说明 |
|---|---|
| `target/linux/qualcommax/dts/ipq5018-rax3000q.dts` | 设备 DTS（网络/交换/LED/按键/射频/内存） |
| `target/linux/qualcommax/patches-6.18/0416-mtd-spinand-add-support-for-Dosilicon-DS35M1GA.patch` | Dosilicon SPI-NAND 支持 |
| `target/linux/qualcommax/image/ipq50xx.mk` | 映像大小（48 MiB）与 DEFAULT 包集合 |
| `target/linux/qualcommax/ipq50xx/base-files/etc/board.d/02_network` | 接口与 tzparam MAC 派生 |
| `target/linux/qualcommax/ipq50xx/base-files/etc/board.d/01_leds` | LED 配置 |
| `target/linux/qualcommax/ipq50xx/base-files/etc/board.d/04_defaults` | 默认 Wi-Fi SSID/开放/国家码 defaults |
| `target/linux/qualcommax/ipq50xx/base-files/etc/uci-defaults/99_rax3000q_defaults` | 首次启动时区/NTP、Wi-Fi 预置、br-lan MAC |
| `target/linux/qualcommax/ipq50xx/base-files/lib/functions/tzparam.sh` | tzparam MAC 读取/校验 |
| `target/linux/qualcommax/ipq50xx/base-files/lib/preinit/09_mount_tzparam` | 早期 tzparam 挂载、重试、回退 |
| `target/linux/qualcommax/ipq50xx/base-files/lib/preinit/81_rax3000q_mac` | MAC 相关缓存刷新与 br-lan 固定 |
| `target/linux/qualcommax/ipq50xx/base-files/etc/hotplug.d/firmware/11-ath11k-caldata` | 2.4G/5G 校准提取与 MAC patch |
| `package/firmware/ipq-wifi/` | `ipq-wifi-cmcc_rax3000q` 板级数据 |
| `package/kernel/mac80211/patches/ath11k/959-wifi-ath11k-allow-qcom-board-id-from-DT.patch` | 允许 DT 指定 ath11k board id |
| `package/nss/nss-tools/` | `nss-status`、NSS 启动与 DSA 拓扑脚本 |
| `target/linux/generic/kernel-7.4` | Linux 7.4.0 版本/官方 tarball hash 定义 |
| `target/linux/qualcommax/patches-7.4/` | qualcommax Linux 7.4 补丁集（含 NSS/ECM/DSA/DTS 适配） |
| `package/kernel/mac80211/patches/subsys/991-wifi-use-netdev-hw-addr-list-count-helpers.patch` | mac80211 backports 7.2 适配 Linux 7.4 `netdev_hw_addr_list` 计数 helper |
| `README.ipq50xx.md` | 主分支说明中的 RAX3000Q 章节 |

## 12. 提交记录与标签

主要提交（自基线 `c68836688b` 起）：

- `b74e6a06d9` qualcommax: ipq50xx: restore CMCC RAX3000Q MAC addresses from tzparam
- `6b405bcc1c` qualcommax: ipq50xx: add RAX3000Q first-boot defaults
- `7cfa6844f9` qualcommax: ipq50xx: enable Wi-Fi and NSS offload on CMCC RAX3000Q
- `64df167c59` qualcommax: ipq50xx: size RAX3000Q image for the 48 MiB A/B slots
- `458593a487` qualcommax: ipq50xx: document CMCC RAX3000Q porting notes
- `2d8d7642a9` nss-tools: add a CMCC RAX3000Q fallback trunk topology
- `4c53717c88` qualcommax: ipq50xx: fix CMCC RAX3000Q QCA8337 CPU port
- `3644b9c0e4` qualcommax: ipq50xx: drop broken ART nvmem cells from RAX3000Q gmac1
- `f34e99abe5` qualcommax: ipq50xx: add Dosilicon DS35M1GA SPI-NAND support
- `54a9b858db` qualcommax: ipq50xx: document RAX3000Q NAND variants and empty tzparam
- `5c59585f0e` qualcommax: ipq50xx: harden RAX3000Q early tzparam probing
- `3f97a93dcf` qualcommax: ipq50xx: refresh RAX3000Q MAC-derived caches on boot
- `ca377de7ac` qualcommax: ipq50xx: add RAX3000Q DEFAULT feature-set image

本地标签：

- `ipq50xx-rax3000q-2026.12.21` — 移植基础版本（不含 DEFAULT 功能集合/默认开放 WiFi 预置）
- `ipq50xx-rax3000q-2026.12.21-DEFAULT` — DEFAULT 功能集合版本，默认双频开放且启用 AP（`RAX3000Q-2G` / `RAX3000Q-5G`）
- `ipq50xx-rax3000q-2026.12.23-kernel-6.18.68-stable` — 2026-12-23 上游同步与 6.18.68 回归，`rax3000q-port` 分支基线
- `ipq50xx-rax3000q-2026.12.24-kernel-7.3.10` — 2026-12-24 Linux 7.3.10 适配、apk-tools 修复与回归，指向独立测试分支 `rax3000q-kernel-7.3.10` 最终提交
- `ipq50xx-rax3000q-2026.12.24-kernel-7.3.11` — 2026-12-24 官方 Linux 7.3.11 stable 移植与回归，指向独立测试分支 `rax3000q-kernel-7.3.11` 最终提交
- `ipq50xx-rax3000q-2026.12.24-kernel-7.4.0` — 2026-12-24 官方 Linux 7.4.0 mainline 移植与回归，指向独立测试分支 `rax3000q-kernel-7.4` 最终提交

## 13. 已知限制与后续建议

1. 当前 sysupgrade 重写活动 `rootfs` 槽位，不自动切换 `rootfs_1`；如需 A/B 回滚应基于 BOOTCONFIG/U-Boot 规则另行实现并验证。
2. 未配置/空 `tzparam` 时 MAC 回退默认流程：`eth0/br-lan` 每次启动随机，2.4G/5G 共用 ART 默认 `00:03:7f:12:34:56`；量产/测试应写入每台设备唯一 `tzparam` 的 `mac_address`。
3. 需要在有 WAN 上联和无线 STA 的真实环境中继续验证：PPPoE 拨号/NAT 线速、Wi-Fi 客户端吞吐、802.11k/v/r 漫游切换、usteer 实际引导效果。
4. 256 MB 内存余量较小（DEFAULT 全部服务启用后约 46 MiB available），额外安装软件包时需关注内存与 zram 使用。
5. 新批次若出现第三种 NAND 芯片，需在 `drivers/mtd/nand/spi` 增加对应厂商驱动/ID 并重新验证分区探测。

## 14. 2026-12-23 上游同步与回归

### 14.1 同步流程

- 本地基线分支：`rax3000q-port`（同步前 HEAD `e7ba2cdb0c`）。
- 上游主分支：`https://github.com/kuncy7/openwrt-nss-edma` 的 `c3po-tag-8021q`（同步时 HEAD `49e4a70650`）。
- 按 OpenWrt 合并式历史管理：从 `rax3000q-port` 创建测试分支 `rax3000q-sync-20261223`，合入 `origin/c3po-tag-8021q`，合并提交 `fdcaf266a1`，无冲突，原有本地移植提交全部保留；上游新增 224 个提交。
- 上游同步内容包含 OpenWrt main 2026-12-21 合并、内核 6.18 升级至 6.18.68、qualcommax 的 qca_ppe/qca_edma/QCA8081/ipq60xx 修复、ipq50xx CR880x NAND ECC 调整（`49e4a70650`）以及工具链/Rust/构建工具更新。
- 验收完成后以快进方式合并回 `rax3000q-port` 并删除测试分支 `rax3000q-sync-20261223`。

### 14.2 配置基线

- 同步后在默认配置上执行 `make defconfig`，有 10 个符号变化并刷新 `.config-rax3000q-default`：
  `CONFIG_HOST_HAS_PREBUILT_RUST=y`、`CONFIG_RUST_PANIC_IMMEDIATE_ABORT=y`、`CONFIG_RUST_PREFER_DYNAMIC=y`、`CONFIG_USE_CBINDGEN=y`、`CONFIG_USE_CORROSION=y`、`CONFIG_USE_RUST_PREBUILT=y`、`CONFIG_USE_RUST_TOOLCHAIN=y`；移除 `CONFIG_PACKAGE_rust`；关闭 `TARGET_exynos`、`TARGET_spacemit`。
- 构建完成后 `.config` 已恢复为与 `.config-rax3000q-default` 一致。

### 14.3 测试固件与设备回归

测试版本：`r0+40104-fdcaf266a1`，Linux 6.18.68；DEFAULT 功能集合，48 MiB A/B 槽位限制校验通过，manifest 共 191 个包且所有 `kmod-*` 版本均为 `6.18.68.*`，`sha256sums` 校验全部通过。

| 文件 | SHA256 |
|---|---|
| `openwrt-qualcommax-ipq50xx-cmcc_rax3000q-initramfs-uImage.itb` | `11b58e7a3c60035bde3c26e1a6109e06d47a45267454348b13a0f6e108f97c63` |
| `openwrt-qualcommax-ipq50xx-cmcc_rax3000q-squashfs-factory.ubi` | `a77e3419ec4a4619744f36c850e81409c84dd925a228ad2ef0f6ad872951c46f` |
| `openwrt-qualcommax-ipq50xx-cmcc_rax3000q-squashfs-sysupgrade.bin` | `2a2d170ded85cdf26040470bceb252ceabae3959c9401a4b32e9be5f53c454ae` |
| `openwrt-qualcommax-ipq50xx-cmcc_rax3000q.manifest` | `a36f701663d9e714f83dc5ec1e442de8457a9cbc85279da6a66d366e673a159d` |
| `profiles.json` | `8444463187aaec1b5f4fd9e309e783161c11456d3c724a627bd7617e4a1f7cb5` |
| `version.buildinfo` | `3854936aa8b81aec523585c4029e3960e5dcab44630cddcb9b50e7131641847c`（内容 `r0+40104-fdcaf266a1`） |
| `config.buildinfo` | `5577630f1358754ed16fa3589fa69badc59cc5ea5a21cb2fecb0a94fc429145c` |
| `feeds.buildinfo` | `55664ab98c1cce04d34d59f2f6ff547d3640d259b26379cf3f8cafa6e91b34c2` |

设备回归（`192.168.1.1`）：

1. 刷机前完成全盘 NAND 备份（19 个分区，raw 约 125.5 MiB，本地备份位于 `.claude/backups/nand-192.168.1.1-20261223-113417/`）。
2. 校验 hash 后执行 `sysupgrade -n` 清空配置刷写，首次启动与二次重启均正常进入系统，确认运行内核 6.18.68、版本 `r0+40104-fdcaf266a1`、默认配置生效。
3. `tzparam` MAC 读取生效：`7c:6a:60:36:1a:36` 及派生 MAC 正确；默认双频开放 AP `RAX3000Q-2G` / `RAX3000Q-5G` 自动开启；usteer、LuCI 正常。
4. NSS：`nss-status` 显示 `OFFLOAD ACTIVE`，固件 `NSS.FW.12.2-156-MP.R`；DSA 节点 `wan`（vid3073）与 `br-lan`（vid3088）存在，ECM `loaded=1`、`pppoe-mgr=1`，双射频 Wi-Fi offload 生效。
5. 内存：zram 启用（88060 KB），DEFAULT 全部服务运行后约 46 MiB available。
6. 内核日志仅见已知良性提示（psci、rdinit、urandom-seed、procd `firmware-2.bin` 回退、odhcpd 无默认路由），未见 NSS/ath11k/交换/存储异常。

### 14.4 packages 插件编译配置

新增 `.config-rax3000q-packages`（基于同步后的 `.config-rax3000q-default` 完整配置），用于后续按需安装扩展插件模块。显式以 `=m` 选择 33 个包/模块请求（来自 `.github/ci/ipq50xx/kmods-extra.config`），涵盖：`kmod-wireguard`、`kmod-tun`、USB 网卡/串口/存储、`vfat/exfat/ntfs3/f2fs/nfs/cifs` 文件系统及 nls、`gre/vxlan/l2tp/bonding`、nft 扩展、`inet-diag/netlink-diag/nf-conntrack-netlink`、`kmod-ovpn-backports`、`libstdcpp`、`LUCI_LANG_pl`；默认已有的 `kmod-zram`、`luci-app-nss` 保持 `=y`。经 `make defconfig` 解析依赖后共 65 个软件包为 `=m`、200 个为 `=y`。

使用方式：

```sh
cp .config-rax3000q-packages .config
make defconfig
make -j$(nproc) world
```

已实际完成编译（退出码 0），生成软件包仓库共 257 个 `.apk`：target 仓库 144 个（内核模块与 target 包），`aarch64_cortex-a53` 下 base 86、luci 23、nss 2、packages 2。按需求 packages 仅验证编译产物，未在设备上额外安装测试。注意该次编译会覆盖 `bin/targets/qualcommax/ipq50xx/` 中的镜像产物，测试通过的 DEFAULT 固件已单独归档于下方压缩包。

### 14.5 归档压缩包

- 路径：`~/RAX3000QY_FIRMWARES/RAX3000QY_20261223-6.18.68.zip`
- 大小/内容：约 64 MiB，299 个条目，包含 257 个 `.apk`
- SHA256：`de57001b637f80fb28657198f90d7866f69dcb1d0448e8366180c28a5a2b4ac0`
- 目录结构：
  - `firmware/`：上表 8 个已测试 DEFAULT 固件及元数据文件
  - `packages/target/qualcommax/ipq50xx/packages/`：target 内核模块与软件包及索引（144 个 `.apk`）
  - `packages/packages/aarch64_cortex-a53/{base,luci,nss,packages}/`：架构相关软件包仓库
  - `configs/`：`.config-rax3000q-default` 与 `.config-rax3000q-packages`
  - `README.txt`、`SHA256SUMS.txt`

## 15. 2026-12-24 上游同步与 Linux 7.3.10 内核适配

### 15.1 同步流程

- 本地基线分支：`rax3000q-port`（同步前 HEAD `07b390aba7`）。
- 上游 OpenWrt main：`upstream/main`，同步时 HEAD `60bf4f5a29`（2026-12-23，相对 2026-12-21 合并点 `7e28f7a2c5` 新增 77 个提交，包含 qualcommax qca_ppe/qca_edma 修复、qca8081/ipq60xx 修复、工具链/Rust/cmake/meson 更新等）。
- 上游 PR：`https://github.com/openwrt/openwrt/pull/27228`（将 Linux 7.3.10 作为 qualcommax 的 testing kernel，head `47bc694e8b`，基于 main `a2147fdafc`，共 160 个提交，前 74 个为 #27168 generic 7.3 bring-up）。
- 按 OpenWrt 合并式历史管理：从 `rax3000q-port` 创建测试分支 `rax3000q-kernel-7.3.10`，先合入 `upstream/main`（合并提交 `98ccf9ce7d`，无冲突），再合入 PR（合并提交 `ce67469569`）。合并冲突共 3 处并已按本设备需求解决：
  - `target/linux/qualcommax/dts/ipq5018-qcn6122.dtsi`：保留本地多 PD/wcss-sec 布局与 QCN6122 节点定义，不合入 PR 针对旧 MPD 节点的 `smem-states` 片段；
  - `patches-6.18/0815-...passing-v1-bootargs.patch`、`0818-...skip-MSA-lock...patch`：沿用本地已改用 `wcss_sec` 的做法保持删除（本地以 `0813-remoteproc-qcom_q6v5_wcss_sec-support-passing-v1-boo.patch` 替代）。
- PR 合并后 qualcommax `Makefile` 提供 `KERNEL_TESTING_PATCHVER:=7.3`，`include/kernel-version.mk` 通过 `CONFIG_TESTING_KERNEL=y` 选择 7.3.10；`target/linux/generic/` 新增 7.3 backport/pending/hack/config/file 集，qualcommax 新增 130 个 patches-7.3 及 `config-7.3` / 各 subtarget `config-7.3`。
- 验收完成后按 2026-12-24 最新要求：测试分支 `rax3000q-kernel-7.3.10` 独立保留，**不合并到 `rax3000q-port`**；`rax3000q-port` 保持同步前基线 `07b390aba7`（标签 `ipq50xx-rax3000q-2026.12.23-kernel-6.18.68-stable`）。测试分支包含上游主分支合并 `98ccf9ce7d`、PR 合并 `ce67469569`、移植提交 `8e8e698aa3`/`6ad963f997`/`b44b35bf6d` 及文档提交；标签 `ipq50xx-rax3000q-2026.12.24-kernel-7.3.10` 打在测试分支最终提交上。

### 15.2 Linux 7.3.10 平台与 NSS 适配

只保留当前设备（RAX3000Q/ipq50xx）构建与运行所需的内容，未移植其他设备/非当前设备必需的补丁：

- generic `pending-7.3` 新增 14 个补丁：`682`（ipmr GSO）、`714`（DSA PHY-to-PHY CPU link conduit）、`759`/`762a-d`/`763`（qca8k MDIO 寄存器访问与 MIB 统计）、`761`（qca8k qca-8021q tagger）、`770`（stmmac RX ring gfp）、`779`/`782`/`784`/`785`（tag_8021q/tag_qca_8021q 修复）。
- qualcommax `patches-7.3` 新增 28 个补丁：`0192`/`0193`（ath11k WiFi power mode、IPQ5018 NSS core clock）、`0423`（qpic-snand 从 bootloader 读取 ECC 强度）、`0813`（wcss_sec v1 bootargs，适配 7.3 的 generic 830 wcss-sec 驱动）、`0818`（NSS reserved memory）、`0955`/`0956`-`0958e`（stmmac DSA conduit 与 NSS firmware GMAC claim API 系列）、`0959a`/`0959b`/`0959e`（tag_8021q VLAN upper 处理与 qca8k 802.1Q upper 保持）、`0960`/`0961`/`0963`/`0966`/`0966a`/`0969`/`0971`（ECM CORE/PPPoE/DSCPREMARK/bridge/RCU/qdisc/ipmr hook）、`0973`-`0975`（IPQ5018 CPU boost 至 1296 MHz）。
- 补丁/驱动适配：
  - `0189`：`ipq5018.dtsi` 的 `q6_region` 保持本地 `0x1700000` 大小；
  - `0956`：将 qca-etype 并入已含 qca-8021q 的 `qca8k_change_tag_protocol`（支持 `qca`/`qca-etype`/`qca-8021q`，`qca-etype` 与 `qca` 间仅切换 HEADER_CTRL，其余走 tag_8021q 注册/注销），`DSA_TAG_PROTO_QCA_8021Q` 在 7.3 枚举取未占用值 40；
  - `0955`/`0956` stmmac 系列、`0813` wcss_sec、`0960`（neighbour 7.3 使用 `call_netevent_notifiers`、`br_private.h` 新增声明）、`0969`（`TCQ_F_DEQUEUE_DROPS` 上下文）、`0971`（7.3 `mroute_clean_tables()` 增加 `dev_kill_list` 参数且 `call_ip6mr_mfc_entry_notifiers` 参数变化）等按 7.3 源码刷新上下文；
  - `0961` ECM PPPoE：7.3 移除 `struct ppp->dev`，改用 `netdev_from_priv(ppp)`；
  - `package/kernel/qca8337-nss`：7.3 的 `mdio_bus_type` 为 phylib 内部 `const` 符号不再对模块导出，改用 `mdio_find_bus()` + `mdiobus_get_phy()` 按 mdio 设备名查找总线与 PHY；
  - 内核配置：`target/linux/qualcommax/config-7.3` 增加 `CONFIG_NET_DSA_TAG_NONE=y`、`CONFIG_NF_CONNTRACK_DSCPREMARK_EXT=y`；`ipq50xx/config-7.3` 增加 `CONFIG_NET_DSA_TAG_QCA_8021Q=y`、`CONFIG_DEVMEM=y`、`CONFIG_MAGIC_SYSRQ_SERIAL=y`、`CONFIG_MAGIC_SYSRQ_DEFAULT_ENABLE=0x1b6`；
  - 未移植与当前设备无关的补丁：AN8855/RTL8365MB/YT92xx 交换机与 8021q tagger 系列、ipq8074 ramoops、其他 ipq50xx 板专属补丁；当前设备构建不需要这些补丁，`make world` 在现有 `.config` 下退出码 0。

### 15.3 配置基线

- 启用 testing kernel 并刷新 `.config-rax3000q-default`（与 `.config` 同步）：47 个符号变化，主要包括 `CONFIG_TESTING_KERNEL=y`、`CONFIG_LINUX_7_3=y` 取代 `CONFIG_LINUX_6_18`、以及 PR/上游 main 的包与固件符号变化（新增 `jiorouter_ax6000` ipq-wifi 包、Cypress 固件拆分为 `brcmfmac-firmware-*`、移除 7.3 不提供的 `kmod-crypto-fcrypt`/`kmod-crypto-michael-mic`/`kmod-crypto-pcbc` 等 6.18-only 选项）。DEFAULT 固件包集合保持 199 个 `=y` 包。

### 15.4 LuCI Software 页面长时间 loading view 修复

- 现象：访问 LuCI `Software` 页面长时间停留在 `Loading view…`。
- 根因：`luci-app-package-manager` 的 `package-manager.js` 在 `downloadLists()` 中用 `Promise.all` 调用 `package-manager-call list-available` 与 `list-installed`，而 `package-manager-call` 分别执行：
  - `apk query --fields all --format json --installed --from system '*'`
  - `apk query --fields all --format json --available '*'`
  旧 apk-tools 中 installed-only 查询使用 `--from system` 时不会走 installed 仓库捷径（实测约 41 s）；`--available` 在索引缓存不存在时由 `is_index_stale()` 触发自动抓取 8 个远端仓库索引，每个连接超时约 5 s（合计约 40 s）。`load()` 返回前 `luci.js` 持续显示 `Loading view…`，因此页面卡住 40–80 s。
- feeds 检查：本地 `feeds/luci` 固定在 `e1f0fb3912d78784c8d2cb8007808bdc4a141722`；拉取 `origin/master` 到 `b014e84`（2026-12-22）检查，`package-manager-call` 仍保留上述两条命令（后续 `6c407b7` 也仅移除危险 `--rdepends`），因此该卡顿**不是** luci feeds 更新可以解决的，无需变更 feeds 版本依赖；`feeds.buildinfo` 保持锁定：packages `b772122b36b088ac7fcd157201d79b0e9c1c83b8`、luci `e1f0fb3912d78784c8d2cb8007808bdc4a141722`、routing `ea8633da9c461a9bdc62a0323439d31180762e03`、telephony `06feffc2c154993f555b43756ef7db6dd7e58225`、video `55ed35b106afe87ce287fc5362509460d395a80f`、nss `d52b55b982b8e1b61e7764aeb77faaf594ae4857`。
- 修复（main 仓库 apk-tools，提交 `b44b35bf6d`）：
  - `package/system/apk/patches/0102-query-keep-installed-only-queries-on-installed-repository.patch`：`apk_query_prepare()` 对 installed-only 查询（`installed && !available`）强制设置 `APK_OPENF_NO_SYS_REPOS`，不打开系统仓库，避免 `--installed --from system` 走远端索引路径；
  - `package/system/apk/patches/0103-database-do-not-fetch-missing-indexes-on-read-only-query.patch`：`is_index_stale()` 在只读查询遇到索引缓存缺失时不再触发抓取，只有 `WRITE`/autoupdate 才刷新/抓取索引。
  - 未使用 `--no-network`：`APK_NO_NETWORK` 会将 `available_repos` 清零，导致即使已有索引缓存，`apk query --available` 也永远为空。
- 验证（新固件设备 `192.168.1.1`）：
  - `/usr/bin/apk` sha256 `3b3a8f45098023117c85e39ffadc0f5101f3203468c5175727c744a77fd89213`，与构建产物 sstrip 后的二进制一致，版本 `apk-tools 3.0.10_git20261208`；
  - `package-manager-call list-installed` rc=0、232242 字节、<1 ms（改前约 41 s 的 `apk query --installed --from system`）；`package-manager-call list-available` rc=0、4 字节、<1 ms（冷启动无可达远端索引时快速返回空列表，点击 LuCI “更新列表”或执行 `apk update` 缓存索引后可列出可用包；缓存存在时查询同样快速返回）；
  - 使用本地构建的 luci 仓库索引执行 `apk add --simulate --allow-untrusted luci-i18n-base-pl`：rc=0，输出 `(1/1) Installing luci-i18n-base-pl (26.353.76370~e1f0fb3)` / `OK: 31.0 MiB in 191 packages`，前后 `/etc/apk/world` 与 `/lib/apk/db/installed` 哈希一致（未写入数据库）。

### 15.5 测试固件与设备回归

测试版本：`r40088+260-49e4a70650`（构建于提交 `b44b35bf6d`；含 7.3.10 移植与 apk-tools 只读查询修复），Linux 7.3.10（`KERNEL_TESTING_PATCHVER=7.3`）；DEFAULT 功能集合，48 MiB A/B 槽位限制校验通过，manifest 共 190 个包（67 个 `kmod-*`，版本均带 `7.3.10` 内核后缀，无 6.18 残留），`sha256sums` 全部校验通过。

| 文件 | SHA256 |
|---|---|
| `openwrt-qualcommax-ipq50xx-cmcc_rax3000q-initramfs-uImage.itb` | `9a61dcd7c6447a0d38dfa2ce0dfc30ca3bd6e65f99171466b1ca792430ffd11a` |
| `openwrt-qualcommax-ipq50xx-cmcc_rax3000q-squashfs-factory.ubi` | `dda4f5ed712f0b58f39874eaed713694f20892a2c7dacfba3f9e3864cbaa8e8b` |
| `openwrt-qualcommax-ipq50xx-cmcc_rax3000q-squashfs-sysupgrade.bin` | `6b544203b2ecd48891a4a5ce7e3bec8d85d504ca4298f8e90bd5648e445864fc` |
| `openwrt-qualcommax-ipq50xx-cmcc_rax3000q.manifest` | `47026fa068c27ce4e2e5dad1e3786e567585704f4446c474d12804bef220dfc8` |
| `profiles.json` | `e8c9568da4fa64ebc5b7c8be1c6d4b35cb3e33ff6b03a386e1018567012c1497` |
| `version.buildinfo` | `8b8f3ca359af4598b55a71b63776661489acadd5ee2f75726935eb5cf88bb620`（内容 `r40088+260-49e4a70650`） |
| `config.buildinfo` | `ee2c0e92c6363be62c5e195d38e9859978ff08156a50868e28b78cf42166cc58` |
| `feeds.buildinfo` | `55664ab98c1cce04d34d59f2f6ff547d3640d259b26379cf3f8cafa6e91b34c2` |

设备回归（测试设备 `192.168.1.1`，tzparam MAC `7c:6a:60:36:1a:36`）：

1. 刷机前确认全盘 NAND 备份已存在（`.claude/backups/nand-192.168.1.1-20261223-113417/`，19 个分区），并完成配置备份（`config-192.168.1.1-20261224-015810.tar.gz`）。
2. 校验 sha256 后执行 `sysupgrade -n -v` 清空配置刷写；设备离线后约 67 s SSH 恢复，重启进入 Linux 7.3.10、版本 `r40088+260-49e4a70650`，`/etc/openwrt_release` 与 `/usr/bin/apk` 校验一致，19 个分区与 `tzparam` MAC 读取正常。
3. 默认配置生效：LAN `192.168.1.1/24`、Wi-Fi `7c:6a:60:56:1a:36` / `7c:6a:60:66:1a:36`，`RAX3000Q-2G`（ch1）/ `RAX3000Q-5G`（ch36）默认开放 AP 自动开启；host ping 设备 10 包 0% 丢包（avg 0.535 ms），设备 ping host 5 包 0% 丢包（avg 0.687 ms）。
4. NSS：`nss-status` 显示 `OFFLOAD ACTIVE`，固件 `NSS.FW.12.2-156-MP.R`（fw_mask 0x2，heartbeat ~1492 pkts/s）；DSA tagger `qca-8021q`，节点 `wan`（vid 3073，if_num 29）与 `br-lan`（vid 3088，if_num 30）；ECM `loaded=1`、`pppoe-mgr=1`（`bridge-mgr=0`）；Wi-Fi offload `wifili` active。
5. 基本网络功能：SSH、LuCI 根页面 HTTP 200、`/cgi-bin/luci/` 返回登录页（未登录 403 + `X-Luci-Login-Required: yes`，uhttpd/rpcd 正常）；CPU `scaling_max_freq=1296000`、`scaling_cur_freq=1296000`；MemAvailable 46956 kB；zram0 swap 88060 KB。
6. 内核日志仅见已知良性提示（`psci: [Firmware Bug]: failed to set PC mode: -1`），无 NSS/ath11k/交换/存储异常；新固件重启后 NSS 仍为 `OFFLOAD ACTIVE`。

基准对比（同一设备 `192.168.1.1`，刷机前 6.18.68 基线与刷机后 7.3.10 测试；SSH 吞吐为 16 MiB ×3 次中位数，reboot 为 2 次 SSH 恢复时间，ping 50 包）。7.3.10 列数据采集自首个通过版本 `r0+40345-ce67469569`；最新 `r40088+260-49e4a70650` 仅增加 apk-tools 用户态补丁，内核/NSS 驱动与配置相同：

| 指标 | 6.18.68 基线 (`r0+40104-fdcaf266a1`) | 7.3.10 测试 (`r0+40345-ce67469569`) |
|---|---|---|
| 内核 | Linux 6.18.68 SMP | Linux 7.3.10 SMP PREEMPT |
| 启动到 SSH 可用（reboot） | 44.9 s / 44.7 s | 47.2 s / 45.9 s |
| SSH 设备→主机 16 MiB | 14.84 MB/s | 14.40 MB/s |
| SSH 主机→设备 16 MiB | 13.55 MB/s | 13.85 MB/s |
| ICMP ping 50 包 | 0% 丢包，avg 0.654 ms（0.459–0.825） | 0% 丢包，avg 0.644 ms（0.505–0.911） |
| MemAvailable | 45512 kB | 47496 kB |
| CPU 频率（2 核） | 1296000 / 1296000 | 1296000 / 1296000 |
| DSA tagger / NSS 模块数 | qca-8021q / 9 | qca-8021q / 9 |
| NSS / ECM 状态 | OFFLOAD ACTIVE / ECM loaded=1 pppoe-mgr=1 | OFFLOAD ACTIVE / ECM loaded=1 pppoe-mgr=1 |
| DSA 节点 | wan vid 3073 (if 30), br-lan vid 3088 (if 31) | wan vid 3073 (if 29), br-lan vid 3088 (if 30) |
| Wi-Fi AP | RAX3000Q-2G ch1 / RAX3000Q-5G ch36 | 同左 |
| LuCI HTTP | 200 | 200 |
| dmesg 告警（已知良性 psci） | 1 | 1 |

> 说明：当前测试环境无 WAN 上联和无线 STA，SSH/ICMP 流量为目的地址为路由器本身的 host 路径，未产生可对比的 LAN→WAN 转发吞吐；NSS/ECM/Wi-Fi offload 已确认 active/loaded，与 6.18.68 基线一致。

### 15.6 packages 插件编译配置

新增 `.config-rax3000q-packages`（基于刷新后的 `.config-rax3000q-default`，含 `CONFIG_TESTING_KERNEL=y`），显式以 `=m` 选择 65 个包/模块（沿用 `.github/ci/ipq50xx/kmods-extra.config` 的 33 项请求解析出依赖）：涵盖 `kmod-wireguard`、`kmod-tun`、USB 网卡/串口/存储、`vfat/exfat/ntfs3/f2fs/nfs/cifs` 文件系统及 nls、`gre/vxlan/l2tp/bonding`、nft 扩展、`inet-diag/netlink-diag/nf-conntrack-netlink`、`kmod-ovpn-backports`、`libstdcpp`、LuCI 语言包（pl）；默认已有的 `kmod-zram`、`luci-app-nss` 保持 `=y`。经 `make defconfig` 解析后共 65 个 `CONFIG_PACKAGE_*=m`、199 个 `=y`。

使用方式：

```sh
cp .config-rax3000q-packages .config
make defconfig
make -j$(nproc) world
```

2026-12-24 apk 修复后已使用该配置完整重编译 packages 仓库（`make world` 退出码 0），并在完成后恢复 `.config` 与 `.config-rax3000q-default` 一致。生成软件包仓库共 256 个 `.apk`：target 仓库 143 个（内核模块与 target 包，均匹配 `kernel=7.3.10~d75f4c2d3572c1f45a6e6da833af8c93-r1`），`aarch64_cortex-a53` 下 base 86、luci 23、nss 2、packages 2；已更新包含完整查询修复的 `apk-mbedtls-3.0.10_git20261208-r1.apk`（sha256 `2180c2ae1328bfde1fd1e9ff92bbae1ab4fcb6393631162454a8c3e3ed523d22`）及仓库索引，并清理旧 6.18 残留包（`kmod-crypto-michael-mic-6.18.68-r1.apk`，7.3 已不再提供该包）。

验证与限制：

- userspace 包已通过设备模拟安装验证：`apk add --simulate --allow-untrusted luci-i18n-base-pl`（luci feed `e1f0fb3`）返回 `OK: 31.0 MiB in 191 packages`，rc=0，数据库未改动。
- 内核模块包按 `.config-rax3000q-packages` 的内核配置编译，其 vermagic 为 `7.3.10~d75f4c2d3572c1f45a6e6da833af8c93`，与 DEFAULT 固件的 `7.3.10~b36e6c0809b37c53d375b26f7f0ef374` 不同；如要在设备上安装 `kmod-*`，需使用该 packages 配置编译配套固件/模块，或把所需模块编入固件。
- 本次 packages 编译会覆盖 `bin/targets/qualcommax/ipq50xx/` 中的镜像产物；测试通过的 DEFAULT 固件已单独归档于 `.claude/firmware-7.3.10/` 与下方压缩包。

### 15.7 归档压缩包

- 路径：`~/RAX3000QY_FIRMWARES/RAX3000QY_20261224-7.3.10.zip`
- 大小/内容：66,668,437 字节（约 63.6 MiB），298 个文件，包含 256 个 `.apk`
- SHA256：`217c828129c6fb34cb2b114fb1bd0081470bff5f10e11cc1b8b72eb5f89d7359`
- 目录结构：
  - `firmware/`：9 个已测试 DEFAULT 固件及元数据文件（见 15.5 表，revision `r40088+260-49e4a70650`，含 apk-tools 修复）
  - `packages/target/qualcommax/ipq50xx/packages/`：target 内核模块与软件包及索引（143 个 `.apk`，均对应 packages 配置内核 `7.3.10~d75f4c2d3572c1f45a6e6da833af8c93`）
  - `packages/packages/aarch64_cortex-a53/{base,luci,nss,packages}/`：架构相关软件包仓库（113 个 `.apk`，含已打补丁的 `apk-mbedtls` 及更新索引）
  - `configs/`：`.config-rax3000q-default` 与 `.config-rax3000q-packages`
  - `README.txt`（含 revision、apk 修复、测试分支、feeds 版本依赖及 packages 说明）、`SHA256SUMS.txt`（283 个文件校验，`sha256sum -c` 全部通过）

## 16. 2026-12-24 Linux 7.3.11 stable 同步与回归

### 16.1 同步流程

- 基线：从独立测试分支 `rax3000q-kernel-7.3.10`（`a633c8c298`）创建新独立测试分支 `rax3000q-kernel-7.3.11`，保留 7.3.10 分支和 tag；`rax3000q-port` 保持 `07b390aba7` 不变。
- 上游同步：按 OpenWrt 合并式历史拉取最新 `upstream/main`，新增 1 个提交 `7f6df9c141`（`realtek: mdio: poll RTL8214FC and RTL8218B as GE PHYs`，相对上次同步点 `60bf4f5a29`），以合并提交 `7c8c7827d4` 合入测试分支；PR #27228 head 仍为 `47bc694e8b`，无新增变更。
- 官方内核：从 `https://www.kernel.org/` 采用 Linux **7.3.11 stable**（2026-12-23 发布，361 个上游提交、342 个文件变化；`linux-7.3.11.tar.xz` sha256 `8113b22d40f3b971283e134e5c666b3ad7f3874d9c1e9bbc0356ca3ff6cfc65e`）：
  - 提交 `b54bb603eb`（`kernel: bump 7.3 to 7.3.11`）将 `target/linux/generic/kernel-7.3` 更新为 `.11` 及官方 tarball hash；
  - 删除已被 7.3.11 上游纳入的 4 个 generic backport 补丁：`113-03`、`113-04`、`113-05`、`113-06`（orion_wdt pretimeout 相关）；
  - 7.3.11 无 Kconfig 变化，`.config-rax3000q-default` 与 `.config-rax3000q-packages` 符号基线无需变更；
  - 在 7.3.11 源码上 `make target/linux/prepare` 全部补丁应用成功（仅少量上下文偏移自动适配），未改动现有 RAX3000Q NSS/ECM/DSA 补丁逻辑；
  - feeds 版本继续锁定在 `packages b772122b...`、`luci e1f0fb3...`、`routing ea8633...`、`telephony 06feff...`、`video 55ed35...`、`nss d52b55b...`，`feeds.buildinfo` 哈希不变（`55664ab9...`）。
- 按最新要求，测试分支 `rax3000q-kernel-7.3.11` 独立保留，**不合并到 `rax3000q-port`**；验收后标签 `ipq50xx-rax3000q-2026.12.24-kernel-7.3.11` 打在测试分支最终提交上。

### 16.2 测试固件与设备回归

测试版本：`r0+40352-b54bb603eb`（构建于提交 `b54bb603eb`，Linux 7.3.11 stable）；DEFAULT 功能集合，48 MiB A/B 槽位限制校验通过，manifest 共 190 个包（67 个 `kmod-*`，版本均带 `7.3.11` 内核后缀，无 6.18/7.3.10 残留），`sha256sums` 全部校验通过。

| 文件 | SHA256 |
|---|---|
| `openwrt-qualcommax-ipq50xx-cmcc_rax3000q-initramfs-uImage.itb` | `eb0470b89e9dc4317832fe66ee2f789985bd506b3c6f895be1807d4ae94a9747` |
| `openwrt-qualcommax-ipq50xx-cmcc_rax3000q-squashfs-factory.ubi` | `901806a6110e0a3b7bb1e6d43589394cfad88aa4f936ea9df683df3ef38ef10e` |
| `openwrt-qualcommax-ipq50xx-cmcc_rax3000q-squashfs-sysupgrade.bin` | `d6b472a3f78cbacc0e762fd9fa83a0517ab94ceb8a6ca81934bec53d68016356` |
| `openwrt-qualcommax-ipq50xx-cmcc_rax3000q.manifest` | `814a664adab0be5b3aa7e432d8cf57192521f05bcff451acf877ea9c3d53ce65` |
| `profiles.json` | `f99d7ab6663c84518d3df49f984558642b02ad60f7a74d4ad5e86fd5c8b5a6b3` |
| `version.buildinfo` | `d04b8a170e9e6003942083f8555568b63e2d2283a587cc073f81647fdb1521e0`（内容 `r0+40352-b54bb603eb`） |
| `config.buildinfo` | `ee2c0e92c6363be62c5e195d38e9859978ff08156a50868e28b78cf42166cc58` |
| `feeds.buildinfo` | `55664ab98c1cce04d34d59f2f6ff547d3640d259b26379cf3f8cafa6e91b34c2` |

设备回归（测试设备 `192.168.1.1`，tzparam MAC `7c:6a:60:36:1a:36`）：

1. 刷机前确认已有全盘 NAND 备份，并生成配置备份 `.claude/backups/config-192.168.1.1-20261224-030954.tar.gz`；校验 sysupgrade sha256 后执行 `sysupgrade -n -v` 清空配置刷写，设备离线后 48 s 恢复 SSH。
2. 启动进入 Linux 7.3.11 SMP PREEMPT、版本 `r0+40352-b54bb603eb`；默认配置生效：LAN `192.168.1.1/24`，br-lan/eth0 MAC `7c:6a:60:46:1a:36`，Wi-Fi `7c:6a:60:56:1a:36` / `7c:6a:60:66:1a:36`，`RAX3000Q-2G`（ch1）/ `RAX3000Q-5G`（ch36，80 MHz）默认 AP 均 `AP-ENABLED`。
3. NSS/加速：`nss-status` 显示 `OFFLOAD ACTIVE`、固件 `NSS.FW.12.2-156-MP.R`（fw_mask 0x2，heartbeat ~1458–1494 pkts/s）；DSA tagger `qca-8021q`，节点 `wan`（vid 3073）、`br-lan`（vid 3088）；ECM `loaded=1`、`pppoe-mgr=1`；Wi-Fi offload `wifili` active，fw mem mode 双射频均为 2。
4. 基本网络/服务：host ping 设备 50 包 0% 丢包 avg 0.655 ms（0.513–0.956）；设备 ping host 50 包 0% 丢包 avg 0.695 ms（0.616–0.862）；SSH、LuCI 根页面 HTTP 200、hostapd/usteerd/uhttpd/rpcd 正常；MemAvailable 46668–46980 kB；CPU `scaling_max_freq=1296000`，空闲 `scaling_cur_freq=1008000`；zram0 swap 88060 KB。
5. LuCI Software 修复继承自 7.3.10：`/usr/bin/apk` sha256 `3b3a8f45098023117c85e39ffadc0f5101f3203468c5175727c744a77fd89213`；`package-manager-call list-installed`/`list-available` 均 rc=0 且 <1 ms；重新上传 7.3.11 构建的 luci 仓库与 `luci-i18n-base-pl` 执行 `apk add --simulate --allow-untrusted` 返回 `OK: 31.0 MiB in 191 packages` rc=0，`/etc/apk/world` 与 `/lib/apk/db/installed` 哈希不变。
6. 日志：`daemon.err` 每次启动仍仅为已知 3 条良性提示（`procd` 尝试 `IPQ5018`/`QCN6122` 的 `firmware-2.bin` 回退 API1，`modprobe` 无 `ath11k_pci`）；内核日志仅已知良性 `psci` 提示，无 WARN/oops、NSS/ath11k/UBI/交换异常；连续重启 2 次后 NSS 仍为 `OFFLOAD ACTIVE`。

基准对比（同一设备 `192.168.1.1`，7.3.10 与 7.3.11 对照；SSH 吞吐为 16 MiB ×3 次中位数，reboot 为 2 次 SSH 恢复时间，ping 50 包）：

| 指标 | 7.3.10 (`r40088+260-49e4a70650`) | 7.3.11 (`r0+40352-b54bb603eb`) |
|---|---|---|
| 内核 | Linux 7.3.10 SMP PREEMPT | Linux 7.3.11 SMP PREEMPT |
| 启动到 SSH 可用（reboot） | 47.2 s / 45.9 s | 45.1 s / 45.1 s |
| SSH 设备→主机 16 MiB 中位数 | 14.40 MiB/s | 14.46 MiB/s |
| SSH 主机→设备 16 MiB 中位数 | 13.85 MiB/s | 13.71 MiB/s |
| ICMP ping 50 包 | 0% 丢包，avg 0.644 ms（0.505–0.911） | host→设备 0% 丢包 avg 0.655 ms（0.513–0.956）；设备→host 0% 丢包 avg 0.695 ms（0.616–0.862） |
| MemAvailable | 47496 kB（另一时点 46956 kB） | 46668–46980 kB |
| CPU 频率（2 核） | 1296000 / 1296000 | 1296000 / 1296000（空闲 1008000） |
| DSA tagger / Wi-Fi offload | qca-8021q / wifili active | qca-8021q / wifili active |
| NSS / ECM 状态 | OFFLOAD ACTIVE / loaded=1 pppoe-mgr=1 | OFFLOAD ACTIVE / loaded=1 pppoe-mgr=1 |
| Wi-Fi AP | RAX3000Q-2G ch1 / RAX3000Q-5G ch36 | 同左 |
| LuCI HTTP | 200 | 200 |
| 内核日志告警 | 1（已知良性 psci） | 1（已知良性 psci；另有 3 条已知 daemon.err 回退提示） |

> 说明：本次为 7.3.10→7.3.11 稳定点升级，基准差异在测量波动范围内，无性能回归迹象。5G Wi-Fi 上 iPhone 单线程 iperf3 上行偏低（此前报告约 50 Mbit/s）的问题仍需单列跟踪；本次升级不涉及 ath11k/NSS Wi-Fi 补丁改动，尚未在 7.3.11 上完成该专项 iperf3 复测。

### 16.3 packages 配置与验证

`.config-rax3000q-packages` 继续沿用 65 个 `CONFIG_PACKAGE_*=m`、199 个 `=y`（含 `CONFIG_TESTING_KERNEL=y`，经 `make defconfig` 与基线一致）。2026-12-24 使用该配置在 7.3.11 上完整重编译 packages 仓库（`make world` 退出码 0），完成后已恢复 `.config` 与 `.config-rax3000q-default` 一致：

- 共 256 个 `.apk`：target 仓库 143 个（全部匹配 `kernel=7.3.11~d75f4c2d3572c1f45a6e6da833af8c93-r1`）、base 86、luci 23、nss 2、packages 2；
- `apk-mbedtls-3.0.10_git20261208-r1.apk` sha256 仍为 `2180c2ae1328bfde1fd1e9ff92bbae1ab4fcb6393631162454a8c3e3ed523d22`（含 apk 只读查询修复），仓库索引已重建；
- userspace 包在设备上 `apk add --simulate --allow-untrusted luci-i18n-base-pl` 验证通过（rc=0，`OK: 31.0 MiB in 191 packages`，数据库未改动）；
- 与 7.3.10 相同，packages 配置编译的内核模块 vermagic 为 `7.3.11~d75f4c2d3572c1f45a6e6da833af8c93`，与 DEFAULT 固件 `7.3.11~b36e6c0809b37c53d375b26f7f0ef374` 不同；安装 `kmod-*` 需使用配套配置编译或集成进固件。
- 本次 packages 编译覆盖 `bin/targets/`，测试通过的 DEFAULT 固件已归档于 `.claude/firmware-7.3.11/` 与压缩包。

### 16.4 归档压缩包

- 路径：`~/RAX3000QY_FIRMWARES/RAX3000QY_20261224-7.3.11.zip`
- 大小/内容：66,676,843 字节（约 63.6 MiB），298 个文件，包含 256 个 `.apk`
- SHA256：`0991ed989127b48bd80fb85f109d6d6896a86ac4837198f85734ac59799b13c1`
- 目录结构：
  - `firmware/`：9 个已测试 DEFAULT 固件及元数据文件（见 16.2 表，revision `r0+40352-b54bb603eb`，kernel 7.3.11）
  - `packages/target/qualcommax/ipq50xx/packages/`：target 内核模块与软件包及索引（143 个 `.apk`，对应 packages 配置内核 `7.3.11~d75f4c2d3572c1f45a6e6da833af8c93`）
  - `packages/packages/aarch64_cortex-a53/{base,luci,nss,packages}/`：架构相关软件包仓库（113 个 `.apk`，含已打补丁的 `apk-mbedtls` 及更新索引）
  - `configs/`：`.config-rax3000q-default` 与 `.config-rax3000q-packages`
  - `README.txt`、`SHA256SUMS.txt`（283 个文件校验，`sha256sum -c` 全部通过）

## 17. 2026-12-24 Linux 7.4.0 测试内核移植与回归

### 17.1 移植流程

- 基线：从独立测试分支 `rax3000q-kernel-7.3.11`（`3e2f409c5e`）创建新独立测试分支 `rax3000q-kernel-7.4`，保留 7.3.11/7.3.10 分支与对应 tag；`rax3000q-port` 保持 `07b390aba7` 不变。
- 上游同步：按 OpenWrt 合并式历史拉取最新 `upstream/main`（`27ac2feee0`，相对上次同步点新增 2 个提交：`c1de323029` realtek DSA FDB、`27ac2feee0` ipq807x QNAP appsbl 分区修复），以合并提交 `e5846588e1` 合入测试分支；PR #27228 head 仍为 `47bc694e8b`，无新增变更。
- 官方内核：kernel.org 当前 mainline 为 **7.4.0**（2026-12-20 发布，尚无 7.4.x stable 点版本），采用官方 `linux-7.4.tar.xz`（sha256 `59e4a4492710120c2bbbb4308a230137d40e5c3addfda656ef443153f02c5db6`）：
  - 新增 `target/linux/generic/kernel-7.4`（`LINUX_VERSION-7.4 = .0`、`LINUX_KERNEL_HASH-7.4.0`）；
  - 在 `include/kernel.mk` / `include/kernel-defaults.mk` 适配 mainline `x.y.0` 发布命名：源码文件使用 `linux-7.4.tar.xz`，解压后目录 `linux-7.4` 重命名为 `linux-7.4.0`（提交 `5aae86ba0c`）。
- 通用 7.4 支持：基于上游社区 OpenWrt 7.4 bring-up（`graysky2/kernel-7.4`）刷新最终 7.4.0 的 `generic/config-7.4`、`generic/pending-7.4`（251 项）、`generic/hack-7.4`（63 项）及 `config-filter`，7.4 已无需 generic backport 目录；重新合入/适配 RAX3000Q NSS 所需的 14 项 pending 补丁（qca8k `qca-8021q`/etype、8021q tagger、qca8k MIB 与寄存器串行化、stmmac GSO/GFP、ipmr 等）；`package/kernel/linux/modules` 补充 7.4 模块依赖与打包路径（`LINUX_7_4` phylink/lib-crc-ccitt/industrialio-triggered-buffer、`hci-uart`/`iio-dps310`/`r8169`、pNFS layout 在 `fs-nfs-common`/`fs-nfs-v4` 中关闭等）。
- qualcommax 7.4（提交 `4516d28ca7`、`3abb85f3ce`）：
  - 由 7.3 补丁/配置复制并刷新 `target/linux/qualcommax/patches-7.4`（157 项）与 target/subtarget `config-7.4`；移除已在 7.4 上游化的 `0149` 补丁和已被 7.4 tg3 DMA mask 重构取代的 generic 791；
  - qca8k/DSA tagger（`0955`/`0956`、`0959e`）适配 7.4 `DSA_TAG_PROTO` 值（`DSA_TAG_PROTO_QCA_ETYPE_VALUE=38`）、`net_bridge_dst` 和 qca8k 7.4 API；
  - ECM CORE/VLAN（`0960`/`0966`）适配 7.4 bridge FDB 重构（`br_fdb_dst_port()`、`__fdb_update()`、`br_fdb_find_vid_by_mac()`、`br_port_dev_get()`）及 `fib_trie` 通知链；
  - `0905` 因 7.4 上游删除了 ipq6018 原 `q6v5_wcss` 节点，改为重新添加完整 secure WCSS 节点（`qcom,ipq6018-wcss-sec-pil`、firmware-name、QDSS clock、smem stop/shutdown、无 qrtr 子节点）；`0820` QCN6122 binding 适配 7.4 `oneOf/enum` 结构；
  - `0151` USB3 combo PHY、`0837` LED triggers binding、`0973` APSS clock 补丁适配 7.4 `devm_kzalloc_obj` 等上下文；
  - 刷新 qualcommax 与 ipq50xx 内核配置基线。
- mac80211：backports 7.2 在 7.4 下因 `struct netdev_hw_addr_list.count` 改名为 `_count` 编译失败；新增补丁 `package/kernel/mac80211/patches/subsys/991-wifi-use-netdev-hw-addr-list-count-helpers.patch`，将 `net/mac80211/driver-ops.h` 与 `wilc1000/netdev.c` 改用 `netdev_hw_addr_list_count()` / `netdev_mc_count()`（提交 `3abb85f3ce`）。
- NSS feed：本地 `feeds/nss` 分支 `ipq50xx-rebase` 增加提交 `063b171ae344b0f8115bd9a943caabad165598d7`（`add Linux 7.4 build compatibility`）：
  - `qca-nss-drv` 版本门禁扩展到 `>= 7.3 && < 7.5`；
  - `qca-nss-clients` 新增补丁 `0001-qca-nss-clients-build-on-Linux-7.4.patch`：openvpn/dtls/ipsecmgr 的 `skb_unshare()` 在 7.4 上迁移到 `skb_unclone_full()`，netlink/gre 的 `arp_tbl` 迁移到 7.4 per-net `arp_table()`/`ipv4_neigh_lookup()`/`ipv4_neigh_create()`；
  - `qca-nss-ecm` 新增补丁 `0062-qca-nss-ecm-build-on-Linux-7.4.patch`：4 处 `arp_tbl` 迁移到 `ipv4_neigh_lookup()`/`ipv4_neigh_create()`；
  - `feeds.buildinfo` 已记录 nss 新 commit；该提交仅存在于本地 feed 分支，尚未推送远端仓库。
- 构建验证：清理 staging/build 根下旧 7.3.11 模块目录后，`target/linux/compile`（exit 0）、`target/linux/dtb`（exit 0，生成 `image-ipq5018-rax3000q.dtb`）、NSS/ECM/glue/mac80211 定向构建、默认配置与 packages 配置两轮 `make world`（均 exit 0）全部通过；`rax3000q-kernel-7.4` 独立保留，**不合并到 `rax3000q-port`**。

### 17.2 测试固件与设备回归

测试版本：`r0+40359-3abb85f3ce`（构建于提交 `3abb85f3ce`，Linux 7.4.0 mainline）；DEFAULT 功能集合，48 MiB A/B 槽位限制校验通过，manifest 共 190 个包（67 个 `kmod-*`，版本均带 `7.4.0` 内核后缀，无 7.3.11 残留），`sha256sums` 全部校验通过；默认固件归档于 `.claude/firmware-7.4.0/`。

| 文件 | SHA256 |
|---|---|
| `openwrt-qualcommax-ipq50xx-cmcc_rax3000q-initramfs-uImage.itb` | `ce03f37d4428ab12cb21614cbbb55adc50e4bca6690d1904984e2fb6840641c7` |
| `openwrt-qualcommax-ipq50xx-cmcc_rax3000q-squashfs-factory.ubi` | `4c0b2c9909dca6be33e63d24f34a2fc649d7ae125fe6b6b169a00e988e7bd4d3` |
| `openwrt-qualcommax-ipq50xx-cmcc_rax3000q-squashfs-sysupgrade.bin` | `a5a13fe8d99f8160cb48d8ecf6b7ad26ab74212176781b8956723a1b05a97ece` |
| `openwrt-qualcommax-ipq50xx-cmcc_rax3000q.manifest` | `ae172b78b57fa89c8d960a4e9aec356c0b7583592bc5f052f78d25d38278f09e` |
| `profiles.json` | `68aabfe876fcadccb9d78ada7dc9ee341a6e2aef4a403f6927c5afbfb3e118b8` |
| `version.buildinfo` | `defa69fd8372028b70c5dde8c6e118eabc137a6e221d8d40c46efc53eb668878`（内容 `r0+40359-3abb85f3ce`） |
| `config.buildinfo` | `dd40f8010e8b7dd40a3476cde3f034adb51e43773b8b71246388072c16050dac` |
| `feeds.buildinfo` | `6c37b3055b8316f63065164505b52895fd2ae1f457c2414486204c4dd84d027e` |

设备回归（测试设备 `192.168.1.1`，tzparam MAC `7c:6a:60:36:1a:36`）：

1. 刷机前确认全盘 NAND 备份（`.claude/backups/nand-192.168.1.1-20261223-113417`），`owrt_flash plan` 检查通过；生成配置备份 `.claude/backups/config-192.168.1.1-20261224-044619.tar.gz`；校验 sysupgrade sha256 后执行 `sysupgrade -n -v` 清空配置刷写，设备重启进入新固件，flash job exit 0。清空配置后镜像默认配置与刷机前一致（LAN/Wi-Fi/SSID 相同），无需额外恢复配置；首次等待 SSH 时清除了主机旧 `known_hosts` 条目。
2. 启动进入 Linux 7.4.0 SMP PREEMPT、版本 `r0+40359-3abb85f3ce`；默认配置生效：LAN `192.168.1.1/24`，br-lan/eth0 MAC `7c:6a:60:46:1a:36`，Wi-Fi `7c:6a:60:56:1a:36` / `7c:6a:60:66:1a:36`；`RAX3000Q-2G`（ch1，20 MHz HE）/ `RAX3000Q-5G`（ch36，80 MHz HE）默认 AP 均正常启用。
3. NSS/加速：`nss-status` 显示 `OFFLOAD ACTIVE`、固件 `NSS.FW.12.2-156-MP.R`（fw_mask 0x2，heartbeat ~1457–1494 pkts/s）；DSA tagger `qca-8021q`（`/sys/class/net/lan1/dsa/tagging`），节点 `wan`（vid 3073）/ `br-lan`（vid 3088）；ECM `loaded=1`、`pppoe-mgr=1`；Wi-Fi offload `wifili` active，fw mem mode 双射频均为 2。
4. 基本网络/服务：host ping 设备 50 包 0% 丢包 avg 0.665 ms（min/max 0.539/0.833）；设备 ping host 50 包 0% 丢包 avg 0.831 ms（0.593–1.258）；SSH、LuCI 根页面 HTTP 200、hostapd/usteerd/uhttpd/rpcd 正常；空闲 MemAvailable 48.5–49.5 MiB（SSH 传输后瞬时 35.1 MiB）；CPU 可用频率 `1008000 1296000`，governor `schedutil`，重启后读数 1296000、空闲 1008000；zram0 swap 87036 KB。
5. LuCI Software / apk：`/usr/bin/apk` sha256 `3b3a8f45098023117c85e39ffadc0f5101f3203468c5175727c744a77fd89213`；`/usr/libexec/package-manager-call list-installed` / `list-available` 均 rc=0 且 0 ms 返回；上传 7.4.0 packages 配置构建的 `luci-i18n-base-pl` 执行 `apk add --simulate --allow-untrusted` 返回 rc=0、`OK: 31.1 MiB in 191 packages`，`/etc/apk/world`（`f233f987...`）与 `/lib/apk/db/installed`（`1b2b5077...`）哈希保持不变。
6. 日志：`daemon.err` 每次启动仍仅为已知 3 条良性提示（`procd` 尝试 `IPQ5018`/`QCN6122` 的 `firmware-2.bin` 回退 API1，`modprobe` 无 `ath11k_pci`）；内核日志仅已知良性 `psci`、`overlayfs null uuid`、`qmi ignore invalid mem req type 10`、`workqueue deprecated` 等提示，无 WARN/oops、NSS/ath11k/DSA/UBI 异常；连续重启 2 次后 NSS 仍为 `OFFLOAD ACTIVE`、双频 AP 正常。
7. **WAN/外网与转发 offload 实测**（WAN 接通后补测）：
   - WAN：`wan@eth0` 1 Gbps/Full 链路正常，DHCPv4 获取地址/默认路由/DNS，IPv6 获得全局地址、`/56` 前缀委派与默认路由，`srcnat_wan` IPv4 masquerade 规则生效。
   - 外网连通性：网关与外部 IPv4/IPv6 ICMP 均 0% 丢包（外部 IPv4 平均约 22 ms、IPv6 约 24 ms），DNS A/AAAA 解析及 HTTP/HTTPS 1 MiB 下载正常。
   - 单客户端双频外网转发：5G 第二轮连接 59 s 内累计下行 453.1 MB / 上行 71.5 MB（首轮 5G 约 55 MB 下行 / 3.5 MB 上行）；2.4G 约 45 s 内约 197 MB 下行 / 54 MB 上行。5G 链路信号 -38～-44 dBm，协商速率最高 1200.9 Mbps（80 MHz HE-MCS11 NSS2），tx retries/failed/rx drop 均为 0。
   - offload 实测：全程 `OFFLOAD ACTIVE`，NSS 固件 heartbeat ~1457–1578 pkts/s，NSS core0 占用 3–5%；ECM 加速 IPv4 连接峰值 193（5G 首轮 177–193、2.4G 115–154、结束 80–95）；`eth0` offload 累计由空闲基线 0.4% tx / 0.0% rx 升至测试结束 96.4% tx（235,207/243,900 包）与 98.8% rx（538,704/545,216 包）；DSA `wan` 累计 240,674 tx / 544,193 rx 包；Wi-Fi offload `wifili` active：QCN6122 tx 380,316 / reorder 185,861 / delivered 149,942 包，IPQ5018 tx 165,871 / reorder 123,754 / delivered 90,850 包。
   - 末段 30 s（5 个样本）连续采样：WAN TX 平均约 23.6 Mbps（首两个样本间），其后约 2–3 Mbps 双向；5G 大流量下行阶段早于采样窗口，按累计计数核算。测试期间 `eth0`/`wan`/`phy0-ap0`/`phy1-ap0` 错误与丢包均为 0，`lan1`/`br-lan` 既有 drop 计数无新增，日志无 NSS/ath11k/ECM WARN/oops；结束时空闲 MemAvailable 约 43 MiB（conntrack 931 条），温度 57–59 °C。

基准对比（同一设备 `192.168.1.1`，7.3.11 与 7.4.0 对照；SSH 吞吐为 16 MiB ×3 次中位数，reboot 为 2 次 SSH 恢复时间，ping 50 包）：

| 指标 | 7.3.11 (`r0+40352-b54bb603eb`) | 7.4.0 (`r0+40359-3abb85f3ce`) |
|---|---|---|
| 内核 | Linux 7.3.11 SMP PREEMPT | Linux 7.4.0 SMP PREEMPT |
| 启动到 SSH 可用（reboot） | 45.1 s / 45.1 s | 45.0 s / 45.9 s |
| SSH 设备→主机 16 MiB 中位数 | 14.46 MiB/s | 13.48 MiB/s（13.48/12.99/14.04） |
| SSH 主机→设备 16 MiB 中位数 | 13.71 MiB/s | 14.03 MiB/s（13.97/14.03/14.65） |
| ICMP ping 50 包 | host→设备 avg 0.655 ms；设备→host avg 0.695 ms，0% 丢包 | host→设备 avg 0.665 ms（0.539–0.833）；设备→host avg 0.831 ms（0.593–1.258），0% 丢包 |
| MemAvailable（空闲） | 46668–46980 kB | 48556–49504 kB |
| CPU 频率 | 1296000（空闲 1008000） | 可用 1008000/1296000，schedutil；重启后 1296000，空闲 1008000 |
| DSA tagger / Wi-Fi offload | qca-8021q / wifili active | qca-8021q / wifili active |
| NSS / ECM 状态 | OFFLOAD ACTIVE / loaded=1 pppoe-mgr=1 | OFFLOAD ACTIVE / loaded=1 pppoe-mgr=1 |
| Wi-Fi AP | RAX3000Q-2G ch1 / RAX3000Q-5G ch36 | 同左 |
| LuCI HTTP | 200 | 200 |
| 内核日志告警 | 已知良性 psci + 3 条 daemon.err | 已知良性 psci/overlayfs/qmi/workqueue + 3 条 daemon.err |

> 说明：从 7.3.11 升级到 7.4.0 mainline 后，启动时间、ping、SSH 吞吐、NSS/ECM/Wi-Fi offload、LuCI/apk 功能均正常；设备→host SSH 吞吐中位数较 7.3.11 低约 6.8%，主机→设备略高，处于 SSH/加密与测量波动范围，未见功能回归。

### 17.3 packages 配置与验证

`.config-rax3000q-packages` 已同步为 `CONFIG_LINUX_7_4=y`，仍为 65 个 `CONFIG_PACKAGE_*=m`、199 个 `=y`（与基线共 122 行差异）；packages 编译完成后已恢复 `.config` 与 `.config-rax3000q-default` 一致。为支持 packages 配置下 NFS 客户端编译，在 `package/kernel/linux/modules/fs.mk` 的 `fs-nfs-common` 中补充 `CONFIG_PNFS_BLOCK_LAYOUT=n@ge7.4` / `CONFIG_PNFS_SCSI_LAYOUT=n@ge7.4`（避免 7.4 新默认 pNFS 选项触发交互配置）。

2026-12-24 使用该配置在 7.4.0 上完整重编译 packages（`make world` 退出码 0）：

- 共 256 个 `.apk`：target 仓库 143 个（其中 126 个 `kmod-*` + `kernel-7.4.0` 均匹配 `7.4.0`，其余 16 个为 base-files/库/工具/nssinfo 等非内核版本化包，无 7.3.11 残留）、base 86、luci 23、nss 2、packages 2；仓库索引已重建；
- `apk-mbedtls-3.0.10_git20261208-r1.apk` sha256 仍为 `2180c2ae1328bfde1fd1e9ff92bbae1ab4fcb6393631162454a8c3e3ed523d22`（含 apk 只读查询修复）；
- userspace 包验证：设备上对 `luci-i18n-base-pl-26.353.76370~e1f0fb3.apk` 执行 `apk add --simulate --allow-untrusted` 返回 rc=0、`OK: 31.1 MiB in 191 packages`，数据库未改动；
- packages 配置编译的内核模块 vermagic 为 `7.4.0~6ce6c1caa0fdc9cc1736febbed902b00-r1`，与 DEFAULT 固件 `7.4.0~ab84c2e9c9ed47aeb461733953add10c-r1` 不同；安装 `kmod-*` 需使用配套配置编译或集成进固件；
- `feeds.buildinfo` 记录的 feeds：`packages b772122b...`、`luci e1f0fb3...`、`routing ea8633...`、`telephony 06feff...`、`video 55ed35...`、`nss 063b171ae344b0f8115bd9a943caabad165598d7`（nss 为本地 feed 提交，包含 7.4 构建兼容补丁）。
- 本次 packages 编译覆盖 `bin/targets/`，测试通过的 DEFAULT 固件已归档于 `.claude/firmware-7.4.0/` 与压缩包。

### 17.4 归档压缩包

- 路径：`~/RAX3000QY_FIRMWARES/RAX3000QY_20261224-7.4.0.zip`
- 大小/内容：67,447,836 字节（约 64.3 MiB），298 个文件，包含 256 个 `.apk`
- SHA256：`db17cab7e789d226160022ccec41c74b769993a15e81a3b0f1e0660465e30efc`（README.txt 已更新 WAN/offload 实测说明；固件与软件包二进制未变）
- 目录结构：
  - `firmware/`：9 个已测试 DEFAULT 固件及元数据文件（见 17.2 表，revision `r0+40359-3abb85f3ce`，kernel 7.4.0）
  - `packages/target/qualcommax/ipq50xx/packages/`：target 内核模块与软件包及索引（143 个 `.apk`，对应 packages 配置内核 `7.4.0~6ce6c1caa0fdc9cc1736febbed902b00`）
  - `packages/packages/aarch64_cortex-a53/{base,luci,nss,packages}/`：架构相关软件包仓库（113 个 `.apk`，含已打补丁的 `apk-mbedtls` 及索引）
  - `configs/`：`.config-rax3000q-default` 与 `.config-rax3000q-packages`
  - `README.txt`、`SHA256SUMS.txt`（283 个文件校验，`sha256sum -c` 全部通过）
