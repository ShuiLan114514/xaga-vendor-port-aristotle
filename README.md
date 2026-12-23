# xaga-vendor-port-aristotle

基于 **Xiaomi 13T (`aristotle`, MT6895, VNDK `202504`)** 重构 **Redmi Note 11T Pro / Pro+ (`xaga` / `xagapro` / `xagain` / `xagaproin`, MT6895)** 新版 `vendor` + `odm` 分区，并配套 **Linux 7.3 ACK (`7.3.0-4k-ArcaneKernel`)** 双 ABI 内核模块补丁与构建/打包脚本。

> 本仓库保存重构工程的脚本、内核驱动补丁、审计报告与构建产物校验清单；大体积分区镜像（`.img` / `.zip`）、内核 `.ko` 产物及调试日志均已通过 `.gitignore` 忽略。

---

## 目录结构

| 路径 | 说明 |
| --- | --- |
| `patches/xaga_73_hyperos4_modules.patch` | 7.3 ACK 内核双 ABI 驱动补丁（同时兼容 xaga 原生主系统与 13T 新版 Vendor） |
| `modules/fpsgo_73/` | Linux 7.3 原生 MTK FPSGO + PerfMgr + PowerHAL CPU/GPU QoS 桥接模块源码（`mtk_fpsgo.ko`） |
| `scripts/build_13t_vendor_odm.sh` | 从 Xiaomi 13T `vendor`/`odm` 与 xaga 固件/TEE/驱动/校准数据构建新版 `vendor.img` & `odm.img` |
| `scripts/wsl_build_k73_modules.sh` | 在 WSL 中增量编译并校验 7.3 ACK 内核 `.ko` 模块（vermagic / CRC / `depends` 完整性校验） |
| `scripts/repack_kernel_images.sh` | 重新打包 `vendor_dlkm` / `vendor_boot` 镜像（含 `fsck.erofs` 与 SELinux xattr 校验） |
| `scripts/patch_vendor_boot_nomiext.py` | 移除 `vendor_boot` first-stage ramdisk 中的 `mi_ext` fstab 挂载 |
| `scripts/patch_boot_arcanekernel.py` | 修改内核版本标识（`7.3.0-4k-ArcaneKernel`）及打包工具 |
| `scripts/build_dsu_from_dna.sh` / `scripts/zip64store.c` | 面向 DSU 侧载的平铺 STORE ZIP64 多分区打包工具 |
| `PHASE0_AUDIT_REPORT.md` | 13T (`aristotle`) 与 xaga 硬件/HAL/TEE/驱动差异审计报告 |
| `out/ko/SHA256SUMS.txt` | 当前已编译内核模块的 SHA-256 校验清单 |
| `out/release_vendor_odm/README.txt` | 已验证 `vendor.img` & `odm.img`（v37）构建说明与校验清单 |

---

## 核心改动与适配内容

### 1. Vendor / ODM 重构 (`aristotle` → `xaga`)
- **4-SKU 设备身份适配**：支持 `xaga` / `xagapro` / `xagain` / `xagaproin`（含 `REDMI Note 11T Pro` / `REDMI Note 11T Pro+` / `REDMI K50i` / `REDMI K50i Pro` `marketname`），`ro.vendor.api_level=202504`，清理冗余 `aristotle` OLED/FOD 文件与属性。
- **Beanpod / Microtrust iSEE TEE 替换**：将 13T 的 MiTEE 整体替换为 xaga 原生 Beanpod iSEE TEE（22 个 TA、KeyMint 1.0、Gatekeeper 1.0、Widevine 1.4、Soter 1.0、THH 2.0、`fidoca_isee`、`mlipayd_isee@1.1`、`mtd_isee@1.3`、`mrmd_isee`）。
- **侧边指纹（FPC1022 / Goodix）**：
  - 移除与 `fingerprint.fpc_isee.so` 虚表偏移不兼容的 13T AIDL `mfp-daemon`，移植 xaga 原厂 HIDL 2.1 `/vendor/bin/hw/mfp-daemon` 及依赖库与 VINTF manifest；
  - 隔离移植 VNDK 31 `libstagefright_foundation.so` 为 `/vendor/lib64/libstagefright_foundati31.so`（仅由 `mfp-daemon` 链接），解决 Android 16 `android::AHandler` 结构体扩容（`0x60 → 0x98`）与 `FingerprintEngine::mLooper` 冲突导致的 96% CPU 死循环和认证/取消消息阻塞；
  - 替换为 xaga 原厂 `FrameworkResOverlay.apk`（及 `XagaPro*` 电池配置），提供 `config_biometric_sensors = 0:2:15` 及 xaga LCD/电池配置。
- **显示 / 色彩管理 / 音频 / 震动 / 通信 / 充电**：
  - LCD 显示与小米色彩管理（关闭 AFBC、13T schema `dsi_l16_*_mi.xml` + `CcorrBaseCoef=2048` + 28 组 TAB 分隔 `miLut_0..27.txt`，并将默认生动槽位 `miLut_21..27.txt` 映射为 xaga 原厂 LCD `miLut_3_{36,42}.txt`）；
  - `pq_aidl-impl.so` `PQ_73` 轮询步进优化为 `usleep(10ms)`（C3D 15 步切换由 7.6s 降至 0.20s，护眼/色温 60 步由 30s 降至 ~0.7s，空闲 CPU 0%）；
  - `hwcomposer.mtk_common.so` 补丁 `DrmDevice::getSupportedColorMode` 返回 `ColorMode::DISPLAY_P3 (9)`，恢复 `wideColorGamut=true` 与 SurfaceFlinger → `PQService::onColorModeChanged` `RenderIntent` 切换（专业原色 `modeId=15` / 生动 `modeId=10` / 鲜艳 `modeId=12`），保留 `DrmHrt::isEnabled` 配合内核 `DRM_IOCTL_MTK_LAYERING_RULE_V2` 消除超级岛/小米互传闪屏，同步清理 `l16_*_pq.xml` 中 13T OLED 过曝曲线并接入 xaga `cust_color_36.xml`；
  - NXP TFA9874 SmartPA 音频栈 + `sound_trigger.primary.default.so` 修复；
  - AW8697 马达还原 5.10 `xaga` 全部 179 个 `*_RTP.bin` 波形至 `/vendor/firmware/vib_170/` 及 `0809` 版 `libaachaptics.so`，保持原生 Haptic 1.0 并清理失效 13T sysfs 路径，调优 `sys.haptic.hold=4,0` 与 `sys.haptic.scroll.edge=1,2` 恢复设置边界回弹震感；
  - NXP SN110T NFC、`conninfra_loader`、xaga 原厂 `batterysecret`（67W 快充；`xagapro` 120W 需替换为 `xagapro` 原厂 `batterysecret`）。
- **USB Gadget / MTP & 互传**：修复 USB Gadget AIDL HAL 权限与 `configfs`/`functionfs` SELinux 规则，修复 `p2p_supplicant_overlay.conf`（`p2p_no_group_iface=1`）。
- **相机与硬件视频编解码（MT6895 ISP7 + Codec2）**：
  - 补齐 MiAlgoEngine / 相机插件 `same_process_hal_file` 标签及 `cameraserver` / `priv_app` / `platform_app` SELinux 规则；
  - 修复 `libwa_sat.so` linker namespace（`/system` → `/vendor`）、`libcameracustom.so` 录像单 RAW 模式（`custom5`）、`libmtkcam_thirdparty.customer.so` SAT 镜头数限制（排除 2MP 微距避免 2x 偏色及 1080P30 卡顿）、`libmtkcam_hal_core_featurepolicy.so` 4K/1080P 切换 `mcnrConfig.dsNum` 崩溃；
  - 启用 `media_codecs_c2.xml` + Dolby 音频，并在 `ueventd.rc` / `init.mt6895.rc` 仅向 `media:system` 开放 `/dev/video0..3`（同时移除 `media.c2` 的 `camera` 组），完整恢复全部 20 个 `c2.mtk.*` 硬件编解码器且规避 `/dev/video78`（`dpe-vid`）内核告警卡死。

### 2. 7.3 ACK 内核双 ABI 模块补丁 (`patches/xaga_73_hyperos4_modules.patch` & `modules/fpsgo_73/`)
全部采用**双 ABI 兼容设计**（不破坏 xaga 原生系统，同时支持 13T 新版 Vendor）：
- `mediatek-drm.ko`：CCORR 13-bit 与 PQ 代理兼容；新增 13T Android 16 HWC 384B/72B `DRM_IOCTL_MTK_LAYERING_RULE_V2` 双 ABI 转换（保留 UAPI 符号 CRC 不变）与 `pan_disp_frame_weight=800`，修复超级岛 / 小米互传 OVL underrun 闪屏；
- `mtk_fpsgo.ko`（`modules/fpsgo_73/`）：Linux 7.3 原生 MTK FPSGO + PerfMgr + PowerHAL CPU/GPU QoS 桥接模块，支持三集群 `freq_qos`、`LIMIT_FPSGO` GPU 调频与 GPU-bound 游戏温控功耗优化；
- `mtk_gpu_hal.ko` / `mtk_gpufreq_wrapper.ko` / `ged.ko` / `mediatek-cpufreq-hw.ko`：修复 `mtk_get_fastdvfs_mode` 签名、`LIMIT_POWERHAL → LIMIT_FPSGO` 边界映射、`ged_gpufreq_bringup()`、空 `sysram_base_addr` 日志刷屏与 `transition_latency` 上限保护；
- `haptic.ko`（`aw86927.c`）：修复 `aw86927_ram_show()` `PAGE_SIZE` 溢出，并优先读取 DT `play_rate_us` 还原原厂震动播放时长；
- `hf_manager.ko` / `audio_ipi.ko` / `i2c-mt65xx.ko` / `mali_kbase_mt6895.ko` / `wlan_drv_gen4m_6895.ko`：传感器、音频、GPU、Wi-Fi P2P/互传兼容修复；
- `nvt36672c.ko`：修复 ESD 恢复流程中 `g_esd_ctx` 空指针解引用；
- `imgsensor.ko`：双 ABI 兼容修复 13T HAL 与 7.3 内核 `pclk = 0` 黑屏问题；
- `mtk_hcp.ko`：修复 `camerahalserver` 重启后 `Sequence mismatch` 死锁；
- `mtk_imgsys_v4l2.ko`：映射 13T MFNR `group_id >= 10`（消除 `imgsys_13t_drop`）；
- `mtk-cam-isp.ko`：13T camsys resource v2 结构体与格式枚举双 ABI 兼容；
- `apusys.ko`：双 ABI 适配 13T `APU_MDW_IOCTL_MEM`（48B）、`APU_MDW_IOCTL_CMD`（240B / 96B subcmd / 44B exec_info）与 RV 固件回调长度，解决 `memAlloc fail` / `-121` / `libneuron_adapter_mgvi.so` 闪退。

---

## 当前进度（截至 v37）

### 已验证正常
- [x] 系统稳定开机、桌面与基础硬件（LCD 显示、触控、Wi-Fi、蓝牙、音频、67W 快充、NFC）
- [x] 屏幕色彩与广色域管理（`wideColorGamut=true`，专业原色 / 生动 / 鲜艳小米官方调教、护眼模式、色温调节 0.2s 丝滑切换；超级岛 / 小米互传无闪屏与 underrun）
- [x] GPU / FPSGO 调度与高负载游戏（《终末地》等）温控功耗表现正常
- [x] AW8697 原厂 179 个 RTP 波形震动反馈与设置边界回弹震感正常
- [x] Beanpod iSEE TEE 全套（`teei_daemon`、RPMB、Google Keybox、KeyMint 1.0、Gatekeeper 1.0、Widevine L1、Soter、IFAA、Mlipay、FIDO、MTD、MRM）
- [x] 侧边指纹录入、息屏/亮屏指纹解锁与锁屏密码设置（`FingerprintProvider/defaultHIDL`，`FingerprintEngi` 0% 静默休眠）
- [x] USB MTP 文件传输与小米互传（Wi-Fi P2P）
- [x] 相机完整闭环：拍照预览、MFNR 成片保存、0.6x/1x/2x+ 变焦、1080P/4K 硬件编解码录像保存与 4K ↔ 1080P 清晰度切换、REDMI 机型名称水印
- [x] 全部 20 个 `c2.mtk.*` 硬件视频编解码器 + Dolby 音频注册正常
