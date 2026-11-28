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

    def test_repo_without_scripts_aborts(self):
        self.setup_repo("readme.md")
        self.assertEqual(self.run_check()[0], 2)

    def test_directory_that_is_not_a_repo_aborts(self):
        status, output = self.run_check()
        self.assertEqual(status, 2)
        self.assertIn("cannot list tracked files", output)


if __name__ == "__main__":
    unittest.main()
