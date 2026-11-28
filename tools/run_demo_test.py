"""Run the playable demo's auto-run through the sandbox entry and check its output.

Passes only when the in-engine sandbox check ran before the bootstrap, the demo
exited with 0, and the whole run (including shutdown at exit) printed no error.
"""
from __future__ import annotations

import argparse
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SANDBOX_LINE = "[sandbox] user dir verified:"
BOOT_LINE = "[mkit] GameBootstrap"
ERROR_MARKERS = ("ERROR", "SCRIPT ERROR")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--log-file", required=True)
    args = parser.parse_args()
    godot_bin = os.environ.get("GODOT_BIN", "/Applications/Godot.app/Contents/MacOS/Godot")
    command = [
        str(ROOT / "tools" / "godot_sandbox.sh"), "--headless", "--log-file", args.log_file,
        "--path", str(ROOT), "res://test/support/sandbox_entry.tscn", "--demo-auto-run",
        "--", "--sandbox-target=res://game/bootstrap.tscn",
    ]
    env = dict(os.environ, GODOT_BIN=godot_bin)
    env.pop("GODOT_TEST_SANDBOX", None)
    result = subprocess.run(command, capture_output=True, text=True, timeout=600, env=env)
    output = result.stdout + result.stderr
    problems = []
    if result.returncode != 0:
        problems.append(f"exit code {result.returncode}")
    sandbox_at = output.find(SANDBOX_LINE)
    boot_at = output.find(BOOT_LINE)
    if sandbox_at < 0:
        problems.append("sandbox verification line missing")
    elif boot_at >= 0 and boot_at < sandbox_at:
        problems.append("bootstrap ran before the sandbox verification")
    for line in output.splitlines():
        if any(marker in line for marker in ERROR_MARKERS):
            problems.append(f"error output: {line.strip()}")
            break
    if problems:
        print(output[-12000:])
        print("demo-test FAILED: " + "; ".join(problems), file=sys.stderr)
        return 1
    print(next(line for line in output.splitlines() if line.startswith(SANDBOX_LINE)))
    print("demo-test passed: auto-run completed in the sandbox without errors")
    return 0


if __name__ == "__main__":
    sys.exit(main())
