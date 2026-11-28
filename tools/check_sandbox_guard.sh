#!/bin/sh
# Reverse checks for the GUT sandbox guard: GUT must refuse to run (exit code 1,
# no test executed) when user:// is not inside a marked sandbox. Both runs use
# throwaway HOME directories, never the real user directory (the engine writes
# its log there on startup).
#
# Usage: GODOT_BIN=<real godot> tools/check_sandbox_guard.sh <res:// test dir>
set -u

real_godot="${GODOT_BIN:-/Applications/Godot.app/Contents/MacOS/Godot}"
test_dir="${1:-res://test/unit/kernel}"
work="$(mktemp -d "${TMPDIR:-/tmp}/mkit-guard-check.XXXXXX")"
work="$(cd "$work" && pwd -P)"
trap 'rm -rf "$work"' EXIT
failures=0

run_case() {
	name="$1"
	home="$2"
	sandbox_env="$3"
	mkdir -p "$home"
	output="$work/$name.out"
	HOME="$home" \
	XDG_DATA_HOME="$home/.local/share" \
	XDG_CONFIG_HOME="$home/.config" \
	XDG_CACHE_HOME="$home/.cache" \
	GODOT_TEST_SANDBOX="$sandbox_env" \
		"$real_godot" --headless -s addons/gut/gut_cmdln.gd "-gdir=$test_dir" -gexit > "$output" 2>&1
	status=$?
	if [ "$status" -ne 1 ]; then
		echo "[guard-check] $name: expected exit code 1, got $status" >&2
		failures=$((failures + 1))
	elif ! grep -q "refusing to run tests" "$output"; then
		echo "[guard-check] $name: guard message missing" >&2
		failures=$((failures + 1))
	elif grep -q "^\* test_\|Passing Tests" "$output"; then
		echo "[guard-check] $name: tests ran although the guard refused" >&2
		failures=$((failures + 1))
	else
		echo "[guard-check] $name: refused as expected"
	fi
	if [ "$status" -ne 1 ] || [ "$failures" -gt 0 ]; then
		tail -n 40 "$output" >&2
	fi
}

# 1. Temporary HOME without the marker file and without GODOT_TEST_SANDBOX.
run_case no-sandbox "$work/no-sandbox-home" ""

# 2. Marker present in HOME, but GODOT_TEST_SANDBOX names another marked directory.
mkdir -p "$work/marked-home" "$work/other-sandbox"
: > "$work/marked-home/.test-sandbox"
: > "$work/other-sandbox/.test-sandbox"
run_case wrong-sandbox "$work/marked-home" "$work/other-sandbox"

exit "$failures"
