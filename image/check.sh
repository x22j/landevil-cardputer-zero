#!/bin/bash
# Checks a finished image. Usage: check.sh IMAGE ROOT_TREE
# Prints one line per check; exits non-zero if any failed.
set -uo pipefail
img=$1 root=$2
. /src/image/layout.conf
t=$(mktemp -d)
# chroot commands need these; they go with the container at the latest.
for m in dev proc; do mount --rbind "/$m" "$root/$m"; done
trap 'umount -l "$root/dev" "$root/proc"; rm -rf "$t"' EXIT
fails=0
ok() { local name=$1; shift; if "$@" > "$t/out" 2>&1; then echo "ok    $name"; else echo "FAIL  $name"; head -5 "$t/out"; fails=$((fails + 1)); fi; }

s2=$((ALIGN_MIB + BOOT_MIB)) s3=$((ALIGN_MIB + BOOT_MIB + ROOT_MIB))
dd if="$img" of="$t/boot" bs=1M skip="$ALIGN_MIB" count="$BOOT_MIB" conv=sparse status=none &
dd if="$img" of="$t/root" bs=1M skip="$s2" count="$ROOT_MIB" conv=sparse status=none &
dd if="$img" of="$t/data" bs=1M skip="$s3" count="$DATA_MIB" conv=sparse status=none &
wait

table() { [ "$(sfdisk -d "$img" | grep -c 'start=')" = 3 ] && sfdisk -d "$img" | grep -q "label-id: 0x$DISK_ID"; }
labels() { [ "$(blkid -s LABEL -o value "$t/boot" "$t/root" "$t/data" | paste -sd' ')" = "BOOT rootfs LANDEVIL" ]; }
boot_files() {
    mdir -b -i "$t/boot" ::/ > "$t/ls" && mdir -b -i "$t/boot" ::/overlays >> "$t/ls" || return 1
    local f r=0
    for f in bootcode.bin start.elf fixup.dat kernel8.img bcm2710-rpi-cm0.dtb config.txt cmdline.txt \
        $(sed -n 's/^dtoverlay=\([^,]*\).*/overlays\/\1.dtbo/p' /src/image/boot/config.txt); do
        grep -qixF "::/$f" "$t/ls" || { echo "missing $f"; r=1; }
    done
    return $r
}
read_only() { grep -qE '^PARTUUID=\S+-02\s+/\s+ext4\s+ro,' "$root/etc/fstab" && grep -qw ro /src/image/boot/cmdline.txt; }
units() {
    local want got
    want=$(sed -n 's/^ENABLED="\(.*\)"/\1/p' /src/image/customize.sh | tr ' ' '\n' | sort)
    got=$(chroot "$root" systemctl list-unit-files --state=enabled --no-legend --no-pager | awk '{print $1}' | sort)
    diff <(echo "$want") <(echo "$got")
}
absent() { ! chroot "$root" dpkg-query -W -f '${db:Status-Abbrev}${Package}\n' sudo openssh-server bluez 2>/dev/null | grep '^ii'; }
wifi() {
    local fw=$root/usr/lib/firmware/brcm/brcmfmac43439-sdio.raspberrypi,0-compute-module.bin
    [ "$(chroot "$root" sh -c "[ -s '${fw#"$root"}' ] && echo y")" = y ] || { echo "no CM0 Wi-Fi firmware"; return 1; }
    ls "$root"/usr/lib/modules/*/kernel/drivers/net/wireless/broadcom/brcm80211/brcmfmac/brcmfmac.ko* &&
        grep -q '^WirelessEnabled=false' "$root/usr/share/landevil/NetworkManager.state" &&
        grep -q '^C /var/lib/NetworkManager/NetworkManager.state' "$root/etc/tmpfiles.d/landevil.conf"
}
mac() {
    printf '00000000a1b2c3d4\0' > "$t/serial"
    sh "$root/usr/lib/landevil/set-mac" "$t/serial" "$t/link" && sh "$root/usr/lib/landevil/set-mac" /nonexistent "$t/link0" &&
        grep -qx 'Name=eth0' "$t/link" && grep -qx 'MACAddress=02:00:a1:b2:c3:d4' "$t/link" &&
        grep -qx 'Name=eth0' "$t/link0" && ! grep -q MACAddress "$t/link0"
}
app() {
    chroot "$root" sh -c 'd=$(mktemp -d); python3 -B /opt/landevil/landevil.py --preview "$d" >/dev/null &&
        [ -s "$d/power-menu.png" ]; r=$?; rm -rf "$d"; exit $r'
}
# The LCD sits on SPI, where the kernel announces only "spi:st7789v_lcd": no
# module claims that name, so the driver has to be loaded by name.
panel() {
    grep -qx panel-mipi-dbi-m "$root/etc/modules-load.d/landevil.conf" || { echo "panel driver is not loaded at boot"; return 1; }
    ls "$root"/usr/lib/modules/*/extra/panel-mipi-dbi-m.ko "$root/usr/lib/firmware/cardputerzero,st7789v_lcd.bin" &&
        mcopy -n -i "$t/boot" ::/overlays/cardputerzero-v5-overlay.dtbo "$t/v5.dtbo" &&
        grep -qa panel-mipi-dbi-m5stack "$t/v5.dtbo" &&
        grep -q 'of:.*Cpanel-mipi-dbi-m5stack ' "$root"/usr/lib/modules/*/modules.alias
}
no_account() { ! grep -vE '^[^:]+:[!*]' "$root/etc/shadow"; }

ok "three partitions" table
ok "labels BOOT rootfs LANDEVIL" labels
ok "ext4 clean" e2fsck -fn "$t/root"
ok "BOOT clean" fsck.vfat -n "$t/boot"
ok "LANDEVIL clean" fsck.vfat -n "$t/data"
ok "every boot file and overlay present" boot_files
ok "system partition read-only" read_only
ok "only our units enabled" units
ok "no sudo, SSH or Bluetooth" absent
ok "no account can log in" no_account
ok "Wi-Fi present, off at boot" wifi
ok "fixed MAC address" mac
ok "LCD driver loaded at boot" panel
ok "the app runs in the image" app
echo "installed: $(du -smx "$root" | cut -f1) MB, $(chroot "$root" dpkg-query -W | wc -l) packages"
[ $fails = 0 ]
