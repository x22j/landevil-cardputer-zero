"""
appliance.py -- what the standalone image adds around the app.

The image (see image/) boots straight into LAN Devil with nothing behind
it, so the app itself has to know where the data partition is, show the
battery, wake the LCD at boot, and shut the device down.
"""

import glob
import os
import subprocess
import time


def data_dir():
    """The LANDEVIL partition's mount point in the standalone image, else None."""
    return os.environ.get("LANDEVIL_DATA") or None


def _read(path):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return ""


def battery(root="/sys/class/power_supply"):
    """(percent, charging) of the first battery, or None if there's no reading."""
    for d in sorted(glob.glob(os.path.join(root, "*"))):
        if _read(os.path.join(d, "type")) != "Battery":
            continue
        capacity = _read(os.path.join(d, "capacity"))
        if capacity.isdigit():
            return min(100, int(capacity)), _read(os.path.join(d, "status")) == "Charging"
    return None


def wait_for_panel(timeout, root="/"):
    """(framebuffer, DRM node) of the built-in LCD once its driver is up, or
    None after `timeout` s. Never an HDMI monitor, which registers first.
    LANDEVIL_FB overrides the search (the QEMU test has only HDMI)."""
    if os.environ.get("LANDEVIL_FB"):
        return os.environ["LANDEVIL_FB"], None
    graphics, drm = os.path.join(root, "sys/class/graphics"), os.path.join(root, "sys/class/drm")
    end = time.monotonic() + timeout
    while True:
        for d in sorted(glob.glob(os.path.join(graphics, "fb[0-9]*"))):
            if not any(k in _read(os.path.join(d, "name")).lower() for k in ("st7789", "mipi-dbi")):
                continue
            hw = os.path.realpath(os.path.join(d, "device"))
            fb = os.path.join(root, "dev", os.path.basename(d))
            for c in glob.glob(os.path.join(drm, "card[0-9]*")):
                card = os.path.join(root, "dev/dri", os.path.basename(c))
                if (os.path.realpath(os.path.join(c, "device")) == hw
                        and os.path.exists(fb) and os.path.exists(card)):
                    return fb, card
        if time.monotonic() >= end:
            return None
        time.sleep(0.1)


def wake_panel(card):
    """Turn the LCD on. Its driver does that only when a display mode is set,
    and drawing to the framebuffer doesn't set one. Closing the last user of
    the DRM node makes the kernel restore the framebuffer's mode, which does."""
    if card:
        os.close(os.open(card, os.O_RDWR | os.O_CLOEXEC))


def power(action):
    """Queue "poweroff" or "reboot" and return, so the app can exit first.
    On this board poweroff only halts: the side switch cuts the power."""
    subprocess.run(["systemctl", "--no-block", action], timeout=10)
