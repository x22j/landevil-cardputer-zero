#!/bin/bash
# Boots a copy of the image in QEMU's raspi3b, a close relative of the CM0,
# twice at once: as built, and with the LANDEVIL partition wiped. There is no
# LCD, keyboard or Ethernet chip there, so this proves the boot path only (the
# app draws on QEMU's HDMI framebuffer if there is one). The serial console stays
# silent with this device tree, so the journal is read off the card.
set -uo pipefail
. /src/image/layout.conf
s2=$((ALIGN_MIB + BOOT_MIB)) s3=$((ALIGN_MIB + BOOT_MIB + ROOT_MIB))

boot() {     # NAME WIPE
    local d=/tmp/$1
    mkdir -p "$d/j"
    cp --sparse=always /work/img/landevil.img "$d/sd.img"
    truncate -s 2G "$d/sd.img"                  # QEMU wants a power of two
    dd if="$d/sd.img" of="$d/root" bs=1M skip=$s2 count="$ROOT_MIB" conv=sparse status=none
    # The test copy differs only by drawing on HDMI, and by a unit that ends
    # the run and saves the journal; the system boots read-only, as shipped.
    cat > "$d/end" <<'UNIT'
[Unit]
After=landevil.service data.mount
[Service]
ExecStart=/bin/sh /etc/smoke-end.sh
UNIT
    cat > "$d/end.sh" <<'END'
sleep 25                                    # Python starts slowly in emulation
echo "root: $(findmnt -no OPTIONS /)"
echo "failed units: $(systemctl --failed --no-legend --plain | cut -d" " -f1 | paste -sd,)."
echo "app: $(systemctl is-active landevil) after $(systemctl show -P NRestarts landevil) restarts, fb: $(cat /proc/fb)"
findmnt -no TARGET,FSTYPE /data
cat /var/lib/NetworkManager/NetworkManager.state
fb=/sys/class/graphics/fb0
echo "$(cat $fb/virtual_size) $(cat $fb/bits_per_pixel)" > /tmp/fb0.txt && cat /dev/fb0 > /tmp/fb0.raw
systemctl kill -s KILL landevil
sleep 4
journalctl --sync
mount -o remount,rw / && cp -a /run/log/journal /tmp/fb0.* /smoke/ && sync
systemctl reboot
END
    printf '[Service]\nEnvironment=LANDEVIL_FB=/dev/fb0\n' > "$d/fb"
    debugfs -w -f - "$d/root" > "$d/debugfs.log" 2>&1 <<DEBUGFS
write $d/end /etc/systemd/system/smoke-end.service
write $d/end.sh /etc/smoke-end.sh
symlink /etc/systemd/system/multi-user.target.wants/smoke-end.service /etc/systemd/system/smoke-end.service
mkdir /smoke
mkdir /etc/systemd/system/landevil.service.d
write $d/fb /etc/systemd/system/landevil.service.d/fb.conf
DEBUGFS
    dd if="$d/root" of="$d/sd.img" bs=1M seek=$s2 conv=notrunc,sparse status=none
    [ -z "$2" ] || dd if=/dev/zero of="$d/sd.img" bs=1M seek=$s3 count="$DATA_MIB" conv=notrunc status=none
    timeout 300 qemu-system-aarch64 -M raspi3b -m 1G -kernel /work/boot/kernel8.img \
        -dtb /work/boot/bcm2710-rpi-3-b.dtb -drive "file=$d/sd.img,format=raw,if=sd" \
        -display none -monitor none -serial null -no-reboot \
        -append "$(cat /src/image/boot/cmdline.txt)" < /dev/null > "$d/qemu.log" 2>&1
    echo "$1: qemu exit $?" >> "$d/qemu.log"
    dd if="$d/sd.img" of="$d/root" bs=1M skip=$s2 count="$ROOT_MIB" conv=sparse status=none
    e2fsck -fy "$d/root" > /dev/null 2>&1
    debugfs -R "rdump /smoke $d/j" "$d/root" > /dev/null 2>&1
    cp "$d"/j/smoke/fb0.* "$d/" 2>/dev/null && cp "$d/fb0.txt" "/out/smoke-$1-fb0.txt" && cp "$d/fb0.raw" "/out/smoke-$1-fb0.raw"
    journalctl -D "$(dirname "$(find "$d/j" -name 'system*.journal' | head -1)")" -o short-monotonic --no-pager > "/out/smoke-$1.txt" 2>&1
}

fails=0
has() { if grep -qE "$3" "/out/smoke-$1.txt"; then echo "ok    $1: $2"; else echo "FAIL  $1: $2"; fails=$((fails + 1)); fi; }
hasnt() { if grep -qE "$3" "/out/smoke-$1.txt"; then echo "FAIL  $1: $2"; fails=$((fails + 1)); else echo "ok    $1: $2"; fi; }

boot normal "" &
boot nodata wipe &
wait
for n in normal nodata; do
    has $n "LAN Devil started" 'Started landevil.service'
    has $n "comes back after a crash" 'landevil.service: Scheduled restart job'
    has $n "Wi-Fi starts off" 'WirelessEnabled=false'
    has $n "LCD driver loads" "Inserted module .panel_mipi_dbi_m"
    has $n "system partition is read-only" 'root: ro,'
    has $n "app still running" 'app: active after 0 restarts'
    hasnt $n "no emergency mode" 'emergency.target|Emergency Shell'
    for u in NetworkManager lldpd systemd-timesyncd landevil-mac; do
        hasnt $n "$u did not fail" "$u.service: Failed with result|Failed to start $u.service"
    done
done
has normal "no failed units at all" 'failed units: \.'
has normal "LANDEVIL partition mounted" '/data +vfat'
hasnt nodata "LANDEVIL partition really was missing" '/data +vfat'
[ $fails = 0 ] || tail -n 3 /tmp/*/qemu.log
[ $fails = 0 ]
