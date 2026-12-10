"""F/X/Z/C work as arrows on the Cardputer, without Fn."""
import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import landevil  # noqa: E402
from device import CHARS, KEY  # noqa: E402

CODE = {c: k for k, c in CHARS.items()}


def app(screen="STAT", **kw):
    a = landevil.App(demo=landevil.demo_data(os.path.join(tempfile.mkdtemp(), "p.csv")), **kw)
    a.screen = landevil.SCREENS.index(screen)
    for k in a.fields:
        a.fields[k] = ""
    return a


def press(a, *keys):
    for k in keys:
        code = KEY[k] if k in KEY else CODE[k]
        a.on_key(code, 1)
        a.on_key(code, 0)


def name(a):
    return landevil.SCREENS[a.screen]


class LetterNav(unittest.TestCase):
    def test_moves_on_every_tab(self):
        for i, s in enumerate(landevil.SCREENS):
            n = len(landevil.SCREENS)
            a = app(s)
            press(a, "c")
            self.assertEqual(a.screen, (i + 1) % n)
            a = app(s)
            press(a, "z")
            self.assertEqual(a.screen, (i - 1) % n)
            a = app(s)
            press(a, "x", "x", "f")
            self.assertEqual(a.scroll[s], 1)
            self.assertFalse(a.typing)

    def test_other_key_starts_typing_then_all_letters_type(self):
        for s in ("PING", "NET", "PORT", "LOG"):
            a = app(s)
            press(a, *"1fxzc")
            self.assertEqual(a.fields[s], "1fxzc")
            self.assertEqual(name(a), s)

    def test_space_starts_typing(self):
        a = app("LOG")
        press(a, "SPACE", "f", "SPACE", "x")
        self.assertEqual(a.fields["LOG"], "f x")

    def test_backspace_starts_typing(self):
        a = app("NET")
        a.fields["NET"] = "a"
        press(a, "BACKSPACE", *"cf")
        self.assertEqual(a.fields["NET"], "cf")

    def test_esc_stops_typing_and_keeps_text(self):
        a = app("LOG")
        press(a, "a", "ESC")
        self.assertEqual((a.typing, a.fields["LOG"], name(a)), (False, "a", "LOG"))
        press(a, "c")
        self.assertEqual(name(a), "STAT")

    def test_enter_runs_and_stops_typing(self):
        a = app("PING")
        with mock.patch.object(a, "start") as start:
            press(a, "a", "ENTER")
        start.assert_called_once_with("PING")
        self.assertFalse(a.typing)

    def test_fn_arrow_and_tab_still_work_while_typing(self):
        for k in ("RIGHT", "TAB"):
            a = app("PING")
            press(a, "a", k)
            self.assertEqual((name(a), a.typing), ("NET", False))

    def test_vlan(self):
        a = app("VLAN")
        with mock.patch.object(a, "vlan_leave") as leave:
            press(a, "2", "0", "x")
            leave.assert_not_called()
            self.assertEqual((a.fields["VLAN"], a.scroll["VLAN"]), ("20", 1))
            press(a, "l")
            leave.assert_called_once()

    def test_uconsole_unchanged(self):
        a = app("PING", letter_nav=False)
        press(a, *"fxzc")
        self.assertEqual((a.fields["PING"], name(a), a.typing), ("fxzc", "PING", False))
        a = app("VLAN", letter_nav=False)
        with mock.patch.object(a, "vlan_leave") as leave:
            press(a, "x")
        leave.assert_called_once()

    def test_renders(self):
        for s in landevil.SCREENS:
            a = app(s)
            a.refresh()
            a.render()
            press(a, "SPACE")
            a.render()


if __name__ == "__main__":
    unittest.main()
