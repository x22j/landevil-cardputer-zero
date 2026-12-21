"""
appliance.py -- what the standalone image adds around the app.

The image (see image/) boots straight into LAN Devil with nothing behind
it, so the app itself has to know where the data partition is.
"""

import os


def data_dir():
    """The LANDEVIL partition's mount point in the standalone image, else None."""
    return os.environ.get("LANDEVIL_DATA") or None
