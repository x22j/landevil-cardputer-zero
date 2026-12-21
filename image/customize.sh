#!/bin/bash
# Turns the plain Debian root at $1 into LAN Devil's. Runs in the build
# container. Env: STAGE (kernel and drivers), KVER, TZ_NAME.
set -euo pipefail
root=$1
# chroot commands need these; they go with the container at the latest.
for m in dev proc; do mount --rbind "/$m" "$root/$m"; done
trap 'umount -l "$root/dev" "$root/proc"' EXIT
ch() { chroot "$root" "$@"; }

# Ours. ENABLED is also what the image check compares against.
ENABLED="landevil.service landevil-mac.service NetworkManager.service NetworkManager-dispatcher.service lldpd.service systemd-timesyncd.service"

cp -a "$STAGE/usr/." "$root/usr/"
cp -r --preserve=mode /src/image/root/. "$root/"
chown -R 0:0 "$root/etc/fstab" "$root/etc/systemd/system" "$root/usr/lib/landevil" "$root/usr/share/landevil"

app=$root/opt/landevil
mkdir -p "$app" "$root/data"
(cd /src && python3 -B -c '
import sys; sys.path.insert(0, "packaging")
import build_deb; print("\n".join(build_deb.APP_FILES))') | while read -r f; do
    install -D -m 644 "/src/$f" "$app/$f"
done
ch python3 -m compileall -q /opt/landevil      # the root is read-only on the device

echo landevil > "$root/etc/hostname"
printf '127.0.0.1\tlocalhost\n127.0.1.1\tlandevil\n::1\t\tlocalhost\n' > "$root/etc/hosts"
[ -f "$root/usr/share/zoneinfo/$TZ_NAME" ] || { echo "error: no time zone $TZ_NAME" >&2; exit 1; }
ln -sf "/usr/share/zoneinfo/$TZ_NAME" "$root/etc/localtime"
echo "$TZ_NAME" > "$root/etc/timezone"
ln -sf /run/NetworkManager/resolv.conf "$root/etc/resolv.conf"
ch passwd -q -l root

# Only our units: everything off, ours on, logins and housekeeping masked.
preset=$root/usr/lib/systemd/system-preset/00-landevil-image.preset
{ for u in $ENABLED; do echo "enable $u"; done; echo 'disable *'; } > "$preset"
ch systemctl preset-all >/dev/null 2>&1
rm "$preset"
ch systemctl mask -q getty@.service autovt@.service serial-getty@.service console-getty.service \
    ctrl-alt-del.target NetworkManager-wait-online.service systemd-backlight@.service \
    apt-daily.timer apt-daily-upgrade.timer dpkg-db-backup.timer systemd-tmpfiles-clean.timer

# Made on the device, never baked in. An empty machine-id (rather than none)
# keeps systemd from treating every boot as the first.
: > "$root/etc/machine-id"
mkdir -p "$root/var/lib/dbus"
ln -sf /etc/machine-id "$root/var/lib/dbus/machine-id"
rm -f "$root/var/lib/systemd/random-seed"
rm -rf "$root"/var/log/* "$root"/var/cache/apt/* "$root"/var/lib/apt/lists/*
