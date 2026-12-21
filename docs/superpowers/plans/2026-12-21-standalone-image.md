# LAN Devil Standalone Image Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One command builds a flashable `.img.xz` that boots a CardputerZero straight into LAN Devil.

**Architecture:** The app gains a `--standalone` mode (power menu, battery, data folder). `image/` builds a minimal Debian 13 arm64 root with mmdebstrap in an arm64 podman container, unpacks a pinned Raspberry Pi kernel, compiles M5Stack's drivers against it, and packs three partitions. A systemd service runs the app as root.

**Tech Stack:** Python 3 + Pillow, bash, podman (rootless, qemu-aarch64 binfmt already present), mmdebstrap, systemd, NetworkManager, lldpd.

**Spec:** `docs/superpowers/specs/2026-12-21-standalone-image-design.md`

## Global Constraints

- Work on branch `standalone-image`; never push.
- Without `--standalone`, app behavior is unchanged (store and uConsole builds).
- Wi-Fi driver, firmware and hotspot support are included, but the radio is off at every boot. The hotspot UI and PDF export are later features.
- No Bluetooth, SSH, sudo, getty, desktop or launcher in the image.
- Nothing may require the Fn key: menus accept F/X as up/down.
- Root is mounted read-only; only `/data` (FAT32, label `LANDEVIL`) persists.
- Every downloaded deb is checked by SHA-256, every git source by commit.
- Kernel `6.18.60+rpt-rpi-v8`; Debian snapshot `20261121T000000Z`; driver
  repo `m5stack/m5stack-linux-dtoverlays` at `a3fd3e83c0247e16e194e7e40f7fc1f5be933dd4`.
- The build never writes to a block device. The user flashes.

## Review Focus

1. Data partition missing or corrupt: app still boots, LOG shows "can't write". (Task 1)
2. Power yanked just after a port is logged: the row is on the card. (Task 1)
3. No battery reading (driver absent): header draws without it, no crash. (Task 2)
4. Esc held during a running probe or joined VLAN: the menu opens, Cancel leaves the job running, Power off/Restart run the normal cleanup. (Task 2)
5. Booting with no cable, then plugging in: STAT picks up `eth0`. (Task 5 checks the `.link` file; Task 6 on hardware)

## File Structure

| File | Responsibility |
|---|---|
| `appliance.py` (new) | battery reading, data folder, power commands |
| `landevil.py`, `portlog.py` | `--standalone`, menu, header battery, data paths |
| `packaging/build_deb.py` | ship `appliance.py` |
| `image/build.sh` | host entry point |
| `image/Containerfile`, `image/lock.json` | build container, pinned inputs |
| `image/build-image.sh` | steps in the container: `fetch`, `drivers`, `image`, `check`, `smoke`, `test` |
| `image/customize.sh` | mmdebstrap hook: files, units, fstab |
| `image/packages.list`, `image/layout.conf` | package roots, partition sizes |
| `image/boot/{config.txt,cmdline.txt}` | boot files |
| `image/root/` | files copied as is into the image |
| `tests/test_standalone.py` | app tests |

---

### Task 1: Data folder

**Files:** Create `appliance.py`, `tests/test_standalone.py`, `image/Containerfile`, `image/build.sh`; modify `portlog.py`, `landevil.py` (`screenshot`), `packaging/build_deb.py` (`APP_FILES`).

**Interfaces:** Produces `appliance.data_dir() -> str | None` (value of `LANDEVIL_DATA`, `None` if unset or empty); `image/build.sh STEP`.

- [ ] **Step 1:** Create `image/Containerfile`: `debian:trixie` arm64 pinned to digest `sha256:9c6e381421d0f48d1b8133e573f33c185ee16cbf505eda9c4a8a4791b25ea8a6`, with `mmdebstrap dpkg-dev ca-certificates curl git jq xz-utils e2fsprogs libarchive13t64 dosfstools mtools fdisk make gcc-14 gcc-14-for-host linux-base libc6-dev bc bison flex kmod device-tree-compiler cpp binutils pahole python3 python3-pil python3-numpy fonts-dejavu-core libelf1t64 libssl3t64 qemu-system-arm`. Create `image/build.sh`: builds it with `podman build --platform linux/arm64`, then runs a step `--privileged` with the repo read-only at `/src`, volume `landevil-image` at `/work`, and `build/` at `/out`. Step `test` runs `python3 -B -m unittest discover -s tests` from `/src`.
- [ ] **Step 2:** Run `image/build.sh test`. Expected: all existing tests pass, no PIL import errors.
- [ ] **Step 3:** Write failing tests:

```python
def test_log_goes_to_data_dir(self):          # env LANDEVIL_DATA=<tmp>, LANDEVIL_LOG unset
    self.assertEqual(portlog.PortLog().path, os.path.join(tmp, "ports.csv"))
    self.assertEqual(portlog.PortLog().display_path(), "LANDEVIL/ports.csv")
def test_append_is_synced(self):              # os.fsync patched
    self.assertTrue(log.append({"switch": "sw1"})); fsync.assert_called()
def test_missing_data_partition_reports(self): # LANDEVIL_DATA under a regular file, so makedirs fails
    self.assertFalse(log.append({"switch": "sw1"})); self.assertIn("can't write", log.error)
def test_screenshot_goes_to_data_dir(self):
    a.screenshot(); self.assertEqual(len(os.listdir(os.path.join(tmp, "screenshots"))), 1)
def test_store_package_ships_every_module(self):
    self.assertIn("appliance.py", build_deb.APP_FILES)
```

- [ ] **Step 4:** Run them; expected FAIL (no `appliance`).
- [ ] **Step 5:** Implement. `LANDEVIL_LOG` still wins over `LANDEVIL_DATA`. `append` flushes and fsyncs in every mode. The saved message in standalone reads `saved LANDEVIL/screenshots/<name>`.
- [ ] **Step 6:** `image/build.sh test` passes. Commit.

### Task 2: Power menu and battery

**Files:** Modify `appliance.py`, `landevil.py`, `tests/test_standalone.py`.

**Interfaces:**
- Consumes: `appliance.data_dir()`.
- Produces: `appliance.battery(root="/sys/class/power_supply") -> tuple[int, bool] | None` (percent, charging; first supply whose `type` is `Battery`); `appliance.power(action: str)` running `systemctl --no-block poweroff|reboot`; `App(..., standalone=False)`; `App.menu: int | None`; `App.exit_action: str | None`; CLI flag `--standalone`.

- [ ] **Step 1:** Write failing tests:

```python
MENU = ["Power off", "Restart", "Cancel"]     # landevil.POWER_MENU
def test_long_esc_opens_menu(self):           # esc_down set LONG_PRESS ago, then tick()
    self.assertEqual(a.menu, 0); self.assertFalse(a.quit)
def test_store_long_esc_still_quits(self):    # standalone=False
    self.assertTrue(a.quit); self.assertIsNone(a.menu)
def test_letters_move_and_enter_picks(self):  # X = down, F = up
    press(a, KEY["X"]); press(a, KEY["ENTER"])
    self.assertEqual(a.exit_action, "reboot"); self.assertTrue(a.quit)
def test_cancel_keeps_job_running(self):      # Esc, and Enter on Cancel
    self.assertIsNone(a.menu); self.assertFalse(a.quit); self.assertFalse(job.stop.is_set())
def test_releasing_esc_does_not_close_menu(self):
    a.on_key(KEY["ESC"], 0); self.assertEqual(a.menu, 0)
def test_battery(self):                       # fake sysfs tree: Mains + Battery, 87, Charging
    self.assertEqual(appliance.battery(tmp), (87, True))
def test_battery_absent_or_garbled(self):
    self.assertIsNone(appliance.battery("/nonexistent"))
def test_header_renders_with_and_without_battery(self):  # every screen, and with a joined VLAN
    a.battery = None; a.render(); a.battery = (9, False); a.render()
```

- [ ] **Step 2:** Run; expected FAIL.
- [ ] **Step 3:** Implement. While the menu is open every other key is ignored and jobs keep running. `refresh()` reads the battery at most every 10 s, only in standalone. The battery sits at the right end of the header, 22 px wide, percent as text; green while charging, red at 15% or less; tabs shift left and the wordmark drops out when there is no room. The STAT footer hint becomes `Hold Esc for power menu`. Standalone never shows the permissions pop-up.
- [ ] **Step 4:** In `main()`, after `app.shutdown()`: for `poweroff` show `Shutting down` / `Then slide the side switch off` instead of the black frame, then call `appliance.power`. For `reboot` show `Restarting`.
- [ ] **Step 5:** Add the menu and battery screens to `--preview` (names `power-menu`, `battery`), render, and look at the PNGs for overlap.
- [ ] **Step 6:** `image/build.sh test` passes. Commit.

### Task 3: Kernel and drivers

**Files:** Create `image/lock.json`, `image/build-image.sh` (steps `fetch`, `drivers`).

**Interfaces:** Produces in `/work`: `cache/debs/`, `cache/git/m5stack-linux-dtoverlays`, and `stage/` (a root tree with `usr/lib/modules/6.18.60+rpt-rpi-v8/`, `usr/lib/firmware/`, `usr/lib/udev/rules.d/`) and `boot/` (FAT contents without config/cmdline).

- [ ] **Step 1:** Write `lock.json` with name, URL, SHA-256 for `linux-image`, `linux-base`, `linux-headers` (arch and common), `linux-kbuild` at `1:6.18.60-1+rpt1` `raspi-firmware` `1:1.20260915-1` and `firmware-brcm80211` (Raspberry Pi's build), plus the driver commit. Values come from Raspberry Pi's archive index; cross-check the hashes against `therezor/CardPuterZeroOS` `os/lock.json`.
- [ ] **Step 2:** `fetch`: download, verify, stop on any mismatch. Run twice; the second run downloads nothing.
- [ ] **Step 3:** `drivers`: install headers in the container and build with `KERNELDIR=/usr/src/linux-headers-6.18.60+rpt-rpi-v8 ARCH=arm64 CC=gcc-14 CONFIG_CARDPUTERO_V0_5=y`, target `all`, in `CardputerZero st7789v-1.0 tca8418-1.0 m5ioe1-1.0 bq27220-1.0`. Never run their `install` targets: they write to absolute paths. Audio, camera and IMU drivers are left out.
- [ ] **Step 4:** Stage these modules in `extra/`: `gpio-forwarder powerfail_suo panel-mipi-dbi-m pwm_bl_m5stack tca8418_keypad_m5stack m5ioe1 bq27xxx_battery bq27xxx_battery_i2c`; also `cardputerzero,st7789v_lcd.bin` and the LCD and keyboard udev rules. Unpack (`dpkg -x`, not install, so no initramfs is pulled in) the kernel deb, then run `depmod`.
- [ ] **Step 5:** Fill `boot/`: `bootcode.bin start.elf fixup.dat LICENCE.broadcom` from raspi-firmware, `kernel8.img`, `bcm2710-rpi-cm0.dtb`, `bcm2710-rpi-3-b.dtb` (for the QEMU test), stock `overlays/`, and `cardputerzero-v5-overlay.dtbo`, `bq27220_v5.dtbo`.
- [ ] **Step 6:** Verify in the step itself: each module's `vermagic` starts with the kernel release, and `modules.alias` has a match for USB `0fe6:9900` (the Ethernet chip). Commit.

### Task 4: Root filesystem and image

**Files:** Create `image/packages.list`, `image/layout.conf`, `image/customize.sh`, `image/boot/*`, `image/root/**`; modify `image/build-image.sh` (step `image`), `image/build.sh`.

**Interfaces:** Consumes `/work/stage`, `/work/boot`. Produces `build/landevil-cardputerzero-<version>.img.xz` and `.sha256`; version comes from `app-builder.json`.

- [ ] **Step 1:** `packages.list`: `systemd-sysv udev dbus kmod iproute2 iputils-ping e2fsprogs dosfstools tzdata systemd-timesyncd network-manager wpasupplicant wireless-regdb dnsmasq-base lldpd python3 python3-pil python3-numpy fonts-dejavu-core`. mmdebstrap `--variant=minbase`, Recommends off, from the pinned snapshot.
- [ ] **Step 2:** `layout.conf`: disk ID `0x4c444556`; boot 128 MiB FAT32 `BOOT`; root 1024 MiB ext4 `rootfs`; data 256 MiB FAT32 `LANDEVIL`; 4 MiB alignment.
- [ ] **Step 3:** `config.txt`: `arm_64bit=1`, `boot_delay=0`, `disable_splash=1`, `camera_auto_detect=0`, `display_auto_detect=0`, `dtparam=i2c_arm=on`, `dtparam=spi=on`, `dtparam=audio=off`, `enable_uart=1` (fixes the core clock the panel's SPI depends on), overlays `vc4-kms-v3d,cma-64`, `dwc2`, `cardputerzero-v5-overlay`, `bq27220_v5`, `disable-bt`. `cmdline.txt`: `console=tty1 root=PARTUUID=4c444556-02 rootfstype=ext4 ro rootwait fsck.repair=yes fbcon=map:off vt.global_cursor_default=0 quiet loglevel=3`.
- [ ] **Step 4:** `fstab`: `/` ro; `/data` by PARTUUID `-03`, `vfat noatime,flush,nofail,x-systemd.device-timeout=5s`, fsck pass 2; tmpfs on `/tmp /var/tmp /var/log /var/lib/NetworkManager /var/lib/systemd`. `/etc/resolv.conf` links to `/run/NetworkManager/resolv.conf`. Journald `Storage=volatile`. Hostname `landevil`. A tmpfiles rule seeds `/var/lib/NetworkManager/NetworkManager.state` with `WirelessEnabled=false` before NetworkManager starts, so Wi-Fi is off at every boot. Empty `/etc/machine-id`. Root password locked.
- [ ] **Step 5:** `landevil.service`:

```ini
[Unit]
Description=LAN Devil
After=data.mount
StartLimitIntervalSec=0
[Service]
Environment=LANDEVIL_DATA=/data PYTHONUNBUFFERED=1
ExecStart=/usr/bin/python3 /opt/landevil/landevil.py --standalone
Restart=always
RestartSec=1
[Install]
WantedBy=multi-user.target
```

  App files are `build_deb.APP_FILES`, copied to `/opt/landevil` and byte-compiled, since root is read-only.
- [ ] **Step 6:** `landevil-mac.service` (oneshot, before `systemd-udevd.service`, `DefaultDependencies=no`) writes `/run/systemd/network/10-lan.link` matching `ID_VENDOR_ID=0fe6 ID_MODEL_ID=9900`, with `Name=eth0` and `MACAddress=02:` + the last 5 bytes of `/proc/device-tree/serial-number`. With no readable serial it writes the file without `MACAddress`.
- [ ] **Step 7:** Enable only `landevil`, `landevil-mac`, `NetworkManager`, `lldpd`, `systemd-timesyncd`. Mask `getty@tty1`, `autovt@`, `serial-getty@`, `ctrl-alt-del.target`, `NetworkManager-wait-online`, `apt-daily*`, `systemd-backlight@`. Time zone from `TZ_NAME`, which `build.sh` defaults to the host's.
- [ ] **Step 8:** Pack: `mke2fs -d rootfs.tar`, `mkfs.vfat` + `mcopy`, `sfdisk` on a sparse file, `xz -T0`. No loop devices. If mmdebstrap cannot run in rootless podman, stop and report rather than switching to `sudo`.
- [ ] **Step 9:** Run `image/build.sh all` (fetch, drivers, image). Expected: the `.img.xz` in `build/`. Commit.

### Task 5: Checks and QEMU boot

**Files:** Modify `image/build-image.sh` (steps `check`, `smoke`), `image/build.sh` (`all` runs `check`).

- [ ] **Step 1:** `check` fails unless: three partitions with the expected labels; `e2fsck -fn` and `fsck.vfat -n` clean; every file named in `config.txt` exists; `import PIL, numpy` and `landevil.py --preview` work in a chroot; enabled units equal the Task 4 list; `fstab` and `cmdline.txt` both say `ro`; `brcmfmac` and the CM0's 43439 firmware are present and the Wi-Fi-off seed is in place; the MAC script, given a fake serial `00000000a1b2c3d4`, writes `Name=eth0` and `MACAddress=02:00:a1:b2:c3:d4`, and given none writes no `MACAddress`; and none of `sudo openssh-server bluez` is installed.
- [ ] **Step 2:** Prove the check bites: delete one overlay from a copy, expect failure.
- [ ] **Step 3:** `smoke`: boot a copy in `qemu-system-aarch64 -M raspi3b` with a persistent-journal drop-in (its copy's `/var/log` tmpfs line removed and root mounted rw), then read the journal. Expect: `/data` mounted, `Started landevil.service`, no `emergency.target`. The app itself exits there because QEMU has no LCD; expect systemd to restart it.
- [ ] **Step 4:** Smoke again with the data partition zeroed. Expect `landevil.service` still starts. Commit.

### Task 6: Docs and hardware test

**Files:** Modify `README.md`; create `image/README.md`, `image/NOTICE`.

- [ ] **Step 1:** README section "Standalone image": what it is, flash with Raspberry Pi Imager (Use custom, no OS customisation), where the logs are, how to switch off. `image/README.md`: build command, `TZ_NAME`, updating pins. `NOTICE`: kernel and driver sources with versions, and credit to Gh0st OS (MIT) for the build approach.
- [ ] **Step 2:** The user flashes a spare card and works through: logo then STAT, no text or errors; boot time; keys incl. F/X/Z/C; no cable then plug in; neighbor, DHCP probe, VLAN watch, ARP; battery; hold Esc, each menu item; same MAC after restart; pull power after a log row, row survives; card shows `LANDEVIL/ports.csv` on a computer.
- [ ] **Step 3:** Fix what that finds, rebuild, commit. The image is not called working until this passes.
