"""Off-device tests for the standalone image's mode of the app."""
import os
import sys
import tempfile
import time
import unittest
from unittest import mock

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
sys.path.insert(0, ROOT)
sys.path.insert(0, os.path.join(ROOT, "packaging"))
import appliance  # noqa: E402
import build_deb  # noqa: E402
import landevil  # noqa: E402
import portlog  # noqa: E402
from device import KEY  # noqa: E402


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


KEYS = dict(KEY, F=33, X=45)               # the Cardputer's no-Fn arrows


def make_app(standalone=True):
    tmp = tempfile.TemporaryDirectory()
    a = landevil.App(demo=landevil.demo_data(os.path.join(tmp.name, "p.csv")), standalone=standalone)
    a._tmp = tmp                           # lives as long as the app
    a.refresh()
    return a


def press(a, code):
    a.on_key(code, 1)
    a.on_key(code, 0)


def hold_esc(a):
    a.on_key(KEY["ESC"], 1)
    a.esc_down = time.monotonic() - landevil.LONG_PRESS
    a.tick()


class PowerMenu(unittest.TestCase):
    def test_long_esc_opens_menu(self):
        a = make_app()
        hold_esc(a)
        self.assertEqual(landevil.POWER_MENU, ["Power off", "Restart", "Cancel"])
        self.assertEqual(a.menu, 0)
        self.assertFalse(a.quit)

    def test_store_long_esc_still_quits(self):
        a = make_app(standalone=False)
        hold_esc(a)
        self.assertTrue(a.quit)
        self.assertIsNone(a.menu)
        self.assertIsNone(a.exit_action)

    def test_releasing_esc_does_not_close_menu(self):
        a = make_app()
        hold_esc(a)
        a.on_key(KEY["ESC"], 0)
        self.assertEqual(a.menu, 0)

    def test_enter_on_first_entry_powers_off(self):
        a = make_app()
        hold_esc(a)
        press(a, KEY["ENTER"])
        self.assertEqual(a.exit_action, "poweroff")
        self.assertTrue(a.quit)

    def test_letters_move_and_enter_picks(self):
        a = make_app()
        hold_esc(a)
        for k in "XXFX":                   # down, down, up, down: lands on Cancel
            press(a, KEYS[k])
        self.assertEqual(a.menu, 2)
        press(a, KEYS["F"])
        press(a, KEY["ENTER"])
        self.assertEqual(a.exit_action, "reboot")
        self.assertTrue(a.quit)

    def test_cancel_keeps_job_running(self):
        for keys in (["ESC"], ["DOWN", "DOWN", "ENTER"]):
            a = make_app()
            a.screen = landevil.SCREENS.index("PING")
            job = a.jobs["PING"] = landevil._Done({}, running=True)
            hold_esc(a)
            a.on_key(KEY["ESC"], 0)
            for k in keys:
                press(a, KEY[k])
            self.assertIsNone(a.menu)
            self.assertFalse(a.quit)
            self.assertFalse(job.stop.is_set())

    def test_other_keys_are_ignored_under_the_menu(self):
        a = make_app()
        hold_esc(a)
        press(a, KEY["TAB"])
        self.assertEqual((a.screen, a.menu), (0, 0))

    def test_power_runs_systemctl(self):
        with mock.patch("subprocess.run") as run:
            appliance.power("reboot")
        self.assertEqual(run.call_args[0][0], ["systemctl", "--no-block", "reboot"])


class Battery(unittest.TestCase):
    def supply(self, root, name, **attrs):
        os.mkdir(os.path.join(root, name))
        for k, v in attrs.items():
            with open(os.path.join(root, name, k), "w") as f:
                f.write(v + "\n")

    def test_reads_the_battery_not_the_charger(self):
        with tempfile.TemporaryDirectory() as t:
            self.supply(t, "ac", type="Mains", online="1")
            self.supply(t, "bq27220-0", type="Battery", capacity="87", status="Charging")
            self.assertEqual(appliance.battery(t), (87, True))

    def test_absent_or_garbled(self):
        self.assertIsNone(appliance.battery("/nonexistent"))
        with tempfile.TemporaryDirectory() as t:
            self.supply(t, "bq27220-0", type="Battery", capacity="", status="Unknown")
            self.assertIsNone(appliance.battery(t))

    def test_header_renders_with_and_without_battery(self):
        a = make_app()
        for joined in (False, True):
            if joined:
                a.vjoin = landevil._Done({"state": "up", "vid": 4094, "iface": "eth0.4094",
                                        "ack": {"yiaddr": "10.30.0.57", "prefix": 24,
                                                "router": ["10.30.0.1"]}})
            for a.screen in range(len(landevil.SCREENS)):
                a.battery = None
                plain = a.render().crop((200, 0, 320, 18)).tobytes()
                a.battery = (9, False)
                self.assertNotEqual(plain, a.render().crop((200, 0, 320, 18)).tobytes())


class Packaging(unittest.TestCase):
    def test_store_package_ships_every_module(self):
        self.assertIn("appliance.py", build_deb.APP_FILES)


if __name__ == "__main__":
    unittest.main()
