"""Host tests: install only on disposable fixtures, never on a real device."""
import codecs
import importlib.util
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
TOOL = ROOT / "tools/device/register-markdown.py"
SPEC = importlib.util.spec_from_file_location("register_markdown", TOOL)
association = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(association)
APP = "applications/dreader.app"
CONFIG = "system/config/extensions.cfg"
WRAPPER = "system/bin/dreader.app"
WRAPPER_CONTENT = b'#!/bin/sh\nexec /mnt/ext1/applications/dreader.app "$@"\n'
RECORDS = (b"md:@Text_file:1:dreader.app:ICON_TXT\n"
           b"markdown:@Text_file:1:dreader.app:ICON_TXT\n")


class MarkdownRegistrationTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.host = Path(self.temporary.name)
        self.mount = self.host / "PocketBook"
        self.config = self.mount / CONFIG
        self.wrapper = self.mount / WRAPPER
        self.launcher = self.mount / APP
        self.backup = self.host / "backup"
        self.config.parent.mkdir(parents=True)
        self.launcher.parent.mkdir()
        self.launcher.write_bytes(b"#!/bin/sh\n")
        self.launcher.chmod(0o755)

    def run_tool(self, *args, backup=None):
        return subprocess.run([sys.executable, str(TOOL), str(self.mount), "--backup",
                               str(backup or self.backup), *args],
                              capture_output=True, text=True)

    def require_success(self, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def backup_entries(self):
        return json.loads((self.backup / "manifest.json").read_text())["files"]

    def test_fresh_install_and_idempotency(self):
        self.require_success(self.run_tool())
        self.assertEqual(self.config.read_bytes(), RECORDS)
        self.assertEqual(self.wrapper.read_bytes(), WRAPPER_CONTENT)
        self.assertEqual(stat.S_IMODE(self.wrapper.stat().st_mode), 0o755)
        self.assertEqual(self.backup_entries(), [
            {"path": CONFIG, "existed": False, "backup": None, "mode": None},
            {"path": WRAPPER, "existed": False, "backup": None, "mode": None},
        ])
        old = {path: path.stat().st_mtime_ns for path in (self.config, self.wrapper)}
        self.require_success(self.run_tool())  # backup already exists; no writes
        self.assertEqual(old, {path: path.stat().st_mtime_ns for path in old})
        self.assertEqual(self.config.read_bytes(), RECORDS)

    def test_existing_config_preserved_exactly_even_non_utf8_and_crlf(self):
        original = (codecs.BOM_UTF8 + b"# user comment\xff\r\n"
                    b"epub:@EPUB_file:1:eink-reader.app:ICON_EPUB\r\n"
                    b"pdf:@PDF_file:1:another.app:ICON_PDF\r\n"
                    b"odd field not edited")
        self.config.write_bytes(original)
        self.config.chmod(0o640)
        self.require_success(self.run_tool())
        self.assertEqual(self.config.read_bytes(),
                         original + b"\r\n" + RECORDS.replace(b"\n", b"\r\n"))
        self.assertEqual(stat.S_IMODE(self.config.stat().st_mode), 0o640)
        self.assertEqual((self.backup / "extensions.cfg").read_bytes(), original)
        self.assertEqual(self.backup_entries()[0]["mode"], 0o640)

    def test_existing_foreign_default_requires_explicit_preference(self):
        original = (b"# user settings\n"
                    b"md:@Custom:1:foreign.app,reader.app:ICON_OTHER\n"
                    b"other:@Other:1:other.app:ICON_OTHER\n"
                    b"markdown:@Text_file:1:x.app,dreader.app,y.app:ICON_TXT\n")
        self.config.write_bytes(original)
        refused = self.run_tool()
        self.assertNotEqual(refused.returncode, 0)
        self.assertIn("--prefer-dreader", refused.stderr)
        self.assertFalse(self.backup.exists())
        self.assertFalse(self.wrapper.exists())
        self.assertEqual(self.config.read_bytes(), original)
        self.require_success(self.run_tool("--prefer-dreader"))
        self.assertEqual(self.config.read_bytes(),
                         original.replace(b"foreign.app,reader.app",
                                          b"dreader.app,foreign.app,reader.app")
                                 .replace(b"x.app,dreader.app,y.app",
                                          b"dreader.app,x.app,y.app"))
        self.assertEqual((self.backup / "extensions.cfg").read_bytes(), original)

    def test_own_default_alternative_handlers_and_absolute_dispatch_preserved(self):
        original = (b"md:@Custom:1:/mnt/ext1/applications/dreader.app,x.app:ICON_OTHER\n"
                    b"markdown:@Text_file:1:dreader.app,y.app:ICON_TXT\n")
        self.config.write_bytes(original)
        self.require_success(self.run_tool())
        self.assertEqual(self.config.read_bytes(), original)
        self.assertEqual(self.wrapper.read_bytes(), WRAPPER_CONTENT)
        self.require_success(self.run_tool())

    def test_duplicate_or_invalid_own_extension_records_refused(self):
        for original in (
            RECORDS + b"MD:@Text_file:1:foreign.app:ICON_TXT\n",
            b"md:@Text_file:2:x.app:ICON_TXT\n",
            b"md:@Text_file:1::ICON_TXT\n",
            b"markdown:missing fields\n",
            b"markdown\n",
            b"# invalid config\0\n",
        ):
            with self.subTest(original=original):
                self.config.write_bytes(original)
                self.assertNotEqual(self.run_tool("--prefer-dreader").returncode, 0)
                self.assertEqual(self.config.read_bytes(), original)
                self.assertFalse(self.backup.exists())
                self.assertFalse(self.wrapper.exists())

    def test_occupied_wrapper_never_overwritten(self):
        self.wrapper.parent.mkdir()
        self.wrapper.write_bytes(b"custom user launcher")
        self.assertNotEqual(self.run_tool().returncode, 0)
        self.assertEqual(self.wrapper.read_bytes(), b"custom user launcher")
        self.assertFalse(self.config.exists())
        self.assertFalse(self.backup.exists())

    def test_matching_wrapper_backup_if_config_changed(self):
        self.wrapper.parent.mkdir()
        self.wrapper.write_bytes(WRAPPER_CONTENT)
        self.wrapper.chmod(0o755)
        self.require_success(self.run_tool())
        self.assertEqual((self.backup / "dreader.app").read_bytes(), WRAPPER_CONTENT)
        self.assertEqual(self.backup_entries()[1]["existed"], True)

    def test_non_executable_host_fat_style_mode_matches_installed_launcher(self):
        self.launcher.chmod(0o644)
        self.require_success(self.run_tool())
        self.assertEqual(stat.S_IMODE(self.wrapper.stat().st_mode), 0o644)

    def test_existing_backup_refused_if_changes_needed(self):
        self.backup.mkdir()
        (self.backup / "keep").write_text("original backup")
        self.assertNotEqual(self.run_tool().returncode, 0)
        self.assertEqual(list(self.backup.iterdir()), [self.backup / "keep"])
        self.assertFalse(self.wrapper.exists())
        self.assertFalse(self.config.exists())

    def test_in_device_backup_and_symlinks_refused(self):
        self.assertNotEqual(self.run_tool(backup=self.mount / "backup").returncode, 0)
        outside = self.host / "outside.cfg"
        outside.write_bytes(RECORDS)
        self.config.symlink_to(outside)
        self.assertNotEqual(self.run_tool().returncode, 0)
        self.assertEqual(outside.read_bytes(), RECORDS)
        self.config.unlink()
        external_bin = self.host / "outside-bin"
        external_bin.mkdir()
        self.wrapper.parent.symlink_to(external_bin)
        self.assertNotEqual(self.run_tool().returncode, 0)
        self.assertEqual(list(external_bin.iterdir()), [])
        self.assertFalse(self.backup.exists())

    def test_missing_launcher_refused(self):
        self.launcher.unlink()
        self.assertNotEqual(self.run_tool().returncode, 0)
        self.assertFalse(self.config.exists())
        self.assertFalse(self.backup.exists())

    def test_config_write_failure_rolls_back_only_new_wrapper(self):
        original = b"txt:@Text_file:1:other.app:ICON_TXT\n"
        self.config.write_bytes(original)
        real_write = association.atomic_write

        def fail_config(path, *args):
            if path == self.config:
                raise OSError("simulated interruption")
            return real_write(path, *args)

        with patch.object(association, "atomic_write", fail_config):
            with self.assertRaises(OSError):
                association.register(self.mount, self.backup)
        self.assertEqual(self.config.read_bytes(), original)
        self.assertFalse(self.wrapper.exists())
        self.assertFalse(self.wrapper.parent.exists())
        self.assertEqual((self.backup / "extensions.cfg").read_bytes(), original)

    def test_real_launcher_forwarding_filename_without_shell_expansion(self):
        shutil.copyfile(ROOT / "tools/device/dreader.app", self.launcher)
        self.launcher.chmod(0o755)
        root = self.launcher.parent / "dreader"
        fake = root / "bin/pb740-dreader"
        fake.parent.mkdir(parents=True)
        fake.write_text("#!/usr/bin/env python3\n"
                        "import json, os, sys\n"
                        "with open(os.environ['ARGS_FILE'], 'w') as f:\n"
                        "    json.dump(sys.argv[1:], f, ensure_ascii=False)\n")
        fake.chmod(0o755)
        book_dir = self.mount / "books"
        book_dir.mkdir()
        book = book_dir / "Тест с пробелом ;$(touch WRONG) \' .markdown"
        book.write_text("# Chapter")
        captured = self.host / "args.json"
        self.require_success(self.run_tool())
        # Use the real generated wrapper, substituting only its hardcoded
        # PocketBook mount point in the host fixture.
        subprocess.run(["/bin/sh", "-n", str(self.wrapper)], check=True)
        host_wrapper = self.host / "wrapper.sh"
        host_wrapper.write_bytes(self.wrapper.read_bytes().replace(
            b"/mnt/ext1/applications/dreader.app",
            str(self.launcher).encode("utf-8")))
        env = dict(os.environ, DREADER_DOCUMENT_ROOT=str(book_dir),
                   ARGS_FILE=str(captured))
        subprocess.run(["/bin/sh", str(host_wrapper), str(book)], cwd=self.host,
                       env=env, check=True)
        self.assertEqual(json.loads(captured.read_text()), [str(root), str(book_dir), str(book)])
        self.assertFalse((self.host / "WRONG").exists())


if __name__ == "__main__":
    unittest.main(verbosity=2)
