extends Node
## Entry scene for automated runs that are not GUT (demo auto-run, sample smoke).
## It checks that user:// resolves into the test sandbox before any game code or
## save loading runs, then enters the target scene. On failure it exits with 1
## without loading the target.
##
## Target: `-- --sandbox-target=res://...`, defaulting to the project's main scene.

const TestSandbox := preload("res://test/support/test_sandbox.gd")
const TARGET_ARG := "--sandbox-target="


func _ready() -> void:
	var problem := TestSandbox.verify()
	if problem != "":
		push_error("[sandbox] refusing to start: %s" % problem)
		get_tree().quit(1)
		return
	var target := _target_scene()
	print("[sandbox] user dir verified: %s; entering %s" % [TestSandbox.user_dir(), target])
	_enter.call_deferred(target)


func _enter(target: String) -> void:
	var error := get_tree().change_scene_to_file(target)
	if error != OK:
		push_error("[sandbox] cannot enter %s: error %d" % [target, error])
		get_tree().quit(1)


func _target_scene() -> String:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with(TARGET_ARG):
			return arg.trim_prefix(TARGET_ARG)
	return str(ProjectSettings.get_setting("application/run/main_scene", ""))
