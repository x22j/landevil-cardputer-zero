# LAN Devil standalone image

```sh
image/build.sh all      # -> build/landevil-cardputerzero-<version>.img.xz
image/build.sh smoke    # boot it in QEMU, with and without the LANDEVIL partition
image/build.sh test     # the app's unit tests
```

Needs rootless podman, `xz`, and on x86 the qemu-aarch64 binfmt handler. The
build works in a podman volume (`landevil-image`) and never writes to a disk.

The port log uses the build computer's time zone. Another one:
`TZ_NAME=America/Chicago image/build.sh all`.

| File | What |
|---|---|
| `lock.json` | pinned kernel, firmware and driver sources, with checksums |
| `packages.list` | the Debian packages, and why each is there |
| `layout.conf` | partition sizes |
| `boot/` | `config.txt`, `cmdline.txt` |
| `root/` | files copied as is: the LAN Devil service, fstab, fixed MAC |
| `customize.sh` | turns plain Debian into the image |
| `check.sh`, `smoke/` | checks on the result, and the QEMU boot |

## What the tests can't show

QEMU has no CardputerZero LCD, keyboard, Ethernet chip, battery or power
switch: there the app draws on HDMI. After changing the kernel, drivers,
`config.txt` or `cmdline.txt`, boot a real device.

## Updating

The kernel, its headers and M5Stack's drivers move together: change them in
`lock.json`, then run `all` and `smoke`. For newer Debian packages, change
`debian_snapshot` to a timestamp from snapshot.debian.org.

## Wi-Fi

The driver, firmware, NetworkManager and dnsmasq are in the image so a later
version can run a hotspot. The radio is off at every boot
(`root/usr/share/landevil/NetworkManager.state`).
