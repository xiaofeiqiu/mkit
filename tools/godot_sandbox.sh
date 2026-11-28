#!/bin/sh
# Run Godot with its user directory redirected into a throwaway test sandbox.
#
# Usage: GODOT_BIN=<real godot> tools/godot_sandbox.sh <godot arguments...>
#
# - GODOT_BIN: the real Godot executable (default: the macOS app bundle path).
# - GODOT_TEST_SANDBOX: optional existing directory to reuse; when unset a new
#   directory is created with mktemp and deleted after Godot exits.
#
# The script writes the marker file `.test-sandbox`, points HOME and the XDG
# directories at the sandbox and exports GODOT_TEST_SANDBOX. It does not prove
# anything by itself: every automated entry (the GUT pre-run guard and
# test/support/sandbox_entry.tscn) checks inside the engine that user://
# actually resolves under the sandbox before any test or game code runs.
#
# Platform status: verified on macOS only. Linux (XDG variables) and Windows
# (APPDATA; this POSIX script does not run there) are unverified.
set -eu

real_godot="${GODOT_BIN:-/Applications/Godot.app/Contents/MacOS/Godot}"
sandbox="${GODOT_TEST_SANDBOX:-}"
created=0
if [ -z "$sandbox" ]; then
	sandbox="$(mktemp -d "${TMPDIR:-/tmp}/mkit-test-home.XXXXXX")"
	created=1
fi
mkdir -p "$sandbox"
sandbox="$(cd "$sandbox" && pwd -P)"
: > "$sandbox/.test-sandbox"

if [ "$(uname -s)" != "Darwin" ]; then
	echo "[sandbox] warning: user-directory isolation is verified on macOS only; the in-engine guard still refuses to run when user:// resolves outside $sandbox" >&2
fi

status=0
HOME="$sandbox" \
XDG_DATA_HOME="$sandbox/.local/share" \
XDG_CONFIG_HOME="$sandbox/.config" \
XDG_CACHE_HOME="$sandbox/.cache" \
GODOT_TEST_SANDBOX="$sandbox" \
	"$real_godot" "$@" || status=$?

if [ "$created" -eq 1 ]; then
	rm -rf "$sandbox"
fi
exit "$status"
