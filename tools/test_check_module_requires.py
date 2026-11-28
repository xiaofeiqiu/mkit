"""Regression tests for the lexical optional-dependency guard check."""
import tempfile
import unittest
from pathlib import Path

import check_module_requires as checker


class GuardTests(unittest.TestCase):
    def scan(self, body):
        with tempfile.TemporaryDirectory(dir=checker.ROOT) as directory:
            path = Path(directory) / "sample.gd"
            path.write_text("func run():\n" + body, encoding="utf-8")
            errors = []
            accesses = checker.scan_file(path, {"pool": "pool"}, {}, errors)
            self.assertEqual(errors, [])
            return [access.guarded for access in accesses]

    def test_ignored_boolean_is_not_guard(self):
        self.assertEqual(self.scan('\tServiceRegistry.has_service("pool")\n\tMkit.pool()\n'), [False])

    def test_positive_scope(self):
        self.assertEqual(self.scan('\tif ServiceRegistry.has_service("pool"):\n\t\tMkit.pool()\n\tMkit.pool()\n'), [True, False])

    def test_negative_early_return(self):
        self.assertEqual(self.scan('\tif not ServiceRegistry.has_service("pool"):\n\t\treturn\n\tMkit.pool()\n'), [True])

    def test_negative_without_return(self):
        self.assertEqual(self.scan('\tif not ServiceRegistry.has_service("pool"):\n\t\tprint("missing")\n\tMkit.pool()\n'), [False])

    def test_or_condition_not_guard(self):
        self.assertEqual(self.scan('\tif enabled or ServiceRegistry.has_service("pool"):\n\t\tMkit.pool()\n'), [False])

    def test_negative_branch_is_not_guarded(self):
        self.assertEqual(self.scan('\tif not ServiceRegistry.has_service("pool"):\n\t\tMkit.pool()\n\t\treturn\n\tMkit.pool()\n'), [False, True])

    def test_false_comparison_is_not_guarded(self):
        self.assertEqual(self.scan('\tif ServiceRegistry.has_service("pool") == false:\n\t\tMkit.pool()\n'), [False])

    def test_positive_and_condition(self):
        self.assertEqual(self.scan('\tif enabled and ServiceRegistry.has_service("pool"):\n\t\tMkit.pool()\n'), [True])

    def test_nested_return_does_not_guard_later_access(self):
        self.assertEqual(self.scan('\tif not ServiceRegistry.has_service("pool"):\n\t\tif enabled:\n\t\t\treturn\n\tMkit.pool()\n'), [False])


if __name__ == "__main__":
    unittest.main()
