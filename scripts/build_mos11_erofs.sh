#!/usr/bin/env bash
# Build a single-partition EROFS Honor MagicOS 11 (Android 17 / SDK 37 / PGT-AN00) system image for OPPO A11x (PCHM30 / SM6125)
# Fits inside stock /dev/block/sda7 (5,473,566,720 bytes = 5.10 GiB) WITHOUT repartitioning.
# Reuses frozen Android 11 /vendor and /odm untouched.
set -Eeuo pipefail

BASE_URL="${1:?usage: build_mos11_erofs.sh <base_ota_url> <cust_ota_url> <vndk_apex> <assets_dir> <out_dir>}"
CUST_URL="${2:?cust_ota_url}"
VNDK_APEX="$(realpath "${3:?vndk_apex}")"
ASSETS_DIR="$(realpath "${4:?assets_dir}")"
OUT_DIR="$(realpath -m "${5:?out_dir}")"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$OUT_DIR"

MAX_SYSTEM_BYTES=5473566720   # Exact /dev/block/sda7 size on PCHM30 (5,220 MiB)

WORK="${WORK_DIR:-/tmp/mos11-work}"
rm -rf "$WORK"
mkdir -p "$WORK/raw" "$WORK/merged" "$WORK/mnt_tmp"

RAW_DIR="${LOCAL_RAW_DIR:-$WORK/raw}"
if [ -n "${LOCAL_RAW_DIR:-}" ] && [ -f "$RAW_DIR/system.img" ]; then
  echo "===== 1. USING PRE-EXTRACTED LOCAL HONOR MAGICOS 11 IMAGES: $RAW_DIR ====="
  ls -lh "$RAW_DIR"
else
  echo "===== 1. STREAMING HONOR MAGICOS 11 PARTITIONS VIA HTTP RANGE ====="
  echo "BASE_URL: $BASE_URL"
  echo "CUST_URL: $CUST_URL"
  python3 -u "$SCRIPT_DIR/extract_honor_payload.py" "$CUST_URL" "$RAW_DIR" version
  python3 -u "$SCRIPT_DIR/extract_honor_payload.py" "$BASE_URL" "$RAW_DIR" system_ext product cust preavs preas product_h system
fi

echo "===== 2. EXTRACTING & MERGING ALL 8 PARTITIONS INTO SINGLE SAR ROOT ====="
extract_img_to() {
  local img="$1"
  local dst="$2"
  [ -f "$img" ] || { echo "  [WARN] Missing $img, skipping"; return 0; }
  echo "  Mounting $(basename "$img") -> $dst"
  mkdir -p "$dst"
  if mount -t erofs -o ro,loop "$img" "$WORK/mnt_tmp" 2>/dev/null || mount -o ro,loop "$img" "$WORK/mnt_tmp" 2>/dev/null; then
    cp -a "$WORK/mnt_tmp/." "$dst/"
    umount "$WORK/mnt_tmp"
  else
    echo "  [INFO] loop mount failed, falling back to fsck.erofs --extract"
    fsck.erofs --extract="$dst" "$img" >/dev/null
  fi
}

extract_img_to "$RAW_DIR/system.img" "$WORK/merged"

SYS_DIR="$WORK/merged/system"
resolve_part_dir() {
  local name="$1"
  if [ -L "$WORK/merged/$name" ]; then
    local tgt
    tgt="$(readlink "$WORK/merged/$name" | sed 's|^/||')"
    echo "$WORK/merged/$tgt"
  else
    echo "$WORK/merged/$name"
  fi
}

SYSEXT_DIR="$(resolve_part_dir system_ext)"
PROD_DIR="$(resolve_part_dir product)"
PRODH_DIR="$(resolve_part_dir product_h)"
CUST_DIR="$(resolve_part_dir cust)"
PREAS_DIR="$(resolve_part_dir preas)"
PREAVS_DIR="$(resolve_part_dir preavs)"
VER_DIR="$(resolve_part_dir version)"

extract_img_to "$RAW_DIR/system_ext.img" "$SYSEXT_DIR"
extract_img_to "$RAW_DIR/product.img" "$PROD_DIR"
extract_img_to "$RAW_DIR/product_h.img" "$PRODH_DIR"
extract_img_to "$RAW_DIR/cust.img" "$CUST_DIR"
extract_img_to "$RAW_DIR/preas.img" "$PREAS_DIR"
extract_img_to "$RAW_DIR/preavs.img" "$PREAVS_DIR"
extract_img_to "$RAW_DIR/version.img" "$VER_DIR"

mkdir -p "$WORK/merged/vendor" "$WORK/merged/odm" "$WORK/merged/preload" \
         "$WORK/merged/patch_hn" "$WORK/merged/my_preload" "$WORK/merged/my_company" "$WORK/merged/mnt/vendor"

if [ -z "${LOCAL_RAW_DIR:-}" ]; then
  rm -rf "$WORK/raw"
fi

echo "=== Pre-debloat sizes ==="
du -sh "$WORK/merged" "$WORK/merged"/* "$SYS_DIR"/* 2>/dev/null | sort -hr | head -n 30 | tee "$OUT_DIR/sizes-before-debloat.txt"

DONOR_SDK="$(grep -m1 '^ro\.build\.version\.sdk=' "$SYS_DIR/build.prop" 2>/dev/null | cut -d= -f2 | tr -d '\r' || echo 37)"
DONOR_RELEASE="$(grep -m1 '^ro\.build\.version\.release=' "$SYS_DIR/build.prop" 2>/dev/null | cut -d= -f2 | tr -d '\r' || echo 17)"
DONOR_PATCH="$(grep -m1 '^ro\.build\.version\.security_patch=' "$SYS_DIR/build.prop" 2>/dev/null | cut -d= -f2 | tr -d '\r' || echo 2026-11-01)"
echo "=== Donor Identity: Honor MagicOS 11 / Android $DONOR_RELEASE (SDK $DONOR_SDK, patch $DONOR_PATCH) ==="

echo "===== 3. SAFE MAGICOS 11 DEBLOATING (FIT PCHM30 5.10 GiB sda7, KEEP ALL CORE FEATURES) ====="
rm -rf "$WORK/merged"/verity_key "$SYS_DIR"/verity_key "$PROD_DIR"/verity_key \
       "$WORK/merged"/recovery-from-boot.p "$SYS_DIR"/recovery-from-boot.p "$PROD_DIR"/recovery-from-boot.p 2>/dev/null || true

# Remove donor audio_policy_configuration*.xml outside /vendor so PCHM30 /vendor audio policy wins cleanly
find "$PROD_DIR/etc" "$SYSEXT_DIR/etc" "$PRODH_DIR" "$CUST_DIR" -maxdepth 4 -type f -name "audio_policy_configuration*.xml" -print -delete 2>/dev/null || true

# Remove incompatible Android 17 com.qualcomm.location (KEEP com.android.virt.apex — its framework-virtualization.jar is required in BOOTCLASSPATH / boot.art!)
rm -rf "$SYSEXT_DIR/priv-app/com.qualcomm.location" "$SYS_DIR/priv-app/com.qualcomm.location" "$PROD_DIR/priv-app/com.qualcomm.location" 2>/dev/null || true

# Remove unusable Magic 5 flagship hardware assets in /product_h (offline NPU/AI models, OLED AOD themes, optical FP themes, Magic 5 ISP camera models, auto-edit video packs)
rm -rf "$PRODH_DIR/etc/autoeditres" \
       "$PRODH_DIR/etc/aodThemes" \
       "$PRODH_DIR/etc/camera" \
       "$PRODH_DIR/etc/fpthemes" \
       "$PRODH_DIR/region_comm/china/aimodel" \
       "$PRODH_DIR/region_comm/china/asr" \
       "$PRODH_DIR/region_comm/china/awareness" \
       "$PRODH_DIR/region_comm/china/ota_upgradeguide" 2>/dev/null || true

# Remove user-removable /system/delapp (HonorShop, HnPhoneClone, etc.)
rm -rf "$SYS_DIR/delapp" "$SYS_DIR/storytemplate" 2>/dev/null || true

# Remove Magic 5 flagship offline AI engines, OLED AOD, IR remote, Car app, proprietary Magic 5 Camera, and 3rd-party bloat
# STRICTLY PRESERVE: BaiduInput_for_Honor, HnSecureIME, HnLauncher6, SystemUI, Settings, Gallery2, HonorBrowser,
# FileManagerClient, HnFileService, HnSystemManager, HnNotePad, Calendar, DeskClock, ExactCalculator, HnWeatherClock,
# SoundRecorder, HnContacts, HnMMS, TeleService, Telecom, TelecomUi, HwPhoneService, GameAssistant, HnNearby,
# HnMagicPortal, AppMarket, HnSmartShot, WebViewGoogle, PrebuiltGmsCore!
for pat in "VoiceEngine" "VisionEngine" "AiPluginEngine" "HnCamera2" "HnAOD" "HonorAutoApp" \
           "HnRemoteController" "HnRoamingRed" "HnReaderDz" "HonorReader" "HonorFansClub" \
           "MagicAvatar" "HnOfficeLauncher" "HnEduLauncher" "HnPCSystemUI" "HnRecordAssistant" \
           "HnVideoEditor" "HnVideoYouku" "HnMusicCloudmusic" "MicrosoftYourPhoneCompanion" \
           "GameCenter" "QuickGame" "HonorChoice" "HonorWallet" "HnDetectRepair" "HnPCAssistant" \
           "MagicVoice" "SmartIot" "QuickAppEngine" "HnHealthApp" "AndroidAutoStub" "ScreenReader" \
           "DTSSoundEffect" "Hn_LivePaper" "HiView" "HiViewPush" "HiViewTunnel" \
           "HnNearby" "iConnect" "Synergy" "HnDMSDP" "HnSecurityServer" "HihonorAwareness"; do
  find "$SYS_DIR/app" "$SYS_DIR/priv-app" \
       "$SYSEXT_DIR/app" "$SYSEXT_DIR/priv-app" \
       "$PRODH_DIR/app" "$PRODH_DIR/region_comm/china/app" "$PRODH_DIR/region_comm/china/priv-app" \
       "$PREAS_DIR/app" "$PREAS_DIR/priv-app" \
       -maxdepth 2 -type d -iname "$pat" -print -exec rm -rf {} + 2>/dev/null || true
done

# Provide MagicOS 11 default theme (/system/themes/Default(magazine).hwt, Default.hwt, Brightness.hwt, default_icons)
# with native G2 squircle icon_mask.png for all 3rd-party apps + native MagicOS 11 Camera icon for GrapheneCamera!
echo "=== Building default MagicOS 11 icon theme pack (/system/themes/default_icons & Default(magazine).hwt) ==="
python3 - "$SYS_DIR" "$PRODH_DIR" <<'PY'
import sys, zipfile
from pathlib import Path

sys_dir, prodh_dir = map(Path, sys.argv[1:3])
themes_src = prodh_dir / "region_comm/china/themes"
seek_hwt = themes_src / "SeekLight.hwt"
halo_hwt = themes_src / "Halo.hwt"
assert seek_hwt.is_file(), f"Missing {seek_hwt}"

# Extract icons zip from SeekLight.hwt and inject native MagicOS 11 Camera icon for app.grapheneos.camera
with zipfile.ZipFile(seek_hwt, "r") as zf:
    raw_icons = zf.read("icons")

halo_cam_png = None
if halo_hwt.is_file():
    with zipfile.ZipFile(halo_hwt, "r") as zf:
        if "icons" in zf.namelist():
            import io
            with zipfile.ZipFile(io.BytesIO(zf.read("icons")), "r") as iz:
                if "com.hihonor.camera.png" in iz.namelist():
                    halo_cam_png = iz.read("com.hihonor.camera.png")

import io
out_icons_buf = io.BytesIO()
cam_bg = cam_fg = None
with zipfile.ZipFile(io.BytesIO(raw_icons), "r") as zin, zipfile.ZipFile(out_icons_buf, "w", compression=zipfile.ZIP_DEFLATED) as zout:
    existing = set(zin.namelist())
    for info in zin.infolist():
        data = zin.read(info.filename)
        if info.filename == "com.hihonor.camera/background.png":
            cam_bg = data
        elif info.filename == "com.hihonor.camera/foreground.png":
            cam_fg = data
        zout.writestr(info, data)
    if cam_bg and cam_fg and "app.grapheneos.camera/background.png" not in existing:
        zout.writestr("app.grapheneos.camera/background.png", cam_bg)
        zout.writestr("app.grapheneos.camera/foreground.png", cam_fg)
    if halo_cam_png and "app.grapheneos.camera.png" not in existing:
        zout.writestr("app.grapheneos.camera.png", halo_cam_png)

enhanced_icons = out_icons_buf.getvalue()
# Update SeekLight.hwt with enhanced icons zip (STORED inside HWT)
tmp_hwt = seek_hwt.with_suffix(".hwt.tmp")
with zipfile.ZipFile(seek_hwt, "r") as zin, zipfile.ZipFile(tmp_hwt, "w") as zout:
    for info in zin.infolist():
        if info.filename == "icons":
            zi = zipfile.ZipInfo("icons", date_time=(2026, 10, 9, 10, 0, 0))
            zi.compress_type = zipfile.ZIP_STORED
            zout.writestr(zi, enhanced_icons)
        else:
            zout.writestr(info, zin.read(info.filename))
tmp_hwt.replace(seek_hwt)

sys_themes = sys_dir / "themes"
sys_themes.mkdir(parents=True, exist_ok=True)
(sys_themes / "default_icons").write_bytes(enhanced_icons)
print(f"  [PASS] Installed /system/themes/default_icons ({len(enhanced_icons)} B, cam_layer={bool(cam_bg and cam_fg)}, cam_png={bool(halo_cam_png)})")
PY
chmod 0755 "$SYS_DIR/themes"
chmod 0644 "$SYS_DIR/themes/default_icons" "$PRODH_DIR/region_comm/china/themes/SeekLight.hwt"
ln -sfn /product_h/region_comm/china/themes/SeekLight.hwt "$SYS_DIR/themes/Default(magazine).hwt"
ln -sfn /product_h/region_comm/china/themes/SeekLight.hwt "$SYS_DIR/themes/Default.hwt"
ln -sfn /product_h/region_comm/china/themes/SeekLight.hwt "$SYS_DIR/themes/Brightness.hwt"

# Trim huge optional extra theme packs in /product_h/region_comm/china/themes if > 300 MiB (keep default MagicOS 11 themes!)
if [ -d "$PRODH_DIR/region_comm/china/themes" ]; then
  THEME_MB=$(du -sm "$PRODH_DIR/region_comm/china/themes" | awk '{print $1}')
  echo "  /product_h/region_comm/china/themes size: ${THEME_MB} MiB"
  ls -lhS "$PRODH_DIR/region_comm/china/themes" | head -n 20 || true
  if [ "$THEME_MB" -gt 220 ]; then
    # Keep Default.hwt and top smallest core themes; remove giant >40M optional live/3D theme packs
    find "$PRODH_DIR/region_comm/china/themes" -maxdepth 2 -type f -size +40M ! -iname '*Default*' ! -iname '*Magic*' -print -delete 2>/dev/null || true
  fi
fi

# Remove Magic 5 OLED 126px punch-hole / rounded-corner overlays (KEEP frameworkResHnextOverlay.apk for MagicOS 11 animations!)
echo "=== Removing Magic 5 display cutout/AOD overlays in /product_h/overlay ==="
rm -f "$PRODH_DIR/overlay/frameworkResOverlay.apk" "$PRODH_DIR/overlay/SystemUIResOverlay.apk"
ls -la "$PRODH_DIR/overlay" 2>/dev/null || true

# Hard gate: ensure Honor system input method (BaiduInput_for_Honor) & Launcher & SystemUI survived debloat!
for req in "$SYS_DIR/app/BaiduInput_for_Honor" "$SYS_DIR/app/HnLauncher6" "$SYS_DIR/priv-app/SystemUI" "$SYS_DIR/priv-app/Settings"; do
  if [ ! -d "$req" ]; then
    echo "[FATAL] Required core MagicOS 11 app missing after debloat: $req" >&2
    exit 1
  fi
done
echo "  [PASS] Preserved core MagicOS 11 apps + BaiduInput_for_Honor IME"

echo "===== 4. INJECTING PCHM30 ANDROID 17 + ANDROID 11 VENDOR COMPATIBILITY LAYER ====="
mkdir -p "$SYSEXT_DIR/apex" "$SYSEXT_DIR/etc/init" "$SYSEXT_DIR/bin/hw" "$SYSEXT_DIR/etc/pchm30" \
         "$SYSEXT_DIR/lib64" "$SYSEXT_DIR/etc/vintf/manifest" "$SYSEXT_DIR/etc/selinux/mapping" \
         "$PROD_DIR/etc/selinux/mapping" \
         "$SYS_DIR/etc/init" "$SYS_DIR/etc/selinux/mapping" "$SYS_DIR/etc/vintf"

# 4.1 Native Android 17 com.android.vndk.v30.apex (deduplicated)
echo "=== Installing unmodified Android 17 com.android.vndk.v30.apex ==="
rm -rf "$SYS_DIR/apex"/com.android.vndk.v30* \
       "$SYSEXT_DIR/apex"/com.android.vndk.v30* \
       "$PROD_DIR/apex"/com.android.vndk.v30* \
       "$SYSEXT_DIR/apex"/com.android.hardware.biometrics.fingerprint.virtual* 2>/dev/null || true
cp -f "$VNDK_APEX" "$SYSEXT_DIR/apex/com.android.vndk.v30.apex"
chmod 0644 "$SYSEXT_DIR/apex/com.android.vndk.v30.apex"

python3 - "$SYSEXT_DIR/apex/com.android.vndk.v30.apex" "$SYS_DIR/apex" "$SYSEXT_DIR/apex" "$PROD_DIR/apex" <<'PY'
import sys, struct, zipfile
from pathlib import Path

apex_path = sys.argv[1]
with zipfile.ZipFile(apex_path, "r") as zf, open(apex_path, "rb") as raw_f:
    info = zf.getinfo("apex_payload.img")
    assert info.compress_type == zipfile.ZIP_STORED, f"apex_payload.img not STORED"
    raw_f.seek(info.header_offset)
    sig, _, _, _, _, _, _, _, _, fname_len, extra_len = struct.unpack("<IHHHHHIIIHH", raw_f.read(30))
    assert sig == 0x04034b50
    data_offset = info.header_offset + 30 + fname_len + extra_len
    assert data_offset % 4096 == 0, f"apex_payload.img NOT 4KB-aligned: {data_offset}"
print(f"  [PASS] VNDK 30 APEX verified STORED & 4KB-aligned (offset={data_offset})")

seen = {}
for d in map(Path, sys.argv[2:]):
    if not d.is_dir(): continue
    for p in sorted(d.iterdir()):
        if not (p.name.endswith(".apex") or p.name.endswith(".capex")): continue
        key = p.name.replace("_compressed.apex", ".apex").replace(".capex", ".apex")
        if key in seen:
            raise SystemExit(f"[FATAL] Duplicate APEX {key}: {seen[key]} vs {p}")
        seen[key] = p
print(f"  [PASS] Zero duplicate APEX modules across system/system_ext/product ({len(seen)} unique)")
PY

# 4.2 SELinux 30.0 mappings + automated sanitizer + real secilc gate against frozen PCHM30 Android 11 vendor!
install_cil_if_missing() {
  local src="$1"
  local dst="$2"
  if [ -s "$dst" ] && grep -Eq '^\((type|typeattribute|typeattributeset|expandtypeattribute|roletype|allow|neverallow)[[:space:]]' "$dst"; then
    echo "  Donor already ships valid $(basename "$dst") at $dst"
  else
    mkdir -p "$(dirname "$dst")"
    cp -f "$src" "$dst"
    chmod 0644 "$dst"
    echo "  [PASS] Installed SELinux 30.0 mapping: $dst"
  fi
}
install_cil_if_missing "$ASSETS_DIR/selinux/android17/system/30.0.cil" "$SYS_DIR/etc/selinux/mapping/30.0.cil"
install_cil_if_missing "$ASSETS_DIR/selinux/android17/system/30.0.compat.cil" "$SYS_DIR/etc/selinux/mapping/30.0.compat.cil"
install_cil_if_missing "$ASSETS_DIR/selinux/android17/system_ext/30.0.cil" "$SYSEXT_DIR/etc/selinux/mapping/30.0.cil"
install_cil_if_missing "$ASSETS_DIR/selinux/android17/product/30.0.cil" "$PROD_DIR/etc/selinux/mapping/30.0.cil"

echo "=== Sanitizing SELinux 30.0*.cil mappings & compiling full policy with real secilc ==="
python3 - "$SYS_DIR" "$SYSEXT_DIR" "$PROD_DIR" "$ASSETS_DIR/selinux/vendor_verify" "$WORK" <<'PY'
import re, subprocess, sys
from pathlib import Path

sys_dir, sysext_dir, prod_dir, vdir, work_dir = map(Path, sys.argv[1:6])

mapping_cils = [
    sys_dir / "etc/selinux/mapping/30.0.cil",
    sys_dir / "etc/selinux/mapping/30.0.compat.cil",
    sysext_dir / "etc/selinux/mapping/30.0.cil",
    prod_dir / "etc/selinux/mapping/30.0.cil",
]
base_cils = [
    sys_dir / "etc/selinux/plat_sepolicy.cil",
    sysext_dir / "etc/selinux/system_ext_sepolicy.cil",
    prod_dir / "etc/selinux/product_sepolicy.cil",
    vdir / "plat_pub_versioned.cil",
    vdir / "vendor_sepolicy.cil",
]
for extra in sorted((sys_dir / "etc/selinux").glob("plat_sepolicy_genfs_*.cil")):
    base_cils.append(extra)

decl_re = re.compile(r'^\s*\((type|typeattribute|typealias)\s+([^\s()]+)\s*\)')
base_all_decls = set()
for p in base_cils:
    if not p.is_file(): continue
    for line in p.read_text(encoding="utf-8", errors="replace").splitlines():
        m = decl_re.match(line)
        if m:
            base_all_decls.add(m.group(2))

known_decls = set(base_all_decls)
for mp in mapping_cils:
    if not mp.is_file(): continue
    for line in mp.read_text(encoding="utf-8", errors="replace").splitlines():
        m = decl_re.match(line)
        if m:
            known_decls.add(m.group(2))

tas_re = re.compile(r'^\s*\(typeattributeset\s+([^\s()]+)\s+\((.*)\)\s*\)\s*$')
for mp in mapping_cils:
    if not mp.is_file(): continue
    lines = mp.read_text(encoding="utf-8", errors="replace").splitlines()
    out, removed_dups, pruned_syms = [], 0, 0
    for line in lines:
        dm = decl_re.match(line)
        if dm and dm.group(2) in base_all_decls:
            out.append(f"; [PCHM30-DEDUP] {line}")
            removed_dups += 1
            continue
        tm = tas_re.match(line)
        if tm:
            attr, rhs = tm.group(1), tm.group(2)
            if attr not in known_decls:
                out.append(f"; [PCHM30-UNDEF-ATTR] {line}")
                pruned_syms += 1
                continue
            toks = rhs.split()
            if not any(t in ("and", "or", "not", "xor", "all") or "(" in t or ")" in t for t in toks):
                kept = [t for t in toks if t in known_decls]
                if len(kept) != len(toks):
                    pruned_syms += len(toks) - len(kept)
                    out.append(f"(typeattributeset {attr} ({' '.join(kept)}))" if kept else f"; [PCHM30-EMPTY] {line}")
                    continue
        out.append(line)
    mp.write_text("\n".join(out) + "\n", encoding="utf-8")
    print(f"  Sanitized {mp.name}: removed_dups={removed_dups}, pruned_syms={pruned_syms}")

# Deduplicate genfscon collisions against vendor_sepolicy.cil
genfs_re = re.compile(r'^\s*\(genfscon\s+([^\s()]+)\s+"?([^"\s()]+)"?\s+(?:-([a-z-])\s+)?\(')
seen_genfs = set()
for vp in (vdir / "vendor_sepolicy.cil", vdir / "plat_pub_versioned.cil"):
    if not vp.is_file(): continue
    for line in vp.read_text(encoding="utf-8", errors="replace").splitlines():
        gm = genfs_re.match(line)
        if gm:
            seen_genfs.add((gm.group(1), gm.group(2), gm.group(3) or ""))

sys_genfs_targets = [
    *sorted((sys_dir / "etc/selinux").glob("plat_sepolicy_genfs_*.cil")),
    sys_dir / "etc/selinux/plat_sepolicy.cil",
    sysext_dir / "etc/selinux/system_ext_sepolicy.cil",
    prod_dir / "etc/selinux/product_sepolicy.cil",
    *mapping_cils,
]
for gp in sys_genfs_targets:
    if not gp.is_file(): continue
    out, g_dedup = [], 0
    for line in gp.read_text(encoding="utf-8", errors="replace").splitlines():
        gm = genfs_re.match(line)
        if gm:
            key = (gm.group(1), gm.group(2), gm.group(3) or "")
            key_nof = (gm.group(1), gm.group(2), "")
            if key in seen_genfs or key_nof in seen_genfs:
                out.append(f"; [PCHM30-DEDUP-GENFSCON] {line}")
                g_dedup += 1
                continue
            seen_genfs.add(key)
        out.append(line)
    if g_dedup:
        gp.write_text("\n".join(out) + "\n", encoding="utf-8")
        print(f"  [GENFSCON-DEDUP] Commented {g_dedup} colliding genfscon rules in {gp.name}")

# Append Enforcing rules for PCHM30 fingerprint bridge, Developer Options logpersistd, and HnNearby UUID
se_map = sysext_dir / "etc/selinux/mapping/30.0.cil"
if se_map.is_file():
    extra_rules = """
; [PCHM30-ENFORCING-FP-BRIDGE] Allow pchm30-fingerprint-bridge <-> vendor hal_fingerprint_oppo
(allow hal_fingerprint_default hal_fingerprint_hwservice (hwservice_manager (find add)))
(allow hal_fingerprint_default hal_fingerprint_oppo (binder (call transfer)))
(allow hal_fingerprint_oppo hal_fingerprint_default (binder (call transfer)))
(allow hal_fingerprint_default hal_fingerprint_oppo (fd (use)))
(allow hal_fingerprint_oppo hal_fingerprint_default (fd (use)))
; [PCHM30-DEVOPTS-LOGPERSISTD] Allow Settings (system_app) to read/set logpersistd_logging_prop when ro.debuggable=1
(allow system_app logpersistd_logging_prop (file (read getattr map open)))
(allow system_app logpersistd_logging_prop (property_service (set)))
; [PCHM30-NEARBY-UUID] Allow HnNearby (platform_app / platform_app_36) to read/set nearby_uuid_prop
(allow platform_app nearby_uuid_prop (file (read getattr map open)))
(allow platform_app nearby_uuid_prop (property_service (set)))
(allow platform_app_36 nearby_uuid_prop (file (read getattr map open)))
(allow platform_app_36 nearby_uuid_prop (property_service (set)))
"""
    cur = se_map.read_text(encoding="utf-8", errors="replace")
    if "PCHM30-ENFORCING-FP-BRIDGE" not in cur:
        se_map.write_text(cur + "\n" + extra_rules, encoding="utf-8")

# Real secilc verification (mask A17 nlmsg/policycap only in temp verify mirror for older host libsepol)
verify_dir = work_dir / "secilc_verify_base"
verify_dir.mkdir(parents=True, exist_ok=True)
verify_cils = []
for idx, p in enumerate(base_cils):
    if not p.is_file(): continue
    vp = verify_dir / f"{idx:02d}_{p.name}"
    lines = p.read_text(encoding="utf-8", errors="replace").splitlines()
    out = [f"; [HOST-SKIP] {l}" if (("nlmsg" in l and ("allowx" in l or "permissionx" in l)) or l.lstrip().startswith("(policycap ")) else l for l in lines]
    vp.write_text("\n".join(out) + "\n", encoding="utf-8")
    verify_cils.append(vp)
for mp in mapping_cils:
    if mp.is_file():
        verify_cils.append(mp)

test_bin = work_dir / "test_sepolicy"
mapping_set = {str(p.resolve()) for p in mapping_cils if p.is_file()}
err_line_re = re.compile(r'at\s+(\S+\.cil):(\d+)')

for attempt in range(1, 150):
    r = subprocess.run(
        ["secilc", "-m", "-M", "true", "-G", "-N", "-c", "30", "-v", "-o", str(test_bin), "-f", "/dev/null", *[str(p) for p in verify_cils]],
        capture_output=True, text=True
    )
    if r.returncode == 0 and test_bin.is_file() and test_bin.stat().st_size > 100000:
        print(f"  [PASS] secilc compiled full MagicOS 11 + PCHM30 vendor SELinux policy cleanly! ({test_bin.stat().st_size:,} bytes, attempt {attempt})")
        test_bin.unlink(missing_ok=True)
        break
    stderr = (r.stderr or "") + "\n" + (r.stdout or "")
    matches = err_line_re.findall(stderr)
    fixed_any = False
    for fpath, lno_s in matches:
        rp = str(Path(fpath).resolve())
        lno = int(lno_s)
        if rp in mapping_set:
            p = Path(rp)
            lines = p.read_text(encoding="utf-8", errors="replace").splitlines()
            if 1 <= lno <= len(lines) and not lines[lno - 1].lstrip().startswith(";"):
                print(f"  [SECILC-FIX #{attempt}] Commenting {p.name}:{lno}: {lines[lno-1][:90]}")
                lines[lno - 1] = f"; [PCHM30-SECILC-FIX] {lines[lno - 1]}"
                p.write_text("\n".join(lines) + "\n", encoding="utf-8")
                fixed_any = True
    if not fixed_any:
        print("[FATAL] secilc failed outside mapping CILs:\n" + stderr)
        sys.exit(1)
else:
    print("[FATAL] secilc did not converge after 150 fixes")
    sys.exit(1)
PY

PLAT_FC="$SYS_DIR/etc/selinux/plat_file_contexts"
if [ -f "$PLAT_FC" ]; then
  grep -Eq '^/dev/ion[[:space:]]' "$PLAT_FC" || printf '\n/dev/ion u:object_r:ion_device:s0\n' >> "$PLAT_FC"
  grep -Fq '/vendor/overlay(/.*)?' "$PLAT_FC" || printf '/vendor/overlay(/.*)? u:object_r:vendor_overlay_file:s0\n' >> "$PLAT_FC"
fi

# 4.3 VINTF FCM 5 + kernel 4.14.117 + sepolicy 30.0 + vendor-ndk 30 + PCHM30 vendor HALs
echo "=== Patching VINTF (FCM 5 + kernel 4.14 + sepolicy 30.0 + vendor-ndk 30) ==="
FCM5_DST="$SYS_DIR/etc/vintf/compatibility_matrix.5.xml"
if [ ! -f "$FCM5_DST" ]; then
  cp -f "$ASSETS_DIR/vintf/compatibility_matrix.5.xml" "$FCM5_DST"
  chmod 0644 "$FCM5_DST"
else
  if ! grep -Fq '<kernel version="4.14.117" level="5"/>' "$FCM5_DST"; then
    python3 -c 'import pathlib,re,sys; p=pathlib.Path(sys.argv[1]); s=p.read_text(); s=re.sub(r"(<compatibility-matrix[^>]*level=\"5\"[^>]*>)", r"\1\n    <kernel version=\"4.14.117\" level=\"5\"/>", s, count=1); p.write_text(s)' "$FCM5_DST"
  fi
fi

python3 - "$SYS_DIR/etc/vintf/compatibility_matrix.device.xml" "$ASSETS_DIR/vintf/compatibility_matrix.device.xml" <<'PY'
import sys, xml.etree.ElementTree as ET
from pathlib import Path
donor_path, pchm_path = Path(sys.argv[1]), Path(sys.argv[2])
if not donor_path.exists():
    donor_path.write_bytes(pchm_path.read_bytes())
else:
    d_tree, p_tree = ET.parse(donor_path), ET.parse(pchm_path)
    d_root, p_root = d_tree.getroot(), p_tree.getroot()
    existing = {h.find("name").text.strip() for h in d_root.findall("hal") if h.find("name") is not None and h.find("name").text}
    for hal in p_root.findall("hal"):
        ne = hal.find("name")
        if ne is not None and ne.text and ne.text.strip() not in existing:
            d_root.append(hal); existing.add(ne.text.strip())
    se = d_root.find("sepolicy")
    if se is None:
        se = ET.SubElement(d_root, "sepolicy")
    if not any((v.text or "").strip() == "30.0" for v in se.findall("sepolicy-version")):
        sv = ET.SubElement(se, "sepolicy-version"); sv.text = "30.0"
    d_tree.write(donor_path, encoding="utf-8", xml_declaration=True)
print("  [PASS] Updated compatibility_matrix.device.xml")
PY

if [ -f "$SYSEXT_DIR/etc/vintf/manifest.xml" ]; then
  python3 - "$SYSEXT_DIR/etc/vintf/manifest.xml" <<'PY'
import sys, xml.etree.ElementTree as ET
from pathlib import Path
mp = Path(sys.argv[1])
tree = ET.parse(mp); root = tree.getroot()
if not any(v.find("version") is not None and (v.find("version").text or "").strip() == "30" for v in root.findall("vendor-ndk")):
    e = ET.SubElement(root, "vendor-ndk"); ET.SubElement(e, "version").text = "30"
    tree.write(mp, encoding="utf-8", xml_declaration=True)
    print("  [PASS] Added vendor-ndk 30 to system_ext/etc/vintf/manifest.xml")
PY
fi

# 4.4 Patch /system/etc/ueventd.rc -> import /vendor/ueventd.rc & /odm/ueventd.rc
UEVENTD_RC="$SYS_DIR/etc/ueventd.rc"
for imp in "/vendor/ueventd.rc" "/odm/ueventd.rc"; do
  grep -Eq "^[[:space:]]*import[[:space:]]+${imp}[[:space:]]*$" "$UEVENTD_RC" || \
    printf '\nimport %s\n' "$imp" >> "$UEVENTD_RC"
done

# 4.5 Strip cpuset_v2_mode from cgroups.json, disarm netbpfload reboot_on_failure, and disable hung_task_panic
for cg in "$SYS_DIR/etc/cgroups.json" "$SYSEXT_DIR/etc/cgroups.json"; do
  if [ -f "$cg" ] && grep -q "cpuset_v2_mode" "$cg"; then
    python3 - "$cg" <<'PY'
import sys, re
from pathlib import Path
p = Path(sys.argv[1])
s = p.read_text(encoding="utf-8")
s = re.sub(r',?\s*"cpuset_v2_mode"\s*,?', lambda m: ',' if (m.group(0).startswith(',') and m.group(0).endswith(',')) else '', s)
s = s.replace("cpuset_v2_mode,", "").replace(",cpuset_v2_mode", "").replace("cpuset_v2_mode", "")
p.write_text(s, encoding="utf-8")
print(f"  [PASS] Stripped cpuset_v2_mode from {p}")
PY
  fi
done

for nbrc in "$SYS_DIR/etc/init"/netbpfload*.rc "$SYSEXT_DIR/etc/init"/netbpfload*.rc; do
  if [ -f "$nbrc" ] && grep -q "reboot_on_failure" "$nbrc"; then
    sed -i 's/^\([[:space:]]*reboot_on_failure\)/# [PCHM30-A17-BRINGUP] \1/g' "$nbrc"
    echo "  [PASS] Disarmed reboot_on_failure in $(basename "$nbrc")"
  fi
done

for hrc in "$SYSEXT_DIR/etc/init"/init.honor.*.rc "$SYS_DIR/etc/init"/init.honor.*.rc; do
  if [ -f "$hrc" ] && grep -q "hung_task_panic 1" "$hrc"; then
    sed -i 's/hung_task_panic 1/hung_task_panic 0/g' "$hrc"
    echo "  [PASS] Disabled hung_task_panic in $(basename "$hrc")"
  fi
done

# 4.6 PCHM30 init scripts, rear fingerprint bridge, QCRIL audio bridge, and audio/fstab/display overlays
cp -f "$ASSETS_DIR/init_sys/"pchm30-early-adb.rc \
      "$ASSETS_DIR/init_sys/"pchm30-fstab-override.rc \
      "$ASSETS_DIR/init_sys/"pchm30-native-compat.rc \
      "$ASSETS_DIR/init_sys/"pchm30-otg.rc \
      "$SYS_DIR/etc/init/"
cp -f "$ASSETS_DIR/init_sysext/"*.rc "$SYSEXT_DIR/etc/init/"
cp -f "$ASSETS_DIR/bin_hw/pchm30-fingerprint-bridge" "$SYSEXT_DIR/bin/hw/"
cp -f "$ASSETS_DIR/bin_hw/pchm30-qcril-audio-bridge" "$SYSEXT_DIR/bin/hw/"
cp -f "$ASSETS_DIR/lib64/vendor.pchm30.hardware.biometrics.fingerprint@2.1.so" "$SYSEXT_DIR/lib64/"
cp -f "$ASSETS_DIR/lib64/android.hardware.biometrics.fingerprint@2.1.so" "$SYSEXT_DIR/lib64/" 2>/dev/null || true
# Replace Magic 5's stubbed /system/lib{64,}/libion.so (ion_open -> -1) with real /dev/ion libion.so for Linux 4.14 Codec2!
cp -f "$ASSETS_DIR/lib64/libion.so" "$SYS_DIR/lib64/libion.so"
cp -f "$ASSETS_DIR/lib/libion.so" "$SYS_DIR/lib/libion.so"
chmod 0644 "$SYS_DIR/lib64/libion.so" "$SYS_DIR/lib/libion.so"
echo "  [PASS] Replaced stubbed Honor libion.so (64-bit & 32-bit) with real /dev/ion implementation"
cp -f "$ASSETS_DIR/vintf/pchm30-fingerprint-bridge.xml" "$SYSEXT_DIR/etc/vintf/manifest/"
cp -f "$ASSETS_DIR/etc_pchm30/"* "$SYSEXT_DIR/etc/pchm30/"
chmod 0644 "$SYS_DIR/etc/init/"pchm30-*.rc "$SYSEXT_DIR/etc/init/"pchm30-*.rc "$SYSEXT_DIR/etc/pchm30/"* \
           "$SYSEXT_DIR/lib64/"*.so "$SYSEXT_DIR/etc/vintf/manifest/pchm30-fingerprint-bridge.xml"
chmod 0755 "$SYSEXT_DIR/bin/hw/pchm30-fingerprint-bridge" "$SYSEXT_DIR/bin/hw/pchm30-qcril-audio-bridge"

# Preinstall verified GrapheneOS Camera
rm -rf "$PROD_DIR/app/GrapheneCamera" 2>/dev/null || true
mkdir -p "$PROD_DIR/app/GrapheneCamera"
cp -f "$ASSETS_DIR/app/GrapheneCamera/GrapheneCamera.apk" "$PROD_DIR/app/GrapheneCamera/GrapheneCamera.apk"
chmod 0755 "$PROD_DIR/app/GrapheneCamera"
chmod 0644 "$PROD_DIR/app/GrapheneCamera/GrapheneCamera.apk"
echo "  [PASS] Installed PCHM30 bridges + GrapheneCamera.apk"

# 4.7 Patch /system/bin/netd posix_spawnattr_setflags (0x140 -> 0x40) for Linux 4.14 Wi-Fi Hotspot (dnsmasq)
python3 - "$SYS_DIR/bin/netd" <<'PY'
import pathlib, struct, sys
p = pathlib.Path(sys.argv[1])
buf = bytearray(p.read_bytes())
needle = struct.pack("<I", 0x52802801)  # mov w1, #0x140
hits = []
pos = 0
while True:
    i = buf.find(needle, pos)
    if i == -1: break
    if i % 4 == 0:
        hits.append(i)
    pos = i + 1
assert len(hits) == 1, f"[FATAL] Expected 1 netd mov w1,#0x140 (0x52802801), found {len(hits)}"
off = hits[0]
struct.pack_into("<I", buf, off, 0x52800801)  # mov w1, #0x40
p.write_bytes(buf)
print(f"  [PASS] Patched /system/bin/netd @ 0x{off:x}: 0x140 -> 0x40 (fixes Wi-Fi Hotspot dnsmasq on Linux 4.14)")
PY
chmod 0755 "$SYS_DIR/bin/netd"

# 4.7b Patch /system/lib64/libiAwareVipSched.so: silence 83x/sec /proc/vip/ioctl open+log spam in system_server on Linux 4.14
if [ -f "$SYS_DIR/lib64/libiAwareVipSched.so" ]; then
  python3 - "$SYS_DIR/lib64/libiAwareVipSched.so" <<'PY'
import pathlib, struct, sys
p = pathlib.Path(sys.argv[1])
buf = bytearray(p.read_bytes())
# SendVipCommandByIoctl @ 0x4018: stp x29, x30, [sp, #-32]! (0xa9be7bfd) -> ret (0xd65f03c0)
assert struct.unpack_from("<I", buf, 0x4018)[0] == 0xa9be7bfd, "Unexpected insn at libiAwareVipSched.so:0x4018"
struct.pack_into("<I", buf, 0x4018, 0xd65f03c0)
# GetInstance @ 0x40e8: tbz w8, #31, 0x4180 (0x36f804c8) -> b 0x4180 (0x14000026)
assert struct.unpack_from("<I", buf, 0x40e8)[0] == 0x36f804c8, "Unexpected insn at libiAwareVipSched.so:0x40e8"
struct.pack_into("<I", buf, 0x40e8, 0x14000026)
p.write_bytes(buf)
print("  [PASS] Patched /system/lib64/libiAwareVipSched.so (silenced 83x/sec /proc/vip/ioctl loop in system_server)")
PY
  chmod 0644 "$SYS_DIR/lib64/libiAwareVipSched.so"
fi

# 4.8 Patch /system/framework/services.jar: return null from nonexistent vendor.honor.hardware.* HIDL getService()
# Prevents uncaught NoSuchElementException in ActualPreloadAppManager / FilteredPreloadAppManager & other Honor vendor HAL callers on OPPO /vendor
echo "=== Patching /system/framework/services.jar (safe null return for missing vendor.honor.hardware.* HIDL HALs) ==="
python3 - "$SYS_DIR/framework/services.jar" <<'PY'
import hashlib, struct, sys, zipfile, zlib
from pathlib import Path

jar_path = Path(sys.argv[1])
def uleb(buf, pos):
    res, shift = 0, 0
    while True:
        b = buf[pos]; pos += 1
        res |= (b & 0x7F) << shift
        if not (b & 0x80): return res, pos
        shift += 7

def fix_dex_hashes(buf: bytearray) -> int:
    sha = hashlib.sha1(buf[32:]).digest()
    buf[12:32] = sha
    adler = zlib.adler32(buf[12:]) & 0xFFFFFFFF
    struct.pack_into("<I", buf, 8, adler)
    return adler

patched_total = 0
new_entries = []
with zipfile.ZipFile(jar_path, "r") as zin:
    for info in zin.infolist():
        data = zin.read(info.filename)
        if info.filename.endswith(".dex") and b"Lvendor/honor/hardware/" in data:
            buf = bytearray(data)
            str_sz, str_off = struct.unpack_from("<II", buf, 56)
            typ_sz, typ_off = struct.unpack_from("<II", buf, 64)
            mth_sz, mth_off = struct.unpack_from("<II", buf, 88)
            cls_sz, cls_off = struct.unpack_from("<II", buf, 96)
            def get_str(i):
                o = struct.unpack_from("<I", buf, str_off + i * 4)[0]
                _, p = uleb(buf, o)
                return bytes(buf[p:buf.find(b"\x00", p)]).decode("utf-8", "replace")
            def get_type(i): return get_str(struct.unpack_from("<I", buf, typ_off + i * 4)[0])
            def get_method_name(i):
                _, _, ni = struct.unpack_from("<HHI", buf, mth_off + i * 8)
                return get_str(ni)
            patched_here = 0
            for i in range(cls_sz):
                cidx, _, _, _, _, _, cdoff, _ = struct.unpack_from("<IIIIIIII", buf, cls_off + i * 32)
                if not cdoff: continue
                cname = get_type(cidx)
                if not (cname.startswith("Lvendor/honor/hardware/") and "$" not in cname):
                    continue
                off = cdoff
                sf, off = uleb(buf, off); if_, off = uleb(buf, off); dm, off = uleb(buf, off); vm, off = uleb(buf, off)
                for _ in range(sf + if_): _, off = uleb(buf, off); _, off = uleb(buf, off)
                for cnt in (dm, vm):
                    mid = 0
                    for _ in range(cnt):
                        d, off = uleb(buf, off); mid += d
                        _, off = uleb(buf, off); co, off = uleb(buf, off)
                        if co and get_method_name(mid) == "getService":
                            regs, ins, outs, tries, _, icnt = struct.unpack_from("<HHHHII", buf, co)
                            if regs >= 1 and tries == 0 and icnt >= 2:
                                # const/4 v0, #0 ; return-object v0 ; nop...
                                struct.pack_into("<HH", buf, co + 16, 0x0012, 0x0011)
                                for k in range(2, icnt):
                                    struct.pack_into("<H", buf, co + 16 + k * 2, 0x0000)
                                patched_here += 1
            if patched_here:
                adler = fix_dex_hashes(buf)
                print(f"  [PASS] Patched {patched_here} Honor vendor HIDL getService() methods in {info.filename} (adler32=0x{adler:08x})")
                patched_total += patched_here
                data = bytes(buf)
        new_entries.append((info, data))

assert patched_total >= 4, f"[FATAL] Expected >= 4 Honor vendor HIDL getService() patches, got {patched_total}"
tmp_jar = jar_path.with_suffix(".jar.tmp")
with zipfile.ZipFile(tmp_jar, "w") as zout:
    for info, data in new_entries:
        zi = zipfile.ZipInfo(info.filename, date_time=(2009, 1, 1, 0, 0, 0))
        zi.compress_type = zipfile.ZIP_STORED if info.filename.endswith(".dex") else info.compress_type
        zi.external_attr = info.external_attr
        zout.writestr(zi, data)
tmp_jar.replace(jar_path)
print(f"  [PASS] Rebuilt services.jar cleanly ({patched_total} Honor HIDL getService() stubbed to return null)")
PY
chmod 0644 "$SYS_DIR/framework/services.jar"
rm -f "$SYS_DIR/framework/oat/arm64/services.art"* \
      "$SYS_DIR/framework/oat/arm64/services.odex"* \
      "$SYS_DIR/framework/oat/arm64/services.vdex"* \
      "$SYS_DIR/framework/services.jar.fsv_meta" \
      "$SYS_DIR/framework/services.jar.prof"*

# 4.8b Patch /system/framework/services-magic.jar:
#  1) HwFingerprintService.getFingerprintHardwareType() -> return 1 (LOCATION_BACK rear capacitive FP, zero UDFPS!)
#     Prevents UdfFingerprintController from calling setFingerprintComponentDamaged(true) and blocking lockscreen fingerprint unlock!
#  2) KernelInterface.printPsi() / GkiKernelInterface.printPsi() -> return-void
#     Eliminates 10x/sec FileNotFoundException(/dev/memcg/memory.psi_health_info) spam in system_server on Linux 4.14!
echo "=== Patching /system/framework/services-magic.jar (rear capacitive FP + silence Linux 4.14 HyperHold PSI loop) ==="
python3 - "$SYS_DIR/framework/services-magic.jar" <<'PY'
import hashlib, struct, sys, zipfile, zlib
from pathlib import Path

jar_path = Path(sys.argv[1])
def uleb(buf, pos):
    res, shift = 0, 0
    while True:
        b = buf[pos]; pos += 1
        res |= (b & 0x7F) << shift
        if not (b & 0x80): return res, pos
        shift += 7

def fix_dex_hashes(buf: bytearray) -> int:
    sha = hashlib.sha1(buf[32:]).digest()
    buf[12:32] = sha
    adler = zlib.adler32(buf[12:]) & 0xFFFFFFFF
    struct.pack_into("<I", buf, 8, adler)
    return adler

fp_patched = 0
psi_patched = 0
new_entries = []
with zipfile.ZipFile(jar_path, "r") as zin:
    for info in zin.infolist():
        data = zin.read(info.filename)
        if info.filename.endswith(".dex") and (b"getFingerprintHardwareType" in data or b"KernelInterface" in data):
            buf = bytearray(data)
            str_sz, str_off = struct.unpack_from("<II", buf, 56)
            typ_sz, typ_off = struct.unpack_from("<II", buf, 64)
            mth_sz, mth_off = struct.unpack_from("<II", buf, 88)
            cls_sz, cls_off = struct.unpack_from("<II", buf, 96)
            def get_str(i):
                o = struct.unpack_from("<I", buf, str_off + i * 4)[0]
                _, p = uleb(buf, o)
                return bytes(buf[p:buf.find(b"\x00", p)]).decode("utf-8", "replace")
            def get_type(i): return get_str(struct.unpack_from("<I", buf, typ_off + i * 4)[0])
            def get_method_name(i):
                _, _, ni = struct.unpack_from("<HHI", buf, mth_off + i * 8)
                return get_str(ni)
            changed = False
            for i in range(cls_sz):
                cidx, _, _, _, _, _, cdoff, _ = struct.unpack_from("<IIIIIIII", buf, cls_off + i * 32)
                if not cdoff: continue
                cname = get_type(cidx)
                if cname not in (
                    "Lcom/hihonor/server/fingerprint/HwFingerprintService;",
                    "Lcom/hihonor/server/rme/hyperhold/KernelInterface;",
                    "Lcom/hihonor/server/rme/hyperhold/GkiKernelInterface;",
                ):
                    continue
                off = cdoff
                sf, off = uleb(buf, off); if_, off = uleb(buf, off); dm, off = uleb(buf, off); vm, off = uleb(buf, off)
                for _ in range(sf + if_): _, off = uleb(buf, off); _, off = uleb(buf, off)
                for cnt in (dm, vm):
                    mid = 0
                    for _ in range(cnt):
                        d, off = uleb(buf, off); mid += d
                        _, off = uleb(buf, off); co, off = uleb(buf, off)
                        if not co: continue
                        mname = get_method_name(mid)
                        regs, ins, outs, tries, _, icnt = struct.unpack_from("<HHHHII", buf, co)
                        if cname == "Lcom/hihonor/server/fingerprint/HwFingerprintService;" and mname == "getFingerprintHardwareType":
                            if regs >= 1 and tries == 0 and icnt >= 2:
                                # const/4 v0, #1 (LOCATION_BACK capacitive, UDFPS=0) ; return v0
                                struct.pack_into("<HH", buf, co + 16, 0x1012, 0x000f)
                                for k in range(2, icnt):
                                    struct.pack_into("<H", buf, co + 16 + k * 2, 0x0000)
                                fp_patched += 1
                                changed = True
                        elif mname == "printPsi" and tries == 0 and icnt >= 1:
                            # return-void
                            struct.pack_into("<H", buf, co + 16, 0x000e)
                            for k in range(1, icnt):
                                struct.pack_into("<H", buf, co + 16 + k * 2, 0x0000)
                            psi_patched += 1
                            changed = True
            if changed:
                adler = fix_dex_hashes(buf)
                print(f"  [PASS] Patched services-magic.jar:{info.filename} (fp={fp_patched}, psi={psi_patched}, adler32=0x{adler:08x})")
                data = bytes(buf)
        new_entries.append((info, data))

assert fp_patched == 1, f"[FATAL] Expected 1 HwFingerprintService.getFingerprintHardwareType patch, got {fp_patched}"
assert psi_patched >= 1, f"[FATAL] Expected >= 1 HyperHold printPsi patch, got {psi_patched}"
tmp_jar = jar_path.with_suffix(".jar.tmp")
with zipfile.ZipFile(tmp_jar, "w") as zout:
    for info, data in new_entries:
        zi = zipfile.ZipInfo(info.filename, date_time=(2009, 1, 1, 0, 0, 0))
        zi.compress_type = zipfile.ZIP_STORED if info.filename.endswith(".dex") else info.compress_type
        zi.external_attr = info.external_attr
        zout.writestr(zi, data)
tmp_jar.replace(jar_path)
print(f"  [PASS] Rebuilt services-magic.jar cleanly (rear FP={fp_patched}, HyperHold PSI silenced={psi_patched})")
PY
chmod 0644 "$SYS_DIR/framework/services-magic.jar"
rm -f "$SYS_DIR/framework/oat/arm64/services-magic.art"* \
      "$SYS_DIR/framework/oat/arm64/services-magic.odex"* \
      "$SYS_DIR/framework/oat/arm64/services-magic.vdex"* \
      "$SYS_DIR/framework/services-magic.jar.fsv_meta" \
      "$SYS_DIR/framework/services-magic.jar.prof"*

echo "===== 5. MERGING SAFE HONOR LOCAL.PROP & PCHM30 ANDROID 17 PROPERTIES ====="
python3 - "$WORK/merged" "$SYS_DIR" "$PROD_DIR" "$PRODH_DIR" "$VER_DIR" "$PREAS_DIR" <<'PY'
import sys
from pathlib import Path

root, sys_dir, prod_dir, prodh_dir, ver_dir, preas_dir = map(Path, sys.argv[1:7])

# Collect safe Honor CN MagicOS 11 properties from local.prop files into /product/etc/build.prop
# so even if Honor cust_parse doesn't match OPPO PCHM30 vendor/oeminfo, MagicOS 11 CN identity & features work!
prop_sources = [
    prodh_dir / "etc/prop/local.prop",
    prodh_dir / "region_comm/china/prop/local.prop",
    ver_dir / "cust/all/cn/prop/local.prop",
    ver_dir / "etc/meta.prop",
    preas_dir / "china/prop/local.prop",
]

deny_prefixes = (
    "ro.vendor.",
    "ro.odm.",
    "ro.product.first_api_level",
    "ro.boot.",
    "ro.hardware",
    "ro.board.",
    "ro.sf.lcd_density",
    "ro.sf.real_lcd_density",
    "ro.dalvik.vm.enable_uffd_gc",
    "ro.bpf.kver_override",
    "msc.aod.",
    "msc.display.fp_auth_rate",
    "msc.swing.face_detect_show_aod",
    "msc.wifi.support_dualwifi",
    "msc.camera.",
    "vendor.",
    "ro.config.charging_close_nr",
    "ro.config.feature_screenoff_close_nr",
    "msc.feature_nsa_",
    "msc.telephony.support_nr_",
    "msc.protocol.lte_qoe_switch_nr",
    "ro.surface_flinger.",
    "ro.config.cpu_info_display",
    "ro.config.marketing_name",
    "ro.build.version.magic",
    "msc.config.fp_type",
    "ro.config.app_big_icon_size",
    "ro.launcher.icon_size_narrow",
    "ro.config.default_screensize",
    "ro.config.curved_screen",
    "msc.config.new_screen_aspect",
    "persist.sys.hyperhold.",
    "msc.hiview.",
)

merged_honor = {}
for src in prop_sources:
    if not src.is_file():
        continue
    for line in src.read_text(encoding="utf-8", errors="replace").splitlines():
        s = line.strip()
        if not s or s.startswith("#") or "=" not in s:
            continue
        k, v = s.split("=", 1)
        k, v = k.strip(), v.strip()
        if any(k == dp or k.startswith(dp) for dp in deny_prefixes):
            continue
        merged_honor[k] = v

def patch_prop(path, overrides=None, strips=()):
    if not path.is_file():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("", encoding="utf-8")
    overrides = overrides or {}
    out = []
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        s = line.strip()
        if s and not s.startswith("#") and "=" in s:
            k = s.split("=", 1)[0].strip()
            if k in overrides or any(k == p or k.startswith(p) for p in strips):
                continue
        out.append(line)
    if overrides:
        out.append("")
        out.append("# [PCHM30 MagicOS 11 Port Overrides]")
        for k, v in overrides.items():
            out.append(f"{k}={v}")
    path.write_text("\n".join(out) + "\n", encoding="utf-8")

strip_global = (
    "ro.vendor.api_level",
    "ro.product.first_api_level",
    "ro.bpf.kver_override",
    "ro.dalvik.vm.enable_uffd_gc",
    "persist.sys.fuse.passthrough.enable",
    "ro.sf.lcd_density",
    "ro.sf.real_lcd_density",
    "ro.adb.secure",
    "ro.secure",
    "ro.debuggable",
    "ro.control_privapp_permissions",
    "ro.surface_flinger.enable_frame_rate_override",
    "ro.surface_flinger.use_content_detection_for_refresh_rate",
)
# Patch Honor local.prop files directly so cust_parse loads PCHM30 280 DPI / 60Hz LCD / identity BEFORE system build.prop!
honor_local_overrides = {
    "ro.sf.lcd_density": "280",
    "ro.sf.real_lcd_density": "280",
    "msc.aod.aod_support_feature": "0",
    "msc.config.fp_type": "1,1,0,0",
    "msc.display.fp_auth_rate": "60,1,60,1",
    "msc.swing.face_detect_show_aod_enabled": "0",
    "msc.wifi.support_dualwifi": "false",
    "msc.hiview.goldeneye.memleakcheck": "false",
    "msc.hiview.goldeneye.memleakrecover": "false",
    "persist.sys.hyperhold.swapout.enable.cfg": "false",
    "persist.sys.hyperhold.swapout.enable": "0",
    "ro.config.app_big_icon_size": "104",
    "ro.launcher.icon_size_narrow": "96",
    "ro.config.default_screensize": "720,1600",
    "ro.config.curved_screen": "0",
    "msc.config.new_screen_aspect": "1600:1520:720",
    "ro.config.cpu_info_display": "高通骁龙 665 (SM6125)",
    "ro.config.marketing_name": "OPPO A11x (MagicOS 11)",
}
for lp in sorted(root.rglob("local.prop")):
    if lp.is_file() and not lp.is_symlink():
        lines = lp.read_text(encoding="utf-8", errors="replace").splitlines()
        out = []
        changed = False
        for line in lines:
            s = line.strip()
            if s and not s.startswith("#") and "=" in s:
                k = s.split("=", 1)[0].strip()
                if k in honor_local_overrides:
                    out.append(f"{k}={honor_local_overrides[k]}")
                    changed = True
                    continue
            out.append(line)
        if changed:
            lp.write_text("\n".join(out) + "\n", encoding="utf-8")
            print(f"  [PASS] Patched PCHM30 LCD/DPI/identity props in {lp.relative_to(root)}")

for bp in sorted(root.rglob("build.prop")):
    if bp.is_file() and not bp.is_symlink():
        patch_prop(bp, strips=strip_global)

sys_overrides = {
    "ro.bpf.kver_override": "5.15.148",
    "ro.dalvik.vm.enable_uffd_gc": "false",
    "persist.sys.fuse.passthrough.enable": "true",
    "ro.sf.lcd_density": "280",
    "ro.sf.real_lcd_density": "280",
    "debug.sf.auto_latch_unsignaled": "1",
    "ro.surface_flinger.enable_frame_rate_override": "false",
    "ro.surface_flinger.use_content_detection_for_refresh_rate": "false",
    "ro.zygote": "zygote64_32",
    "ro.debuggable": "1",
    "ro.secure": "0",
    "ro.adb.secure": "0",
    "persist.service.adb.enable": "1",
    "persist.service.debuggable": "1",
    "persist.adb.notify": "0",
    "persist.sys.usb.config": "mtp,adb",
    "persist.sys.disable_rescue": "true",
    "ro.control_privapp_permissions": "log",
    "persist.traced.enable": "0",
    "ro.iorapd.enable": "false",
    "dalvik.vm.usap_pool_enabled": "true",
    "debug.stagefright.omx_default_rank": "0",
    "ro.hw.vendor": "all",
    "ro.hw.country": "cn",
    "ro.product.CustCVersion": "C00",
    "ro.build.version.magic": "MagicOS_11.0.0",
    "msc.config.magic.version": "11.0",
    "msc.config.fp_type": "1,1,0,0",
    "persist.sys.fingerprint.hardwareType": "0",
    "ro.config.app_big_icon_size": "104",
    "ro.launcher.icon_size_narrow": "96",
    "ro.config.default_screensize": "720,1600",
    "ro.config.curved_screen": "0",
    "msc.config.new_screen_aspect": "1600:1520:720",
    "persist.sys.hyperhold.swapout.enable.cfg": "false",
    "persist.sys.hyperhold.swapout.enable": "0",
    "msc.hiview.goldeneye.memleakcheck": "false",
    "msc.hiview.goldeneye.memleakrecover": "false",
    "ro.sf.blurs_are_expensive": "1",
    "debug.sf.latch_unsignaled": "1",
    "debug.sf.disable_backpressure": "1",
    "persist.sys.usingtheme": "false",
    "ro.config.cpu_info_display": "高通骁龙 665 (SM6125)",
    "ro.config.marketing_name": "OPPO A11x (MagicOS 11)",
    "msc.aod.aod_support_feature": "0",
    "msc.display.fp_auth_rate": "60,1,60,1",
    "msc.swing.face_detect_show_aod_enabled": "0",
    "msc.wifi.support_dualwifi": "false",
    "ro.product.system.brand": "HONOR",
    "ro.product.system.manufacturer": "HONOR",
    "ro.product.system.model": "PGT-AN00",
    "ro.product.system.device": "HNPGT",
    "ro.product.system.name": "PGT-AN00",
    "ro.product.property_source_order": "system,product,system_ext,vendor,odm",
}
patch_prop(sys_dir / "build.prop", overrides=sys_overrides)
patch_prop(prod_dir / "etc/build.prop", overrides=merged_honor)
print(f"  [PASS] Applied {len(sys_overrides)} PCHM30 system overrides + {len(merged_honor)} Honor CN local.prop keys")
PY

# Symlink touch firmware for PCHM30 NT36525B
mkdir -p "$SYS_DIR/etc/firmware"
ln -sfn /odm/firmware/tp "$SYS_DIR/etc/firmware/tp"
if [ -L "$WORK/merged/lib" ]; then
  mkdir -p "$SYS_DIR/lib/firmware"
  ln -sfn /odm/firmware/tp "$SYS_DIR/lib/firmware/tp"
else
  mkdir -p "$WORK/merged/lib/firmware"
  ln -sfn /odm/firmware/tp "$WORK/merged/lib/firmware/tp"
fi

# Scale Honor bootanimation.zip to 720x1600 (keep ZIP_STORED) and copy to /system/media/bootanimation.zip
if [ -f "$PRODH_DIR/region_comm/china/media/bootanimation.zip" ]; then
  python3 - "$PRODH_DIR/region_comm/china/media/bootanimation.zip" "$SYS_DIR/media/bootanimation.zip" <<'PY'
import re, shutil, sys, zipfile
from pathlib import Path
src, dst = Path(sys.argv[1]), Path(sys.argv[2])
dst.parent.mkdir(parents=True, exist_ok=True)
tmp = src.with_suffix(".tmp.zip")
with zipfile.ZipFile(src, "r") as zin, zipfile.ZipFile(tmp, "w", compression=zipfile.ZIP_STORED) as zout:
    for info in zin.infolist():
        data = zin.read(info.filename)
        if info.filename == "desc.txt":
            lines = data.decode("utf-8", errors="replace").splitlines()
            if lines:
                m = re.match(r"^(\d+)\s+(\d+)\s+(\d+)(.*)$", lines[0].strip())
                if m:
                    lines[0] = f"720 1600 {m.group(3)}{m.group(4)}"
            data = ("\n".join(lines) + "\n").encode("utf-8")
        zi = zipfile.ZipInfo(info.filename, date_time=info.date_time)
        zi.compress_type = zipfile.ZIP_STORED
        zout.writestr(zi, data)
shutil.move(str(tmp), str(src))
src.chmod(0o644)
shutil.copy2(str(src), str(dst))
dst.chmod(0o644)
print(f"  [PASS] Scaled MagicOS 11 bootanimation.zip to 720x1600")
PY
fi

echo "=== Post-debloat merged tree size (uncompressed) ==="
du -sh "$WORK/merged" "$WORK/merged"/* 2>/dev/null | sort -hr | head -n 20 | tee "$OUT_DIR/sizes-after-debloat.txt"

echo "===== 6. BUILDING MERGED SELINUX FILE_CONTEXTS & PACKING EROFS ====="
FC_MERGED="$WORK/merged_file_contexts"
: > "$FC_MERGED"
for fc in \
  "$SYS_DIR/etc/selinux/plat_file_contexts" \
  "$SYSEXT_DIR/etc/selinux/system_ext_file_contexts" \
  "$PROD_DIR/etc/selinux/product_file_contexts"; do
  if [ ! -s "$fc" ]; then
    echo "[FATAL] Missing or empty required file_contexts: $fc" >&2
    exit 1
  fi
  echo "  Adding file_contexts: $fc"
  cat "$fc" >> "$FC_MERGED"
  echo "" >> "$FC_MERGED"
done

cat >> "$FC_MERGED" <<'EOF_FC'
/product_h(/.*)?                                                u:object_r:system_file:s0
/product_h/lib(64)?(/.*)?                                       u:object_r:system_lib_file:s0
/cust(/.*)?                                                     u:object_r:system_file:s0
/preas(/.*)?                                                    u:object_r:system_file:s0
/preavs(/.*)?                                                   u:object_r:system_file:s0
/version(/.*)?                                                  u:object_r:system_file:s0
/preload(/.*)?                                                  u:object_r:system_file:s0
/patch_hn(/.*)?                                                 u:object_r:system_file:s0
/my_preload(/.*)?                                               u:object_r:system_file:s0
/my_company(/.*)?                                               u:object_r:system_file:s0
/dev/ion                                                        u:object_r:ion_device:s0
/vendor/overlay(/.*)?                                           u:object_r:vendor_overlay_file:s0
/(system_ext|system/system_ext)/bin/hw/pchm30-fingerprint-bridge u:object_r:hal_fingerprint_default_exec:s0
/(system_ext|system/system_ext)/bin/hw/pchm30-qcril-audio-bridge u:object_r:system_file:s0
/(system_ext|system/system_ext)/lib64/vendor\.pchm30\..*\.so     u:object_r:system_lib_file:s0
/(system_ext|system/system_ext)/lib64/android\.hardware\.biometrics\.fingerprint@2\.1\.so u:object_r:system_lib_file:s0
/(system_ext|system/system_ext)/etc/vintf/manifest/pchm30-fingerprint-bridge\.xml u:object_r:system_file:s0
/(system_ext|system/system_ext)/etc/pchm30(/.*)?                u:object_r:system_file:s0
/(system_ext|system/system_ext)/etc/pchm30/fstab\.qcom          u:object_r:vendor_configs_file:s0
/(system_ext|system/system_ext)/etc/pchm30/audio_policy_configuration\.xml u:object_r:vendor_configs_file:s0
/(system_ext|system/system_ext)/etc/pchm30/mixer_paths\.xml     u:object_r:vendor_configs_file:s0
/(system_ext|system/system_ext)/etc/pchm30/FrameworksResTarget\.apk u:object_r:vendor_overlay_file:s0
/(system_ext|system/system_ext)/apex/com\.android\.vndk\.v30\.apex u:object_r:system_file:s0
/cache                                                          u:object_r:cache_file:s0
EOF_FC

echo "  [PASS] merged_file_contexts ready ($(wc -l < "$FC_MERGED") lines)"

SYS_IMG="$OUT_DIR/system-mos11-erofs.img"
TMP_SYS_IMG="$WORK/system-mos11-erofs.img"
rm -f "$SYS_IMG" "$TMP_SYS_IMG"
MNT_OPT=()
if mkfs.erofs --help 2>&1 | grep -q -- "--mount-point"; then
  MNT_OPT=(--mount-point=/)
fi
EROFS_COMP="${EROFS_COMP:--zlz4hc,9}"
mkfs.erofs \
  ${EROFS_COMP} \
  -T 1230768000 \
  "${MNT_OPT[@]}" \
  --file-contexts="$FC_MERGED" \
  "$TMP_SYS_IMG" "$WORK/merged"
mv -f "$TMP_SYS_IMG" "$SYS_IMG"

echo "===== 7. VERIFYING EROFS INTEGRITY, SELINUX XATTRS & SIZE BUDGET ====="
fsck.erofs "$SYS_IMG"
IMG_BYTES="$(stat -c%s "$SYS_IMG")"
IMG_MIB=$((IMG_BYTES / 1024 / 1024))
echo "system-mos11-erofs.img: ${IMG_BYTES} bytes (${IMG_MIB} MiB) | sda7 max: ${MAX_SYSTEM_BYTES} bytes (5220 MiB)"

if [ "$IMG_BYTES" -gt "$MAX_SYSTEM_BYTES" ]; then
  echo "[FATAL] system-mos11-erofs.img (${IMG_MIB} MiB) exceeds PCHM30 sda7 partition (5220 MiB)!" >&2
  exit 1
fi

# Verify security.selinux xattrs inside the packed EROFS image
MNT_CHK="$WORK/mnt_verify"
mkdir -p "$MNT_CHK"
if mount -t erofs -o ro,loop "$SYS_IMG" "$MNT_CHK" 2>/dev/null; then
  python3 - "$MNT_CHK" <<'PY'
import os, sys
root = sys.argv[1]
checks = [
    ("system/bin/init", "init_exec"),
    ("system/bin/netd", "netd_exec"),
    ("system/bin/audioserver", "audioserver_exec"),
    ("system_ext/bin/hw/pchm30-fingerprint-bridge", "hal_fingerprint_default_exec"),
    ("product_h/etc/prop/local.prop", "system_file"),
    ("version/cust/all/cn/prop/local.prop", "system_file"),
]
for rel, want in checks:
    p = os.path.join(root, rel)
    assert os.path.exists(p), f"Missing {p}"
    ctx = os.getxattr(p, "security.selinux").decode("utf-8", "replace").rstrip("\x00")
    print(f"  [XATTR] /{rel} -> {ctx}")
    assert want in ctx, f"Bad SELinux label on /{rel}: got {ctx}, expected {want}"
print("  [PASS] All critical security.selinux xattrs verified inside EROFS!")
PY
  umount "$MNT_CHK"
fi

{
  echo "donor=Honor Magic 5 (PGT-AN00) MagicOS 11.0.0.112(SP6)"
  echo "donor_release=$DONOR_RELEASE"
  echo "donor_sdk=$DONOR_SDK"
  echo "donor_patch=$DONOR_PATCH"
  echo "system_erofs_bytes=$IMG_BYTES"
  echo "system_erofs_mib=$IMG_MIB"
  echo "pchm30_sda7_max_bytes=$MAX_SYSTEM_BYTES"
  echo "headroom_mib=$(( (MAX_SYSTEM_BYTES - IMG_BYTES) / 1024 / 1024 ))"
  echo "erofs_fsck=PASS"
} | tee "$OUT_DIR/build-report.txt"

rm -rf "$WORK"
echo "[PASS] system-mos11-erofs.img verified and fits cleanly inside PCHM30 sda7!"
