extends RefCounted
## Verifies, inside the running engine, that user:// resolves into the test sandbox
## prepared by `tools/godot_sandbox.sh`. Shared by the GUT pre-run guard and the
## non-GUT automation entry so both use one rule.

const MARKER_FILE := ".test-sandbox"
const SANDBOX_ENV := "GODOT_TEST_SANDBOX"


## Returns an empty string when the sandbox is valid, otherwise the reason it is not.
static func verify() -> String:
	var sandbox := OS.get_environment(SANDBOX_ENV).strip_edges()
	if sandbox == "":
		return "%s is not set; run through tools/godot_sandbox.sh" % SANDBOX_ENV
	sandbox = _normalize(sandbox)
	if not FileAccess.file_exists(sandbox.path_join(MARKER_FILE)):
		return "sandbox marker %s is missing in %s" % [MARKER_FILE, sandbox]
	var resolved := {
		"ProjectSettings.globalize_path(\"user://\")": ProjectSettings.globalize_path("user://"),
		"OS.get_user_data_dir()": OS.get_user_data_dir(),
	}
	for source in resolved:
		var path := _normalize(str(resolved[source]))
		if not path.begins_with(sandbox + "/"):
			return "%s resolves to %s, outside the sandbox %s" % [source, path, sandbox]
	return ""


## The user directory as the engine resolved it, for log lines.
static func user_dir() -> String:
	return _normalize(OS.get_user_data_dir())


static func _normalize(path: String) -> String:
	var normalized := path.replace("\\", "/").simplify_path()
	while normalized.length() > 1 and normalized.ends_with("/"):
		normalized = normalized.left(-1)
	return normalized
