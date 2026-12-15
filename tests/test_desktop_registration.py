"""Host-only tests for desktop registration; no physical device access."""
import copy
import json
from pathlib import Path
import subprocess
import struct
import sys
import tempfile
import unittest


TOOL = Path(__file__).resolve().parents[1] / "tools/device/register-desktop.py"
APP_ID = "U_dreader"
EXPECTED = {
    "path": "/mnt/ext1/applications/dreader.app",
    "title": "DReader",
    "icon": {"path": "applications/dreader/icons/dreader.bmp"},
    "focused_icon": {"path": "applications/dreader/icons/dreader_f.bmp"},
}


class LauncherIconTest(unittest.TestCase):
    def test_windows_8bit_grayscale_and_inverse(self):
        directory = TOOL.parents[2] / "assets/icon"
        bitmaps = [(directory / name).read_bytes()
                   for name in ("dreader.bmp", "dreader_f.bmp")]
        palette = bytes(v for i in range(256) for v in (i, i, i, 0))
        for data in bitmaps:
            self.assertEqual(data[:2], b"BM")
            self.assertEqual(struct.unpack_from("<IiiHHI", data, 14),
                             (40, 106, 106, 1, 8, 0))
            self.assertEqual(struct.unpack_from("<I", data, 10)[0], 1078)
            self.assertEqual(data[54:1078], palette)
            self.assertEqual(len(data), 1078 + 108 * 106)
        for row in range(106):
            start = 1078 + row * 108
            self.assertTrue(all(a + b == 255 for a, b in
                                zip(*(data[start:start + 106] for data in bitmaps))))


class DesktopRegistrationTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        self.mount = root / "pocketbook"
        self.backup = root / "original-view.json"
        self.config = self.mount / "system/config/desktop/view.json"
        self.config.parent.mkdir(parents=True)
        self.original = {
            "version": "4",
            "applications": {
                "_comment": ["Schema comment"],
                "PB_Calc": {"title": "Калькулятор", "icon": "custom.bmp"},
                "U_other": {"path": "applications/other.app", "title": "Other"},
            },
            "view": {
                "_comment": ["group schema"],
                "groups": [
                    {"title": "@General", "sort": "title", "apps": ["PB_Calc"]},
                    {"title": "My Apps", "apps": ["U_other"], "custom": True},
                ],
            },
            "extra": [1, "α", {"nested": 2}],
        }
        self.write_config(self.original)
        for name in (
            "applications/dreader.app",
            "applications/dreader/icons/dreader.bmp",
            "applications/dreader/icons/dreader_f.bmp",
        ):
            path = self.mount / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"fixture")

    def write_config(self, data):
        self.config.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n",
                               encoding="utf-8")

    def run_tool(self, backup=None):
        return subprocess.run([sys.executable, str(TOOL), str(self.mount),
                               "--backup", str(backup or self.backup)],
                              capture_output=True, text=True)

    def assert_refused(self, backup=None):
        original = self.config.read_bytes()
        result = self.run_tool(backup)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.config.read_bytes(), original)
        self.assertFalse((backup or self.backup).exists())
        self.assertEqual(list(self.config.parent.glob(".dreader-view-*")), [])

    def test_registration_idempotent(self):
        original_bytes = self.config.read_bytes()
        result = self.run_tool()
        self.assertEqual(result.returncode, 0, result.stderr)
        expected = copy.deepcopy(self.original)
        expected["applications"][APP_ID] = EXPECTED
        expected["view"]["groups"][0]["apps"].append(APP_ID)
        self.assertEqual(json.loads(self.config.read_bytes()), expected)
        self.assertEqual(self.backup.read_bytes(), original_bytes)
        registered_bytes = self.config.read_bytes()
        registered_time = self.config.stat().st_mtime_ns
        backup_time = self.backup.stat().st_mtime_ns
        result = self.run_tool()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("already registered", result.stdout)
        self.assertEqual(self.config.read_bytes(), registered_bytes)
        self.assertEqual(self.config.stat().st_mtime_ns, registered_time)
        self.assertEqual(self.backup.read_bytes(), original_bytes)
        self.assertEqual(self.backup.stat().st_mtime_ns, backup_time)

    def test_upgrade_relative_launcher_preserves_working_icons(self):
        previous = copy.deepcopy(self.original)
        previous["applications"][APP_ID] = {
            **EXPECTED, "path": "applications/dreader.app",
        }
        previous["view"]["groups"][0]["apps"].append(APP_ID)
        self.write_config(previous)
        original = self.config.read_bytes()
        result = self.run_tool()
        self.assertEqual(result.returncode, 0, result.stderr)
        updated = copy.deepcopy(previous)
        updated["applications"][APP_ID]["path"] = EXPECTED["path"]
        self.assertEqual(json.loads(self.config.read_bytes()), updated)
        self.assertEqual(self.backup.read_bytes(), original)
        repeat = self.run_tool()
        self.assertEqual(repeat.returncode, 0, repeat.stderr)
        self.assertIn("already registered", repeat.stdout)

    def test_preserve_our_unknown_metadata_and_deduplicate(self):
        data = copy.deepcopy(self.original)
        data["applications"][APP_ID] = {
            "path": "/mnt/ext1/applications/DReader.app", "title": "Old name",
            "param": ["-a", "25"], "future": {"field": 1},
        }
        data["view"]["groups"][0]["apps"] += [APP_ID, APP_ID]
        self.write_config(data)
        result = self.run_tool()
        self.assertEqual(result.returncode, 0, result.stderr)
        registered = json.loads(self.config.read_bytes())
        self.assertEqual(registered["applications"][APP_ID],
                         {**EXPECTED, "param": ["-a", "25"], "future": {"field": 1}})
        self.assertEqual(registered["view"]["groups"][0]["apps"], ["PB_Calc", APP_ID])

    def test_id_collision(self):
        self.original["applications"][APP_ID] = {"path": "applications/unrelated.app"}
        self.write_config(self.original)
        self.assert_refused()

    def test_same_launcher_under_other_id(self):
        self.original["applications"]["U_alias"] = {"path": "applications/dreader.app"}
        self.write_config(self.original)
        self.assert_refused()

    def test_casefold_id_collision(self):
        self.original["applications"]["U_DReader"] = {"path": "applications/dreader.app"}
        self.write_config(self.original)
        self.assert_refused()

    def test_existing_group_conflict(self):
        self.original["applications"][APP_ID] = dict(EXPECTED)
        self.original["view"]["groups"][1]["apps"].append(APP_ID)
        self.write_config(self.original)
        self.assert_refused()

    def test_invalid_json(self):
        self.config.write_bytes(b'{"applications": ')
        self.assert_refused()

    def test_duplicate_json_keys(self):
        self.config.write_bytes(b'{"applications": {}, "applications": {}, "view": {}}')
        self.assert_refused()

    def test_missing_general(self):
        self.original["view"]["groups"][0]["title"] = "Not General"
        self.write_config(self.original)
        self.assert_refused()

    def test_backup_inside_device(self):
        self.assert_refused(self.mount / "backup.json")

    def test_existing_backup_is_never_overwritten(self):
        old_config = self.config.read_bytes()
        self.backup.write_bytes(b"precious backup")
        result = self.run_tool()
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.config.read_bytes(), old_config)
        self.assertEqual(self.backup.read_bytes(), b"precious backup")

    def test_missing_icon(self):
        (self.mount / "applications/dreader/icons/dreader_f.bmp").unlink()
        self.assert_refused()


if __name__ == "__main__":
    unittest.main(verbosity=2)
