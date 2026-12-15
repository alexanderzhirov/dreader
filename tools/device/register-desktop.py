#!/usr/bin/env python3
"""Register the DReader launcher in a mounted PocketBook desktop config.

Runs on the host only. Never replaces a user's unrelated configuration or
an existing backup. A successful repeated registration does not write files.
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import posixpath
import stat
import sys
import tempfile


APP_ID = "U_dreader"
LAUNCHER = "applications/dreader.app"
DEVICE_LAUNCHER = "/mnt/ext1/" + LAUNCHER
ICON = "applications/dreader/icons/dreader.bmp"
FOCUSED_ICON = "applications/dreader/icons/dreader_f.bmp"
CONFIG = "system/config/desktop/view.json"


class RegistrationError(ValueError):
    """The current device configuration cannot safely be registered."""


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise RegistrationError(f"Duplicate JSON field: {key}")
        result[key] = value
    return result


def reject_constant(value):
    raise RegistrationError(f"Invalid JSON constant: {value}")


def installed_file(mount: Path, relative: str) -> Path:
    path = mount / relative
    if (path.is_symlink() or not path.is_file()
            or not path.resolve().is_relative_to(mount)):
        raise RegistrationError(f"Missing or unsafe device file: {relative}")
    return path


def is_dreader_path(value) -> bool:
    """Recognize the same launcher across firmware userspace path forms."""
    if not isinstance(value, str):
        return False
    normalized = posixpath.normpath(value).casefold()
    prefix = "/mnt/ext1/"
    if normalized.startswith(prefix):
        normalized = normalized[len(prefix):]
    return normalized == LAUNCHER


def update_desktop(data: dict) -> bool:
    """Modify only our registration, returning True if anything changed."""
    if not isinstance(data, dict):
        raise RegistrationError("Desktop root is not an object")
    apps = data.get("applications")
    view = data.get("view")
    if not isinstance(apps, dict) or not isinstance(view, dict):
        raise RegistrationError("Unsupported desktop applications/view schema")
    groups = view.get("groups")
    if not isinstance(groups, list) or any(not isinstance(g, dict) for g in groups):
        raise RegistrationError("Unsupported desktop groups schema")
    general = [g for g in groups if g.get("title") == "@General"]
    if len(general) != 1:
        raise RegistrationError("Expected exactly one @General application group")

    # A different registered app must not take over our id (or launcher).
    for app_id, entry in apps.items():
        if app_id == APP_ID:
            if not isinstance(entry, dict) or not is_dreader_path(entry.get("path")):
                raise RegistrationError(f"Application ID is already occupied: {APP_ID}")
        elif (app_id.casefold() == APP_ID.casefold()
              or (isinstance(entry, dict) and is_dreader_path(entry.get("path")))):
            raise RegistrationError(f"Conflicting application registration: {app_id}")

    general_group = general[0]
    for group in groups:
        if "apps" in group:
            members = group["apps"]
            if not isinstance(members, list) or any(not isinstance(v, str) for v in members):
                raise RegistrationError("Unsupported desktop group membership schema")
            if any(v.casefold() == APP_ID.casefold() and v != APP_ID for v in members):
                raise RegistrationError("Conflicting DReader identifier in a desktop group")
            if group is not general_group and APP_ID in members:
                raise RegistrationError("DReader is already assigned to another group")

    # The firmware resolves relative icon objects, but PB740's desktop
    # did not launch a relative app path. Dispatch the actual on-device path.
    desired = {
        "path": DEVICE_LAUNCHER,
        "title": "DReader",
        "icon": {"path": ICON},
        "focused_icon": {"path": FOCUSED_ICON},
    }
    entry = apps.get(APP_ID, {})
    # Keep unknown DReader metadata (params etc.) as well as every unrelated
    # entry/group/comment. Only our own required title/path/icons are updated.
    updated = {**entry, **desired}
    next_members = []
    added = False
    for member in general_group.get("apps", []):
        if member == APP_ID:
            if added:
                continue
            added = True
        next_members.append(member)
    if not added:
        next_members.append(APP_ID)
    if entry == updated and general_group.get("apps") == next_members:
        return False
    apps[APP_ID] = updated
    general_group["apps"] = next_members
    return True


def register(mount: Path, backup: Path) -> bool:
    mount = mount.resolve(strict=True)
    if not mount.is_dir():
        raise RegistrationError("PocketBook mount must be a directory")
    if backup.is_symlink():
        raise RegistrationError("Backup path must not be a symbolic link")
    backup = backup.resolve()
    if backup.is_relative_to(mount):
        raise RegistrationError("Backup must be outside the device")

    for relative in (LAUNCHER, ICON, FOCUSED_ICON):
        installed_file(mount, relative)
    config = installed_file(mount, CONFIG)
    original = config.read_bytes()
    data = json.loads(original.decode("utf-8"), object_pairs_hook=unique_object,
                      parse_constant=reject_constant)
    if not update_desktop(data):
        return False
    content = (json.dumps(data, ensure_ascii=False, indent=4, allow_nan=False)
               + "\n").encode("utf-8")

    # Exclusive creation protects older backups or other user data.
    # Complete the backup before creating/replacing the on-device file.
    if not backup.parent.is_dir():
        raise RegistrationError(f"Backup directory does not exist: {backup.parent}")
    with backup.open("xb") as stream:
        stream.write(original)
        stream.flush()
        os.fsync(stream.fileno())

    mode = stat.S_IMODE(config.stat().st_mode)
    fd, tmp_name = tempfile.mkstemp(prefix=".dreader-view-", suffix=".tmp", dir=config.parent)
    tmp = Path(tmp_name)
    try:
        with os.fdopen(fd, "wb") as stream:
            if stat.S_IMODE(os.fstat(stream.fileno()).st_mode) != mode:
                os.fchmod(stream.fileno(), mode)
            stream.write(content)
            stream.flush()
            os.fsync(stream.fileno())
        if config.read_bytes() != original:
            raise RegistrationError("Desktop config changed while being registered; refusing replacement")
        os.replace(tmp, config)
    finally:
        tmp.unlink(missing_ok=True)
    return True


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mount", type=Path, help="mounted PocketBook filesystem")
    parser.add_argument("--backup", type=Path, required=True,
                        help="new backup file outside the device (never overwritten)")
    args = parser.parse_args()
    try:
        changed = register(args.mount, args.backup)
    except (OSError, ValueError) as error:
        print(f"DReader desktop registration failed: {error}", file=sys.stderr)
        return 1
    print("DReader desktop registered" if changed else "DReader desktop already registered")
    return 0


if __name__ == "__main__":
    sys.exit(main())
