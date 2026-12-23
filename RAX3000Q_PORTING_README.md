# CMCC RAX3000Q / RAX3000QY OpenWrt 移植说明

本文档记录 CMCC RAX3000Q（含 RAX3000QY）在 `rax3000q-port` 分支上的移植基线、硬件适配、关键问题处理、NSS/Wi-Fi 功能、DEFAULT 镜像组合及验证结果。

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

- 分支：`rax3000q-port`（基于 `c3po-tag-8021q`）
- OpenWrt：main（SNAPSHOT），Linux 6.18.67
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

当前 DEFAULT 构建产物（SHA256）：

| 文件 | SHA256 |
|---|---|
| `bin/targets/qualcommax/ipq50xx/openwrt-qualcommax-ipq50xx-cmcc_rax3000q-initramfs-uImage.itb` | `11b58e7a3c60035bde3c26e1a6109e06d47a45267454348b13a0f6e108f97c63` |
| `bin/targets/qualcommax/ipq50xx/openwrt-qualcommax-ipq50xx-cmcc_rax3000q-squashfs-factory.ubi` | `a77e3419ec4a4619744f36c850e81409c84dd925a228ad2ef0f6ad872951c46f` |
| `bin/targets/qualcommax/ipq50xx/openwrt-qualcommax-ipq50xx-cmcc_rax3000q-squashfs-sysupgrade.bin` | `2a2d170ded85cdf26040470bceb252ceabae3959c9401a4b32e9be5f53c454ae` |

> 上表为 2026-12-23 上游同步后的最新测试版本（revision `r0+40104-fdcaf266a1`，kernel 6.18.68）；`bin/` 中产物随后会被 packages 配置的 `make world` 覆盖，历史测试固件以 `~/RAX3000QY_FIRMWARES/RAX3000QY_20261223-6.18.68.zip` 为准，详见第 14 节。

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
