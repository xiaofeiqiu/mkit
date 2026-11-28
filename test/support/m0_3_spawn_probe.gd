extends EntityRoot
## Test-only root for verifying what initial state and synchronous grant observers can see.

class InitialState extends State:
	func enter(_ctx: Dictionary) -> void:
		owner.call("_record_initial_enter")


var initial_enter_count: int = 0
var entered_position: Vector2
var entered_attack: float
var entered_abilities: Array = []
var grant_observations: Array[Dictionary] = []
var entry_admission: Dictionary


func _enter_tree() -> void:
	super._enter_tree()
	var controller := get_controller("AbilityController") as AbilityController
	if not controller.ability_registered.is_connected(_on_granted):
		controller.ability_registered.connect(_on_granted)


func _requires_state_machine() -> bool:
	return true


func _configure_state_machine() -> bool:
	var sm := StateMachine.new(self)
	return sm.add_state(InitialState.new("Idle")) and start_state_machine(sm, "Idle")


func _record_initial_enter() -> void:
	initial_enter_count += 1
	entered_position = global_position
	var stats := get_component("StatsComponent") as StatsComponent
	entered_attack = stats.get_stat_value("attack_power")
	var controller := get_controller("AbilityController") as AbilityController
	entered_abilities = controller.abilities.keys()
	entered_abilities.sort()
	entry_admission = _probe_admission("scene.grant")


func _probe_admission(ability_id: String) -> Dictionary:
	var receiver := get_command_receiver_node()
	var command := GameCommand.new()
	command.command_type = "probe"
	command.target_id = receiver.receiver_id
	var routed := GameCommand.new()
	routed.command_type = "probe"
	routed.target_id = receiver.receiver_id
	var controller := get_controller("AbilityController") as AbilityController
	var router := Mkit.commands()
	return {
		"ready": is_runtime_ready(),
		"direct": receiver.receive_command(command),
		"routed": router.dispatch(routed),
		"cast": controller.cast(ability_id, GameplayContext.from_nodes(self)),
		"detach": prepare_for_detach(),
		"history": receiver.command_history.size(),
		"registered": router._receivers.has(receiver.receiver_id),
	}


func _on_granted(ability_id: String) -> void:
	grant_observations.append(_probe_admission(ability_id))
	if ability_id == "def.close":
		queue_free()


func _on_runtime_stopping() -> void:
	var controller := get_controller("AbilityController") as AbilityController
	if is_instance_valid(controller):
		controller.close_casts()
