# LAN Devil standalone image for CardputerZero

Status: approved in conversation 2026-12-21.

## Intent
A microSD image that powers on straight into LAN Devil, with only what it
needs underneath and no sudo/permission errors. Assumed purpose: a dedicated
tester you can hand to a tech.

## Goals
- Fresh minimal Debian 13 arm64, plus the Raspberry Pi kernel/firmware and
  M5Stack's hardware drivers.
- Boot: logo, then STAT. No desktop, launcher, login or permissions pop-up.
- LAN Devil runs as root from a system service and restarts if it crashes.
- lldpd is included.
- Wi-Fi support is in the image but off at every boot, so a later version can
  start a hotspot to pull files off.
- Holding Esc opens Power off / Restart / Cancel.
- Battery level in the header.
- Port log and screenshots go to a "LANDEVIL" partition any computer can read.
- The system partition is read-only.
- One build command produces one .img.xz, flashable with Raspberry Pi Imager.

## Found after approval (builder's calls, to confirm)
- Software cannot cut power on this board; only the side switch can. "Power
  off" shuts down cleanly and tells the user to slide the switch off.
- The Ethernet chip has no address of its own and gets a random MAC at every
  plug. The image derives a fixed one from the board serial, so a unit keeps
  its DHCP lease and does not look like a new device to port security.
- Log times need a clock: network time when online, the board's RTC
  otherwise. Time zone is set at build time, defaulting to the build
  computer's.

## Non-goals
- Bluetooth, SSH, on-device updates (update = reflash).
- Running other CardputerZero apps.
- The hotspot screen and PDF export: wanted later, not in this build.

## Anti-goals
- Breaking or forking the app store / uConsole versions: same code, with
  standalone behavior switched on only in the image.

## Constraints
- Kernel and driver versions must match and be pinned.
- Screen, keyboard, Ethernet and battery can only be proven on the device.
- The owner's Fn key is broken: nothing may require Fn.

## Approaches
1. Fresh minimal Debian image (picked): small and only what we put in; we
   have to assemble kernel, drivers and boot files ourselves.
2. Strip the stock image: quicker start, but a 1.5 GB download base and
   leftovers to chase.

## Left to the builder
Package list, partition sizes, build tooling, how the read-only system
handles temporary files, battery icon style.
