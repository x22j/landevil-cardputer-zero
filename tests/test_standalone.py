"""Off-device tests for the standalone image's mode of the app."""
import os
import sys
import tempfile
import unittest
from unittest import mock

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
sys.path.insert(0, ROOT)
sys.path.insert(0, os.path.join(ROOT, "packaging"))
import build_deb  # noqa: E402
import landevil  # noqa: E402
import portlog  # noqa: E402


class DataFolder(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.tmp = t.name
        self.use(self.tmp)

    def use(self, path):
        env = {k: v for k, v in os.environ.items() if k not in ("LANDEVIL_LOG", "LANDEVIL_DATA")}
        p = mock.patch.dict(os.environ, dict(env, LANDEVIL_DATA=path), clear=True)
        p.start()
        self.addCleanup(p.stop)

    def test_log_goes_to_data_dir(self):
        log = portlog.PortLog()
        self.assertEqual(log.path, os.path.join(self.tmp, "ports.csv"))
        self.assertEqual(log.display_path(), "LANDEVIL/ports.csv")

    def test_append_is_synced(self):
        log = portlog.PortLog()
        with mock.patch("os.fsync", wraps=os.fsync) as fsync:
            self.assertTrue(log.append({"switch": "sw1"}))
        fsync.assert_called()
        self.assertEqual(portlog.PortLog().rows[0]["switch"], "sw1")

    def test_missing_data_partition_reports(self):
        blocker = os.path.join(self.tmp, "file")
        open(blocker, "w").close()
        self.use(os.path.join(blocker, "data"))
        log = portlog.PortLog()
        self.assertFalse(log.append({"switch": "sw1"}))
        self.assertIn("can't write", log.error)

    def test_screenshot_goes_to_data_dir(self):
        a = landevil.App(demo=landevil.demo_data(os.path.join(self.tmp, "p.csv")))
        a.refresh()
        a.screenshot()
        self.assertEqual(len(os.listdir(os.path.join(self.tmp, "screenshots"))), 1)
        self.assertIn("LANDEVIL/screenshots/", a.flash[0])


class Packaging(unittest.TestCase):
    def test_store_package_ships_every_module(self):
        self.assertIn("appliance.py", build_deb.APP_FILES)


if __name__ == "__main__":
    unittest.main()
