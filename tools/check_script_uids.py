#!/usr/bin/env python3
"""Require every script and shader to be committed together with its .uid file.

Godot writes `<source>.uid` next to each script and shader it imports. A sidecar
left out of version control reappears as an untracked file in every checkout,
with a different id each time.

All checks read the git index, not the working tree: sidecars that an import
generated but nobody added still count as missing.
  1. Every tracked .gd / .gdshader / .gdshaderinc has a tracked <source>.uid.
     Directories with a tracked .gdignore, including their subdirectories, are
     exempt: Godot does not scan them, so it never generates sidecars there.
  2. Every tracked .uid has its tracked source file. This also applies inside
     .gdignore directories, where a leftover sidecar is just as dead.
  3. Tracked addon .gd/.gd.uid pairs must have valid, unique ResourceUID values.
     Validate staged bytes, not regenerated or unstaged working-tree contents.
"""

from __future__ import annotations

import os
import re
import subprocess
import sys
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[1]
SOURCE_SUFFIXES = (".gd", ".gdshader", ".gdshaderinc")


def tracked_files(root: Path) -> set[str]:
    """Return the paths in the git index, relative to root."""
    listing = subprocess.run(
        ["git", "-C", str(root), "ls-files", "-z"], check=True, capture_output=True
    ).stdout
    return {os.fsdecode(path) for path in listing.split(b"\0") if path}


def find_violations(paths: set[str]) -> list[str]:
    ignored_dirs = {
        PurePosixPath(path).parent for path in paths if PurePosixPath(path).name == ".gdignore"
    }
    violations: list[str] = []
    for path in sorted(paths):
        if path.endswith(".uid"):
            source = path.removesuffix(".uid")
            if source not in paths:
                violations.append(f"{path}: orphan .uid, {source} is not tracked")
        elif path.endswith(SOURCE_SUFFIXES) and f"{path}.uid" not in paths:
            if ignored_dirs.isdisjoint(PurePosixPath(path).parents):
                violations.append(f"{path}: {path}.uid is not tracked")
    return violations


def find_addon_uid_value_violations(root: Path, paths: set[str]) -> list[str]:
    """Validate the indexed values of tracked addon script/sidecar pairs.

    Missing and orphan sidecars are handled solely by find_violations.
    A tracked .gdignore exempts missing sidecars, not invalid tracked values.
    """
    violations: list[str] = []
    seen: dict[int, str] = {}
    for path in sorted(paths):
        if not path.startswith("addons/mkit/") or not path.endswith(".gd.uid"):
            continue
        if path.removesuffix(".uid") not in paths:
            continue
        data = subprocess.run(
            ["git", "-C", str(root), "show", f":{path}"],
            check=True, capture_output=True,
        ).stdout
        try:
            uid = data.decode("utf-8").strip()
        except UnicodeDecodeError:
            violations.append(f"{path}: invalid ResourceUID text")
            continue
        if not re.fullmatch(r"uid://[a-y0-8]{1,13}", uid):
            violations.append(f"{path}: invalid ResourceUID text")
            continue
        value = 0
        for char in uid[6:]:
            value = value * 34 + "abcdefghijklmnopqrstuvwxy012345678".index(char)
        if value > 0x7FFFFFFFFFFFFFFF:
            violations.append(f"{path}: ResourceUID exceeds signed 63-bit range")
            continue
        if value in seen:
            violations.append(f"{path}: duplicate UID also in {seen[value]}")
        else:
            seen[value] = path
    return violations


def main(root: Path = ROOT) -> int:
    try:
        paths = tracked_files(root)
    except (OSError, subprocess.CalledProcessError) as error:
        detail = os.fsdecode(getattr(error, "stderr", None) or b"").strip() or str(error)
        print(f"check_script_uids: cannot list tracked files: {detail}", file=sys.stderr)
        return 2
    if not any(path.endswith(SOURCE_SUFFIXES) for path in paths):
        print("check_script_uids: no tracked scripts found; aborting", file=sys.stderr)
        return 2

    try:
        violations = find_violations(paths) + find_addon_uid_value_violations(root, paths)
    except (OSError, subprocess.CalledProcessError) as error:
        detail = os.fsdecode(getattr(error, "stderr", None) or b"").strip() or str(error)
        print(f"check_script_uids: cannot read indexed UID values: {detail}", file=sys.stderr)
        return 2
    if violations:
        print("Script .uid violations (commit, move and delete each source together with its .uid):")
        for violation in violations:
            print(f"  {violation}")
        return 1
    print("check_script_uids: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
