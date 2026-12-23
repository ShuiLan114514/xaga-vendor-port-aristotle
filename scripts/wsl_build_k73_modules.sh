#!/bin/bash
set -euo pipefail

if [ "${IN_UNSHARE:-0}" != "1" ]; then
  exec env IN_UNSHARE=1 unshare -m bash "$0" "$@"
fi

PATCH_FILE=/mnt/e/Xaga-6.12-Vendor/patches/xaga_73_hyperos4_modules.patch
OUT_KO_DIR=/mnt/e/Xaga-6.12-Vendor/out/ko
SRC=/home/cafeslneko/work/xaga-ack-73
OUT=/home/cafeslneko/work/xaga-ack-73-out

mount --make-rprivate /

BASE=/dev/shm/xaga_kmod_ns_$$
mkdir -p "$BASE/src_up" "$BASE/src_wk" "$BASE/out_up" "$BASE/out_wk" "$BASE/fixbin" "$BASE/tmp"
export TMPDIR="$BASE/tmp"

cleanup() {
  rm -rf "$BASE"
}
trap cleanup EXIT

if ! /usr/bin/grep --version >/dev/null 2>&1; then
  cp -f /mnt/e/Xaga-6.12-Vendor/bin/grep_rb "$BASE/fixbin/grep"
  chmod 0755 "$BASE/fixbin/grep"
  printf '#!/bin/sh\nexec grep -E "$@"\n' > "$BASE/fixbin/egrep"
  printf '#!/bin/sh\nexec grep -F "$@"\n' > "$BASE/fixbin/fgrep"
  chmod 0755 "$BASE/fixbin/egrep" "$BASE/fixbin/fgrep"
  export PATH="$BASE/fixbin:$PATH"
fi

mount -t overlay overlay -o "lowerdir=$SRC,upperdir=$BASE/src_up,workdir=$BASE/src_wk" "$SRC"
mount -t overlay overlay -o "lowerdir=$OUT,upperdir=$BASE/out_up,workdir=$BASE/out_wk" "$OUT"

echo "=== [1/4] Applying xaga_73_hyperos4_modules.patch ==="
cd "$SRC"
patch -p1 < "$PATCH_FILE"

echo "=== [2/4] Reconstructing 100% clean vmlinux.symvers & preserving incremental auto.conf ==="
# 1) Prevent unnecessary syncconfig touching autoconf.h (keeps existing .o cache intact -> ~20s incremental build!)
printf '# skip syncconfig in incremental overlay\n' > "$OUT/include/config/auto.conf.cmd"

# 2) Reconstruct clean zero-NUL vmlinux.symvers from:
#    - original vmlinux.symvers (0 NULs, 16,767 vmlinux symbols)
#    - valid non-NUL lines of Module.symvers (EXCLUDING our 8 target modules to avoid duplicate exports)
#    - __crc_ & __versions of staged .ko files (EXCLUDING symbols exported by our 8 target modules)
python3 - "$OUT/vmlinux.symvers" "$OUT/Module.symvers" "/home/cafeslneko/work/xaga-73-stage/all" "$BASE/clean_vmlinux.symvers" << 'EOPY'
import glob, os, re, struct, subprocess, sys

vml_path, mod_path, stage_dir, out_path = sys.argv[1:5]
if os.environ.get('ONLY_TARGETS'):
    target_mods = {os.path.splitext(os.path.basename(t))[0] for t in os.environ['ONLY_TARGETS'].split()}
else:
    target_mods = {
        'audio_ipi', 'hf_manager', 'mediatek-drm', 'mali_kbase_mt6895',
        'i2c-mt65xx', 'wlan_drv_gen4m_6895', 'imgsensor', 'mtk-cam-isp',
        'mtk_hcp', 'mtk_imgsys_v4l2', 'apusys', 'nvt36672c', 'haptic',
        'mediatek-cpufreq-hw', 'mtk_gpu_hal', 'mtk_gpufreq_wrapper', 'ged',
    }
syms = {}  # sym_name -> (crc_hex, module, export_type, ns)
target_exported = set()

# First collect all symbols exported by our 8 target modules so we NEVER inject them into vmlinux.symvers
for mod in target_mods:
    ko = os.path.join(stage_dir, mod + '.ko')
    if not os.path.isfile(ko):
        continue
    r = subprocess.run(['llvm-readelf', '-s', '-W', ko], capture_output=True, text=True)
    for line in r.stdout.splitlines():
        if ' __crc_' in line:
            parts = line.split()
            if len(parts) >= 8 and parts[7].startswith('__crc_'):
                target_exported.add(parts[7][6:])

line_re = re.compile(r'^(0x[0-9a-fA-F]{8})\t([^\t\x00]+)\t([^\t\x00]+)\t(EXPORT_SYMBOL(?:_GPL)?)(?:\t([^\t\x00]*))?$')

def load_symvers(path):
    added = 0
    if not os.path.isfile(path):
        return 0
    raw = open(path, 'rb').read()
    for bline in raw.splitlines():
        if b'\x00' in bline:
            continue
        try:
            line = bline.decode('ascii')
        except UnicodeDecodeError:
            continue
        m = line_re.match(line)
        if m:
            crc, name, mod, etype, ns = m.groups()
            if os.path.basename(mod) in target_mods or name in target_exported:
                continue
            if name not in syms:
                syms[name] = (crc.lower(), mod, etype, ns or '')
                added += 1
    return added

n_vml = load_symvers(vml_path)
n_mod = load_symvers(mod_path)

def read_ko_versions(ko_path):
    r = subprocess.run(['llvm-readelf', '-S', '-W', ko_path], capture_output=True, text=True)
    if r.returncode != 0:
        return {}
    off = sz = None
    for line in r.stdout.splitlines():
        if ' __versions ' in line:
            parts = line.split(']')[1].split()
            off = int(parts[3], 16)
            sz = int(parts[4], 16)
            break
    if off is None:
        return {}
    data = open(ko_path, 'rb').read()[off:off+sz]
    res = {}
    for i in range(0, len(data), 64):
        chunk = data[i:i+64]
        if len(chunk) < 64:
            break
        crc = struct.unpack_from('<Q', chunk, 0)[0] & 0xFFFFFFFF
        name = chunk[8:].split(b'\x00', 1)[0].decode('ascii', 'replace')
        if name and crc != 0:
            res[name] = crc
    return res

def read_ko_exports(ko_path):
    # Parse section table for file offsets (handles both ABS __crc_ and __kcrctab section-offset __crc_)
    r_sec = subprocess.run(['llvm-readelf', '-S', '-W', ko_path], capture_output=True, text=True)
    if r_sec.returncode != 0:
        return {}
    sec_offs = {}
    for line in r_sec.stdout.splitlines():
        m = re.match(r'^\s*\[\s*(\d+)\]\s+\S+\s+\S+\s+[0-9a-fA-F]+\s+([0-9a-fA-F]+)\s+([0-9a-fA-F]+)', line)
        if m:
            sec_offs[int(m.group(1))] = (int(m.group(2), 16), int(m.group(3), 16))
    r_sym = subprocess.run(['llvm-readelf', '-s', '-W', ko_path], capture_output=True, text=True)
    if r_sym.returncode != 0:
        return {}
    ko_data = None
    out = {}
    for line in r_sym.stdout.splitlines():
        if ' __crc_' not in line:
            continue
        parts = line.split()
        if len(parts) < 8 or not parts[7].startswith('__crc_'):
            continue
        sym_name = parts[7][6:]
        val = int(parts[1], 16)
        ndx = parts[6]
        if ndx == 'ABS':
            crc = val & 0xFFFFFFFF
        elif ndx.isdigit() and int(ndx) in sec_offs:
            off, sz = sec_offs[int(ndx)]
            if val + 4 <= sz:
                if ko_data is None:
                    ko_data = open(ko_path, 'rb').read()
                crc = struct.unpack_from('<I', ko_data, off + val)[0]
            else:
                continue
        else:
            continue
        if crc != 0:
            out[sym_name] = crc
    return out

n_backfill_exp = 0
for ko in sorted(glob.glob(os.path.join(stage_dir, '*.ko'))):
    mod_name = os.path.splitext(os.path.basename(ko))[0]
    if mod_name in target_mods:
        continue
    for sym_name, crc in read_ko_exports(ko).items():
        if sym_name not in syms and sym_name not in target_exported:
            syms[sym_name] = (f'0x{crc:08x}', mod_name, 'EXPORT_SYMBOL', '')
            n_backfill_exp += 1

n_backfill = 0
for ko in sorted(glob.glob(os.path.join(stage_dir, '*.ko'))):
    for name, crc in read_ko_versions(ko).items():
        if name not in syms and name not in target_exported:
            syms[name] = (f'0x{crc:08x}', 'vmlinux', 'EXPORT_SYMBOL', '')
            n_backfill += 1

with open(out_path, 'w', encoding='ascii', newline='\n') as f:
    for name, (crc, mod, etype, ns) in syms.items():
        f.write(f'{crc}\t{name}\t{mod}\t{etype}\t{ns}\n')

for k, expected in [('gpufreq_bringup', '0xd2c7d4a1'), ('slbc_request', '0x93a0e400'), ('mtk_disp_notifier_register', '0xb862648d')]:
    got = syms.get(k, ('MISSING',))[0]
    assert got == expected, f'Symvers sanity check failed for {k}: got {got}, expected {expected}'

print(f'  reconstructed clean vmlinux.symvers: vmlinux={n_vml}, Module.symvers={n_mod}, ko_exp={n_backfill_exp}, ko_ver={n_backfill}, excluded_target_exports={len(target_exported)}, total={len(syms)} (SANITY OK)')
EOPY

cp -f "$BASE/clean_vmlinux.symvers" "$OUT/vmlinux.symvers"
# CRITICAL: Remove overlay vmlinux.o so Makefile.modpost enters the
# `ifeq ($(wildcard vmlinux.o),)` branch and passes `-i vmlinux.symvers`!
rm -f "$OUT/vmlinux.o" "$OUT/.Module.symvers.cmd" "$OUT/.modules-only.symvers.cmd"

TARGETS=(
  drivers/misc/mediatek/audio_ipi/audio_ipi.ko
  drivers/misc/mediatek/sensor/2.0/core/hf_manager.ko
  drivers/gpu/drm/mediatek/mediatek_v2/mediatek-drm.ko
  drivers/gpu/mediatek/mali-valhall/gpu/arm/midgard/mali_kbase_mt6895.ko
  drivers/i2c/busses/i2c-mt65xx.ko
  drivers/misc/mediatek/connectivity/wlan/core/gen4m/wlan_drv_gen4m_6895.ko
  drivers/misc/mediatek/imgsensor/src-v4l2/imgsensor.ko
  drivers/media/platform/mtk-isp/mtk-hcp/mtk_hcp.ko
  drivers/media/platform/mtk-isp/imgsys/mtk_imgsys_v4l2.ko
  drivers/misc/mediatek/apusys/apusys.ko
  drivers/input/touchscreen/NVT36672C/nvt36672c.ko
  drivers/input/misc/aw8697_haptic/haptic.ko
  drivers/cpufreq/mediatek-cpufreq-hw.ko
  drivers/gpu/mediatek/hal/mtk_gpu_hal.ko
  drivers/gpu/mediatek/gpufreq/v2/mtk_gpufreq_wrapper.ko
  drivers/gpu/mediatek/ged/ged.ko
)
# Also include mtk_cam_isp / mtk-cam-isp if present in paths.tsv
cam_rel=$(awk -F'\t' '$1 ~ /cam_isp|cam-isp/ { sub(/^\/home\/cafeslneko\/work\/xaga-ack-73-out\//, "", $2); print $2 }' /home/cafeslneko/work/xaga-73-stage/paths.tsv || true)
for r in $cam_rel; do
  [ -n "$r" ] && TARGETS+=("$r")
done
if [ -n "${ONLY_TARGETS:-}" ]; then
  read -r -a TARGETS <<< "$ONLY_TARGETS"
fi
printf '  target: %s\n' "${TARGETS[@]}"
for t in "${TARGETS[@]}"; do
  rm -f "$OUT/$t" "$OUT/${t%.ko}.mod.o" "$OUT/${t%.ko}.mod.c"
done

echo "=== [3/4] Compiling target modules (strict modpost check) ==="
# Note: DO NOT set KBUILD_MODPOST_WARN=1 so any real unresolved symbol fails immediately!
make -C "$SRC" O="$OUT" \
  ARCH=arm64 LLVM=1 LLVM_IAS=1 PRODUCT_NAME=xaga CONFIG_RUST= \
  -j"$(nproc)" "${TARGETS[@]}" < /dev/null

BUILD_FPSGO=0
if [ -z "${ONLY_TARGETS:-}" ] && [ -d /mnt/e/Xaga-6.12-Vendor/modules/fpsgo_73 ]; then
  echo "=== [3b/4] Compiling out-of-tree modules/fpsgo_73 (mtk_fpsgo.ko) ==="
  cp -a /mnt/e/Xaga-6.12-Vendor/modules/fpsgo_73 "$BASE/fpsgo_73"
  cat "$OUT/vmlinux.symvers" > "$BASE/fpsgo.symvers"
  [ -f "$OUT/Module.symvers" ] && cat "$OUT/Module.symvers" >> "$BASE/fpsgo.symvers"
  make -C "$SRC" O="$OUT" M="$BASE/fpsgo_73" \
    KBUILD_EXTRA_SYMBOLS="$BASE/fpsgo.symvers" \
    ARCH=arm64 LLVM=1 LLVM_IAS=1 PRODUCT_NAME=xaga CONFIG_RUST= \
    -j"$(nproc)" modules < /dev/null
  BUILD_FPSGO=1
fi

echo "=== [4/4] Stripping debuginfo, verifying vermagic & 100% __versions CRC match ==="
mkdir -p "$OUT_KO_DIR"
if [ -z "${ONLY_TARGETS:-}" ]; then
  rm -f "$OUT_KO_DIR"/*.ko "$OUT_KO_DIR"/*.unstripped "$OUT_KO_DIR"/SHA256SUMS.txt
fi

REF_VERMAGIC=$(llvm-strings /home/cafeslneko/work/xaga-73-stage/all/ged.ko | sed -n 's/^vermagic=//p' | head -n 1)

for t in "${TARGETS[@]}"; do
  ko="$OUT/$t"
  bn="$(basename "$t")"
  if [ ! -f "$ko" ]; then
    echo "ERROR: missing built module $ko"
    exit 1
  fi
  orig_stage="/home/cafeslneko/work/xaga-73-stage/all/$bn"
  cp -f "$ko" "$OUT_KO_DIR/${bn}.unstripped"
  llvm-strip --strip-debug -o "$OUT_KO_DIR/$bn" "$ko"
  vm_new=$(llvm-strings "$OUT_KO_DIR/$bn" | sed -n 's/^vermagic=//p' | head -n 1)
  vm_old=$(llvm-strings "$orig_stage" | sed -n 's/^vermagic=//p' | head -n 1)
  echo "  $bn: orig=$(stat -c %s "$orig_stage")B -> new=$(stat -c %s "$OUT_KO_DIR/$bn")B"
  echo "    vermagic=[$vm_new]"
  if [ "$vm_new" != "$vm_old" ]; then
    echo "ERROR: VERMAGIC MISMATCH on $bn! old=[$vm_old] new=[$vm_new]"
    exit 1
  fi
done

if [ "$BUILD_FPSGO" = "1" ]; then
  ko="$BASE/fpsgo_73/mtk_fpsgo.ko"
  bn="mtk_fpsgo.ko"
  [ -f "$ko" ] || { echo "ERROR: missing built module $ko"; exit 1; }
  cp -f "$ko" "$OUT_KO_DIR/${bn}.unstripped"
  llvm-strip --strip-debug -o "$OUT_KO_DIR/$bn" "$ko"
  vm_new=$(llvm-strings "$OUT_KO_DIR/$bn" | sed -n 's/^vermagic=//p' | head -n 1)
  echo "  $bn (out-of-tree): new=$(stat -c %s "$OUT_KO_DIR/$bn")B"
  echo "    vermagic=[$vm_new]"
  if [ "$vm_new" != "$REF_VERMAGIC" ]; then
    echo "ERROR: VERMAGIC MISMATCH on $bn! expected=[$REF_VERMAGIC] new=[$vm_new]"
    exit 1
  fi
fi

# Strict Python ELF __versions CRC verifier
python3 - "$BASE/clean_vmlinux.symvers" << 'EOPY'
import glob, os, re, struct, subprocess, sys

out_dir = "/mnt/e/Xaga-6.12-Vendor/out/ko"
orig_dir = "/home/cafeslneko/work/xaga-73-stage/all"
symvers_path = sys.argv[1]

def read_versions(ko_path):
    # Find __versions section offset & size via llvm-readelf -S
    r = subprocess.run(["llvm-readelf", "-S", "-W", ko_path], capture_output=True, text=True, check=True)
    off = sz = None
    for line in r.stdout.splitlines():
        if " __versions " in line:
            parts = line.split("]")[1].split()
            # Name Type Address Off Size
            off = int(parts[3], 16)
            sz = int(parts[4], 16)
            break
    if off is None:
        return {}
    data = open(ko_path, "rb").read()[off:off+sz]
    res = {}
    # Each entry is 64 bytes: u64 crc (little endian) + 56-byte NUL-padded name
    for i in range(0, len(data), 64):
        chunk = data[i:i+64]
        if len(chunk) < 64:
            break
        crc = struct.unpack_from("<Q", chunk, 0)[0]
        name = chunk[8:].split(b"\x00", 1)[0].decode("ascii", "replace")
        if name:
            res[name] = crc
    return res

def read_exports(ko_path):
    r_sec = subprocess.run(["llvm-readelf", "-S", "-W", ko_path], capture_output=True, text=True, check=True)
    sec_offs = {}
    for line in r_sec.stdout.splitlines():
        m = re.match(r'^\s*\[\s*(\d+)\]\s+\S+\s+\S+\s+[0-9a-fA-F]+\s+([0-9a-fA-F]+)\s+([0-9a-fA-F]+)', line)
        if m:
            sec_offs[int(m.group(1))] = (int(m.group(2), 16), int(m.group(3), 16))
    r_sym = subprocess.run(["llvm-readelf", "-s", "-W", ko_path], capture_output=True, text=True, check=True)
    ko_data = None
    out = {}
    for line in r_sym.stdout.splitlines():
        if " __crc_" not in line:
            continue
        parts = line.split()
        if len(parts) < 8 or not parts[7].startswith("__crc_"):
            continue
        sym_name = parts[7][6:]
        val = int(parts[1], 16)
        ndx = parts[6]
        if ndx == "ABS":
            crc = val & 0xFFFFFFFF
        elif ndx.isdigit() and int(ndx) in sec_offs:
            off, sz = sec_offs[int(ndx)]
            if val + 4 <= sz:
                if ko_data is None:
                    ko_data = open(ko_path, "rb").read()
                crc = struct.unpack_from("<I", ko_data, off + val)[0]
            else:
                continue
        else:
            continue
        if crc != 0:
            out[sym_name] = crc
    return out

rebuilt_exports = {}
for ko in sorted(glob.glob(os.path.join(out_dir, "*.ko"))):
    rebuilt_exports.update(read_exports(ko))

ref_symvers = {}
if os.path.isfile(symvers_path):
    for line in open(symvers_path, encoding="ascii"):
        parts = line.rstrip("\n").split("\t")
        if len(parts) >= 2:
            ref_symvers[parts[1]] = int(parts[0], 16)

for new_ko in sorted(glob.glob(os.path.join(out_dir, "*.ko"))):
    bn = os.path.basename(new_ko)
    orig_ko = os.path.join(orig_dir, bn)
    v_new = read_versions(new_ko)
    v_old = read_versions(orig_ko) if os.path.isfile(orig_ko) else ref_symvers
    zeros = [k for k, v in v_new.items() if v == 0]
    mismatches = []
    for k, v in v_new.items():
        if k in rebuilt_exports:
            if v != rebuilt_exports[k]:
                mismatches.append((k, hex(rebuilt_exports[k]), hex(v)))
        elif k in v_old and v != v_old[k]:
            mismatches.append((k, hex(v_old[k]), hex(v)))
    print(f"  CRC CHECK {bn}: {len(v_new)} syms, zero_crc={len(zeros)}, mismatches={len(mismatches)}")
    if zeros:
        raise SystemExit(f"ERROR: zero CRC symbols in {bn}: {zeros[:10]}")
    if mismatches:
        raise SystemExit(f"ERROR: CRC mismatches in {bn}: {mismatches[:10]}")
print("CRC_VERIFY_ALL_PASSED")
EOPY

(cd "$OUT_KO_DIR" && sha256sum *.ko > SHA256SUMS.txt && cat SHA256SUMS.txt)
echo "ALL_MODULES_BUILT_OK"
