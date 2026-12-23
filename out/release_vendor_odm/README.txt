xaga / xagapro / xagain / xagaproin (MT6895) - HyperOS 4 Vendor & ODM (v37)
===========================================================================
Base: Xiaomi 13T (aristotle, OS3.0.302.0.WMFMIXM, VNDK 202504) rebuilt for xaga
Target: Redmi Note 11T Pro / Pro+ (xaga / xagapro / xagain / xagaproin)
Format: EROFS (lz4hc,9), verified with fsck.erofs & offline secilc (EXIT=0)

Contents & SHA-256:
  vendor.img  2,793,345,024 bytes  d70027d30629e24bc503c77a241ea2908a2a464ab5c8db741ec777aa3a663fdd
  odm.img        12,083,200 bytes  20d5af7107f5db429f3cf755dbdeb06e8feb847dd6eda1093864b0d4eac9b7bc

Key Features Integrated:
  - 4-SKU device identity (xaga / xagapro / xagain / xagaproin) with REDMI marketnames,
    ro.vendor.api_level=202504
  - Beanpod/Microtrust iSEE TEE + 22 TAs + KeyMint 1.0 + Gatekeeper 1.0 + Widevine 1.4
    + Soter 1.0 + THH 2.0 + fidoca_isee + mlipayd_isee@1.1 + mtd_isee@1.3 + mrmd_isee
  - Side FPC1022/Goodix fingerprint: native xaga HIDL 2.1 mfp-daemon + isolated VNDK 31
    libstagefright_foundati31.so (resolves AHandler layout conflict) + xaga FrameworkResOverlay.apk
  - MT6895 ISP7 camera stack + libcam.halsensor.so ioctl patches + xaga tuning_DB
    + MiAlgoEngine/camera plugin same_process_hal_file labels & SELinux rules
    + libwa_sat.so linker namespace fix, libcameracustom.so single-RAW video fix,
      libmtkcam_thirdparty.customer.so SAT lens cap, libmtkcam_hal_core_featurepolicy.so 4K/1080P fix
  - Full 20 c2.mtk.* hardware video codecs (media_codecs_c2.xml + Dolby audio, /dev/video0..3 only)
  - USB Gadget AIDL HAL (user root + os_desc + functionfs/configfs SELinux) for MTP transfer
    + Wi-Fi P2P / MiShare (p2p_no_group_iface=1)
  - NXP TFA9874 SmartPA audio stack + sound_trigger.primary.default.so /dev/vow stack-fix
  - AW8697 haptics: restored 5.10 xaga 179 *_RTP.bin waveforms in /vendor/firmware/vib_170/
    + 0809 libaachaptics.so, native Haptic 1.0, sys.haptic.hold=4,0 & sys.haptic.scroll.edge=1,2
  - LCD display (AFBC off, 13T-schema dsi_l16_*_mi.xml w/ CcorrBaseCoef=2048,
    28 TAB-delimited miLut_0..27.txt, pq_aidl PQ_73 10ms usleep patch, HWC DISPLAY_P3 WCG
    with DrmHrt::isEnabled kept enabled for kernel LAYERING_RULE_V2 anti-flicker)
  - xaga stock batterysecret (67W private fast charge), conninfra_loader, NXP SN110T NFC
  - No mi_ext mount in vendor fstab (merged into system/product/vendor)

Important Prerequisites on Target Device:
  1. Kernel (ACK 7.3):
     - vendor_boot must NOT mount host mi_ext (remove mi_ext from first_stage_ramdisk/fstab.*)
       and include patched mediatek-drm.ko, i2c-mt65xx.ko, mediatek-cpufreq-hw.ko
     - Requires HyperOS 4 patched vendor_dlkm modules (all 18 modules listed in out/ko/SHA256SUMS.txt,
       including mediatek-drm.ko w/ CCORR 13-bit & LAYERING_RULE_V2, mtk_fpsgo.ko, ged.ko,
       mtk_gpu_hal.ko, mtk_gpufreq_wrapper.ko, haptic.ko, nvt36672c.ko, apusys.ko,
       mtk_imgsys_v4l2.ko, mtk_hcp.ko, imgsensor.ko, mtk-cam-isp.ko, mali_kbase_mt6895.ko,
       audio_ipi.ko, hf_manager.ko, wlan_drv_gen4m_6895.ko)
  2. System (Android 17 / HyperOS 4):
     - system_ext/etc/vintf/manifest.xml MUST remove ` max-level="8"` on
       android.hidl.manager & android.hidl.token (keeps hwservicemanager alive for Beanpod HIDL HALs)
     - Recommended product overrides: remove /product/etc/pipeline_infos, add xaga device_features
       XMLs + IFAAService/SoterService APKs + LCD/Vulkan props
  3. Note for xagapro (120W):
     - Included /vendor/bin/batterysecret is from xaga (67W); xagapro users need xagapro stock batterysecret for 120W.

Flash Commands (in fastbootd, after `fastboot reboot fastboot`):
  fastboot flash vendor vendor.img
  fastboot flash odm odm.img
