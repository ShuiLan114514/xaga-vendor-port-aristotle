#!/system/bin/sh
set -eu
WORK=/data/local/tmp/xaga_vendor_work
OUT="$WORK/out_img"
MNT_13V="$WORK/mnt_13t_vendor"
MNT_13O="$WORK/mnt_13t_odm"
MNT_MIEXT="$WORK/mnt_warhol_mi_ext"
MNT_WSYS="$WORK/mnt_warhol_sys"
MNT_WSEXT="$WORK/mnt_warhol_sysext"
MNT_WPROD="$WORK/mnt_warhol_prod"
WV="$WORK/work_vendor"
WO="$WORK/work_odm"
mkdir -p "$OUT" "$WORK/tmp"

# Ensure mounts are active (fall back to $OUT/{system,system_ext,product}.img if DNA_HyperOS originals were moved)
mountpoint -q "$MNT_13V" || mount -t erofs -o ro,loop "$WORK/src_13t/vendor.img" "$MNT_13V"
mountpoint -q "$MNT_13O" || mount -t erofs -o ro,loop "$WORK/src_13t/odm.img" "$MNT_13O"
mountpoint -q "$MNT_MIEXT" || mount -t erofs -o ro,loop /sdcard/DNA/DNA_HyperOS/mi_ext.img "$MNT_MIEXT"
WSYS_IMG=/sdcard/DNA/DNA_HyperOS/system.img; [ -f "$WSYS_IMG" ] || WSYS_IMG="$OUT/system.img"
WSEXT_IMG=/sdcard/DNA/DNA_HyperOS/system_ext.img; [ -f "$WSEXT_IMG" ] || WSEXT_IMG="$OUT/system_ext.img"
WPROD_IMG=/sdcard/DNA/DNA_HyperOS/product.img; [ -f "$WPROD_IMG" ] || WPROD_IMG="$OUT/product.img"
mountpoint -q "$MNT_WSYS" || mount -t erofs -o ro,loop "$WSYS_IMG" "$MNT_WSYS"
mountpoint -q "$MNT_WSEXT" || mount -t erofs -o ro,loop "$WSEXT_IMG" "$MNT_WSEXT"
mountpoint -q "$MNT_WPROD" || mount -t erofs -o ro,loop "$WPROD_IMG" "$MNT_WPROD"

echo "=== [1/7] Unpack 13T vendor & odm trees ==="
rm -rf "$WV" "$WO"
mkdir -p "$WV" "$WO"
cp -a "$MNT_13V/." "$WV/"
cp -a "$MNT_13O/." "$WO/"

echo "=== [2/7] Strip 13T MiTEE & conflicting FOD/Widevine components ==="
# Vendor MiTEE removal
rm -rf \
  "$WV/bin/hw/android.hardware.security.keymint@4.0-service.mitee" \
  "$WV/bin/hw/android.hardware.gatekeeper-service.mitee" \
  "$WV/bin/hw/android.hardware.identity-service.mitee@5.0" \
  "$WV/bin/tee-supplicant" \
  "$WV/bin/miteelog" \
  "$WV/mitee" \
  "$WV/apex/com.google.android.widevine.nonupdatable.apex" \
  "$WV/etc/init/android.hardware.security.keymint.mitee@4.0-service.rc" \
  "$WV/etc/init/android.hardware.gatekeeper-service.mitee.rc" \
  "$WV/etc/init/android.hardware.identity@5.0-service.mitee.rc" \
  "$WV/etc/init/tee-supplicant.rc" \
  "$WV/etc/init/miteelog.rc" \
  "$WV/etc/vintf/manifest/android.hardware.security.keymint-service.mitee.xml" \
  "$WV/etc/vintf/manifest/android.hardware.security.secureclock-service.mitee.xml" \
  "$WV/etc/vintf/manifest/android.hardware.security.sharedsecret-service.mitee.xml" \
  "$WV/etc/vintf/manifest/android.hardware.gatekeeper-service.mitee.xml" \
  "$WV/etc/vintf/manifest/android.hardware.identity@5.0-service.mitee.xml" \
  "$WV/etc/permissions/android.hardware.identity_credential.mitee.xml"

# ODM MiTEE & optical FOD removal (keep 13T AIDL V4 mfp-daemon & AHBF-V4-service.xml for side-FP)
rm -rf \
  "$WO/bin/SoterProvisioningTool_mitee" \
  "$WO/bin/mlipayd_mitee" \
  "$WO/bin/mrmd_mitee" \
  "$WO/bin/mtd_mitee" \
  "$WO/bin/soterd" \
  "$WO/mitee" \
  "$WO/etc/init/mrm_mitee.rc" \
  "$WO/etc/init/vendor.xiaomi.hardware.aidl.mtdservice-miteeservice.rc" \
  "$WO/etc/init/vendor.xiaomi.hardware.mlipay-miteeservice.rc" \
  "$WO/etc/init/vendor.xiaomi.hardware.soterservice-service.rc" \
  "$WO/etc/vintf/manifest/manifest_vendor.xiaomi.hardware.aidl.mtdservice.xml" \
  "$WO/etc/vintf/manifest/manifest_vendor.xiaomi.hardware.mlipay.xml" \
  "$WO/etc/vintf/manifest/manifest_vendor.xiaomi.hardware.soterservice.xml" \
  "$WO/lib64/libmfido_mitee.so" \
  "$WO/lib64/libmiriskmanager_mitee.so" \
  "$WO/lib64/libmlipay_mitee.so" \
  "$WO/lib64/libmt_mitee.so" \
  "$WO/lib64/libsoter.so" \
  "$WO/app/goodix_sz_aristotle" \
  "$WO/etc/selinux/precompiled_sepolicy" \
  "$WO/etc/selinux/precompiled_sepolicy.plat_sepolicy_and_mapping.sha256" \
  "$WO/etc/selinux/precompiled_sepolicy.system_ext_sepolicy_and_mapping.sha256"

# Remove 13T incompatible MMLPQ (spams ENOTTY ioctl storm), VGO service, and Goodix FOD HAL
rm -rf \
  "$WV/etc/init/vendor.mediatek.hardware.mmlpq@V1-service.rc" \
  "$WV/etc/init/vgoservice.rc" \
  "$WV/bin/hw/vendor.mediatek.hardware.vgoservice" \
  "$WV/lib64/libvgoservice.so" \
  "$WV/lib64/hw/fingerprint.goodix_fod.so" \
  "$WV/lib/hw/fingerprint.goodix_fod.so"

echo "=== [3/7] Transplant xaga Beanpod TEE / KeyMint / Gatekeeper / Widevine / Side-FP ==="
copy_v() {
  local rel="$1"
  if [ -e "/vendor/$rel" ]; then
    mkdir -p "$(dirname "$WV/$rel")"
    cp -a "/vendor/$rel" "$WV/$rel"
  else
    echo "  WARN missing /vendor/$rel"
  fi
}

# Beanpod TAs (all 22 .ta + isee_model.json)
copy_v "thh"

# Beanpod / Microtrust / KeyMint / Gatekeeper / Widevine / iSEE binaries
for b in \
  bin/teei_daemon \
  bin/bp_kmsetkey_ca \
  bin/kmsetkey_isee \
  bin/SoterProvisioningTool_isee \
  bin/fidoca_isee \
  bin/mlipayd_isee@1.1 \
  bin/mtd_isee@1.3 \
  bin/hw/android.hardware.security.keymint@1.0-service.beanpod \
  bin/hw/android.hardware.gatekeeper@1.0-service \
  bin/hw/vendor.microtrust.hardware.thh@2.0-service \
  bin/hw/vendor.microtrust.hardware.soter@1.0-service \
  bin/hw/vendor.mediatek.hardware.keymaster_attestation@1.1-service \
  bin/hw/android.hardware.drm@1.4-service.widevine
do
  copy_v "$b"
done

# Beanpod APKs
copy_v "app/IFAAService"
copy_v "app/SoterService"

# Critical KeyMint V1 ndk_platform libs from VNDK 31 APEX
for l in \
  android.hardware.security.keymint-V1-ndk_platform.so \
  android.hardware.security.secureclock-V1-ndk_platform.so \
  android.hardware.security.sharedsecret-V1-ndk_platform.so
do
  cp -a "/apex/com.android.vndk.v31/lib64/$l" "$WV/lib64/$l"
  chown 0:0 "$WV/lib64/$l" && chmod 0644 "$WV/lib64/$l"
done

# Xaga KeyMint 1.0 + Beanpod + Gatekeeper + Widevine + iSEE + Side-FP 64-bit libs
for l in \
  lib64/libkeymint.so \
  lib64/libkeymaster_messages.so \
  lib64/libkeymaster_portable.so \
  lib64/lib_android_keymaster_keymint_utils.so \
  lib64/libpuresoftkeymasterdevice.so \
  lib64/libTEECommon.so \
  lib64/libteei_daemon_vfs.so \
  lib64/libthha.so \
  lib64/libthhclient.so \
  lib64/libimsg_log.so \
  lib64/libkmsetkey.so \
  lib64/libteeclientjni_isee.so \
  lib64/libteeclientjni_isee@1.1.so \
  lib64/wechat.beanpod.so \
  lib64/vendor.microtrust.hardware.thh@2.0.so \
  lib64/vendor.microtrust.hardware.soter@1.0.so \
  lib64/vendor.mediatek.hardware.keymaster_attestation@1.0.so \
  lib64/vendor.mediatek.hardware.keymaster_attestation@1.1.so \
  lib64/android.hardware.gatekeeper@1.0.so \
  lib64/android.hardware.drm@1.0.so \
  lib64/android.hardware.drm@1.1.so \
  lib64/android.hardware.drm@1.2.so \
  lib64/android.hardware.drm@1.3.so \
  lib64/android.hardware.drm@1.4.so \
  lib64/hw/android.hardware.gatekeeper@1.0-impl.so \
  lib64/hw/gatekeeper.beanpod.so \
  lib64/hw/gatekeeper.default.so \
  lib64/hw/kmsetkey.beanpod.so \
  lib64/hw/libSoftGatekeeper.so \
  lib64/hw/vendor.mediatek.hardware.keymaster_attestation@1.1-impl.so \
  lib64/libwvhidl.so \
  lib64/libtlcWidevineModularDrm.so \
  lib64/mediadrm/libwvdrmengine.so \
  lib64/liburee_meta_drmkeyinstall.so \
  lib64/vendor.xiaomi.hardware.mfidoca@1.0.so \
  lib64/libmfido_isee.so \
  lib64/vendor.xiaomi.hardware.mlipay@1.0.so \
  lib64/vendor.xiaomi.hardware.mlipay@1.1.so \
  lib64/libmlipay_isee@1.1.so \
  lib64/vendor.xiaomi.hardware.mtdservice@1.0.so \
  lib64/vendor.xiaomi.hardware.mtdservice@1.1.so \
  lib64/vendor.xiaomi.hardware.mtdservice@1.2.so \
  lib64/vendor.xiaomi.hardware.mtdservice@1.3.so \
  lib64/libmt_isee@1.3.so \
  lib64/se_nq_extn_client-v1.so \
  lib64/ls_nq_client-v1.so \
  lib64/jcos_nq_client-v1.so \
  lib64/secure_element-impl.so \
  lib64/libchrome.so \
  lib64/hw/fingerprint.fpc_isee.so \
  lib64/hw/fingerprint.goodix.so \
  lib64/libgoodixhwfingerprint.so \
  lib64/libgf_ca.so \
  lib64/libprotobuf-cpp-lite-3.9.1.so \
  lib64/android.hardware.biometrics.fingerprint@2.1.so \
  lib64/com.fingerprints.extension@3.0.so \
  lib64/vendor.xiaomi.hardware.fingerprintextension@1.0.so \
  lib64/vendor.xiaomi.hardware.fx.tunnel@1.0.so \
  lib64/vendor.xiaomi.hardware.dtool@1.0.so \
  lib64/vendor.xiaomi.hw.touchfeature@1.0.so
do
  copy_v "$l"
done

# Also 32-bit Beanpod/Widevine/FP libs where present
for l in \
  lib/libTEECommon.so \
  lib/libteei_daemon_vfs.so \
  lib/libthha.so \
  lib/libthhclient.so \
  lib/libimsg_log.so \
  lib/libtlcWidevineModularDrm.so \
  lib/mediadrm/libwvdrmengine.so \
  lib/hw/android.hardware.gatekeeper@1.0-impl.so \
  lib/hw/gatekeeper.beanpod.so \
  lib/hw/kmsetkey.beanpod.so \
  lib/wechat.beanpod.so \
  lib/hw/fingerprint.fpc_isee.so \
  lib/hw/fingerprint.goodix.so \
  lib/libgoodixhwfingerprint.so \
  lib/libgf_ca.so \
  lib/libchrome.so
do
  copy_v "$l"
done

# Wire xaga Beanpod FPC side-FP library as fingerprint.fpc.so for 13T AIDL mfp-daemon
cp -a "$WV/lib64/hw/fingerprint.fpc_isee.so" "$WV/lib64/hw/fingerprint.fpc.so"
[ -f "$WV/lib/hw/fingerprint.fpc_isee.so" ] && cp -a "$WV/lib/hw/fingerprint.fpc_isee.so" "$WV/lib/hw/fingerprint.fpc.so"

# Fingerprint permissions & extension jar
copy_v "etc/permissions/com.fingerprints.extension.xml"
copy_v "framework/com.fingerprints.extension.jar"

# Beanpod + Side-FP init scripts
for rc in \
  etc/init/microtrust.rc \
  etc/init/microtrust.bp_kmsetkey_ca.rc \
  etc/init/android.hardware.security.keymint-service.beanpod.rc \
  etc/init/android.hardware.gatekeeper@1.0-service.rc \
  etc/init/vendor.microtrust.hardware.thh@2.0-service.rc \
  etc/init/vendor.microtrust.hardware.soter@1.0-service.rc \
  etc/init/vendor.mediatek.hardware.keymaster_attestation@1.1-service.rc \
  etc/init/android.hardware.drm@1.4-service.widevine.rc \
  etc/init/vendor.xiaomi.hardware.mfidoca@1.0-iseeservice.rc \
  etc/init/vendor.xiaomi.hardware.mlipay@1.1-iseeservice.rc \
  etc/init/vendor.xiaomi.hardware.mtdservice@1.3-iseeservice.rc
do
  copy_v "$rc"
done

# Beanpod VINTF manifests (Side-FP uses 13T AIDL AHBF-V4-service.xml in odm)
for m in \
  etc/vintf/manifest/android.hardware.security.keymint-service.beanpod.xml \
  etc/vintf/manifest/android.hardware.security.secureclock-service.beanpod.xml \
  etc/vintf/manifest/android.hardware.security.sharedsecret-service.beanpod.xml \
  etc/vintf/manifest/manifest.microtrust.xml \
  etc/vintf/manifest/manifest_android.hardware.drm@1.4-service.widevine.xml \
  etc/vintf/manifest/manifest_wechat.xml
do
  copy_v "$m"
done

# Add Gatekeeper HIDL 1.0 + Keymaster Attestation + iSEE HIDL entries to modular VINTF manifest
cat > "$WV/etc/vintf/manifest/manifest_xaga_beanpod.xml" << 'EOF'
<manifest version="1.0" type="device">
    <hal format="hidl">
        <name>android.hardware.gatekeeper</name>
        <transport>hwbinder</transport>
        <version>1.0</version>
        <interface>
            <name>IGatekeeper</name>
            <instance>default</instance>
        </interface>
        <fqname>@1.0::IGatekeeper/default</fqname>
    </hal>
    <hal format="hidl">
        <name>vendor.mediatek.hardware.keymaster_attestation</name>
        <transport>hwbinder</transport>
        <version>1.1</version>
        <interface>
            <name>IKeymasterDevice</name>
            <instance>default</instance>
        </interface>
        <fqname>@1.1::IKeymasterDevice/default</fqname>
    </hal>
    <hal format="hidl">
        <name>vendor.xiaomi.hardware.mfidoca</name>
        <transport>hwbinder</transport>
        <version>1.0</version>
        <interface>
            <name>IFidoService</name>
            <instance>default</instance>
        </interface>
        <fqname>@1.0::IFidoService/default</fqname>
    </hal>
    <hal format="hidl">
        <name>vendor.xiaomi.hardware.mlipay</name>
        <transport>hwbinder</transport>
        <version>1.1</version>
        <interface>
            <name>IMlipayService</name>
            <instance>default</instance>
        </interface>
        <fqname>@1.1::IMlipayService/default</fqname>
    </hal>
    <hal format="hidl">
        <name>vendor.xiaomi.hardware.mtdservice</name>
        <transport>hwbinder</transport>
        <version>1.3</version>
        <interface>
            <name>IMTService</name>
            <instance>default</instance>
        </interface>
        <fqname>@1.3::IMTService/default</fqname>
    </hal>
</manifest>
EOF
chown 0:0 "$WV/etc/vintf/manifest/manifest_xaga_beanpod.xml"
chmod 0644 "$WV/etc/vintf/manifest/manifest_xaga_beanpod.xml"

# ODM Beanpod MRM transplant
cp -a /odm/bin/mrmd_isee "$WO/bin/mrmd_isee"
cp -a /odm/etc/init/mrm_isee.rc "$WO/etc/init/mrm_isee.rc"
cp -a /odm/etc/vintf/manifest/mrm.xml "$WO/etc/vintf/manifest/mrm.xml"
cp -a /odm/lib64/libmiriskmanager_isee.so "$WO/lib64/libmiriskmanager_isee.so"
cp -a /odm/lib64/vendor.xiaomi.hardware.mrm-V1-ndk_platform.so "$WO/lib64/vendor.xiaomi.hardware.mrm-V1-ndk_platform.so"

echo "=== [4/7] Firmware, Connsys init, Display/NFC/Thermal configs, warhol cust_features, Fstab ==="
# Mali reload copy (13T mali_csffw.bin is already byte-identical to xaga r54p1)
cp -a "$WV/firmware/mali_csffw.bin" "$WV/firmware/mali_csffw_reload.bin"

# Novatek L16 touch firmware + criteria
for f in /vendor/firmware/novatek_* /vendor/firmware/NT36xxx_*; do
  [ -e "$f" ] && cp -a "$f" "$WV/firmware/"
done

# AW8697 haptics firmware, xaga 0809 RichTap core & all *_RTP.bin waveforms into vib_170/
for f in /vendor/firmware/aw8697_*; do
  [ -e "$f" ] && cp -a "$f" "$WV/firmware/"
done
mkdir -p "$WV/firmware/vib_170"
for f in /vendor/firmware/*_RTP.bin /vendor/firmware/*_Rtp.bin; do
  [ -e "$f" ] || continue
  bn=$(basename "$f")
  # 13T vibratorfeature.service regex matches case-sensitive "_RTP.bin" inside /vendor/firmware/vib_170/
  bn_norm="${bn%_Rtp.bin}"
  [ "$bn_norm" != "$bn" ] && bn="${bn_norm}_RTP.bin"
  cp -a "$f" "$WV/firmware/vib_170/$bn"
done
rm -f "$WV/firmware/haptic_config.bin"
if [ -f /vendor/lib64/libaachaptics.so ]; then
  cp -a /vendor/lib64/libaachaptics.so "$WO/lib64/libaachaptics.so"
  chown 0:0 "$WO/lib64/libaachaptics.so" && chmod 0644 "$WO/lib64/libaachaptics.so"
fi

# TFA98xx audio SmartPA firmware
for f in /vendor/firmware/tfa98xx.cnt /vendor/firmware/mono.cnt; do
  [ -e "$f" ] && cp -a "$f" "$WV/firmware/"
done

# Xaga Connsys soc7_0 firmware & cfg (matching xaga 7.3 kernel drivers)
for f in \
  /vendor/firmware/WIFI_RAM_CODE_soc7_0_* \
  /vendor/firmware/soc7_0_ram_* \
  /vendor/firmware/BT_FW.cfg \
  /vendor/firmware/conninfra.cfg \
  /vendor/firmware/wifi.cfg \
  /vendor/firmware/txpowerctrl.cfg \
  /vendor/firmware/fm_cust.cfg \
  /vendor/firmware/mt6635_fm_* \
  /vendor/firmware/soc_fm_* \
  /vendor/firmware/lib3a.ccu \
  /vendor/firmware/lib3a.ccu_dummy
do
  [ -e "$f" ] && cp -a "$f" "$WV/firmware/"
done

# Xaga Connsys insmod init scripts (required for 7.3 vendor_dlkm)
for rc in \
  etc/init/init.conninfra.rc \
  etc/init/init.connfem.rc \
  etc/init/init.wlan_drv.rc \
  etc/init/init.bt_drv.rc \
  etc/init/init.fmradio_drv.rc \
  etc/init/init.gps_drv.rc \
  etc/init/init.gps_pwr.rc \
  etc/init/init.gps_scp.rc \
  etc/init/xaga_display.rc
do
  copy_v "$rc"
done

# Xaga LCD display configs, Dolby Vision, Color XMLs, LUTs, thermal configs & SN110T NFC configs
# CRITICAL: 13T displayfeature_aidl-service requires 13T schema <eyeCare>, <PaperMode>, <TrueTone>,
# and <MtkNode><CcorrBaseCoef>2048</CcorrBaseCoef> 闂?xaga's old VNDK 31 *_mi.xml omits <MtkNode>
# causing CcorrBaseCoef=0 -> setColorMatrix3x3(0,0,0) -> pure black screen with backlight!
copy_v "etc/dolby_vision.cfg"
copy_v "etc/cust_color.xml"
copy_v "etc/cust_color_36.xml"
copy_v "etc/cust_color_42.xml"
# pq_aidl-service opens /vendor/etc/cust_color.xml; promote xaga panel-36 full 18-index table (Index_3 u4SatGain=53)
if [ -f "$WV/etc/cust_color_36.xml" ]; then
  cp -f "$WV/etc/cust_color_36.xml" "$WV/etc/cust_color.xml"
  chown 0:0 "$WV/etc/cust_color.xml" && chmod 0644 "$WV/etc/cust_color.xml"
fi
if [ -f "$WO/etc/dsi_m12a_36_02_0a_dsc_cmd_mi.xml" ]; then
  for mixml in dsi_l16_36_02_0b_dsc_vdo_mi.xml dsi_l16_42_02_0a_dsc_vdo_mi.xml; do
    cp -f "$WO/etc/dsi_m12a_36_02_0a_dsc_cmd_mi.xml" "$WO/etc/$mixml"
    # Apply xaga LCD maxBrightness values + add C3DLutStep to MtkNode while keeping CcorrBaseCoef=2048
    sed -i 's|<maxBrightnessEnable>0</maxBrightnessEnable>|<maxBrightnessEnable>1</maxBrightnessEnable>|g' "$WO/etc/$mixml"
    sed -i 's|<startBrightness>308</startBrightness>|<startBrightness>437</startBrightness>|g' "$WO/etc/$mixml"
    sed -i 's|CustSilkyBrightnessEnable</MtkNodeParamName>|CustSilkyBrightnessEnable C3DLutStep</MtkNodeParamName>|g' "$WO/etc/$mixml"
    sed -i 's|</MtkNode>|            <C3DLutStep>15</C3DLutStep>\n        </MtkNode>|g' "$WO/etc/$mixml"
    grep -q '<CcorrBaseCoef>2048</CcorrBaseCoef>' "$WO/etc/$mixml" || { echo "ERROR: CcorrBaseCoef=2048 missing in $mixml"; exit 1; }
    cp -f "$WO/etc/$mixml" "$WV/etc/$mixml"
    chown 0:0 "$WO/etc/$mixml" "$WV/etc/$mixml"
    chmod 0644 "$WO/etc/$mixml" "$WV/etc/$mixml"
  done
  echo "  installed 13T-schema dsi_l16_*_mi.xml (CcorrBaseCoef=2048 + EyeCare + TrueTone + MtkNode) OK"
fi
for panel in dsi_l16_36_02_0b_dsc_vdo dsi_l16_42_02_0a_dsc_vdo; do
  mkdir -p "$WO/etc/disp0/$panel"
  cp -a /vendor/etc/miLut*.txt "$WO/etc/disp0/$panel/" 2>/dev/null || true
  # CRITICAL: xaga names panel-specific LUTs miLut_{0,1,2,3,19}_{36,42}.txt,
  # while 13T libmi_dspp.so / libeyecare.so open unsuffixed miLut_%d.txt!
  # Missing miLut_0..3.txt causes C3D to load an all-zero LUT -> pure black screen with backlight!
  case "$panel" in
    *_36_*) sfx="36" ;;
    *_42_*) sfx="42" ;;
    *) sfx="36" ;;
  esac
  for idx in 0 1 2 3 19; do
    if [ -f "$WO/etc/disp0/$panel/miLut_${idx}_${sfx}.txt" ]; then
      cp -f "$WO/etc/disp0/$panel/miLut_${idx}_${sfx}.txt" "$WO/etc/disp0/$panel/miLut_${idx}.txt"
    fi
  done
  # Extend LUTs to 28 (0..27) + cct_pcc.txt:
  # Map 13T default Vivid slots (miLut_24/25, plus 21..23/26..27) to xaga's native LCD Vivid LUT (miLut_3_{36,42}.txt)
  # instead of 13T OLED m12a LUTs (which desaturate & green-tint xaga's LCD in default "Vivid" mode!)
  M12A_DIR="$WO/etc/disp0/dsi_m12a_36_02_0a_dsc_cmd"
  if [ -d "$M12A_DIR" ]; then
    [ -f "$M12A_DIR/cct_pcc.txt" ] && cp -f "$M12A_DIR/cct_pcc.txt" "$WO/etc/disp0/$panel/cct_pcc.txt"
    for idx in 21 22 23 24 25 26 27; do
      cp -f "$WO/etc/disp0/$panel/miLut_3.txt" "$WO/etc/disp0/$panel/miLut_${idx}.txt"
    done
    printf '28\n' > "$WO/etc/disp0/$panel/miLutInfo.txt"
  fi
  # Sanity verify all 28 miLut_0..27.txt exist, are non-empty, and use TAB delimiters (required by 13T libeyecare.so strtok("\t")!)
  for idx in 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27; do
    f="$WO/etc/disp0/$panel/miLut_${idx}.txt"
    [ -s "$f" ] || { echo "ERROR: missing $panel/miLut_${idx}.txt"; exit 1; }
    tr -s ' ' '\t' < "$f" > "${f}.tmp" && mv -f "${f}.tmp" "$f"
  done
  chown -R 0:0 "$WO/etc/disp0/$panel"
  chmod 0755 "$WO/etc/disp0/$panel"
  chmod 0644 "$WO/etc/disp0/$panel/"*.txt 2>/dev/null || true
done
# Provide xaga panel PQ XMLs from 13T m12a PQ XML for pq_aidl-service,
# cleaning 13T AMOLED tone/luma blowout in Mode 0 (boot default) and Mode 7/9 (sRGB/P3)
# by copying verbatim checksum-valid Feature blocks from Mode 10 (Vivid) and Mode 14 (Original).
if [ -f "$WO/etc/m12a_36_02_0a_dsc_cmd_pq.xml" ]; then
  PQ_CLEAN="$TMP/l16_pq_clean.xml"
  awk '
    FNR == NR {
      if ($0 ~ /<Mode ModeID="/) { match($0, /ModeID="[0-9]+"/); cur = substr($0, RSTART+8, RLENGTH-9) }
      if (cur == "10" && $0 ~ /Type="Normal"/ && $0 ~ /FeatureID="0x(0100|2500|2520|2800)"/) {
        match($0, /FeatureID="0x[0-9a-fA-F]+"/); fid = substr($0, RSTART+11, RLENGTH-12); m10[fid] = $0
      }
      if (cur == "14" && $0 ~ /Type="Normal"/ && $0 ~ /FeatureID="0x(2500|2520|2800)"/) {
        match($0, /FeatureID="0x[0-9a-fA-F]+"/); fid = substr($0, RSTART+11, RLENGTH-12); m14[fid] = $0
      }
      next
    }
    {
      if ($0 ~ /<Mode ModeID="/) { match($0, /ModeID="[0-9]+"/); cur = substr($0, RSTART+8, RLENGTH-9) }
      if (cur == "0" && $0 ~ /Type="Normal"/ && $0 ~ /FeatureID="0x(0100|2500|2520|2800)"/) {
        match($0, /FeatureID="0x[0-9a-fA-F]+"/); fid = substr($0, RSTART+11, RLENGTH-12)
        if (fid in m10) { print m10[fid]; next }
      }
      if ((cur == "7" || cur == "9") && $0 ~ /Type="Normal"/) {
        if ($0 ~ /FeatureID="0x0100"/ && ("0x0100" in m10)) { print m10["0x0100"]; next }
        if ($0 ~ /FeatureID="0x(2500|2520|2800)"/) {
          match($0, /FeatureID="0x[0-9a-fA-F]+"/); fid = substr($0, RSTART+11, RLENGTH-12)
          if (fid in m14) { print m14[fid]; next }
        }
      }
      print
    }
  ' "$WO/etc/m12a_36_02_0a_dsc_cmd_pq.xml" "$WO/etc/m12a_36_02_0a_dsc_cmd_pq.xml" > "$PQ_CLEAN"
  for pqxml in l16_36_02_0b_dsc_vdo_pq.xml l16_42_02_0a_dsc_vdo_pq.xml; do
    cp -f "$PQ_CLEAN" "$WO/etc/$pqxml"
    chown 0:0 "$WO/etc/$pqxml"
    chmod 0644 "$WO/etc/$pqxml"
  done
  rm -f "$PQ_CLEAN"
fi
# Persist 5G NR SA VoNR IMS registration
cat > "$WV/etc/init/init.xaga_vonr.rc" << 'EOVONR'
on boot
    setprop persist.vendor.mtk.vonr.enable 1

on property:persist.vendor.mtk.vonr.enable=0
    setprop persist.vendor.mtk.vonr.enable 1
EOVONR
chown 0:0 "$WV/etc/init/init.xaga_vonr.rc"
chmod 0644 "$WV/etc/init/init.xaga_vonr.rc"

# CRITICAL: Android 17 init requires explicit `user` on every service.
# Stock xaga vendor.xiaomi.hardware.mtdservice@1.3-iseeservice.rc omitted `user root` and trailing newline,
# preventing mtd_isee@1.3 from ever starting (hanging Mi Account / FindDevice in Setup Wizard)!
cat > "$WV/etc/init/vendor.xiaomi.hardware.mtdservice@1.3-iseeservice.rc" << 'EOMTD'
service vendor.isee.mtdservice-1-3 /vendor/bin/mtd_isee@1.3
    class hal
    user root
    group system keystore drmrpc
    disabled

on property:vendor.soter.teei.init=INIT_OK && property:ro.boot.tee_type=2
    start vendor.isee.mtdservice-1-3

on property:sys.boot_completed=1 && property:ro.boot.tee_type=2
    start vendor.isee.mtdservice-1-3
EOMTD
chown 0:0 "$WV/etc/init/vendor.xiaomi.hardware.mtdservice@1.3-iseeservice.rc"
chmod 0644 "$WV/etc/init/vendor.xiaomi.hardware.mtdservice@1.3-iseeservice.rc"
for f in /vendor/etc/thermal-l16u-*.conf /vendor/etc/thermal-map-l16u-cn.conf; do
  [ -e "$f" ] && cp -a "$f" "$WV/etc/"
done
for f in libnfc-nci.conf libnfc-nxp.conf libnfc-nxp_RF.conf libnfc-nxp-pnscr.conf sn100u_nfcon.pnscr; do
  [ -e "/vendor/etc/$f" ] && cp -a "/vendor/etc/$f" "$WV/etc/$f"
  [ -e "/vendor/etc/$f" ] && cp -a "/vendor/etc/$f" "$WO/etc/$f"
done

# Xaga stock 67W/120W private fast charge batterysecret & BT/Wi-Fi conninfra_loader
copy_v "bin/batterysecret"
copy_v "bin/conninfra_loader"

# Xaga NXP TFA9874 SmartPA Audio stack (replaces 13T Awinic AW882xx)
for f in \
  lib64/libnxpsmartpaparser.so \
  lib/libnxpsmartpaparser.so \
  lib64/libnxp_extamp_intf.so \
  lib/libnxp_extamp_intf.so \
  etc/smartpa_param/tfa98xx_device.bin \
  etc/smartpa_param/tfa98xx_ringtone.bin \
  etc/smartpa_param/tfa98xx_voice.bin \
  etc/audio_param/tfa98xx_music.bin \
  etc/audio_param/tfa98xx_ringtone.bin \
  etc/audio_param/tfa98xx_voice.bin \
  etc/audio_param/SmartPa_AudioParam.xml \
  etc/audio_param/SmartPa_ParamUnitDesc.xml \
  etc/audio_device.xml \
  etc/aurisys_config_hifi3.xml
do
  copy_v "$f"
done
sed -i 's/smartpa_awinic_aw882xx/smartpa_nxp_tfa9874/g' "$WV/etc/audio_param/AudioParamOptions_vext.xml"

# Xaga MT6895 ISP7 Camera stack (keep 13T libcameracustom.so, libcameracustom.camera.isp.so & 198-stage core SQLite DBs)
install_mt6895_camlib() {
  local arch="$1" name="$2"
  local src=""
  if [ -e "/vendor/$arch/mt6895/$name" ]; then
    src="/vendor/$arch/mt6895/$name"
  elif [ -e "/vendor/$arch/$name" ]; then
    src="/vendor/$arch/$name"
  else
    return 0
  fi
  mkdir -p "$WV/$arch/mt6895"
  rm -f "$WV/$arch/mt6895/$name"
  cp -L "$src" "$WV/$arch/mt6895/$name"
  chown 0:0 "$WV/$arch/mt6895/$name" && chmod 0644 "$WV/$arch/mt6895/$name"
  rm -f "$WV/$arch/$name"
  ln -s "mt6895/$name" "$WV/$arch/$name"
}
for lib in \
  libcameracustom.imgsensor.core.so \
  libcameracustom.camera.sensors.so \
  libcameracustom.camera_calibration.core.so \
  libcameracustom.cfg_setting.core.so \
  libcameracustom.camera.3a.so \
  libcameracustom.camera_exif.so \
  libcameracustom.eis.so \
  libcameracustom.flashlight.so \
  libcameracustom.lens.so \
  libcameracustom.plugin.so
do
  install_mt6895_camlib lib64 "$lib"
  install_mt6895_camlib lib "$lib"
done
# Remove 13T aristotle sensor tuning libs (keep aristotle*_IdxMgr.so needed by 13T libcameracustom.so DT_NEEDED), install all xaga/xagapro sensor libs & tuning DBs
for f in "$WV"/lib64/aristotle*_mipi_raw_*.so "$WV"/lib64/mt6895/aristotle*_mipi_raw_*.so \
         "$WV"/lib/aristotle*_mipi_raw_*.so "$WV"/lib/mt6895/aristotle*_mipi_raw_*.so; do
  case "$(basename "$f")" in
    *_IdxMgr.so) ;;
    *) rm -f "$f" ;;
  esac
done
for f in /vendor/lib64/mt6895/xaga*_mipi_raw_*.so /vendor/lib64/mt6895/mtk000_mipi_raw_*.so; do
  if [ -e "$f" ]; then install_mt6895_camlib lib64 "$(basename "$f")"; fi
done
for f in /vendor/lib/mt6895/xaga*_mipi_raw_*.so /vendor/lib/mt6895/mtk000_mipi_raw_*.so; do
  if [ -e "$f" ]; then install_mt6895_camlib lib "$(basename "$f")"; fi
done
DST_TDB="$WV/bin/crossbuild/DataSet/SQLiteModule/db/tuning_DB"
# Keep 13T aristotle* tuning_DB dirs alongside xaga* dirs (required by 13T TuningDataProvider Iso_Env init)
for d in /vendor/bin/crossbuild/DataSet/SQLiteModule/db/tuning_DB/xaga*; do
  if [ -d "$d" ]; then
    bn="$(basename "$d")"
    rm -rf "$DST_TDB/$bn"
    cp -a "$d" "$DST_TDB/$bn"
  fi
done
# Copy missing/cal camera files without clobbering 13T xiaomi/ JSONs
for f in /vendor/etc/camera/*; do
  [ -f "$f" ] || continue
  bn="$(basename "$f")"
  case "$bn" in
    cal_*) cp -a "$f" "$WV/etc/camera/$bn" ;;
    *) [ -e "$WV/etc/camera/$bn" ] || cp -a "$f" "$WV/etc/camera/$bn" ;;
  esac
done

# Binary patches (verified byte-exact against 13T OS3.0.302.0.WMFMIXM binaries)
echo "--- Applying verified binary patches (HWC, Camera ioctls, Vibrator /default, mfp-daemon) ---"
# 1) hwcomposer.mtk_common.so: enableHWVSync (0x17C9C0), kickIdle (0x17E130) -> mov w0,#0; ret
#    (DrmHrt::isEnabled @ 0x1691A0 is kept ENABLED because mediatek-drm.ko implements 384B/72B DRM_IOCTL_MTK_LAYERING_RULE_V2)
#    plus DrmDevice::getSupportedColorMode (0x17D0C4 / 1560772): ldr w0,[x0,#0x534] -> mov w0,#9 (ColorMode::DISPLAY_P3)
#    so SurfaceFlinger enables wideColorGamut=true (NATIVE/SRGB/DISPLAY_P3) and dispatches RenderIntent 0x100/0x101/0x102 to PQService.
HWC_SO="$WV/lib64/hw/hwcomposer.mtk_common.so"
for off in 1558976 1564976; do
  printf '\x00\x00\x80\x52\xc0\x03\x5f\xd6' | dd of="$HWC_SO" bs=1 seek="$off" conv=notrunc 2>/dev/null
done
printf '\x20\x01\x80\x52' | dd of="$HWC_SO" bs=1 seek=1560772 conv=notrunc 2>/dev/null
# Verify HWC patches
for off in 1558976 1564976; do
  got=$(od -An -tx1 -j "$off" -N 8 "$HWC_SO" | tr -d ' \n')
  [ "$got" = "00008052c0035fd6" ] || { echo "ERROR: HWC patch verify failed at $off (got $got)"; exit 1; }
done
[ "$(od -An -tx1 -j 1560772 -N 4 "$HWC_SO" | tr -d ' \n')" = "20018052" ] || { echo "ERROR: HWC WCG patch verify failed"; exit 1; }
echo "  HWC 2x8B + 1x4B WCG patches verified OK (DrmHrt::isEnabled kept enabled)"

# 2) libcam.halsensor.so: VIDIOC_MTK_G_SENSOR_INFO (92B->88B), G_PCLK_BY_SCENARIO (16B->8B), G_PCLK (8B->4B)
CAM_SO="$WV/lib64/mt6895/libcam.halsensor.so"
printf '\x01\x0b\xb0\x72' | dd of="$CAM_SO" bs=1 seek=262628 conv=notrunc 2>/dev/null
printf '\x01\x01\xb8\x72' | dd of="$CAM_SO" bs=1 seek=257668 conv=notrunc 2>/dev/null
printf '\x81\x00\xb0\x72' | dd of="$CAM_SO" bs=1 seek=255500 conv=notrunc 2>/dev/null
[ "$(od -An -tx4 -j 262628 -N 4 "$CAM_SO" | tr -d ' \n')" = "72b00b01" ] || { echo "ERROR: CAM patch 1 failed"; exit 1; }
[ "$(od -An -tx4 -j 257668 -N 4 "$CAM_SO" | tr -d ' \n')" = "72b80101" ] || { echo "ERROR: CAM patch 2 failed"; exit 1; }
[ "$(od -An -tx4 -j 255500 -N 4 "$CAM_SO" | tr -d ' \n')" = "72b00081" ] || { echo "ERROR: CAM patch 3 failed"; exit 1; }
echo "  libcam.halsensor.so 3x4B ioctl patches verified OK"

# 2b) libwa_sat.so @ 0x13e55e (1303902): "/system\0" -> "/vendor\0" (only 2 xrefs: DmaBufferAllocator & IonBufferAllocator)
# Android 17 vendor linker namespace blocks dlopen("/system/lib64/libdmabufheap.so"); use /vendor/lib64/libdmabufheap.so instead
WASAT_SO="$WV/lib64/libwa_sat.so"
if [ -f "$WASAT_SO" ]; then
  got_wasat=$(od -An -tx1 -j 1303902 -N 8 "$WASAT_SO" | tr -d ' \n')
  if [ "$got_wasat" = "2f73797374656d00" ] || [ "$got_wasat" = "2f76656e646f7200" ]; then
    printf '/vendor\x00' | dd of="$WASAT_SO" bs=1 seek=1303902 conv=notrunc 2>/dev/null
    [ "$(od -An -tx1 -j 1303902 -N 8 "$WASAT_SO" | tr -d ' \n')" = "2f76656e646f7200" ] || { echo "ERROR: libwa_sat.so patch verify failed"; exit 1; }
    echo "  libwa_sat.so 7B /system->/vendor patch verified OK"
  else
    echo "ERROR: unexpected bytes at libwa_sat.so:1303902 ($got_wasat)"
    exit 1
  fi
fi

# 2c) libcameracustom.so (64-bit & 32-bit): switch ARISTOTLE_BACK_WIDE multi-cam SAT/Bokeh recording from "Video" (mode 2, 1110 Mpix/s -> 1-RAW TG Overrun_Err)
# to xagas5kgw1 native 16:9 single-RAW mode "custom5" (mode 9, 4640x2612@30fps, linelength=10080 -> 663 Mpix/s < 680 MHz) via exact same-length JSON in-place replacement
patch_camcust_json() {
  local so="$1" off1="$2" off2="$3"
  [ -f "$so" ] || return 0
  local new1='"SensorScenarioRecording":{"Zoom":"custom5","VSDoF":"custom5","3rdParty":"custom1","MtkDepthmap": "custom1"}'
  local new2='"SensorScenarioRecording":["custom5","custom2"]'
  printf '%s' "$new1" | dd of="$so" bs=1 seek="$off1" conv=notrunc 2>/dev/null
  printf '%s' "$new2" | dd of="$so" bs=1 seek="$off2" conv=notrunc 2>/dev/null
  local chk1 chk2
  chk1=$(dd if="$so" bs=1 skip="$off1" count=108 2>/dev/null)
  chk2=$(dd if="$so" bs=1 skip="$off2" count=47 2>/dev/null)
  [ "$chk1" = "$new1" ] || { echo "ERROR: libcameracustom.so patch1 failed on $so"; exit 1; }
  [ "$chk2" = "$new2" ] || { echo "ERROR: libcameracustom.so patch2 failed on $so"; exit 1; }
}
patch_camcust_json "$WV/lib64/mt6895/libcameracustom.so" 44791 47322
patch_camcust_json "$WV/lib/mt6895/libcameracustom.so"   44982 47513
echo "  libcameracustom.so (64/32-bit) ARISTOTLE_BACK_WIDE recording->custom5 JSON patches verified OK"

# 2d) libmtkcam_thirdparty.customer.so @ 0x14bcfc (1359100): SatSensorControl::init
# Cap mCameraNum to 2 (Ultra 0.6x + Wide 1x..20x), excluding xaga's 2MP fixed-focus Macro (cam2/xagagc02m1) from SAT
# Fixes BOTH 2x color tint / no-AF AND 1080p30 4fps SyncHelper stall when cam2 is woken
SAT_SO="$WV/lib64/mt6895/libmtkcam_thirdparty.customer.so"
if [ -f "$SAT_SO" ]; then
  got_sat=$(od -An -tx1 -j 1359100 -N 4 "$SAT_SO" | tr -d ' \n')
  if [ "$got_sat" = "08fd42d3" ] || [ "$got_sat" = "48008052" ]; then
    printf '\x48\x00\x80\x52' | dd of="$SAT_SO" bs=1 seek=1359100 conv=notrunc 2>/dev/null
    [ "$(od -An -tx1 -j 1359100 -N 4 "$SAT_SO" | tr -d ' \n')" = "48008052" ] || { echo "ERROR: libmtkcam_thirdparty.customer.so patch verify failed"; exit 1; }
    echo "  libmtkcam_thirdparty.customer.so SatSensorControl mCameraNum=2 patch verified OK"
  else
    echo "ERROR: unexpected bytes at libmtkcam_thirdparty.customer.so:1359100 ($got_sat)"
    exit 1
  fi
fi

# 2d2) libmtkcam_hal_core_featurepolicy.so @ 0x8476c (542572): evaluateP1DMASetting_Streaming
# NOP `b.ne 0x84788` (e1000054 -> 1f2003d5) so ONLY master sensor (sensorId[0], cam7 Wide in SAT) sets global mcnrConfig;
# prevents xaga's 2MP Macro (cam2, 1600x1200, dsNum=2) from overwriting 4K video dsNum=4 -> P2GMgr::checkIO SIGABRT (dsRatio 2 != P1F0/F1 ratio 4)!
FP_SO="$WV/lib64/mt6895/libmtkcam_hal_core_featurepolicy.so"
if [ -f "$FP_SO" ]; then
  got_fp=$(od -An -tx1 -j 542572 -N 4 "$FP_SO" | tr -d ' \n')
  if [ "$got_fp" = "e1000054" ] || [ "$got_fp" = "1f2003d5" ]; then
    printf '\x1f\x20\x03\xd5' | dd of="$FP_SO" bs=1 seek=542572 conv=notrunc 2>/dev/null
    [ "$(od -An -tx1 -j 542572 -N 4 "$FP_SO" | tr -d ' \n')" = "1f2003d5" ] || { echo "ERROR: libmtkcam_hal_core_featurepolicy.so patch verify failed"; exit 1; }
    echo "  libmtkcam_hal_core_featurepolicy.so master-only global mcnrConfig patch verified OK"
  else
    echo "ERROR: unexpected bytes at libmtkcam_hal_core_featurepolicy.so:542572 ($got_fp)"
    exit 1
  fi
fi

# 2e) Prevent C2MtkVdec (/dev/video* scanner) from opening legacy camera dpe-vid V4L2 node (/dev/video78, missing v4l2_fh -> Linux 7.3 WARN_ON -> 18s ttyS0 hard lockup on every video thumbnail!)
# On xaga 7.3 kernel, modules.load registers: video0/1=jpgenc, video2=16000000.vdec, video3=17020000.venc, video4..76=imgsys_fw, video77=aie, video78=dvp(dpe-vid), video79+=camisp.
# Grant media:system 0660 ONLY to /dev/video0..3 (jpgenc + vdec + venc), keep /dev/video4+ camera:camera 0660, and drop camera group from media.c2 HAL!
UEV_RC="$WV/etc/ueventd.rc"
if [ -f "$UEV_RC" ]; then
  awk '
    /^\/dev\/video[0-3][[:space:]]/ { next }
    /^\/dev\/video\*[[:space:]]/ {
      print "/dev/video0      0660 media system"
      print "/dev/video1      0660 media system"
      print "/dev/video2      0660 media system"
      print "/dev/video3      0660 media system"
      print "/dev/video*      0660 camera camera"
      next
    }
    { print $0 }
  ' "$UEV_RC" > "${UEV_RC}.tmp" && mv -f "${UEV_RC}.tmp" "$UEV_RC"
  chown 0:0 "$UEV_RC" && chmod 0644 "$UEV_RC"
  grep -qE '^/dev/video3[[:space:]]+0660 media system$' "$UEV_RC" || { echo "ERROR: ueventd.rc /dev/video0..3 patch failed"; exit 1; }
  grep -qE '^/dev/video\*[[:space:]]+0660 camera camera$' "$UEV_RC" || { echo "ERROR: ueventd.rc /dev/video* patch failed"; exit 1; }
  echo "  ueventd.rc /dev/video0..3 -> media:system, /dev/video* -> camera:camera OK"
fi
INIT_MT6895="$WV/etc/init/hw/init.mt6895.rc"
if [ -f "$INIT_MT6895" ]; then
  if ! grep -q 'chown media system /dev/video2' "$INIT_MT6895"; then
    sed -i '/chown media system \/dev\/video1/a\    chmod 0660 /dev/video2\n    chown media system /dev/video2\n    chmod 0660 /dev/video3\n    chown media system /dev/video3' "$INIT_MT6895"
  fi
  grep -q 'chown media system /dev/video3' "$INIT_MT6895" || { echo "ERROR: init.mt6895.rc /dev/video2..3 patch failed"; exit 1; }
  echo "  init.mt6895.rc /dev/video2..3 -> media:system OK"
fi
C2_RC="$WV/etc/init/android.hardware.media.c2-mediatek-64b.rc"
if [ -f "$C2_RC" ]; then
  sed -i 's/group camera /group /' "$C2_RC"
  grep -q 'group camera ' "$C2_RC" && { echo "ERROR: media.c2 rc group patch failed"; exit 1; }
  echo "  android.hardware.media.c2-mediatek-64b.rc removed camera group OK"
fi

# 3) vendor.xiaomi.hardware.vibratorfeature.service: "/vibratorfeature\0" -> "/default\0..." (offset 21337) + VINTF XML
VIB_BIN="$WV/bin/hw/vendor.xiaomi.hardware.vibratorfeature.service"
printf '/default\x00\x00\x00\x00\x00\x00\x00\x00\x00' | dd of="$VIB_BIN" bs=1 seek=21337 conv=notrunc 2>/dev/null
sed -i 's|<fqname>IVibrator/vibratorfeature</fqname>|<fqname>IVibrator/default</fqname>|g' \
  "$WV/etc/vintf/manifest/vendor.xiaomi.hardware.vibratorfeature.service.xml"
echo "  vibrator HAL + VINTF patched -> IVibrator/default OK"

# 4) Replace 13T AIDL /odm/bin/hw/mfp-daemon (ABI-incompatible with xaga's HIDL 2.1 fingerprint.fpc_isee.so/goodix.so:
#    shifted fingerprint_device_t offsets & async msg->type 6/7/8/9 deadlock BiometricScheduler on enumerateEnrollments!)
#    with xaga's native HIDL 2.1 /vendor/bin/hw/mfp-daemon + libs + init.mfp-daemon.rc + VINTF manifests (works natively on Android 17 via HidlToAidlSensorAdapter!)
rm -f \
  "$WO/bin/hw/mfp-daemon" \
  "$WO/etc/init/init.mfp-daemon.aidl.rc" \
  "$WO/etc/vintf/manifest/AHBF-V4-service.xml" \
  "$WO/etc/vintf/manifest/fod-aidl.xml"
copy_v "bin/hw/mfp-daemon"
copy_v "etc/init/init.mfp-daemon.rc"
copy_v "etc/vintf/manifest/AHBF@2.1-service.xml"
copy_v "etc/vintf/manifest/fod.xml"
for fplib in \
  lib64/android.hardware.biometrics.fingerprint@2.1.so \
  lib64/android.frameworks.sensorservice@1.0.so \
  lib64/com.fingerprints.extension@3.0.so \
  lib64/vendor.xiaomi.hardware.fingerprintextension@1.0.so \
  lib64/vendor.xiaomi.hardware.fx.tunnel@1.0.so \
  lib64/vendor.xiaomi.hw.touchfeature@1.0.so
do
  copy_v "$fplib"
done
# Isolate VNDK 31 libstagefright_foundation.so as libstagefright_foundati31.so for xaga mfp-daemon:
# Android 16 (VNDK 202504) libstagefright_foundation.so grew android::AHandler from 0x60 to 0x98 (adding mLock at +0x60),
# colliding with FingerprintEngine::mLooper at +0x60 -> FingerprintEngi 96% CPU futex spin & AUTH/CACN messages never delivered!
SF31="$WV/lib64/libstagefright_foundati31.so"
cp -a /apex/com.android.vndk.v31/lib64/libstagefright_foundation.so "$SF31"
chown 0:0 "$SF31" && chmod 0644 "$SF31"
printf 'libstagefright_foundati31.so' | dd of="$SF31" bs=1 seek=43019 conv=notrunc 2>/dev/null
printf 'libstagefright_foundati31.so' | dd of="$WV/bin/hw/mfp-daemon" bs=1 seek=18490 conv=notrunc 2>/dev/null
readelf -d "$SF31" | grep -q '\[libstagefright_foundati31\.so\]' || { echo "ERROR: libstagefright_foundati31.so SONAME patch failed"; exit 1; }
readelf -d "$WV/bin/hw/mfp-daemon" | grep -q '\[libstagefright_foundati31\.so\]' || { echo "ERROR: mfp-daemon DT_NEEDED patch failed"; exit 1; }
echo "  transplanted xaga native HIDL 2.1 /vendor/bin/hw/mfp-daemon + 6 HIDL libs + isolated libstagefright_foundati31.so OK"

# 5) sound_trigger.primary.default.so: skip the 2 aristotle /dev/vow ioctls (0x40045612 / 0x40045613)
#    in stdev_get_properties() whose struct size mismatches xaga mtk_vow.ko and smashes the stack canary,
#    preventing android.hardware.audio.service-aidl.mediatek SIGABRT every 5s & SystemUI/Watchdog soft-reboot!
ST_SO="$WV/lib64/hw/sound_trigger.primary.default.so"
[ "$(od -An -tx1 -j 69180 -N 4 "$ST_SO" | tr -d ' \n')" = "0d1a0094" ] || { echo "ERROR: sound_trigger vow1 signature mismatch"; exit 1; }
[ "$(od -An -tx1 -j 69380 -N 4 "$ST_SO" | tr -d ' \n')" = "db190094" ] || { echo "ERROR: sound_trigger vow2 signature mismatch"; exit 1; }
printf '\x00\x00\x80\x52' | dd of="$ST_SO" bs=1 seek=69180 conv=notrunc 2>/dev/null
printf '\x00\x00\x80\x52' | dd of="$ST_SO" bs=1 seek=69380 conv=notrunc 2>/dev/null
[ "$(od -An -tx1 -j 69180 -N 4 "$ST_SO" | tr -d ' \n')" = "00008052" ] || { echo "ERROR: sound_trigger vow1 patch verify failed"; exit 1; }
[ "$(od -An -tx1 -j 69380 -N 4 "$ST_SO" | tr -d ' \n')" = "00008052" ] || { echo "ERROR: sound_trigger vow2 patch verify failed"; exit 1; }
echo "  sound_trigger.primary.default.so 2x4B /dev/vow ioctl patches verified OK"

# 6) vendor.mediatek.hardware.pq_aidl-impl.so @ 0x808f8 (526584): replace zero-sleep PQ_VIRTUAL_GET_IRQ
#    (0x000aed1d) busy-wait call in PQService::threadLoop() with usleep(10000) (10ms / 100Hz):
#    prevents 100% CPU busy-spin while keeping 15-step C3D LUT (~0.15s) & 60-step EyeCare/CCORR (~0.6s) fast & smooth!
PQ_SO="$WV/lib64/hw/mt6895/vendor.mediatek.hardware.pq_aidl-impl.so"
got_pq=$(od -An -tx1 -j 526584 -N 12 "$PQ_SO" | tr -d ' \n')
if [ "$got_pq" = "e5031faae6031f2ac8ea0194" ] || [ "$got_pq" = "00249452e000a072e8eb0194" ] || [ "$got_pq" = "00e284521f2003d5e8eb0194" ]; then
  printf '\x00\xe2\x84\x52\x1f\x20\x03\xd5\xe8\xeb\x01\x94' | dd of="$PQ_SO" bs=1 seek=526584 conv=notrunc 2>/dev/null
  [ "$(od -An -tx1 -j 526584 -N 12 "$PQ_SO" | tr -d ' \n')" = "00e284521f2003d5e8eb0194" ] || { echo "ERROR: pq_aidl-impl patch verify failed"; exit 1; }
  echo "  vendor.mediatek.hardware.pq_aidl-impl.so PQ_73 usleep(10ms) patch verified OK"
else
  echo "ERROR: pq_aidl-impl signature mismatch ($got_pq)"
  exit 1
fi

# Remove 13T Goodix AMOLED touch firmware from odm/firmware
rm -rf "$WO/firmware/goodix_cfg_group_aristotle.bin" "$WO/firmware/goodix_firmware_aristotle.bin" "$WO/firmware/goodix_test_limits_255.csv"

# Merge warhol mi_ext/vendor/etc/cust_features/device_features.xml into vendor
if [ -d "$MNT_MIEXT/vendor" ]; then
  cp -a "$MNT_MIEXT/vendor/." "$WV/"
fi

# Fstab: based on xaga's exact fstab.mt6895 & fstab.emmc, removing ALL mi_ext mounts/overlays
# while preserving /product/pangu/system/* overlays cleanly!
patch_fstab() {
  local src="$1"
  local dst="$2"
  awk '
    /^mi_ext[[:space:]]/ { next }
    /^\/mnt\/vendor\/mi_ext[[:space:]]/ { next }
    /^overlay[[:space:]].*\/mnt\/vendor\/mi_ext\// {
      if ($0 ~ /\/product\/pangu\//) {
        gsub(/lowerdir=\/mnt\/vendor\/mi_ext\/[^:]+:/, "lowerdir=")
        print $0
      }
      next
    }
    { print $0 }
  ' "$src" > "$dst"
  chown 0:0 "$dst" && chmod 0644 "$dst"
}
patch_fstab /vendor/etc/fstab.mt6895 "$WV/etc/fstab.mt6895"
patch_fstab /vendor/etc/fstab.emmc "$WV/etc/fstab.emmc"

echo "=== [5/7] Multi-SKU (xaga/xagapro/xagain/xagaproin) & hardware build.prop updates ==="
# Vendor build.prop edits
VPROP="$WV/build.prop"
VPROP_TMP="$WORK/tmp/vendor_build.prop.new"
awk '
  /^ro\.product\.vendor\.brand=Xiaomi$/ { print "ro.product.vendor.brand=Redmi"; next }
  /^ro\.product\.vendor\.device=aristotle$/ { print "ro.product.vendor.device=xaga"; next }
  /^ro\.product\.vendor\.model=2306EPN60G$/ { print "ro.product.vendor.model=xaga"; next }
  /^ro\.product\.vendor\.name=miodm_aristotle$/ { print "ro.product.vendor.name=xaga"; next }
  /^ro\.vendor\.build\.fingerprint=Xiaomi\/aristotle\/aristotle:/ {
    sub(/Xiaomi\/aristotle\/aristotle:/, "Redmi/xaga/xaga:")
    print $0; next
  }
  /^ro\.product\.board=aristotle$/ { print "ro.product.board=xaga"; next }
  /^ro\.product\.first_api_level=(33|34)$/ { print "ro.product.first_api_level=36"; next }
  /^ro\.board\.api_level=31$/ { print "ro.board.api_level=202504"; next }
  /^ro\.vendor\.mtk_mitee_support=/ { print "ro.vendor.mtk_mitee_support=0"; next }
  /^ro\.vendor\.mtk_aod_support=/ { print "ro.vendor.mtk_aod_support=0"; next }
  /^ro\.vendor\.mtk_vgo_support=/ { print "ro.vendor.mtk_vgo_support=0"; next }
  /^ro\.vendor\.arm\.gralloc\.no_afbc_usage_flags=/ { next }
  /^ro\.vendor\.arm\.gralloc\.no_afbc_usage_mask=/ { next }
  /^ro\.vendor\.afbc\.enable=/ { next }
  /^debug\.hwui\.initialize_gl_always=/ { next }
  /^debug\.sf\.disable_backpressure=/ { next }
  /^ro\.hardware\.fp\.fod/ { next }
  /^persist\.vendor\.sys\.fp\.fod\./ { next }
  { print $0 }
' "$VPROP" > "$VPROP_TMP"

cat >> "$VPROP_TMP" << 'EOF'

# === xaga overrides ===
ro.hardware.gatekeeper=beanpod
ro.hardware.kmsetkey=beanpod
ro.hardware.wechat=beanpod
ro.vendor.mtk_microtrust_tee_support=1
ro.vendor.mtk_widevine_drm_l1_support=1
ro.hardware.fp.sideCap=true
ro.vendor.display.type=lcd
ro.vendor.cabc.enable=true
ro.vendor.display.default_fps=144
ro.vendor.idle_fps=50
ro.vendor.display.fod_monitor_default_fps=144
ro.vendor.nfc.wallet_fusion=1
ro.vendor.nfc.mibeam=1
# Disable display AFBC & OVL/MDP FBDC decompression for VDO-mode LCD (keeps Mali Vulkan + offscreen AFBC)
ro.vendor.arm.gralloc.no_afbc_usage_flags=0x800
ro.vendor.arm.gralloc.no_afbc_usage_mask=0x800
ro.vendor.afbc.enable=0
debug.mediatek.disp_decompress=0
debug.mediatek.appgamepq_compress=0
vendor.debug.hwc.disp_support_decompress=0
vendor.debug.hwc.mdp_support_compress=0
vendor.debug.hwc.mdp_support_decompress=0
# IMS/VoNR (keep xaga stock Haptic 1.0 default — do NOT set sys.haptic.version=2.0 without 201..217 waveforms)
persist.vendor.mtk.vonr.enable=1
persist.vendor.vonr_setting_support=1
ro.vendor.radio.5g=3
ro.telephony.default_network=33,33,33,33
telephony.lteOnCdmaDevice=1
# Disable 13T HybridIS_V5 TPI (hardcoded M12A lens table crashes on xaga video exit/lens switch)
vendor.debug.tpi.s.eis.onoff=0
vendor.debug.tpi.s.his.onoff=0
# Match 13T MI_STREAMING_SAT_Plugin 22x11 warp grid (default falls back to 200x150 when device != aristotle/XIG04 -> OOB SIGSEGV in handleAlgoOutput)
vendor.debug.sat.warp.width=22
vendor.debug.sat.warp.height=11
EOF
cp "$VPROP_TMP" "$VPROP"
chown 0:0 "$VPROP" && chmod 0644 "$VPROP"

# Remove aristotle SKU prop and create 4 xaga SKU props in /vendor
rm -f "$WV/aristotle_build.prop"
write_vsku() {
  local sku="$1" model="$2" mname="$3"
  cat > "$WV/${sku}_build.prop" << EOF

# begin sku build properties
# autogenerated for xaga multi-SKU (13T Android 16 vendor base)
ro.vendor.build.fingerprint=Redmi/${sku}/${sku}:16/BP2A.250605.031.A3/OS3.0.302.0.WMFMIXM:user/release-keys
ro.product.vendor.brand=Redmi
ro.product.vendor.device=${sku}
ro.product.vendor.manufacturer=Xiaomi
ro.product.vendor.model=${model}
ro.product.vendor.name=${sku}
ro.product.vendor.marketname=${mname}
ro.product.vendor.cert=${model}
# end sku build properties
ro.product.board=${sku}
EOF
  chown 0:0 "$WV/${sku}_build.prop" && chmod 0644 "$WV/${sku}_build.prop"
}
write_vsku "xaga"      "22041216C"  "REDMI Note 11T Pro"
write_vsku "xagapro"   "22041216UC" "REDMI Note 11T Pro+"
write_vsku "xagain"    "22041216I"  "REDMI K50i"
write_vsku "xagaproin" "22041216UI" "REDMI K50i Pro"

# ODM build.prop edits (LCD 1080x2460 + xaga identity + Beanpod/xaga params)
OPROP="$WO/etc/build.prop"
OPROP_TMP="$WORK/tmp/odm_build.prop.new"
awk '
  /^ro\.product\.odm\.brand=Xiaomi$/ { print "ro.product.odm.brand=Redmi"; next }
  /^ro\.product\.odm\.device=aristotle$/ { print "ro.product.odm.device=xaga"; next }
  /^ro\.product\.odm\.model=2306EPN60G$/ { print "ro.product.odm.model=22041216C"; next }
  /^ro\.product\.odm\.name=miodm_aristotle$/ { print "ro.product.odm.name=xaga"; next }
  /^ro\.product\.model_for_attestation=2306EPN60G$/ { print "ro.product.model_for_attestation=22041216C"; next }
  /^ro\.product\.brand_for_attestation=Xiaomi$/ { print "ro.product.brand_for_attestation=Redmi"; next }
  /^ro\.product\.name_for_attestation=aristotle_global$/ { print "ro.product.name_for_attestation=xaga"; next }
  /^ro\.product\.device_for_attestation=aristotle$/ { print "ro.product.device_for_attestation=xaga"; next }
  /^ro\.odm\.build\.fingerprint=Xiaomi\/aristotle\/aristotle:/ {
    sub(/Xiaomi\/aristotle\/aristotle:/, "Redmi/xaga/xaga:")
    print $0; next
  }
  /^ro\.vendor\.display\.type=oled$/ { print "ro.vendor.display.type=lcd"; next }
  /^ro\.vendor\.cabc\.enable=false$/ { print "ro.vendor.cabc.enable=true"; next }
  /^ro\.vendor\.bcbc\.enable=true$/ { print "ro.vendor.bcbc.enable=false"; next }
  /^ro\.vendor\.localhbm\.enable=/ { next }
  /^ro\.vendor\.histogram\.enable=1$/ { print "ro.vendor.histogram.enable=0"; next }
  /^ro\.vendor\.disable_idle_fps\.threshold=837$/ { print "ro.vendor.disable_idle_fps.threshold=400"; next }
  /^ro\.vendor\.idle_fps=60$/ { print "ro.vendor.idle_fps=50"; next }
  /^ro\.vendor\.display\.default_fps=60$/ { print "ro.vendor.display.default_fps=144"; next }
  /^ro\.vendor\.display\.fod_monitor_default_fps=/ { next }
  /^ro\.vendor\.display\.heartrate_lockfps_support=/ { next }
  /^vendor\.display\.default_resolution=1220,2712$/ { print "vendor.display.default_resolution=1080,2460"; next }
  /^ro\.vendor\.display\.enable_unlock_insert_black_frame=/ { next }
  /^ro\.vendor\.mtk\.pq\.silky\.brightness\.enable=/ { next }
  /^ro\.vendor\.display\.dynamic_pu\.enable=/ { next }
  /^ro\.vendor\.display\.update_gray_by_temperature=/ { next }
  /^persist\.vendor\.dc_backlight\.enable=/ { next }
  /^ro\.vendor\.display\.max_hdr_luminance=/ { print "ro.vendor.display.max_hdr_luminance=500"; next }
  /^sys\.haptic\.hold=4,2$/ { print "sys.haptic.hold=4,0"; next }
  # Scroll-edge bounce: xaga RAM wave 8 (effect 7, 7ms) is imperceptible -> use wave 2 (effect 1, 18.5ms) at full strength
  /^sys\.haptic\.scroll\.edge=/ { print "sys.haptic.scroll.edge=1,2"; next }
  /^ro\.odm\.mm\.vibrator\.si_sys_path=/ { next }
  /^ro\.odm\.mm\.vibrator\.aac_sys_path=/ { next }
  /^ro\.odm\.mm\.vibrator\.device_type=ff$/ { if (seen_vib_devtype++) next }
  { print $0 }
' "$OPROP" > "$OPROP_TMP"
grep -q '^ro\.vendor\.display\.max_hdr_luminance=' "$OPROP_TMP" || echo "ro.vendor.display.max_hdr_luminance=500" >> "$OPROP_TMP"
cp "$OPROP_TMP" "$OPROP"
chown 0:0 "$OPROP" && chmod 0644 "$OPROP"

# Remove unused 13T aristotle OLED files & leftover silky-brightness/FOD vendor props
rm -rf \
  "$WO/etc/disp0/dsi_m12a_36_02_0a_dsc_cmd" \
  "$WO/etc/dsi_m12a_36_02_0a_dsc_cmd_mi.xml" \
  "$WO/etc/m12a_36_02_0a_dsc_cmd_cust_silky_brightness.xml" \
  "$WO/etc/m12a_36_02_0a_dsc_cmd_pq.xml" \
  "$WV/overlay/FrameworkResOverlay_aristotle.apk"

# Replace 13T FrameworkResOverlay with xaga stock overlay (defines config_biometric_sensors=["0:2:15"]
# required by Android 17 AuthService to instantiate HIDL 2.1 FingerprintProvider/defaultHIDL, plus xaga LCD/battery power_profile)
for ov in \
  overlay/FrameworkResOverlay/FrameworkResOverlay.apk \
  overlay/XagaProFrameworkResOverlay.apk \
  overlay/XagaProInFrameworkResOverlay.apk
do
  copy_v "$ov"
  [ -f "$WV/$ov" ] && chown 0:0 "$WV/$ov" && chmod 0644 "$WV/$ov"
done
awk '
  /^persist\.vendor\.sys\.pq\.disp\.ccorr\.silky\.brightness=/ { next }
  /^ro\.vendor\.pq\.mtk_silky_brigtness_support=/ { next }
  /^ro\.vendor\.display\.fod_monitor_default_fps=/ { next }
  /^ro\.vendor\.mtk_aod_support=/ { if (seen_aod++) next }
  /^ro\.lmk\.kill_heaviest_task=/ { if (seen_lmk++) next }
  { print $0 }
' "$WV/build.prop" > "$WORK/tmp/vendor_build.prop.clean"
cp "$WORK/tmp/vendor_build.prop.clean" "$WV/build.prop"
chown 0:0 "$WV/build.prop" && chmod 0644 "$WV/build.prop"

# Enable all MTK Codec2 hardware encoders/decoders (c2.mtk.avc/hevc/vp9/av1) + Dolby audio in media_codecs.xml
# (default 13T media_codecs.xml was a legacy OMX stub missing media_codecs_c2.xml, causing 4K recording to fail on SW c2.android.avc.encoder)
if [ -s "$WV/etc/media_codecs_c2.xml" ]; then
  awk '
    /<Settings>/ {
      print $0
      print "        <Setting name=\"max-video-encoder-input-buffers\" value=\"10\" />"
      next
    }
    /<\/MediaCodecs>/ {
      print "    <Include href=\"media_codecs_dolby_audio.xml\" />"
      print $0
      next
    }
    { print $0 }
  ' "$WV/etc/media_codecs_c2.xml" > "$WORK/tmp/media_codecs_merged.xml"
  cp "$WORK/tmp/media_codecs_merged.xml" "$WV/etc/media_codecs.xml"
  cp "$WORK/tmp/media_codecs_merged.xml" "$WV/etc/media_codecs_system_default.xml"
  chown 0:0 "$WV/etc/media_codecs.xml" "$WV/etc/media_codecs_system_default.xml"
  chmod 0644 "$WV/etc/media_codecs.xml" "$WV/etc/media_codecs_system_default.xml"
  echo "  merged media_codecs_c2.xml + dolby into media_codecs.xml OK"
fi

rm -f "$WO/etc/aristotle_build.prop"
write_osku() {
  local sku="$1" model="$2" mname="$3"
  cat > "$WO/etc/${sku}_build.prop" << EOF

# begin sku build properties
# autogenerated for xaga multi-SKU (13T Android 16 odm base)
ro.odm.build.fingerprint=Redmi/${sku}/${sku}:16/BP2A.250605.031.A3/OS3.0.302.0.WMFMIXM:user/release-keys
ro.product.odm.brand=Redmi
ro.product.odm.device=${sku}
ro.product.odm.manufacturer=Xiaomi
ro.product.odm.model=${model}
ro.product.odm.name=${sku}
ro.product.odm.marketname=${mname}
ro.product.odm.cert=${model}
ro.product.model_for_attestation=${model}
ro.product.brand_for_attestation=Redmi
ro.product.name_for_attestation=${sku}
ro.product.device_for_attestation=${sku}
ro.product.manufacturer_for_attestation=Xiaomi
# end sku build properties
EOF
  chown 0:0 "$WO/etc/${sku}_build.prop" && chmod 0644 "$WO/etc/${sku}_build.prop"
}
write_osku "xaga"      "22041216C"  "REDMI Note 11T Pro"
write_osku "xagapro"   "22041216UC" "REDMI Note 11T Pro+"
write_osku "xagain"    "22041216I"  "REDMI K50i"
write_osku "xagaproin" "22041216UI" "REDMI K50i Pro"

# USB Gadget AIDL HAL: run as root (matching stock xaga vendor.usb-hal-1-2) and grant os_desc access
# so MTP FunctionFS (/dev/usb-ffs/mtp/ep1..3) & configfs os_desc/b.1 work cleanly without hanging
USB_G_RC="$WV/etc/init/android.hardware.usb.gadget-aidl-service.mediatek.rc"
if [ -f "$USB_G_RC" ]; then
  sed -i 's/^[[:space:]]*user system$/    user root/' "$USB_G_RC"
  sed -i 's/^[[:space:]]*group system mtp shell$/    group root system mtp shell/' "$USB_G_RC"
  grep -q 'os_desc' "$USB_G_RC" || sed -i '/^on boot/a\    chown root system /config/usb_gadget/g1/os_desc\n    chmod 0775 /config/usb_gadget/g1/os_desc' "$USB_G_RC"
  echo "  patched android.hardware.usb.gadget-aidl-service.mediatek.rc (user root + os_desc) OK"
fi

# Wi-Fi P2P (Mi Share): match stock xaga p2p_no_group_iface=1 so wpa_supplicant reuses p2p0 directly
# (avoids gen4m virtual p2p-p2p0-* wdev->registered skip on Linux 7.3 cfg80211 -> SCAN-FAILED ret=-19)
P2P_CONF="$WV/etc/wifi/p2p_supplicant_overlay.conf"
if [ -f "$P2P_CONF" ]; then
  sed -i 's/^p2p_no_group_iface=0$/p2p_no_group_iface=1/' "$P2P_CONF"
  grep -q '^p2p_add_cli_chan=' "$P2P_CONF" || echo "p2p_add_cli_chan=1" >> "$P2P_CONF"
  echo "  patched p2p_supplicant_overlay.conf (p2p_no_group_iface=1) OK"
fi

echo "=== [6/7] Merge missing SELinux contexts & run secilc + recursive ELF audit ==="
# Append missing file_contexts entries (all target types verified present in 13T vendor_sepolicy.cil)
cat >> "$WV/etc/selinux/vendor_file_contexts" << 'EOF'

# === xaga Beanpod / iSEE additions ===
/(vendor|system/vendor)/bin/bp_kmsetkey_ca u:object_r:bp_kmsetkey_ca_exec:s0
/(vendor|system/vendor)/bin/hw/vendor\.microtrust\.hardware\.se@1\.0-service u:object_r:hal_secure_element_default_exec:s0
/(vendor|system/vendor)/bin/hw/vendor\.mediatek\.hardware\.keymaster_attestation@1\.1-service u:object_r:hal_keymaster_attestation_exec:s0
/(vendor|system/vendor)/bin/fidoca_isee u:object_r:hal_mfidoca_default_exec:s0
/(vendor|system/vendor)/bin/mlipayd_isee@1\.1 u:object_r:hal_mlipay_default_exec:s0
/(vendor|system/vendor)/bin/mtd_isee@1\.3 u:object_r:hal_mtdservice_default_exec:s0
/(vendor|system/vendor)/bin/kmsetkey_isee u:object_r:hal_mtdservice_default_exec:s0
/(odm|vendor/odm|system/vendor)/bin/mrmd_isee u:object_r:hal_mrm_default_exec:s0
/dev/0:0:0:49476 u:object_r:teei_rpmb_device:s0

# === Xiaomi Camera MiAlgoEngine + plugins same_process_hal_file (prevents com.android.camera dlopen AVC crash loop) ===
/(vendor|system/vendor)/lib(64)?/camera(/.*)? u:object_r:same_process_hal_file:s0
EOF

# Recursively label libmialgoengine.so + all Xiaomi/ArcSoft/Neuron camera algo libs and their full vendor DT_NEEDED closure as same_process_hal_file
SPHAL_LIST="$WORK/tmp/sphal_closure.txt"
SPHAL_QUEUE="$WORK/tmp/sphal_queue.txt"
: > "$SPHAL_LIST"
: > "$SPHAL_QUEUE"
for f in \
  "$WV"/lib64/libmialgoengine*.so \
  "$WV"/lib64/libmialgo_*.so \
  "$WV"/lib64/librelight_only.so \
  "$WV"/lib64/libcom.xiaomi.*.so \
  "$WV"/lib64/libcamlog.so \
  "$WV"/lib64/libarcsoft_*.so \
  "$WV"/lib64/libneuron_*.so \
  "$WV"/lib64/libanc_*.so \
  "$WV"/lib64/libalhLDC.so \
  "$WV"/lib64/libmibokeh_*.so \
  "$WV"/lib64/libmiphone_*.so \
  "$WV"/lib64/libmiai_*.so \
  "$WV"/lib64/libbeauty_face_interface.so \
  "$WV"/lib64/libvideoBokeh.so \
  "$WV"/lib64/libalgobaseutils.so \
  "$WV"/lib64/camera/plugins/*.so
do
  [ -e "$f" ] || continue
  bn="$(basename "$f")"
  if ! grep -Fxq "$bn" "$SPHAL_LIST"; then
    echo "$bn" >> "$SPHAL_LIST"
    echo "$f" >> "$SPHAL_QUEUE"
  fi
done
while [ -s "$SPHAL_QUEUE" ]; do
  NEXT_Q="$WORK/tmp/sphal_queue_next.txt"
  : > "$NEXT_Q"
  while IFS= read -r cur_f; do
    for dep in $(readelf -d "$cur_f" 2>/dev/null | grep '(NEEDED)' | sed 's/.*\[\(.*\)\].*/\1/'); do
      dep_path=""
      if [ -e "$WV/lib64/$dep" ]; then
        dep_path="$WV/lib64/$dep"
      elif [ -e "$WV/lib64/mt6895/$dep" ]; then
        dep_path="$WV/lib64/mt6895/$dep"
      fi
      if [ -n "$dep_path" ] && ! grep -Fxq "$dep" "$SPHAL_LIST"; then
        echo "$dep" >> "$SPHAL_LIST"
        echo "$dep_path" >> "$NEXT_Q"
      fi
    done
  done < "$SPHAL_QUEUE"
  mv -f "$NEXT_Q" "$SPHAL_QUEUE"
done
SPHAL_CNT=$(wc -l < "$SPHAL_LIST")
while IFS= read -r bn; do
  esc=$(printf '%s' "$bn" | sed 's/[.+]/\\&/g')
  printf '/(vendor|system/vendor)/lib(64)?/(mt6895/)?%s u:object_r:same_process_hal_file:s0\n' "$esc" >> "$WV/etc/selinux/vendor_file_contexts"
done < "$SPHAL_LIST"
echo "  labeled $SPHAL_CNT Xiaomi Camera MiAlgoEngine + transitive vendor libs as same_process_hal_file OK"
if [ -f "$WO/etc/selinux/odm_file_contexts" ]; then
  grep -q 'libalCFR' "$WO/etc/selinux/odm_file_contexts" || \
    printf '\n/(odm|vendor/odm)/lib(64)?/libalCFR\\.so u:object_r:same_process_hal_file:s0\n' >> "$WO/etc/selinux/odm_file_contexts"
fi

# Append missing Connsys property_contexts
cat >> "$WV/etc/selinux/vendor_property_contexts" << 'EOF'

# === xaga Connsys property contexts ===
ro.vendor.wlan.chrdev u:object_r:vendor_mtk_default_prop:s0
ro.vendor.wlan.gen u:object_r:vendor_mtk_default_prop:s0
ro.vendor.bt.platform u:object_r:vendor_mtk_default_prop:s0
ro.vendor.fm.platform u:object_r:vendor_mtk_default_prop:s0
ro.vendor.gps.chrdev u:object_r:vendor_mtk_default_prop:s0
ro.vendor.wlan.standalone.log u:object_r:vendor_mtk_default_prop:s0
# Allow vendor_init to set HybridIS_V5 disable & SAT warp grid props (vendor_mtk_camera_prop allows vendor_init set + mtk_hal_camera read)
vendor.debug.tpi.s.eis.onoff u:object_r:vendor_mtk_camera_prop:s0
vendor.debug.tpi.s.his.onoff u:object_r:vendor_mtk_camera_prop:s0
vendor.debug.sat.warp.width u:object_r:vendor_mtk_camera_prop:s0
vendor.debug.sat.warp.height u:object_r:vendor_mtk_camera_prop:s0
EOF

# Append missing iSEE hwservice_contexts (skip any already present)
# Note: vendor_sepolicy.cil in 13T uses AIDL hal_mfidoca_service/hal_mlipay_service/hal_mtdservice_service
# Check if hwservice types exist in 13T cil before referencing them
for line in \
  "vendor.xiaomi.hardware.mfidoca::IFidoService u:object_r:hal_mfidoca_hwservice:s0" \
  "vendor.xiaomi.hardware.mlipay::IMlipayService u:object_r:hal_mlipay_hwservice:s0" \
  "vendor.xiaomi.hardware.mtdservice::IMTService u:object_r:hal_mtdservice_hwservice:s0" \
  "vendor.xiaomi.hardware.dtool::IDtool u:object_r:vendor_hal_fingerprint_hwservice_xiaomi:s0"
do
  stype=$(echo "$line" | sed 's/.*u:object_r:\([^:]*\):s0/\1/')
  if grep -q "(type $stype)" "$WV/etc/selinux/vendor_sepolicy.cil"; then
    echo "$line" >> "$WV/etc/selinux/vendor_hwservice_contexts"
  else
    echo "  adding hwservice type ($stype) to vendor_sepolicy.cil"
    cat >> "$WV/etc/selinux/vendor_sepolicy.cil" << EOF
(type $stype)
(roletype object_r $stype)
(typeattributeset hwservice_manager_type ($stype))
EOF
    echo "$line" >> "$WV/etc/selinux/vendor_hwservice_contexts"
  fi
done

# Allow hal_mfidoca_default / hal_mlipay_default / hal_mtdservice_default to register & serve HIDL hwservices + Beanpod iSEE TEE access
cat >> "$WV/etc/selinux/vendor_sepolicy.cil" << 'EOF'
(allow hal_mfidoca_default hal_mfidoca_hwservice (hwservice_manager (add find)))
(allow hal_mlipay_default hal_mlipay_hwservice (hwservice_manager (add find)))
(allow hal_mtdservice_default hal_mtdservice_hwservice (hwservice_manager (add find)))
(allow hal_mfidoca_default hidl_base_hwservice_202504 (hwservice_manager (add)))
(allow hal_mlipay_default hidl_base_hwservice_202504 (hwservice_manager (add)))
(allow hal_mtdservice_default hidl_base_hwservice_202504 (hwservice_manager (add)))
(allow hal_mtdservice_default hwservicemanager_202504 (binder (call transfer)))
(allow hwservicemanager_202504 hal_mtdservice_default (binder (call transfer)))
(allow hwservicemanager_202504 hal_mtdservice_default (dir (search)))
(allow hwservicemanager_202504 hal_mtdservice_default (file (read map open)))
(allow hwservicemanager_202504 hal_mtdservice_default (process (getattr)))
(allow hal_mfidoca_default hwservicemanager_202504 (binder (call transfer)))
(allow hwservicemanager_202504 hal_mfidoca_default (binder (call transfer)))
(allow hwservicemanager_202504 hal_mfidoca_default (dir (search)))
(allow hwservicemanager_202504 hal_mfidoca_default (file (read map open)))
(allow hwservicemanager_202504 hal_mfidoca_default (process (getattr)))
(allow hal_mlipay_default hwservicemanager_202504 (binder (call transfer)))
(allow hwservicemanager_202504 hal_mlipay_default (binder (call transfer)))
(allow hwservicemanager_202504 hal_mlipay_default (dir (search)))
(allow hwservicemanager_202504 hal_mlipay_default (file (read map open)))
(allow hwservicemanager_202504 hal_mlipay_default (process (getattr)))
(allow hal_mtdservice_client hal_mtdservice_hwservice (hwservice_manager (find)))
(allow hal_mfidoca_client hal_mfidoca_hwservice (hwservice_manager (find)))
(allow hal_mlipay_client hal_mlipay_hwservice (hwservice_manager (find)))
(allow priv_app_202504 hal_mtdservice_hwservice (hwservice_manager (find)))
(allow priv_app_202504 hal_mtdservice_default (binder (call transfer)))
(allow hal_mtdservice_default priv_app_202504 (binder (transfer)))
(allow priv_app_202504 hal_mtdservice_default (fd (use)))
(allow hal_mtdservice_default teei_client_device (chr_file (ioctl read write getattr lock append map open watch watch_reads)))
(allow hal_mtdservice_default teei_data_file (dir (ioctl read write create getattr setattr lock relabelto rename open watch watch_reads add_name remove_name reparent search rmdir)))
(allow hal_mtdservice_default teei_data_file (file (ioctl read write create getattr setattr lock relabelto append map unlink rename open watch watch_reads)))
(allow hal_mfidoca_default teei_client_device (chr_file (ioctl read write getattr lock append map open watch watch_reads)))
(allow hal_mfidoca_default teei_data_file (dir (ioctl read write create getattr setattr lock relabelto rename open watch watch_reads add_name remove_name reparent search rmdir)))
(allow hal_mfidoca_default teei_data_file (file (ioctl read write create getattr setattr lock relabelto append map unlink rename open watch watch_reads)))
(allow hal_mlipay_default teei_client_device (chr_file (ioctl read write getattr lock append map open watch watch_reads)))
(allow hal_mlipay_default teei_data_file (dir (ioctl read write create getattr setattr lock relabelto rename open watch watch_reads add_name remove_name reparent search rmdir)))
(allow hal_mlipay_default teei_data_file (file (ioctl read write create getattr setattr lock relabelto append map unlink rename open watch watch_reads)))
(allow hal_mrm_default teei_client_device (chr_file (ioctl read write getattr lock append map open watch watch_reads)))
(allow hal_mrm_default teei_data_file (dir (ioctl read write create getattr setattr lock relabelto rename open watch watch_reads add_name remove_name reparent search rmdir)))
(allow hal_mrm_default teei_data_file (file (ioctl read write create getattr setattr lock relabelto append map unlink rename open watch watch_reads)))
(allow system_server_202504 vendor_sysfs_displayfeature (file (read open getattr)))
(typeattributeset hal_misys_vendor_client (cameraserver_202504))
(typeattributeset hal_mtk_power_client (platform_app_202504))
(allow mtk_hal_usb functionfs_202504 (dir (ioctl read getattr lock open watch watch_reads search)))
(allow mtk_hal_usb functionfs_202504 (file (ioctl read write getattr lock open)))
(allow mtk_hal_usb configfs_202504 (lnk_file (getattr read create unlink)))
(typeattributeset hal_aidlbgservice (mtk_hal_camera))
(typeattributeset hal_aidlbgservice_server (mtk_hal_camera))
(typeattributeset hal_misys_vendor_client (priv_app_202504))
(typeattributeset hal_mtk_isphal_client (priv_app_202504))
(typeattributeset hal_mtk_bgs_client (priv_app_202504))
(typeattributeset hal_mtk_postproc_client (priv_app_202504))
(typeattributeset hal_mtk_power_client (priv_app_202504))
EOF

# Offline secilc compilation check against warhol Android 17 policy
PLAT_VER=$(cat "$WV/etc/selinux/plat_sepolicy_vers.txt")
CIL_FILES="$MNT_WSYS/system/etc/selinux/plat_sepolicy.cil $MNT_WSYS/system/etc/selinux/mapping/${PLAT_VER}.cil"
[ -f "$MNT_WSYS/system/etc/selinux/mapping/${PLAT_VER}.compat.cil" ] && CIL_FILES="$CIL_FILES $MNT_WSYS/system/etc/selinux/mapping/${PLAT_VER}.compat.cil"
[ -f "$MNT_WSEXT/etc/selinux/system_ext_sepolicy.cil" ] && CIL_FILES="$CIL_FILES $MNT_WSEXT/etc/selinux/system_ext_sepolicy.cil"
[ -f "$MNT_WSEXT/etc/selinux/mapping/${PLAT_VER}.cil" ] && CIL_FILES="$CIL_FILES $MNT_WSEXT/etc/selinux/mapping/${PLAT_VER}.cil"
[ -f "$MNT_WSEXT/etc/selinux/mapping/${PLAT_VER}.compat.cil" ] && CIL_FILES="$CIL_FILES $MNT_WSEXT/etc/selinux/mapping/${PLAT_VER}.compat.cil"
[ -f "$MNT_WPROD/etc/selinux/product_sepolicy.cil" ] && CIL_FILES="$CIL_FILES $MNT_WPROD/etc/selinux/product_sepolicy.cil"
[ -f "$MNT_WPROD/etc/selinux/mapping/${PLAT_VER}.cil" ] && CIL_FILES="$CIL_FILES $MNT_WPROD/etc/selinux/mapping/${PLAT_VER}.cil"
CIL_FILES="$CIL_FILES $WV/etc/selinux/plat_pub_versioned.cil $WV/etc/selinux/vendor_sepolicy.cil $WO/etc/selinux/odm_sepolicy.cil"
secilc -m -M true -G -N -c 30 -o "$WORK/tmp/sepolicy_check.bin" -f /dev/null $CIL_FILES
rm -f "$WORK/tmp/sepolicy_check.bin"
echo "  SECILC COMPILE CHECK: PASSED (EXIT=0)!"

# Recursive DT_NEEDED ELF closure check for all transplanted Beanpod/FP binaries
echo "--- Recursive ELF DT_NEEDED check ---"
MISSING=0
check_elf() {
  local f="$1"
  for lib in $(readelf -d "$f" 2>/dev/null | grep '(NEEDED)' | sed 's/.*\[\(.*\)\].*/\1/'); do
    if [ -e "$WV/lib64/$lib" ] || [ -e "$WV/lib64/hw/$lib" ] || [ -e "$WO/lib64/$lib" ] || [ -e "$MNT_WSYS/system/lib64/$lib" ] || [ -e "$MNT_WSEXT/lib64/$lib" ]; then
      :
    else
      echo "  MISSING DEP for $f -> $lib"
      # Auto-check if present in xaga /vendor/lib64 or /apex/com.android.vndk.v31/lib64
      if [ -e "/vendor/lib64/$lib" ]; then
        cp -a "/vendor/lib64/$lib" "$WV/lib64/$lib"
        echo "    AUTO-FIXED from /vendor/lib64/$lib"
      elif [ -e "/apex/com.android.vndk.v31/lib64/$lib" ]; then
        cp -a "/apex/com.android.vndk.v31/lib64/$lib" "$WV/lib64/$lib"
        echo "    AUTO-FIXED from vndk.v31/$lib"
      else
        MISSING=$((MISSING + 1))
      fi
    fi
  done
}
for b in \
  "$WV/bin/teei_daemon" \
  "$WV/bin/bp_kmsetkey_ca" \
  "$WV/bin/hw/android.hardware.security.keymint@1.0-service.beanpod" \
  "$WV/bin/hw/android.hardware.gatekeeper@1.0-service" \
  "$WV/bin/hw/vendor.microtrust.hardware.thh@2.0-service" \
  "$WV/bin/hw/vendor.microtrust.hardware.soter@1.0-service" \
  "$WV/bin/hw/vendor.microtrust.hardware.se@1.0-service" \
  "$WV/bin/hw/vendor.mediatek.hardware.keymaster_attestation@1.1-service" \
  "$WV/bin/hw/android.hardware.drm@1.4-service.widevine" \
  "$WV/bin/batterysecret" \
  "$WV/bin/conninfra_loader" \
  "$WV/bin/fidoca_isee" \
  "$WV/bin/mlipayd_isee@1.1" \
  "$WV/bin/mtd_isee@1.3" \
  "$WO/bin/mrmd_isee" \
  "$WV/bin/hw/mfp-daemon" \
  "$WV/lib64/libstagefright_foundati31.so" \
  "$WV/lib64/android.hardware.biometrics.fingerprint@2.1.so" \
  "$WV/lib64/android.frameworks.sensorservice@1.0.so" \
  "$WV/lib64/com.fingerprints.extension@3.0.so" \
  "$WV/lib64/vendor.xiaomi.hardware.fingerprintextension@1.0.so" \
  "$WV/lib64/vendor.xiaomi.hardware.fx.tunnel@1.0.so" \
  "$WV/lib64/vendor.xiaomi.hw.touchfeature@1.0.so" \
  "$WV/lib64/libkeymint.so" \
  "$WV/lib64/libTEECommon.so" \
  "$WV/lib64/hw/gatekeeper.beanpod.so" \
  "$WV/lib64/hw/kmsetkey.beanpod.so" \
  "$WV/lib64/libwvhidl.so" \
  "$WV/lib64/mediadrm/libwvdrmengine.so" \
  "$WV/lib64/hw/fingerprint.fpc_isee.so" \
  "$WV/lib64/hw/fingerprint.fpc.so" \
  "$WV/lib64/hw/fingerprint.goodix.so" \
  "$WV/lib64/libnxp_extamp_intf.so" \
  "$WV/lib64/libnxpsmartpaparser.so" \
  "$WV/lib64/mt6895/libcameracustom.imgsensor.core.so" \
  "$WO/lib64/libmiriskmanager_isee.so"
do
  [ -f "$b" ] && check_elf "$b"
done
echo "  ELF MISSING COUNT=$MISSING"
if [ "$MISSING" -gt 0 ]; then
  echo "ERROR: Unresolved ELF dependencies!"
  exit 1
fi

echo "=== [7/7] Pack vendor.img & odm.img as EROFS and verify ==="
FC_V="$WORK/tmp/vendor_odm_file_contexts"
cat "$MNT_WSYS/system/etc/selinux/plat_file_contexts" > "$FC_V"
echo "" >> "$FC_V"
cat "$WV/etc/selinux/vendor_file_contexts" >> "$FC_V"
echo "" >> "$FC_V"
cat "$WO/etc/selinux/odm_file_contexts" >> "$FC_V"

# Fix root ownership on work_vendor / work_odm (vendor root is 0:2000 0755, odm root is 0:0 0755)
chown 0:2000 "$WV" && chmod 0755 "$WV"
chown 0:0 "$WO" && chmod 0755 "$WO"

rm -f "$OUT/vendor.img" "$OUT/odm.img"
mkfs.erofs --quiet -zlz4hc,9 -T 1230768000 --mount-point=/vendor --file-contexts="$FC_V" "$OUT/vendor.img" "$WV"
mkfs.erofs --quiet -zlz4hc,9 -T 1230768000 --mount-point=/odm --file-contexts="$FC_V" "$OUT/odm.img" "$WO"

fsck.erofs "$OUT/vendor.img"
fsck.erofs "$OUT/odm.img"

# Loop-mount verification of root & critical Beanpod/SKU/fstab labels
VMNT="$WORK/tmp/verify_mnt"
mkdir -p "$VMNT"
umount "$VMNT" 2>/dev/null || true

mount -t erofs -o ro,loop "$OUT/vendor.img" "$VMNT"
echo "--- VERIFY vendor.img ---"
ls -ldZ "$VMNT"
ls -lZ "$VMNT/bin/teei_daemon" "$VMNT/bin/hw/android.hardware.security.keymint@1.0-service.beanpod" "$VMNT/bin/hw/android.hardware.gatekeeper@1.0-service" "$VMNT/bin/hw/android.hardware.drm@1.4-service.widevine" "$VMNT/bin/batterysecret" "$VMNT/bin/conninfra_loader" "$VMNT/lib/modules" "$VMNT/lib64/libmialgoengine.so" "$VMNT/lib64/librelight_only.so" "$VMNT/lib64/libcom.xiaomi.pluginutils.so" "$VMNT/lib64/camera/plugins/com.xiaomi.plugin.hdr.so"
echo "TA count: $(ls -1 "$VMNT/thh/ta/"*.ta | wc -l)"
echo "SKU props: $(ls -1 "$VMNT/"*_build.prop | tr '\n' ' ')"
echo "fstab mi_ext lines (should be 0): $(grep -c 'mi_ext' "$VMNT/etc/fstab.mt6895" || true)"
umount "$VMNT"

mount -t erofs -o ro,loop "$OUT/odm.img" "$VMNT"
echo "--- VERIFY odm.img ---"
ls -ldZ "$VMNT"
ls -lZ "$VMNT/bin/mrmd_isee" "$VMNT/etc/xaga_build.prop" "$VMNT/etc/xagapro_build.prop" "$VMNT/etc/xagain_build.prop" "$VMNT/etc/xagaproin_build.prop"
umount "$VMNT"

rm -rf "$WV" "$WO"
echo "=== VENDOR & ODM BUILD COMPLETE ==="
ls -lh "$OUT/vendor.img" "$OUT/odm.img"
