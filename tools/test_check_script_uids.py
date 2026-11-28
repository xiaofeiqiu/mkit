"""Regression tests for the tracked script .uid check, run against throwaway git repos."""
import contextlib
import io
import subprocess
import tempfile
import unittest
from pathlib import Path

import check_script_uids as checker


class ScriptUidCheck(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)

    def git(self, *args):
        subprocess.run(["git", "-C", str(self.root), *args], check=True, stdout=subprocess.DEVNULL)

    def write(self, *paths, tracked=True):
        for path in paths:
            file = self.root / path
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text("", encoding="utf-8")
        if tracked:
            # --force keeps the developer's global excludes out of the fixture.
            self.git("add", "--force", "--", *paths)

    def run_check(self):
        output = io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            status = checker.main(self.root)
        return status, output.getvalue()

    def violations(self):
        return checker.find_violations(checker.tracked_files(self.root))

    def setup_repo(self, *paths):
        self.git("init", "--quiet")
        if paths:
            self.write(*paths)

    def test_complete_pairs_pass(self):
        self.setup_repo(
            "a.gd", "a.gd.uid",
            "fx/b.gdshader", "fx/b.gdshader.uid",
            "fx/c.gdshaderinc", "fx/c.gdshaderinc.uid",
            "scene.tscn",
        )
        status, output = self.run_check()
        self.assertEqual(status, 0, output)

    def test_missing_uid_fails_for_every_source_type(self):
        self.setup_repo("a.gd", "fx/b.gdshader", "fx/c.gdshaderinc")
        status, output = self.run_check()
        self.assertEqual(status, 1)
        for path in ("a.gd", "fx/b.gdshader", "fx/c.gdshaderinc"):
            self.assertIn(f"{path}.uid is not tracked", output)

    def test_generated_but_untracked_uid_still_fails(self):
        self.setup_repo("a.gd")
        self.write("a.gd.uid", tracked=False)
        self.assertEqual(self.violations(), ["a.gd: a.gd.uid is not tracked"])

    def test_orphan_uid_fails(self):
        self.setup_repo("a.gd", "a.gd.uid", "gone.gd.uid")
        status, output = self.run_check()
        self.assertEqual(status, 1)
        self.assertIn("gone.gd.uid: orphan .uid, gone.gd is not tracked", output)

    def test_uid_with_untracked_source_is_orphan(self):
        self.setup_repo("a.gd", "a.gd.uid", "b.gd.uid")
        self.write("b.gd", tracked=False)
        self.assertEqual(self.violations(), ["b.gd.uid: orphan .uid, b.gd is not tracked"])

    def test_gdignore_exempts_its_directory_and_subdirectories(self):
        self.setup_repo("art/.gdignore", "art/a.gd", "art/deep/b.gdshader")
        self.assertEqual(self.violations(), [])

    def test_gdignore_does_not_exempt_parent_or_sibling(self):
        self.setup_repo("art/raw/.gdignore", "art/a.gd", "art/raw_tools/b.gd")
        self.assertEqual(
            self.violations(),
            [
                "art/a.gd: art/a.gd.uid is not tracked",
                "art/raw_tools/b.gd: art/raw_tools/b.gd.uid is not tracked",
            ],
        )

    def test_untracked_gdignore_does_not_exempt(self):
        self.setup_repo("art/a.gd")
        self.write("art/.gdignore", tracked=False)
        self.assertEqual(self.violations(), ["art/a.gd: art/a.gd.uid is not tracked"])

    def test_orphan_uid_inside_gdignore_fails(self):
        self.setup_repo("art/.gdignore", "art/gone.gd.uid")
        self.assertEqual(
            self.violations(), ["art/gone.gd.uid: orphan .uid, art/gone.gd is not tracked"]
        )

    def test_non_ascii_and_spaced_paths_are_matched(self):
        self.setup_repo("素材 目录/脚本.gd", "素材 目录/脚本.gd.uid")
        self.assertEqual(self.violations(), [])

    def write_uid(self, name, content, *, tracked=True):
        source = f"addons/mkit/{name}.gd"
        sidecar = f"{source}.uid"
        self.write(source, sidecar, tracked=tracked)
        (self.root / sidecar).write_text(content, encoding="utf-8")
        if tracked:
            self.git("add", "--force", "--", sidecar)
        return sidecar

    def test_addon_ignored_and_untracked_scripts_do_not_require_uids(self):
        self.setup_repo("addons/mkit/helpers/.gdignore", "addons/mkit/helpers/inner/raw.gd")
        self.write("addons/mkit/scratch.gd", tracked=False)
        self.write_uid("stable", "uid://b")
        status, output = self.run_check()
        self.assertEqual(status, 0, output)

    def test_addon_untracked_generated_sidecar_does_not_pass(self):
        self.setup_repo("addons/mkit/missing.gd")
        self.write("addons/mkit/missing.gd.uid", tracked=False)
        (self.root / "addons/mkit/missing.gd.uid").write_text("uid://b")
        status, output = self.run_check()
        self.assertEqual(status, 1, output)
        self.assertIn("addons/mkit/missing.gd.uid is not tracked", output)

    def test_addon_invalid_duplicate_overflow_and_valid_indexed_values(self):
        self.setup_repo()
        self.write_uid("a", "uid://b")
        self.write_uid("b", "uid://ab")
        self.write_uid("bad", "uid://invalid-z9")
        self.write_uid("overflow", "uid://8888888888888")
        self.write_uid("valid", "uid://c")
        status, output = self.run_check()
        self.assertEqual(status, 1, output)
        self.assertIn("addons/mkit/b.gd.uid: duplicate UID also in addons/mkit/a.gd.uid", output)
        self.assertIn("addons/mkit/bad.gd.uid: invalid ResourceUID text", output)
        self.assertIn("addons/mkit/overflow.gd.uid: ResourceUID exceeds signed 63-bit range", output)
        self.assertNotIn("addons/mkit/valid.gd.uid:", output)

    def test_addon_uid_validation_uses_index_not_worktree(self):
        self.setup_repo()
        sidecar = self.write_uid("valid", "uid://c")
        (self.root / sidecar).write_text("bad unstaged value")
        self.assertEqual(self.run_check()[0], 0)
        self.git("add", "--", sidecar)
        (self.root / sidecar).write_text("uid://c")
        status, output = self.run_check()
        self.assertEqual(status, 1, output)
        self.assertIn(f"{sidecar}: invalid ResourceUID text", output)

    def test_tracked_addon_uid_in_ignored_directory_still_validated(self):
        self.setup_repo("addons/mkit/helpers/.gdignore")
        sidecar = self.write_uid("helpers/raw", "invalid")
        status, output = self.run_check()
        self.assertEqual(status, 1, output)
        self.assertIn(f"{sidecar}: invalid ResourceUID text", output)

    def test_repo_without_scripts_aborts(self):
        self.setup_repo("readme.md")
        self.assertEqual(self.run_check()[0], 2)

    def test_directory_that_is_not_a_repo_aborts(self):
        status, output = self.run_check()
        self.assertEqual(status, 2)
        self.assertIn("cannot list tracked files", output)


if __name__ == "__main__":
    unittest.main()
