extends SceneTree
# DD-11 child. A marker proves this process reached K4, and another write
# would invalidate that marker if the hard stop were to fail.

const TestSandbox := preload("res://test/support/test_sandbox.gd")


class StopBeforeReplace extends DurableDocumentStore:
	func _on_checkpoint(point: String, _slot: int) -> void:
		if point == "K4":
			_mark(point)
			OS.kill(OS.get_process_id())
			_mark("kill failed")

	func _mark(text: String) -> void:
		var file := FileAccess.open(_path + ".marker", FileAccess.WRITE)
		file.store_string(text)
		file.flush()
		file.close()


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	if not TestSandbox.verify().is_empty() or args.size() != 2 or not args[0].is_valid_int() or args[1] not in ["1", "2"]:
		quit(2)
		return
	var path := "user://dd_%s/document" % args[0]
	var store := StopBeforeReplace.new(path, int(args[1]))
	store.write_document({"revision": 12}, _validate, DurableDocumentStore.BackupPolicy.PRESERVE)
	quit(3)


func _validate(data: Dictionary) -> String:
	return "" if SaveData.read_int(data.get("revision")) == 12 else "not recovery data"
