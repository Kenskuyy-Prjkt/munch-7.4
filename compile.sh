#!/usr/bin/env bash
# munch mainline 7.4 standalone build + AnyKernel3 packaging.
#
# Usage:
#   ./compile.sh              build Image/dtbs/modules, then package zip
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
# A fragment symbol capped by unmet dependencies drops silently;
# fail the build instead of shipping a kernel missing a driver
# that must be built in before modules can load.
for sym in SCSI_UFS_QCOM QCOM_KGSL QCOM_SDE_DISPLAY MUNCH_QSEECOM \
           QCOM_WDT PSTORE_RAM USB_DWC3 BOOT_CONFIG \
           SND_SOC_SIMPLE_MUX REGULATOR_QCOM_USB_VBUS; do
    grep -qx "CONFIG_${sym}=y" "$OUT_DIR/.config" || {
        echo "Critical config not built-in: CONFIG_${sym}" >&2
        grep -E "^#? ?CONFIG_${sym}[= ]" "$OUT_DIR/.config" >&2 || true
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
cat > "$AK3_DIR/anykernel.sh" <<'AK3EOF'
# AnyKernel3 Ramdisk Mod Script
# osm0sis @ xda-developers
properties() { '
kernel.string=munch mainline 7.4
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
PATCH_VBMETA_FLAG=1;
. tools/ak3-core.sh;
dump_boot;
write_boot;
ui_print "Installing to vendor_boot partition...";
BLOCK=/dev/block/bootdevice/by-name/vendor_boot;
reset_ak;
dump_boot;
# ABL replaces chosen/bootargs with the vendor_boot cmdline and
# CONFIG_CMDLINE_FROM_BOOTLOADER makes the kernel ignore its built-in
# cmdline, so the DTS/CONFIG_CMDLINE values never reach the kernel on
# this flash path: SELinux stays enforcing against vendor sepolicy
# labels and unused clocks get gated. Patch them into the vendor_boot
# header cmdline instead. patch_cmdline replaces the matching token
# or appends the replacement when absent.
patch_cmdline androidboot.selinux androidboot.selinux=permissive;
patch_cmdline clk_ignore_unused clk_ignore_unused;
patch_cmdline firmware_class.path firmware_class.path=/vendor/firmware;
# patch_cmdline cannot take a leading-space match (its cut yields an
# empty match and the sed fails silently), so rewrite the console=
# token directly, anchored so androidboot.console= is untouched.
for f in $SPLITIMG/header $SPLITIMG/cmdline.txt; do
  [ -f "$f" ] && sed -i -E 's/(^cmdline=| )console=[^ ]*/\1console=tty0/' "$f";
done;
grep -Eq '(^| )console=tty0' $SPLITIMG/header $SPLITIMG/cmdline.txt 2>/dev/null || patch_cmdline console=tty0 console=tty0;
patch_cmdline ignore_loglevel ignore_loglevel;
# anchored: unanchored patch_cmdline loglevel/reboot also matches
# inside ignore_loglevel / init_fatal_reboot_target and corrupts it
for f in $SPLITIMG/header $SPLITIMG/cmdline.txt; do
  [ -f "$f" ] && sed -i -E 's/(^cmdline=| )loglevel=[^ ]*/\1loglevel=8/' "$f";
  [ -f "$f" ] && sed -i -E 's/(^cmdline=| )reboot=[^ ]*/\1reboot=panic_warm/' "$f";
done;
grep -Eq '(^| )loglevel=8' $SPLITIMG/header $SPLITIMG/cmdline.txt 2>/dev/null || patch_cmdline loglevel=8 loglevel=8;
grep -Eq '(^| )reboot=panic_warm' $SPLITIMG/header $SPLITIMG/cmdline.txt 2>/dev/null || patch_cmdline reboot=panic_warm reboot=panic_warm;
patch_cmdline printk.devkmsg printk.devkmsg=on;
patch_cmdline androidboot.boot_devices androidboot.boot_devices=soc/1d84000.ufshc;
patch_cmdline androidboot.fstab_suffix androidboot.fstab_suffix=qcom;
patch_cmdline androidboot.usbcontroller androidboot.usbcontroller=a600000.dwc3;
patch_cmdline androidboot.init_fatal_reboot_target androidboot.init_fatal_reboot_target=recovery;
# Remaining DTS/CONFIG_CMDLINE tokens: any absent from the stock
# vendor_boot cmdline would otherwise be lost on this flash path.
patch_cmdline androidboot.hardware androidboot.hardware=qcom;
# anchored: unanchored androidboot.bootdevice also matches the
# androidboot.boot_devices token patched above and corrupts it
for f in $SPLITIMG/header $SPLITIMG/cmdline.txt; do
  [ -f "$f" ] && sed -i -E 's/(^cmdline=| )androidboot\.bootdevice=[^ ]*/\1androidboot.bootdevice=1d84000.ufshc/' "$f";
done;
grep -Eq '(^| )androidboot\.bootdevice=' $SPLITIMG/header $SPLITIMG/cmdline.txt 2>/dev/null || patch_cmdline androidboot.bootdevice=1d84000.ufshc androidboot.bootdevice=1d84000.ufshc;
patch_cmdline androidboot.console androidboot.console=ttyMSM0;
patch_cmdline loop.max_part loop.max_part=7;
patch_cmdline swiotlb swiotlb=2048;
patch_cmdline androidboot.memcg androidboot.memcg=1;
patch_cmdline cgroup.memory cgroup.memory=nokmem,nosocket;
patch_cmdline service_locator.enable service_locator.enable=1;
# androidboot.selinux=permissive is only applied by init second
# stage; enforcing=0 makes the kernel itself start permissive.
# regulator_ignore_unused stops the ~30s late cleanup disabling
# bootloader-on panel supplies before HWC takes its vote.
patch_cmdline enforcing enforcing=0;
patch_cmdline regulator_ignore_unused regulator_ignore_unused;
write_boot;
# AnyKernel3 do.modules only pushes *.ko and only remounts
# system/vendor/product rw, so modules/vendor_dlkm/* never lands on
# the vendor_dlkm partition and the ROM keeps its 4.19 modules.load.
# Install the module set ourselves: mount the active slot's
# vendor_dlkm rw, replace lib/modules wholesale (stale 4.19 .ko
# cannot load on this kernel anyway) and restore contexts.
ui_print "Installing modules to vendor_dlkm...";
SLOT=$(getprop ro.boot.slot_suffix);
# Never guess the slot: installing modules to the inactive slot
# leaves the booted slot with stale 4.19 modules.
[ -z "$SLOT" ] && abort "ro.boot.slot_suffix empty, cannot pick module slot";
mkdir -p /tmp/vendor_dlkm;
if mount -o rw /dev/block/mapper/vendor_dlkm$SLOT /tmp/vendor_dlkm 2>/dev/null || mount -o rw /dev/block/bootdevice/by-name/vendor_dlkm$SLOT /tmp/vendor_dlkm 2>/dev/null; then
  rm -rf /tmp/vendor_dlkm/lib/modules;
  mkdir -p /tmp/vendor_dlkm/lib/modules;
  cp -r $AKHOME/modules/vendor_dlkm/lib/modules/. /tmp/vendor_dlkm/lib/modules/ || abort "Module copy failed, vendor partition may be full";
  [ -f /tmp/vendor_dlkm/lib/modules/modules.load ] || abort "modules.load missing after module copy";
  chown -R 0:0 /tmp/vendor_dlkm/lib/modules;
  chmod 644 /tmp/vendor_dlkm/lib/modules/*;
  chcon -R u:object_r:vendor_file:s0 /tmp/vendor_dlkm/lib/modules 2>/dev/null;
  sync;
  umount /tmp/vendor_dlkm;
elif mount -o rw /dev/block/mapper/vendor$SLOT /tmp/vendor_dlkm 2>/dev/null; then
  # No vendor_dlkm partition (vendor 4.19 ROMs keep everything
  # built-in and have no vendor_dlkm in the partition list): init
  # looks for modules.load in vendor_dlkm/odm_dlkm/vendor
  # lib/modules, never in vendor/vendor_dlkm, so stage into
  # /vendor/lib/modules, the path init and netmgrd modprobe use.
  # The vendor .ko there cannot load on this kernel anyway.
  ui_print "No vendor_dlkm partition, staging modules in vendor/lib/modules...";
  rm -rf /tmp/vendor_dlkm/lib/modules;
  mkdir -p /tmp/vendor_dlkm/lib/modules;
  cp -r $AKHOME/modules/vendor_dlkm/lib/modules/. /tmp/vendor_dlkm/lib/modules/ || abort "Module copy failed, vendor partition may be full";
  [ -f /tmp/vendor_dlkm/lib/modules/modules.load ] || abort "modules.load missing after module copy";
  chown -R 0:0 /tmp/vendor_dlkm/lib/modules;
  chmod 644 /tmp/vendor_dlkm/lib/modules/*;
  chcon -R u:object_r:vendor_file:s0 /tmp/vendor_dlkm/lib/modules 2>/dev/null;
  sync;
  umount /tmp/vendor_dlkm;
else
  abort "vendor_dlkm/vendor mount failed, modules not installed";
fi;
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

ZIP_NAME="munch-7.4-$(date "+%Y%m%d-%H%M%S").zip"
cd "$AK3_DIR"
zip -r9 "$OUT_DIR/$ZIP_NAME" META-INF tools Image dtb dtbo.img anykernel.sh modules >/dev/null
echo "Flashable zip: $OUT_DIR/$ZIP_NAME"
echo "Note: boot is unproven. Test with fastboot boot before flashing."
