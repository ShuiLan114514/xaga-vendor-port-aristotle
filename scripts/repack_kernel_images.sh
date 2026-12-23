#!/bin/bash
set -euo pipefail

KO_DIR=/mnt/e/Xaga-6.12-Vendor/out/ko
ORIG_STAGE=/home/cafeslneko/work/xaga-73-stage/all
OUT_DIR=/mnt/e/Xaga-6.12-Vendor/out
VBOOT_STOCK=/mnt/d/XagaEvalTemp/out-73/vendor_boot.img
VBOOT_IN="$OUT_DIR/vendor_boot_nomiext.img"
VBOOT_OUT="$OUT_DIR/vendor_boot_hyperos4.img"
VDLKM_IN=/mnt/d/XagaEvalTemp/out-73/vendor_dlkm_fixed.img
VDLKM_OUT="$OUT_DIR/vendor_dlkm_hyperos4.img"

TMP="/dev/shm/xaga_repack_$$"
mkdir -p "$TMP"
cleanup() {
  rm -rf "$TMP"
}
trap cleanup EXIT

echo "=== [1/4] Verify built .ko depends= vs original staged .ko ==="
for ko in "$KO_DIR"/*.ko; do
  bn=$(basename "$ko")
  orig="$ORIG_STAGE/$bn"
  d_new=$(llvm-strings "$ko" | sed -n 's/^depends=//p' | head -n 1)
  if [ -f "$orig" ]; then
    d_old=$(llvm-strings "$orig" | sed -n 's/^depends=//p' | head -n 1)
    echo "  $bn: depends old=[$d_old] new=[$d_new]"
    if [ "$d_old" != "$d_new" ]; then
      echo "  WARNING: depends changed on $bn!"
    fi
  else
    echo "  $bn (out-of-tree): depends=[$d_new]"
  fi
done

echo "=== [2/4] Extract magiskboot to /dev/shm and repack vendor_boot_hyperos4.img ==="
python3 - "$TMP/magiskboot" << 'PY'
import sys, zipfile
with zipfile.ZipFile('/mnt/c/Users/16775/Downloads/Magisk-v25.2.zip') as z:
    with open(sys.argv[1], 'wb') as f:
        f.write(z.read('lib/x86_64/libmagiskboot.so'))
PY
chmod 0755 "$TMP/magiskboot"

if [ ! -f "$VBOOT_IN" ]; then
  VBOOT_IN="$TMP/vendor_boot_nomiext.img"
  python3 /mnt/e/Xaga-6.12-Vendor/scripts/patch_vendor_boot_nomiext.py \
    "$VBOOT_STOCK" \
    "$VBOOT_IN" \
    "$TMP/magiskboot decompress - -" \
    "$TMP/magiskboot compress=lz4_legacy - -"
fi

VBOOT_KOS=(
  "$KO_DIR/mediatek-drm.ko"
  "$KO_DIR/i2c-mt65xx.ko"
)
[ -f "$KO_DIR/mediatek-cpufreq-hw.ko" ] && VBOOT_KOS+=("$KO_DIR/mediatek-cpufreq-hw.ko")

python3 /mnt/e/Xaga-6.12-Vendor/scripts/patch_vendor_boot_modules.py \
  "$VBOOT_IN" \
  "$VBOOT_OUT" \
  "$TMP/magiskboot decompress - -" \
  "$TMP/magiskboot compress=lz4_legacy - -" \
  "${VBOOT_KOS[@]}"

echo "=== [3/4] Unpack vendor_dlkm_fixed.img and repack vendor_dlkm_hyperos4.img ==="
mkdir -p "$TMP/dlkm_tree"
fsck.erofs --extract="$TMP/dlkm_tree" "$VDLKM_IN"

REPLACED_LIST=()
for ko in "$KO_DIR"/*.ko; do
  bn=$(basename "$ko")
  target="$TMP/dlkm_tree/lib/modules/$bn"
  if [ -f "$target" ]; then
    osz=$(stat -c %s "$target")
    nsz=$(stat -c %s "$ko")
    cp -f "$ko" "$target"
    chmod 0644 "$target"
    echo "  vendor_dlkm replaced $bn: ${osz}B -> ${nsz}B"
    REPLACED_LIST+=("$bn")
  fi
done

# Install out-of-tree mtk_fpsgo.ko into vendor_dlkm and register in modules.dep / modules.load
if [ -f "$KO_DIR/mtk_fpsgo.ko" ]; then
  cp -f "$KO_DIR/mtk_fpsgo.ko" "$TMP/dlkm_tree/lib/modules/mtk_fpsgo.ko"
  chmod 0644 "$TMP/dlkm_tree/lib/modules/mtk_fpsgo.ko"
  if ! awk '$0 ~ /^\/vendor_dlkm\/lib\/modules\/mtk_fpsgo\.ko:/ { found=1 } END { exit !found }' "$TMP/dlkm_tree/lib/modules/modules.dep"; then
    echo "/vendor_dlkm/lib/modules/mtk_fpsgo.ko: /vendor_dlkm/lib/modules/mtk_gpufreq_wrapper.ko /vendor_dlkm/lib/modules/mtk_gpu_hal.ko" >> "$TMP/dlkm_tree/lib/modules/modules.dep"
  fi
  if ! awk '$0 == "mtk_fpsgo.ko" { found=1 } END { exit !found }' "$TMP/dlkm_tree/lib/modules/modules.load"; then
    echo "mtk_fpsgo.ko" >> "$TMP/dlkm_tree/lib/modules/modules.load"
  fi
  echo "  vendor_dlkm installed out-of-tree mtk_fpsgo.ko ($(stat -c %s "$KO_DIR/mtk_fpsgo.ko")B)"
  REPLACED_LIST+=("mtk_fpsgo.ko")
fi

if [ "${#REPLACED_LIST[@]}" -lt 5 ]; then
  echo "ERROR: Expected at least 5 modules replaced in vendor_dlkm, got ${#REPLACED_LIST[@]}"
  exit 1
fi

cat > "$TMP/vendor_dlkm_file_contexts" << 'EOF'
/vendor_dlkm(/.*)?                  u:object_r:vendor_file:s0
/vendor_dlkm/etc(/.*)?              u:object_r:vendor_configs_file:s0
EOF

mkfs.erofs --quiet \
  -zlz4hc,9 \
  -T 1749817866 \
  -U fd3a65af-187b-44c2-940a-8dbb57afe5a7 \
  --mount-point=/vendor_dlkm \
  --file-contexts="$TMP/vendor_dlkm_file_contexts" \
  --force-uid=0 \
  --force-gid=0 \
  "$TMP/vendor_dlkm_raw.img" \
  "$TMP/dlkm_tree"

ORIG_SIZE=$(stat -c %s "$VDLKM_IN")
RAW_SIZE=$(stat -c %s "$TMP/vendor_dlkm_raw.img")
echo "  vendor_dlkm raw EROFS size=${RAW_SIZE}B, partition target size=${ORIG_SIZE}B"
if [ "$RAW_SIZE" -gt "$ORIG_SIZE" ]; then
  echo "ERROR: vendor_dlkm_raw.img ($RAW_SIZE) exceeds partition size ($ORIG_SIZE)!"
  exit 1
fi

cp -f "$TMP/vendor_dlkm_raw.img" "$VDLKM_OUT"
truncate -s "$ORIG_SIZE" "$VDLKM_OUT"

echo "=== [4/4] Round-trip verify vendor_dlkm_hyperos4.img ==="
fsck.erofs "$VDLKM_OUT"
dump.erofs "$VDLKM_OUT" | sed -n '1,15p'
mkdir -p "$TMP/dlkm_verify"
fsck.erofs --extract="$TMP/dlkm_verify" "$VDLKM_OUT"
for bn in "${REPLACED_LIST[@]}"; do
  s1=$(sha256sum "$KO_DIR/$bn" | awk '{print $1}')
  s2=$(sha256sum "$TMP/dlkm_verify/lib/modules/$bn" | awk '{print $1}')
  if [ "$s1" != "$s2" ]; then
    echo "ERROR: round-trip SHA256 mismatch for $bn ($s1 != $s2)!"
    exit 1
  fi
  echo "  verified round-trip $bn: $s2"
done

echo "--- Verify SELinux xattrs in vendor_dlkm_hyperos4.img ---"
for p in / /etc /etc/build.prop /lib/modules/audio_ipi.ko /lib/modules/hf_manager.ko; do
  echo "  path=$p:"
  dump.erofs --path="$p" "$VDLKM_OUT" | awk '/Path|Uid|Xattr|Access/'
done
python3 - "$VDLKM_OUT" << 'PY'
import sys
d = open(sys.argv[1], 'rb').read()
assert b'u:object_r:vendor_file:s0' in d, 'Missing vendor_file xattr!'
assert b'u:object_r:vendor_configs_file:s0' in d, 'Missing vendor_configs_file xattr!'
print('  SELINUX XATTR STRINGS PRESENT: vendor_file + vendor_configs_file OK')
PY

echo "=== FINAL SHA-256 CHECKSUMS ==="
sha256sum \
  "$VBOOT_STOCK" \
  "$VBOOT_OUT" \
  "$VDLKM_IN" \
  "$VDLKM_OUT"
echo "REPACK_KERNEL_IMAGES_OK"
