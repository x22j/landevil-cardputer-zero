#!/bin/bash
# Runs inside the build container (see image/build.sh): repo read-only at
# /src, work volume at /work, results to /out.
set -euo pipefail
SRC=/src IMG=/src/image WORK=/work OUT=/out

log() { printf '\033[1m== %s\033[0m\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

LOCK=$IMG/lock.json
KVER=$(jq -r .kernel "$LOCK")
DEBS=$WORK/debs DRIVERS=$WORK/drivers STAGE=$WORK/stage BOOT=$WORK/boot
export DEBS

# --- fetch: every pinned input, checked ------------------------------------

fetch_deb() {     # NAME URL SHA256
    local f=$DEBS/${2##*/}
    [ -f "$f" ] && echo "$3  $f" | sha256sum -c --status && return
    echo "  $1"
    curl -fsSL --retry 3 -o "$f.part" "$2"
    echo "$3  $f.part" | sha256sum -c --status || { echo "error: $1: SHA-256 mismatch" >&2; return 1; }
    mv "$f.part" "$f"
}
export -f fetch_deb

deb() { echo "$DEBS/$(jq -r --arg n "$1" '.debs[] | select(.name == $n) | .url | split("/")[-1]' "$LOCK")"; }

step_fetch() {
    log "fetch"
    mkdir -p "$DEBS"
    jq -r '.debs[] | .name, .url, .sha256' "$LOCK" |
        xargs -d '\n' -n 3 -P 4 bash -c 'fetch_deb "$@"' _ || die "fetch failed"
    local commit; commit=$(jq -r .drivers.commit "$LOCK")
    if [ "$(git -C "$DRIVERS" rev-parse HEAD 2>/dev/null)" != "$commit" ]; then
        echo "  drivers $commit"
        rm -rf "$DRIVERS"
        git init -q "$DRIVERS"
        git -C "$DRIVERS" fetch -q --depth 1 "$(jq -r .drivers.url "$LOCK")" "$commit"
        git -C "$DRIVERS" -c advice.detachedHead=false checkout -q FETCH_HEAD
    fi
    [ "$(git -C "$DRIVERS" rev-parse HEAD)" = "$commit" ] || die "drivers: wrong commit"
}

# --- drivers: kernel, M5Stack's modules, boot files ------------------------

# M5's `make install` writes to absolute paths, so only `all` runs. Audio,
# camera, IMU and IR drivers are left out: LAN Devil uses none of them.
DRIVER_DIRS="CardputerZero st7789v-1.0 tca8418-1.0 m5ioe1-1.0 bq27220-1.0"
MODULES="CardputerZero/gpio-forwarder CardputerZero/powerfail_suo
    st7789v-1.0/panel-mipi-dbi-m st7789v-1.0/pwm_bl_m5stack
    tca8418-1.0/tca8418_keypad_m5stack m5ioe1-1.0/m5ioe1
    bq27220-1.0/bq27xxx_battery bq27220-1.0/bq27xxx_battery_i2c"

# Compiled once per kernel and driver commit; the volume keeps the result.
build_drivers() {     # SRC
    local kdir=/usr/src/linux-headers-$KVER src=$1 d pids=() stamp
    stamp="$KVER $(jq -r .drivers.commit "$LOCK") $DRIVER_DIRS"
    [ "$(cat "$src/.built" 2>/dev/null)" = "$stamp" ] && return
    log "kernel headers"
    dpkg -i "$(deb "linux-base-$KVER")" "$(deb "linux-kbuild-${KVER%-rpi-v8}")" \
        "$(deb "linux-headers-${KVER%-rpi-v8}-common-rpi")" "$(deb "linux-headers-$KVER")" >/dev/null
    log "drivers"
    rm -rf "$src"
    cp -a "$DRIVERS/modules" "$src"
    for d in $DRIVER_DIRS; do
        make -s -C "$src/$d" KERNELDIR="$kdir" ARCH=arm64 CC=gcc-14 CONFIG_CARDPUTERO_V0_5=y all \
            > "$WORK/build-$d.log" 2>&1 &
        pids+=("$!:$d")
    done
    for d in "${pids[@]}"; do
        wait "${d%%:*}" || { tail -30 "$WORK/build-${d#*:}.log"; die "${d#*:} did not build"; }
    done

    echo "$stamp" > "$src/.built"
}

step_drivers() {
    local src=$WORK/driver-build m
    build_drivers "$src"
    log "stage"
    rm -rf "$STAGE" "$BOOT" "$WORK/fw"
    mkdir -p "$STAGE" "$BOOT/overlays" "$WORK/fw"
    dpkg -x "$(deb "linux-image-$KVER")" "$STAGE"
    dpkg -x "$(deb firmware-brcm80211)" "$STAGE"
    dpkg -x "$(deb raspi-firmware)" "$WORK/fw"
    local mods=$STAGE/usr/lib/modules/$KVER
    [ -d "$mods" ] || die "no $mods in the kernel package"
    mkdir -p "$mods/extra" "$STAGE/usr/lib/udev/rules.d"
    for m in $MODULES; do
        case $(modinfo -F vermagic "$src/$m.ko") in
            "$KVER "*) install -m 644 "$src/$m.ko" "$mods/extra/" ;;
            *) die "$m.ko was not built for $KVER" ;;
        esac
    done
    install -m 644 "$src/st7789v-1.0/cardputerzero,st7789v_lcd.bin" "$STAGE/usr/lib/firmware/"
    install -m 644 "$src/st7789v-1.0/99-cardputer-zero-lcd.rules" \
        "$src/tca8418-1.0/99-cardputer-zero-keyboard.rules" "$STAGE/usr/lib/udev/rules.d/"
    ln -s usr/lib "$STAGE/lib"          # depmod looks in /lib
    depmod -b "$STAGE" "$KVER"
    rm "$STAGE/lib"

    local fw=$WORK/fw/usr/lib/raspi-firmware dt=$STAGE/usr/lib/linux-image-$KVER
    cp "$fw"/{bootcode.bin,start.elf,fixup.dat,LICENCE.broadcom} "$BOOT/"
    cp "$STAGE/boot/vmlinuz-$KVER" "$BOOT/kernel8.img"
    cp "$dt"/broadcom/{bcm2710-rpi-cm0.dtb,bcm2710-rpi-3-b.dtb} "$BOOT/"
    cp "$dt"/overlays/* "$BOOT/overlays/"
    cp "$src/CardputerZero/cardputerzero-v5-overlay.dtbo" "$src/bq27220-1.0/bq27220_v5.dtbo" "$BOOT/overlays/"
    rm -rf "$STAGE/boot" "$STAGE/usr/lib/linux-image-$KVER"

    # The Ethernet chip (USB 0fe6:9900) must have a driver to load.
    grep -q '^alias usb:v0FE6p9900d' "$mods/modules.alias" ||
        die "no driver claims the Ethernet chip"
}

# --- rootfs: plain Debian, cached until the package list or snapshot moves --

step_rootfs() {
    local snap key roots
    snap=$(jq -r .debian_snapshot "$LOCK")
    roots=$(awk '!/^#/ && NF {print $1}' "$IMG/packages.list" | paste -sd,)
    key="$snap $roots"
    [ -f "$WORK/base.tar" ] && [ "$(cat "$WORK/base.key" 2>/dev/null)" = "$key" ] && return
    log "rootfs: Debian trixie, snapshot $snap"
    rm -f "$WORK/base.key"
    mmdebstrap --mode=root --variant=minbase --architectures=arm64 \
        --aptopt='APT::Install-Recommends "false"' --aptopt='Acquire::Languages "none"' \
        --aptopt='Acquire::Queue-Mode "host"' --aptopt='Acquire::Retries "5"' \
        --dpkgopt='path-exclude=/usr/share/man/*' --dpkgopt='path-exclude=/usr/share/locale/*' \
        --dpkgopt='path-exclude=/usr/share/doc/*' --dpkgopt='path-include=/usr/share/doc/*/copyright' \
        --include="$roots" trixie "$WORK/base.tar" \
        "deb [check-valid-until=no] https://snapshot.debian.org/archive/debian/$snap trixie trixie-updates main" \
        "deb [check-valid-until=no] https://snapshot.debian.org/archive/debian-security/$snap trixie-security main" \
        > "$WORK/mmdebstrap.log" 2>&1 || { tail -30 "$WORK/mmdebstrap.log"; die "mmdebstrap failed"; }
    echo "$key" > "$WORK/base.key"
}

# --- image: our files on top, then three partitions -------------------------

step_image() {
    . "$IMG/layout.conf"
    local root=$WORK/root b=$WORK/img at=$ALIGN_MIB
    log "customize"
    rm -rf "$root" "$b"
    mkdir -p "$root" "$b"
    # No device nodes: rootless podman can't make them, and the kernel mounts
    # its own /dev before init.
    tar -xpf "$WORK/base.tar" -C "$root" --numeric-owner --exclude='./dev/*'
    STAGE=$STAGE KVER=$KVER bash "$IMG/customize.sh" "$root"
    tar -cf "$b/root.tar" -C "$root" --numeric-owner --xattrs --exclude='./dev/*' --exclude='./proc/*' --exclude='./sys/*' .

    log "partitions"
    mkfs.vfat -F 32 -n BOOT -C "$b/boot.vfat" $((BOOT_MIB * 1024)) >/dev/null
    mcopy -s -i "$b/boot.vfat" "$BOOT"/* "$IMG/boot/config.txt" "$IMG/boot/cmdline.txt" ::/
    mdel -i "$b/boot.vfat" ::/bcm2710-rpi-3-b.dtb          # for the QEMU test only
    mke2fs -q -t ext4 -L rootfs -m 0 -d "$b/root.tar" "$b/root.ext4" "${ROOT_MIB}M"
    mkfs.vfat -F 32 -n LANDEVIL -C "$b/data.vfat" $((DATA_MIB * 1024)) >/dev/null

    local img=$b/landevil.img p size
    truncate -s $((ALIGN_MIB + BOOT_MIB + ROOT_MIB + DATA_MIB))M "$img"
    sfdisk -q "$img" <<SFDISK
label: dos
label-id: 0x$DISK_ID
start=$((ALIGN_MIB * 2048)), size=$((BOOT_MIB * 2048)), type=c, bootable
size=$((ROOT_MIB * 2048)), type=83
size=$((DATA_MIB * 2048)), type=c
SFDISK
    for p in "boot.vfat $BOOT_MIB" "root.ext4 $ROOT_MIB" "data.vfat $DATA_MIB"; do
        size=${p#* }
        dd if="$b/${p% *}" of="$img" bs=1M seek="$at" conv=notrunc,sparse status=none
        at=$((at + size))
    done
    local v; v=$(sed -n 's/^VERSION = "\(.*\)"/\1/p' "$SRC"/{landevil,ui}.py | head -1)
    cp --sparse=always "$img" "$OUT/landevil-cardputerzero-${v:?no VERSION}.img"
}

step_test() { cd "$SRC" && python3 -B -m unittest discover -s tests; }

step_preview() { cd "$SRC" && python3 -B landevil.py --preview "$OUT/preview"; }

case ${1:-} in
    fetch) step_fetch ;;
    drivers) step_drivers ;;
    rootfs) step_rootfs ;;
    image) step_image ;;
    check) bash "$IMG/check.sh" "${2:-$WORK/img/landevil.img}" "$WORK/root" ;;
    preview) step_preview ;;
    test) step_test ;;
    shell) exec bash ;;
    *) die "unknown step: ${1:-}" ;;
esac
