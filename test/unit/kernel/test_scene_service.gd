extends GutTest
## SceneService 的原生切换语义：在 GUT 中做真实的 SceneTree 切换，用例结束时 unload_current_scene() 恢复。
## SceneTree 的信号手动连接，不对 SceneTree 调用 watch_signals()。

const SCENE_DIR := "user://tests/scene_service"
const TARGET_PATH := SCENE_DIR + "/target.tscn"
const OTHER_PATH := SCENE_DIR + "/other.tscn"
const EMPTY_PATH := SCENE_DIR + "/empty.tscn"


class RecordingSceneService:
	extends SceneService
	var quit_codes: Array[int] = []

	func _quit_on_fatal_entry(exit_code: int) -> void:
		quit_codes.append(exit_code)


var _router: RecordingSceneService = null
var _failures: Array = []
# A cached PackedScene without nodes: loading succeeds, instantiate() fails inside the engine.
var _empty_scene: PackedScene = null


func before_all() -> void:
	DirAccess.make_dir_recursive_absolute(SCENE_DIR)
	_save_scene(TARGET_PATH, "SceneServiceTarget")
	_save_scene(OTHER_PATH, "SceneServiceOther")
	_empty_scene = PackedScene.new()
	_empty_scene.take_over_path(EMPTY_PATH)


func after_all() -> void:
	_empty_scene = null
	for path in [TARGET_PATH, OTHER_PATH]:
		DirAccess.remove_absolute(path)


func before_each() -> void:
	_router = RecordingSceneService.new()
	add_child_autofree(_router)
	_failures = []
	_router.scene_change_failed.connect(func(path: String, reason: String) -> void:
		_failures.append([path, reason])
	)
	watch_signals(_router)


func after_each() -> void:
	if _router != null and is_instance_valid(_router):
		_router._on_services_shutdown()
	get_tree().unload_current_scene()
	await get_tree().process_frame


func test_success_confirms_entry_after_native_change() -> void:
	assert_true(_router.change_scene(TARGET_PATH))
	assert_true(_router.is_transition_pending())
	assert_signal_emitted_with_parameters(_router, "scene_change_requested", [TARGET_PATH])
	assert_signal_not_emitted(_router, "scene_changed")
	assert_eq(_router.current_scene_path, "", "path only changes after confirmation")

	await wait_for_signal(_router.scene_changed, 2.0)

	assert_false(_router.is_transition_pending())
	assert_eq(_router.current_scene_path, TARGET_PATH)
	assert_eq(get_tree().current_scene.name, "SceneServiceTarget")
	assert_signal_emit_count(_router, "scene_changed", 1)
	assert_signal_emitted_with_parameters(_router, "scene_changed", [TARGET_PATH])
	await wait_process_frames(3)
	assert_signal_emit_count(_router, "scene_changed", 1)
	assert_eq(_failures, [])


func test_rejects_invalid_requests_without_state_change() -> void:
	assert_false(_router.change_scene(""))
	assert_false(_router.change_scene(SCENE_DIR + "/missing.tscn"))
	assert_false(_router.change_scene(EMPTY_PATH))
	assert_engine_error("Failed to instantiate scene state")
	assert_eq(
		_failures,
		[
			["", "empty_scene_path"],
			[SCENE_DIR + "/missing.tscn", "scene_not_found"],
			[EMPTY_PATH, "instantiate_failed"],
		]
	)
	assert_false(_router.is_transition_pending())
	assert_signal_not_emitted(_router, "scene_change_requested")
	assert_eq(_router.current_scene_path, "")
	await wait_process_frames(2)
	assert_null(get_tree().current_scene)


func test_second_request_while_pending_is_rejected_and_first_still_enters() -> void:
	assert_true(_router.change_scene(TARGET_PATH))
	assert_false(_router.change_scene(OTHER_PATH))
	assert_eq(_failures, [[OTHER_PATH, "transition_pending"]])

	await wait_for_signal(_router.scene_changed, 2.0)

	assert_eq(get_tree().current_scene.name, "SceneServiceTarget")
	assert_eq(_router.current_scene_path, TARGET_PATH)
	assert_true(_router.change_scene(OTHER_PATH), "a new request is accepted after confirmation")
	await wait_for_signal(_router.scene_changed, 2.0)
	assert_eq(get_tree().current_scene.name, "SceneServiceOther")


func test_direct_native_change_while_waiting_reports_superseded() -> void:
	assert_true(_router.change_scene(TARGET_PATH))
	# Queued after SceneService's own deferred native call, so it runs while confirmation is pending.
	_change_natively_to.call_deferred(OTHER_PATH)

	await wait_for_signal(_router.scene_change_failed, 2.0)

	assert_eq(_failures, [[TARGET_PATH, "superseded"]])
	assert_signal_not_emitted(_router, "scene_changed")
	assert_false(_router.is_transition_pending())
	assert_eq(_router.current_scene_path, "")
	assert_eq(get_tree().current_scene.name, "SceneServiceOther")
	assert_eq(_router.quit_codes, [], "only boot entries are fatal")


func test_freed_pending_instance_reports_not_entered_and_allows_retry() -> void:
	assert_true(_router.change_scene(TARGET_PATH))
	_free_pending_instance.call_deferred()

	await wait_for_signal(_router.scene_change_failed, 2.0)

	assert_engine_error("freed before becoming the current scene")
	assert_eq(_failures, [[TARGET_PATH, "not_entered"]])
	assert_false(_router.is_transition_pending())
	assert_null(get_tree().current_scene)
	assert_true(_router.change_scene(TARGET_PATH))
	await wait_for_signal(_router.scene_changed, 2.0)
	assert_eq(get_tree().current_scene.name, "SceneServiceTarget")


func test_failed_boot_entry_quits_with_code_1() -> void:
	assert_true(_router.change_scene(TARGET_PATH, true))
	_change_natively_to.call_deferred(OTHER_PATH)

	await wait_for_signal(_router.scene_change_failed, 2.0)

	assert_push_error("was accepted but not entered")
	assert_eq(_router.quit_codes, [1])
	assert_eq(_failures, [[TARGET_PATH, "superseded"]])


func test_rejected_boot_entry_request_is_not_fatal() -> void:
	assert_false(_router.change_scene(SCENE_DIR + "/missing.tscn", true))
	assert_eq(_router.quit_codes, [], "GameBootstrap reports a rejected request itself")


func test_shutdown_before_native_call_cancels_and_frees_the_instance() -> void:
	assert_true(_router.change_scene(TARGET_PATH, true))
	var pending_id: int = _router._pending_node.get_instance_id()

	_router._on_services_shutdown()

	assert_false(_router.is_transition_pending())
	assert_false(is_instance_id_valid(pending_id), "the prepared instance is freed")
	await wait_process_frames(3)
	assert_null(get_tree().current_scene, "nothing enters after the cancelled request")
	assert_signal_not_emitted(_router, "scene_changed")
	assert_eq(_failures, [])
	assert_eq(_router.quit_codes, [])


func test_shutdown_after_native_call_stops_reporting() -> void:
	assert_true(_router.change_scene(TARGET_PATH, true))
	_shutdown_router.call_deferred()

	await wait_process_frames(3)

	assert_false(_router.is_transition_pending())
	assert_eq(get_tree().current_scene.name, "SceneServiceTarget", "the engine change cannot be undone")
	assert_signal_not_emitted(_router, "scene_changed")
	assert_eq(_failures, [])
	assert_eq(_router.quit_codes, [], "shutdown never triggers the fatal exit")


func test_shutdown_is_safe_in_any_state() -> void:
	_router._on_services_shutdown()
	_router._on_services_shutdown()
	assert_false(_router.is_transition_pending())
	assert_true(_router.change_scene(TARGET_PATH))
	await wait_for_signal(_router.scene_changed, 2.0)
	_router._on_services_shutdown()
	_router._on_services_shutdown()
	assert_eq(_router.current_scene_path, TARGET_PATH)
	assert_eq(_failures, [])


func _change_natively_to(path: String) -> void:
	var node := (load(path) as PackedScene).instantiate()
	get_tree().change_scene_to_node(node)


func _free_pending_instance() -> void:
	var node := instance_from_id(_router._pending_node_id) as Node
	if node != null:
		node.free()


func _shutdown_router() -> void:
	assert_true(_router._frames_since_native >= 0, "shutdown runs after the native call")
	_router._on_services_shutdown()


func _save_scene(path: String, root_name: String) -> void:
	var root := Node.new()
	root.name = root_name
	var packed := PackedScene.new()
	packed.pack(root)
	ResourceSaver.save(packed, path)
	root.free()
