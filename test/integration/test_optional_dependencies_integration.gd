extends GutTest
## Optional dependencies: each documented fallback gives the same result with and without the
## optional module, "error when used" reports clearly, and an optional module neither joins the
## composition nor changes the initialization order.

const WORK_DIR := "user://tests/optional_dependencies"
const SPAWN_SCENE := WORK_DIR + "/spawned.tscn"


class ProbeEffect:
	extends GameEffect
	var applied: int = 0

	func _apply_impl(_context: GameplayContext) -> EffectResult:
		applied += 1
		return EffectResult.ok(effect_id)


class PingReceiver:
	extends CommandReceiver

	func handle_unhandled_command(command: GameCommand) -> bool:
		return command.command_type == "ping"


## Module "a" lists "b" as optional; it may use b only at runtime, never in its hooks.
class OptionalUser:
	extends Node
	static var journal: Array[String] = []

	func _on_services_ready() -> Error:
		journal.append("ready:a")
		return OK

	func _on_services_shutdown() -> void:
		journal.append("shutdown:a")

	func use_b_at_runtime() -> bool:
		if not ServiceRegistry.has_service("b"):
			return false
		(ServiceRegistry.get_port("b") as OptionalProvider).ping()
		return true


class OptionalProvider:
	extends Node
	var pings: int = 0

	func _on_services_ready() -> Error:
		OptionalUser.journal.append("ready:b")
		return OK

	func _on_services_shutdown() -> void:
		OptionalUser.journal.append("shutdown:b(pings=%d)" % pings)

	func ping() -> void:
		pings += 1


func before_all() -> void:
	DirAccess.make_dir_recursive_absolute(WORK_DIR)
	var root := Node2D.new()
	root.name = "Spawned"
	var packed := PackedScene.new()
	packed.pack(root)
	ResourceSaver.save(packed, SPAWN_SCENE)
	root.free()


func after_all() -> void:
	DirAccess.remove_absolute(SPAWN_SCENE)


func after_each() -> void:
	IntTestHelpers.cleanup_service_registry()
	get_tree().current_scene = null


func _boot(modules: PackedStringArray, extra: Array[MkitModule] = []) -> GameBootstrap:
	var bootstrap := IntTestHelpers.make_bootstrap(modules)
	bootstrap.extra_modules = extra
	bootstrap.load_profile_on_boot = false
	add_child_autofree(bootstrap)
	assert_eq(bootstrap.failed_step, GameBootstrap.BootStep.NONE)
	return bootstrap


func _run_action_with_effect() -> ProbeEffect:
	var effect := ProbeEffect.new()
	var action := GameAction.new()
	action.action_id = "act.optional"
	action.on_start_effects = [effect]
	action.start(ActionContext.new())
	return effect


func test_game_action_runs_effects_when_effects_is_composed() -> void:
	_boot(["effects"])
	assert_eq(_run_action_with_effect().applied, 1)


func test_game_action_reports_missing_effects_module() -> void:
	_boot([])
	assert_false(ServiceRegistry.has_service(EffectService.SERVICE_ID))
	assert_eq(_run_action_with_effect().applied, 0)
	assert_push_error("GameAction act.optional: module 'effects' is not composed; 1 effect(s) were not executed")


func test_game_action_without_effects_needs_no_effects_module() -> void:
	_boot([])
	var action := GameAction.new()
	action.start(ActionContext.new())
	action.complete()
	assert_true(action.is_finished())


func _spawn(use_pool: bool) -> EffectResult:
	var host := Node2D.new()
	get_tree().root.add_child(host)
	autofree(host)
	get_tree().current_scene = host
	var effect := SpawnSceneEffect.new()
	effect.effect_id = "fx.spawn"
	effect.scene_path = SPAWN_SCENE
	effect.use_pool = use_pool
	var result := Mkit.effects().execute(effect, GameplayContext.new())
	assert_true(result.success)
	assert_eq(host.get_child_count(), 1, "the instance is added under the current scene")
	assert_eq((result.payload["instance"] as Node).name, "Spawned")
	return result


func test_spawn_scene_effect_uses_the_pool_when_composed() -> void:
	_boot(["effects", "pool"])
	assert_true(_spawn(true).payload["pooled"])


func test_spawn_scene_effect_instantiates_directly_without_pool() -> void:
	_boot(["effects"])
	assert_false(_spawn(true).payload["pooled"], "same spawn, only without reuse")


func _make_receiver() -> PingReceiver:
	var entity := Node.new()
	add_child_autofree(entity)
	var receiver := PingReceiver.new()
	receiver.receiver_id = "entity.optional"
	entity.add_child(receiver)
	return receiver


func test_command_receiver_routes_through_commands_when_composed() -> void:
	_boot(["commands"])
	var receiver := _make_receiver()
	var command := GameCommand.create("ping", "test", "entity.optional")
	assert_true(Mkit.commands().dispatch(command))
	assert_true(command.consumed)
	assert_eq(receiver.command_history.size(), 1)


func test_command_receiver_handles_locally_without_commands() -> void:
	_boot([])
	var receiver := _make_receiver()
	var command := GameCommand.create("ping", "test", "entity.optional")
	assert_true(receiver.receive_command(command), "same result without the router")
	assert_true(command.consumed)
	assert_eq(receiver.command_history.size(), 1)


func test_optional_module_is_not_composed_or_ordered() -> void:
	OptionalUser.journal = []
	var a := MkitModule.define("a", [], {"a": OptionalUser}, ["b"])
	var b := MkitModule.define("b", [], {"b": OptionalProvider})

	var without := _boot(["a"], [a, b])
	assert_eq(without.composition, PackedStringArray(["core", "a"]), "optional b is not added")
	assert_false((ServiceRegistry.get_port("a") as OptionalUser).use_b_at_runtime())
	assert_true(ServiceRegistry.shutdown_owned_services())

	OptionalUser.journal = []
	var with_b := _boot(["a", "b"], [a, b])
	assert_eq(with_b.composition, PackedStringArray(["core", "a", "b"]), "b initializes after a")
	assert_eq(OptionalUser.journal, ["ready:a", "ready:b"] as Array[String])
	assert_true((ServiceRegistry.get_port("a") as OptionalUser).use_b_at_runtime(), "a uses b after boot")
	assert_true(ServiceRegistry.shutdown_owned_services())
	assert_eq(
		OptionalUser.journal,
		["ready:a", "ready:b", "shutdown:b(pings=1)", "shutdown:a"] as Array[String],
		"only the runtime call pinged b; b shuts down before a"
	)
