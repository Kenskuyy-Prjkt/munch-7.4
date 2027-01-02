#!/usr/bin/env bash
# munch mainline 7.4 standalone build + AnyKernel3 packaging.
#
# Usage:
#   No options: build once and package the HWC and fbcon test zips
#   ./compile.sh --build-only build only, no AnyKernel3 zip
#
# AnyKernel3 lives outside this repo, next to the kernel folder
# (../AnyKernel3), same layout as the E404 reference tree. It is cloned
# from osm0sis/AnyKernel3 on first packaging run if missing.
set -euo pipefail

KERNEL_DIR="$(cd "$(dirname "$0")" && pwd)"
BASE_DIR="$(dirname "$KERNEL_DIR")"
OUT_DIR="$KERNEL_DIR/out"
AK3_DIR="$BASE_DIR/AnyKernel3"
JOBS="$(nproc)"
PACKAGE=1
[[ "${1:-}" == "--build-only" ]] && PACKAGE=0

export ARCH=arm64
export SUBARCH=arm64

# Custom clang: if ~/clang/bin/clang exists (Neutron, AOSP/Google, or any
# other clang toolchain unpacked there), it wins over the system clang.
# Swap the contents of ~/clang to switch toolchains.
if [[ -x "$HOME/clang/bin/clang" ]]; then
    export PATH="$HOME/clang/bin:$PATH"
    echo "Using custom clang: $HOME/clang/bin/clang"
else
    echo "Using system clang"
fi

# Preflight: fail before touching anything if a prerequisite is missing.
for tool in make clang ld.lld llvm-ar bc flex bison zip git; do
    command -v "$tool" >/dev/null 2>&1 || {
        echo "Missing tool: $tool" >&2
        echo "Ubuntu: sudo apt install -y git clang lld llvm bc flex bison libelf-dev pahole build-essential zip" >&2
        exit 1
    }
done

cd "$KERNEL_DIR"
make O="$OUT_DIR" ARCH=arm64 LLVM=1 munch_defconfig
# munch_defconfig is pre-merged, but fragment edits must not be silently
# ignored: re-merge munch-android.config on top, then resolve deps.
KCONFIG_CONFIG="$OUT_DIR/.config" scripts/kconfig/merge_config.sh -m \
    "$OUT_DIR/.config" arch/arm64/configs/munch-android.config
make O="$OUT_DIR" ARCH=arm64 LLVM=1 olddefconfig
# Fail before packaging if dependencies removed a required built-in.
for option in SCSI_UFS_QCOM QCOM_KGSL QCOM_SDE_DISPLAY MUNCH_QSEECOM \
              QCOM_WDT PSTORE_RAM USB_DWC3 BOOT_CONFIG \
              SND_SOC_SIMPLE_MUX REGULATOR_QCOM_USB_VBUS \
              DRM_CLIENT_SETUP DRM_CLIENT_DEFAULT_FBDEV FRAMEBUFFER_CONSOLE; do
    grep -qx "CONFIG_${option}=y" "$OUT_DIR/.config" || {
        echo "Missing built-in CONFIG_$option" >&2
        grep -E "^#? ?CONFIG_${option}[= ]" "$OUT_DIR/.config" >&2 || true
        exit 1
    }
done
echo "Critical built-in config verified"
# Use ccache when available so rebuilds stay fast.
CC_ARG=()
command -v ccache >/dev/null 2>&1 && CC_ARG=(CC="ccache clang")
make O="$OUT_DIR" ARCH=arm64 LLVM=1 "${CC_ARG[@]}" -j"$JOBS" Image dtbs modules

IMG="$OUT_DIR/arch/arm64/boot/Image"
DTB="$OUT_DIR/arch/arm64/boot/dts/qcom/sm8250-xiaomi-munch.dtb"
DTBO="$OUT_DIR/arch/arm64/boot/dts/qcom/sm8250-xiaomi-munch-overlay.dtbo"
for f in "$IMG" "$DTB" "$DTBO"; do
    [[ -f "$f" ]] || { echo "Build output missing: $f" >&2; exit 1; }
done
echo "Build done: $IMG"

[[ "$PACKAGE" == 1 ]] || exit 0

if [[ ! -d "$AK3_DIR" ]]; then
    echo "AnyKernel3 not found at $AK3_DIR, cloning..."
    git clone --depth 1 https://github.com/osm0sis/AnyKernel3.git "$AK3_DIR"
fi

# Write the munch AnyKernel3 installer. The DTB lives in vendor_boot on
# this device, so the kernel and DTB are written to boot first and then
# to vendor_boot, the same two-stage mechanism the E404 reference uses.
cat > "$OUT_DIR/anykernel.sh.in" <<'AK3EOF'
# AnyKernel3 Ramdisk Mod Script
# osm0sis @ xda-developers
properties() { '
kernel.string=munch mainline 7.4 SDE @MODE@
do.devicecheck=1
do.modules=0
do.systemless=0
do.cleanup=1
do.cleanuponabort=0
device.name1=munch
device.name2=munchin
supported.versions=
supported.patchlevels=
'; }
BLOCK=/dev/block/bootdevice/by-name/boot;
IS_SLOT_DEVICE=1;
RAMDISK_COMPRESSION=auto;
PATCH_VBMETA_FLAG=auto;
. tools/ak3-core.sh;
dump_boot;
write_boot;
ui_print "Installing to vendor_boot partition...";
BLOCK=/dev/block/bootdevice/by-name/vendor_boot;
reset_ak;
dump_boot;
# ABL uses the vendor_boot header. Keep display clocks running until
# the SDE driver takes over. Leave the ROM's security policy alone.
# Set both values explicitly so a previous diagnostic install cannot
# keep the in-kernel client active on a later normal boot.
patch_cmdline msm_drm.boot_fbcon msm_drm.boot_fbcon=@FBCON@;
patch_cmdline clk_ignore_unused clk_ignore_unused;
# Bring-up only. Late cleanup can drop the panel rails before HWC starts.
patch_cmdline regulator_ignore_unused regulator_ignore_unused;
patch_cmdline firmware_class.path firmware_class.path=/vendor/firmware;
# Match whole keys so console, loglevel and reboot cannot alter
# androidboot.console, ignore_loglevel or init_fatal_reboot_target.
set_boot_arg() {
  local key="$1" val="$2" pattern f;
  pattern=$(echo "$key" | sed 's/[.]/[.]/g');
  f="$SPLITIMG/cmdline.txt";
  [ -f "$f" ] || f="$SPLITIMG/header";
  if grep -Eq "(^cmdline=|^| )${pattern}=" "$f"; then
    sed -i -E "s/(^cmdline=|^| )${pattern}=[^ ]*/\\1${key}=${val}/g" "$f";
  elif [ "$f" = "$SPLITIMG/header" ]; then
    sed -i "/^cmdline=/s/$/ ${key}=${val}/" "$f";
  else
    echo "$(cat "$f") ${key}=${val}" > "$f";
  fi;
}
set_boot_arg console tty0;
patch_cmdline ignore_loglevel ignore_loglevel;
set_boot_arg loglevel 8;
set_boot_arg reboot panic_warm;
set_boot_arg androidboot.hardware qcom;
set_boot_arg androidboot.bootdevice 1d84000.ufshc;
set_boot_arg androidboot.console ttyMSM0;
set_boot_arg loop.max_part 7;
set_boot_arg swiotlb 2048;
set_boot_arg androidboot.memcg 1;
set_boot_arg cgroup.memory nokmem,nosocket;
set_boot_arg service_locator.enable 1;
patch_cmdline printk.devkmsg printk.devkmsg=on;
patch_cmdline androidboot.boot_devices androidboot.boot_devices=soc/1d84000.ufshc;
patch_cmdline androidboot.fstab_suffix androidboot.fstab_suffix=qcom;
patch_cmdline androidboot.usbcontroller androidboot.usbcontroller=a600000.dwc3;
patch_cmdline androidboot.init_fatal_reboot_target androidboot.init_fatal_reboot_target=recovery;
write_boot;
# Keep modules in the archive for manual deployment. A display test
# must not replace the ROM's vendor or vendor_dlkm module directory.
AK3EOF

# Stage the build outputs under the names AnyKernel3 expects.
rm -f "$AK3_DIR"/MUNCH-* "$AK3_DIR/Image" "$AK3_DIR/dtb" "$AK3_DIR/dtbo.img"
cp "$IMG" "$AK3_DIR/Image"
cp "$DTB" "$AK3_DIR/dtb"
# Package our own dtbo.img holding only the no-op munch overlay.
# ABL applies the dtbo partition overlay matching the hardware
# board-id (0x32) on top of the vendor_boot DTB; left alone, that is
# the 458 KB vendor munch overlay, whose fragments reference vendor
# nodes and corrupt the mainline tree before the kernel can log.
# Replacing it with our identity-only overlay keeps the mainline DTB
# intact. AnyKernel3 write_boot flashes dtbo.img when present.
python3 - "$DTBO" "$AK3_DIR/dtbo.img" <<'PYEOF'
import struct, sys
ov = open(sys.argv[1], 'rb').read()
page = 4096
header = struct.pack('>IIIIIIII', 0xd7b7ab1e, 0, 32, 32, 1, 32, page, 0)
entry = struct.pack('>IIIIIIII', len(ov), 64, 0, 0, 0, 0, 0, 0)
img = header + entry + ov
img += b'\0' * (((len(img) + page - 1) // page) * page - len(img))
img = img[:4] + struct.pack('>I', len(img)) + img[8:]
open(sys.argv[2], 'wb').write(img)
PYEOF

# Stage the modules built with this exact kernel into the zip, laid out
# for /vendor_dlkm/lib/modules where Android loads vendor modules from.
MOD_STAGE="$OUT_DIR/modules-staging"
rm -rf "$MOD_STAGE" "$AK3_DIR/modules"
make O="$OUT_DIR" ARCH=arm64 LLVM=1 modules_install \
    INSTALL_MOD_PATH="$MOD_STAGE" INSTALL_MOD_STRIP=1 >/dev/null
mkdir -p "$AK3_DIR/modules/vendor_dlkm/lib/modules"
find "$MOD_STAGE" -name '*.ko' -exec cp {} "$AK3_DIR/modules/vendor_dlkm/lib/modules/" \;
for f in modules.dep modules.alias modules.softdep modules.symbols; do
    find "$MOD_STAGE" -name "$f" -exec cp {} "$AK3_DIR/modules/vendor_dlkm/lib/modules/" \;
done
# Android init loads vendor modules by the names in modules.load and
# resolves dependencies through modules.dep. Without our own
# modules.load the ROM keeps its 4.19 list (every entry fails
# vermagic) and none of these .ko ever load; with depmod's
# kernel/... paths in modules.dep, libmodprobe cannot find the flat
# files either. Emit both in the flat layout actually packaged,
# modules.load in dependency order (dependencies first).
python3 - "$AK3_DIR/modules/vendor_dlkm/lib/modules" <<'PYEOF'
import os, sys
moddir = sys.argv[1]
deps = {}
with open(os.path.join(moddir, 'modules.dep')) as f:
    for line in f:
        line = line.strip()
        if not line:
            continue
        target, _, rest = line.partition(':')
        deps[os.path.basename(target)] = [os.path.basename(d)
                                          for d in rest.split()]
with open(os.path.join(moddir, 'modules.dep'), 'w') as f:
    for name in sorted(deps):
        f.write('%s:%s\n' % (name, ''.join(' ' + d for d in deps[name])))
order, seen = [], set()
def visit(name):
    if name in seen or name not in deps:
        return
    seen.add(name)
    for dep in deps[name]:
        visit(dep)
    order.append(name)
for name in sorted(deps):
    visit(name)
for fname in ('modules.load', 'modules.load.recovery'):
    with open(os.path.join(moddir, fname), 'w') as f:
        f.write('\n'.join(order) + '\n')
PYEOF
echo "Modules packaged: $(find "$AK3_DIR/modules" -name '*.ko' | wc -l)"

# Both packages use identical kernel, device tree and modules. Only the
# diagnostic installer requests a kernel modeset on the SDE device.
cd "$AK3_DIR"
stamp=$(date "+%Y%m%d-%H%M%S")
for mode in hwc fbcon; do
    fbcon=0
    if [[ "$mode" == fbcon ]]; then
        fbcon=1
    fi
    sed -e "s/@MODE@/$mode/g" -e "s/@FBCON@/$fbcon/g" \
        "$OUT_DIR/anykernel.sh.in" > anykernel.sh
    ZIP_NAME="munch-7.4-$stamp-$mode.zip"
    zip -r9 "$OUT_DIR/$ZIP_NAME" META-INF tools Image dtb dtbo.img anykernel.sh modules >/dev/null
    echo "Flashable zip: $OUT_DIR/$ZIP_NAME"
done
echo "Back up boot, vendor_boot and dtbo. Test hwc first, fbcon for diagnostics."
