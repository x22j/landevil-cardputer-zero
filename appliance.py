"""
appliance.py -- what the standalone image adds around the app.

The image (see image/) boots straight into LAN Devil with nothing behind
it, so the app itself has to know where the data partition is, show the
battery, and shut the device down.
"""

import glob
import os
import subprocess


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


def power(action):
    """Queue "poweroff" or "reboot" and return, so the app can exit first.
    On this board poweroff only halts: the side switch cuts the power."""
    subprocess.run(["systemctl", "--no-block", action], timeout=10)
