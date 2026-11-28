extends GutHookScript
## GUT pre-run hook configured in res://.gutconfig.json. Refuses to run any test
## unless user:// resolves into the test sandbox (see test_sandbox.gd).
##
## GUT 9.6.0 ignores a pre-run hook's exit code after `abort()` and exits with 0,
## so on failure this hook quits the engine with code 1 itself and never returns,
## which keeps GUT from starting the run.

const TestSandbox := preload("res://test/support/test_sandbox.gd")

signal _never_emitted


func run() -> void:
	var problem := TestSandbox.verify()
	if problem == "":
		gut.logger.log("[sandbox] user dir verified: %s" % TestSandbox.user_dir())
		return
	push_error("[sandbox] refusing to run tests: %s" % problem)
	set_exit_code(1)
	abort()
	gut.get_tree().quit(1)
	await _never_emitted
