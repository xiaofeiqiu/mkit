#!/usr/bin/env python3
"""Reject GUT runs which return success despite script loading/runtime errors.

GUT can omit an unparseable test script and still return exit code zero. Ordinary
push_error/engine errors asserted by a test remain GUT's responsibility.
"""
from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

SCRIPT_ERROR = re.compile(r"\bSCRIPT ERROR\s*:|\bERROR:\s*Failed to load script")


def script_errors(log: str) -> list[str]:
    return [line.strip() for line in log.splitlines() if SCRIPT_ERROR.search(line)]


def verify_log(path: Path) -> int:
    try:
        log = path.read_text(encoding="utf-8", errors="replace")
    except OSError as exc:
        print(f"GUT log check failed: {exc}", file=sys.stderr)
        return 1
    if not log.strip():
        print("GUT log check failed: empty log", file=sys.stderr)
        return 1
    errors = script_errors(log)
    if errors:
        print("GUT log check failed: script errors may invalidate test discovery or execution", file=sys.stderr)
        for line in errors:
            print(line, file=sys.stderr)
        return 1
    print("GUT log check passed: no script errors")
    return 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("log", type=Path)
    sys.exit(verify_log(parser.parse_args().log))
