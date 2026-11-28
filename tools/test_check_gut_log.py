import contextlib
import io
import tempfile
import unittest
from pathlib import Path

from check_gut_log import script_errors, verify_log


class GutLogCheck(unittest.TestCase):
    def test_parse_error_detected_even_when_all_discovered_tests_pass(self):
        log = 'SCRIPT ERROR: Parse Error: bad test\nERROR: Failed to load script "res://test/unit/broken.gd"\nPassing Tests 100\n'
        self.assertEqual(len(script_errors(log)), 2)

    def test_runtime_script_error_detected(self):
        self.assertEqual(len(script_errors("SCRIPT ERROR: Invalid access to property")), 1)

    def test_expected_engine_error_not_classified_as_script_error(self):
        self.assertEqual(script_errors("ERROR: Duplicate content id: test\n[ExpectedError]"), [])

    def test_missing_empty_and_invalid_log_fail(self):
        with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stderr(io.StringIO()):
            path = Path(tmp) / "gut.log"
            self.assertEqual(verify_log(path), 1)
            path.write_text("")
            self.assertEqual(verify_log(path), 1)
            path.write_text("SCRIPT ERROR: Parse Error: bad test")
            self.assertEqual(verify_log(path), 1)

    def test_clean_log_passes(self):
        with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(io.StringIO()):
            path = Path(tmp) / "gut.log"
            path.write_text("Passing Tests 1\n")
            self.assertEqual(verify_log(path), 0)


if __name__ == "__main__":
    unittest.main()
