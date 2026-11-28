extends GutTest
## Flat and hierarchical pure-object state machines use the same entity wiring.

class IdleState extends State:
	func handle_command(command: GameCommand) -> bool:
		if command.command_type != "move":
			return false
		blackboard.set_value("last_command_type", command.command_type)
		return request_transition("move", {"reason": command.command_type})


class MoveState extends State:
	var entered: bool = false
	func enter(_context: Dictionary) -> void:
		entered = true


class ProbeReceiver extends CommandReceiver:
	var fallback_count: int = 0
	var consume_fallback: bool = false
	var reenter: bool = false
	func handle_unhandled_command(command: GameCommand) -> bool:
		fallback_count += 1
		if reenter:
			var nested := GameCommand.new()
			nested.command_type = "move"
			nested.target_id = receiver_id
			assert(not receive_command(nested))
			assert(not nested.consumed)
		return consume_fallback


class ProbeEntity extends EntityRoot:
	var idle: IdleState
	var move: MoveState
	var startup_admitted: bool = true
	var startup_fallback_count: int = -1
	var invalid_graph: bool = false
	var init_count: int = 0

	func _requires_state_machine() -> bool:
		return true

	func _configure_state_machine() -> bool:
		init_count += 1
		var receiver := get_command_receiver_node() as ProbeReceiver
		var cmd := GameCommand.new()
		cmd.command_type = "move"
		startup_admitted = receiver.receive_command(cmd)
		startup_fallback_count = receiver.fallback_count
		var sm := StateMachine.new(self)
		idle = IdleState.new("idle")
		move = MoveState.new("move")
		return sm.add_state(idle) and sm.add_state(move) and start_state_machine(sm, "missing" if invalid_graph else "idle")


var entity: ProbeEntity
var receiver: ProbeReceiver
var router: CommandService


func before_each() -> void:
	router = CommandService.new()
	add_child_autofree(router)
	ServiceRegistry.register_service(CommandService.SERVICE_ID, router)
	entity = ProbeEntity.new()
	entity.name = "ProbeEntity"
	var identity := EntityIdentity.new()
	identity.name = "EntityIdentity"
	identity.entity_id = "state.int"
	entity.add_child(identity)
	receiver = ProbeReceiver.new()
	receiver.name = "CommandReceiver"
	receiver.receiver_id = "state.int"
	entity.add_child(receiver)


func after_each() -> void:
	if is_instance_valid(entity):
		entity.free()
	ServiceRegistry.unregister_service(CommandService.SERVICE_ID)


func _attach() -> void:
	add_child(entity)


func _command(kind: String) -> GameCommand:
	var cmd := GameCommand.new()
	cmd.command_type = kind
	cmd.target_id = "state.int"
	return cmd


func test_entity_owns_machine_and_initialization_rejects_command() -> void:
	receiver.consume_fallback = true
	_attach()
	assert_true(entity.is_runtime_ready())
	assert_eq(EntityContract.get_state_machine(receiver), entity.get_state_machine())
	assert_eq(entity.get_state_machine().get_current_path(), "idle")
	assert_false(entity.startup_admitted)
	assert_eq(entity.startup_fallback_count, 0)
	assert_eq(entity.init_count, 1)
	assert_true(entity.finalize_runtime())
	assert_eq(entity.init_count, 1)


func test_routed_command_drives_flat_machine() -> void:
	_attach()
	var sm := entity.get_state_machine()
	watch_signals(sm)
	var cmd := _command("move")
	assert_true(router.dispatch(cmd))
	assert_true(cmd.consumed)
	assert_eq(sm.get_current_path(), "move")
	assert_true(entity.move.entered)
	assert_eq(sm.blackboard.get_value("last_command_type"), "move")
	assert_signal_emitted_with_parameters(sm, "state_changed", ["idle", "move", "move"])


func test_unhandled_command_and_fallback_reentry() -> void:
	_attach()
	assert_false(receiver.receive_command(_command("jump")))
	assert_eq(receiver.fallback_count, 1)
	receiver.consume_fallback = true
	receiver.reenter = true
	assert_true(receiver.receive_command(_command("jump")))
	assert_eq(receiver.fallback_count, 2)
	assert_eq(entity.get_state_machine().get_current_path(), "idle")


func test_failed_required_machine_never_falls_back_or_routes() -> void:
	entity.invalid_graph = true
	receiver.consume_fallback = true
	_attach()
	assert_false(entity.is_runtime_ready())
	assert_false(receiver.receive_command(_command("jump")))
	assert_false(router.dispatch(_command("jump")))
	assert_eq(receiver.fallback_count, 0)
	assert_false(entity.finalize_runtime())


func test_busy_notification_rejects_direct_and_routed_commands_and_detach() -> void:
	_attach()
	receiver.consume_fallback = true
	var sm := entity.get_state_machine()
	sm.state_changed.connect(func(_from, _to, _reason):
		assert_false(receiver.receive_command(_command("jump")))
		assert_false(router.dispatch(_command("jump")))
		assert_false(entity.prepare_for_detach())
	)
	assert_true(router.dispatch(_command("move")))
	assert_true(entity.is_runtime_ready())
	assert_eq(receiver.fallback_count, 0)
	# Disconnect this observer before the intentional stop notification.
	for connection in sm.state_changed.get_connections():
		sm.state_changed.disconnect(connection.callable)


func test_closing_and_raw_reentry_rebuild_machine_and_registration() -> void:
	_attach()
	var first := entity.get_state_machine()
	assert_true(router.dispatch(_command("move")))
	entity.begin_runtime_closing()
	assert_false(receiver.receive_command(_command("move")))
	assert_false(router.dispatch(_command("move")))
	assert_true(entity.prepare_for_detach())
	assert_eq(first.get_current_path(), "")
	remove_child(entity)
	add_child(entity)
	assert_true(entity.is_runtime_ready())
	assert_ne(entity.get_state_machine(), first)
	assert_eq(entity.get_state_machine().get_current_path(), "idle")
	assert_eq(entity.init_count, 2)
	assert_true(router.dispatch(_command("move")))


func test_raw_detach_rejects_commands_until_reentry() -> void:
	_attach()
	var old := entity.get_state_machine()
	remove_child(entity)
	assert_false(receiver.receive_command(_command("move")))
	assert_false(router.dispatch(_command("move")))
	assert_eq(old.get_current_path(), "")
	add_child(entity)
	assert_true(router.dispatch(_command("move")))
