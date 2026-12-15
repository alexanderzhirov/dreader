#!/usr/bin/env python3
"""Register .md and .markdown in a mounted PocketBook's user configuration.

Uses only system/config/extensions.cfg and a small user-space system/bin
launcher. No firmware, other extension registrations or documents are changed.
A backup directory outside the device records the exact prior files (or their
absence); repeated registration performs no writes.
"""
from __future__ import annotations

import argparse
import codecs
import json
import os
from pathlib import Path
import stat
import sys
import tempfile


CONFIG = "system/config/extensions.cfg"
LAUNCHER = "applications/dreader.app"
DISPATCH = "system/bin/dreader.app"
DISPATCH_SCRIPT = (b"#!/bin/sh\n"
                   b'exec /mnt/ext1/applications/dreader.app "$@"\n')
EXTENSIONS = (b"md", b"markdown")
APP = b"dreader.app"
# Book type 1; use the firmware's existing text-document label and icon.
TEXT_ENTRY = b":@Text_file:1:" + APP + b":ICON_TXT"
APP_PATHS = {
    APP,
    b"/mnt/ext1/" + LAUNCHER.encode("ascii"),
    b"/mnt/ext1/" + DISPATCH.encode("ascii"),
}
MAX_CONFIG_BYTES = 1024 * 1024


class RegistrationError(ValueError):
    """Registration cannot be done safely on this configuration."""


def extension_records(original: bytes, prefer_dreader: bool = False) -> bytes:
    """Merge just two extension records, preserving unrelated bytes and EOLs."""
    if len(original) > MAX_CONFIG_BYTES or b"\0" in original:
        raise RegistrationError("Unsupported extensions.cfg content (size/binary)")
    lines = original.splitlines(keepends=True)
    # Preserve the optional UTF-8 BOM separately, including a BOM-only file.
    bom = codecs.BOM_UTF8 if original.startswith(codecs.BOM_UTF8) else b""
    if bom:
        lines = original[len(bom):].splitlines(keepends=True)
    newline = (b"\r\n" if b"\r\n" in original else
               b"\r" if b"\r" in original and b"\n" not in original else b"\n")
    seen = set()
    for i, line in enumerate(lines):
        body = line.rstrip(b"\r\n")
        ending = line[len(body):]
        fields = body.split(b":")
        extension = fields[0].strip().lower()
        if extension not in EXTENSIONS:
            continue
        label = extension.decode("ascii")
        if extension in seen:
            raise RegistrationError(f"Duplicate {label} extension records")
        seen.add(extension)
        if (len(fields) != 5 or not fields[1].strip() or fields[2].strip() != b"1"
                or not fields[4].strip()):
            raise RegistrationError(f"Unsupported {label} extension record (book type 1 required)")
        handlers = fields[3].split(b",")
        if any(not handler.strip() for handler in handlers):
            raise RegistrationError(f"Empty handler in {label} extension record")
        our_handlers = [handler.strip().lower() in APP_PATHS for handler in handlers]
        # A matching bare or absolute dispatch entry at the front already
        # selects DReader; keep the existing exact representation untouched.
        if our_handlers[0]:
            continue
        if not prefer_dreader:
            raise RegistrationError(
                f"{label} already has another default handler; "
                "use --prefer-dreader to keep alternatives and put DReader first")
        # Only the app list changes. In particular preserve the existing
        # translation/icon/type, order and spelling of alternatives.
        fields[3] = b",".join([APP] + [
            handler for handler, ours in zip(handlers, our_handlers) if not ours
        ])
        lines[i] = b":".join(fields) + ending
    merged = b"".join(lines)
    for extension in EXTENSIONS:
        if extension not in seen:
            if merged and not merged.endswith((b"\r", b"\n")):
                merged += newline
            merged += extension + TEXT_ENTRY + newline
    return bom + merged


def safe_directory(mount: Path, relative: str) -> Path:
    """Reject nested symlinks; the actual user filesystem is not a staging tree."""
    path = mount
    for part in Path(relative).parts:
        path = path / part
        if path.is_symlink() or not path.is_dir():
            raise RegistrationError(f"Missing or unsafe device directory: {relative}")
    return path


def safe_file(path: Path) -> bytes | None:
    if path.is_symlink():
        raise RegistrationError(f"Unsafe symbolic link: {path}")
    if not path.exists():
        return None
    if not path.is_file():
        raise RegistrationError(f"Not a regular file: {path}")
    if path.stat().st_size > MAX_CONFIG_BYTES:
        raise RegistrationError(f"File too large: {path}")
    return path.read_bytes()


def atomic_write(path: Path, content: bytes, mode: int | None,
                 original: bytes | None):
    fd, name = tempfile.mkstemp(prefix=".dreader-assoc-", suffix=".tmp", dir=path.parent)
    temp = Path(name)
    try:
        with os.fdopen(fd, "wb") as stream:
            # FAT mounts can synthesize permission bits, which are already
            # correct if the temp and target have the same mode.
            if mode is not None and stat.S_IMODE(os.fstat(stream.fileno()).st_mode) != mode:
                os.fchmod(stream.fileno(), mode)
            stream.write(content)
            stream.flush()
            os.fsync(stream.fileno())
        if safe_file(path) != original:
            raise RegistrationError(f"{path.name} changed during registration")
        os.replace(temp, path)
    finally:
        temp.unlink(missing_ok=True)


def backup_files(backup: Path, files: dict[str, tuple[bytes | None, int | None]]):
    """Exclusive backup directory, with an explicit record of missing files."""
    if not backup.parent.is_dir():
        raise RegistrationError(f"Backup parent directory does not exist: {backup.parent}")
    backup.mkdir(mode=0o700)
    entries = []
    for relative, (content, mode) in files.items():
        name = Path(relative).name
        if content is not None:
            with (backup / name).open("xb") as stream:
                stream.write(content)
                stream.flush()
                os.fsync(stream.fileno())
        entries.append({"path": relative, "existed": content is not None,
                        "backup": name if content is not None else None,
                        "mode": mode})
    with (backup / "manifest.json").open("x", encoding="utf-8") as stream:
        json.dump({"files": entries}, stream, indent=2)
        stream.write("\n")
        stream.flush()
        os.fsync(stream.fileno())


def register(mount: Path, backup: Path, prefer_dreader: bool = False) -> bool:
    mount = mount.resolve(strict=True)
    if not mount.is_dir():
        raise RegistrationError("PocketBook mount must be a directory")
    if backup.is_symlink() or backup.resolve().is_relative_to(mount):
        raise RegistrationError("Backup must be a directory outside the device")
    backup = backup.resolve()
    safe_directory(mount, "applications")
    launcher = mount / LAUNCHER
    if safe_file(launcher) is None:
        raise RegistrationError("Install applications/dreader.app first")
    # Match the working launcher mode, including synthetic FAT mode bits.
    launcher_mode = stat.S_IMODE(launcher.stat().st_mode)
    config_parent = safe_directory(mount, "system/config")
    system = safe_directory(mount, "system")
    dispatch_parent = system / "bin"
    if dispatch_parent.is_symlink() or (dispatch_parent.exists() and not dispatch_parent.is_dir()):
        raise RegistrationError("Missing or unsafe system/bin directory")
    config = config_parent / Path(CONFIG).name
    dispatch = dispatch_parent / Path(DISPATCH).name
    config_original, dispatch_original = safe_file(config), safe_file(dispatch)
    if dispatch_original not in (None, DISPATCH_SCRIPT):
        raise RegistrationError("system/bin/dreader.app is occupied; refusing to replace it")
    config_mode = stat.S_IMODE(config.stat().st_mode) if config_original is not None else None
    dispatch_mode = (stat.S_IMODE(dispatch.stat().st_mode)
                     if dispatch_original is not None else None)
    if dispatch_mode is not None and launcher_mode & 0o111 and not dispatch_mode & 0o111:
        raise RegistrationError("Existing system/bin/dreader.app lacks launcher execute permissions")
    # This is a per-extension override table, not a replacement firmware
    # table. The primary KOReader implementation commits only the formats
    # selected in file_ext_assoc.lua (even an empty list on Disable All);
    # PocketBook retains stock defaults for unlisted extensions.
    # https://github.com/koreader/koreader/blob/master/frontend/ui/elements/file_ext_assoc.lua
    # https://github.com/koreader/koreader/blob/master/frontend/device/pocketbook/device.lua
    merged = extension_records(config_original or b"", prefer_dreader)
    if merged == config_original and dispatch_original == DISPATCH_SCRIPT:
        return False
    backup_files(backup, {CONFIG: (config_original, config_mode),
                          DISPATCH: (dispatch_original, dispatch_mode)})

    # Install the indirection first, before enabling a handler that needs it.
    # If the config fails to update, roll back just the newly created file.
    made_directory = False
    created_dispatch = False
    try:
        if not dispatch_parent.exists():
            dispatch_parent.mkdir()
            made_directory = True
        if dispatch_original is None:
            atomic_write(dispatch, DISPATCH_SCRIPT, launcher_mode, None)
            created_dispatch = True
        if merged != config_original:
            atomic_write(config, merged, config_mode, config_original)
    except BaseException:
        if (created_dispatch and safe_file(config) == config_original
                and safe_file(dispatch) == DISPATCH_SCRIPT):
            dispatch.unlink()
        if made_directory:
            # A changed directory may contain a user's new file. Never remove it.
            if not any(dispatch_parent.iterdir()):
                dispatch_parent.rmdir()
        raise
    return True


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mount", type=Path, help="mounted PocketBook internal storage")
    parser.add_argument("--backup", type=Path, required=True,
                        help="new backup directory outside the device")
    parser.add_argument("--prefer-dreader", action="store_true",
                        help="put DReader first for existing Markdown records, keeping alternatives")
    args = parser.parse_args()
    try:
        changed = register(args.mount, args.backup, args.prefer_dreader)
    except (OSError, ValueError) as error:
        print(f"DReader Markdown registration failed: {error}", file=sys.stderr)
        return 1
    print("DReader Markdown association registered" if changed
          else "DReader Markdown association already registered")
    return 0


if __name__ == "__main__":
    sys.exit(main())
