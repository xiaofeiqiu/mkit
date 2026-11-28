extends State

var current_action: GameAction = null


func enter(context: Dictionary = {}) -> void:
	var body := (owner as Node) as CharacterBody2D
	if body != null:
		body.velocity = Vector2.ZERO
	var facing := _facing_from_context(context)
	blackboard.set_value("facing", facing)
	var hitbox := (owner as Node).get_node_or_null("Components/HitboxComponent") as HitboxComponent
	if hitbox != null:
		hitbox.position = facing.normalized() * 28.0
	var ctx := ActionContext.new()
	ctx.source = (owner as Node)
	ctx.direction = facing
	var action := TimedAttackAction.new()
	action.startup_duration = 0.05
	action.active_duration = 0.12
	action.recovery_duration = 0.10
	action.hitbox_path = NodePath("Components/HitboxComponent")
	var runner := Mkit.actions()
	current_action = action
	action.completed.connect(_on_action_completed)
	action.cancelled.connect(_on_action_cancelled)
	if runner == null or runner.start_action(action, ctx) == null:
		_clear_action("start_rejected")
		request_transition("Enemy/Idle", {"reason": "start_rejected"})


func exit(context: Dictionary = {}) -> void:
	_clear_action("state_exit")


func handle_command(command: GameCommand) -> bool:
	match command.command_type:
		BuiltinCommands.MOVE, BuiltinCommands.STOP_MOVE, BuiltinCommands.ATTACK:
			return true
	return false


func _facing_from_context(context: Dictionary) -> Vector2:
	var command := context.get("command", null) as GameCommand
	if command != null:
		var target := command.payload.get("target", null) as Node2D
		var owner_2d := (owner as Node) as Node2D
		if target != null and owner_2d != null:
			var dir := target.global_position - owner_2d.global_position
			if dir != Vector2.ZERO:
				return dir.normalized()
	var facing: Vector2 = blackboard.get_value("facing", Vector2.LEFT)
	return facing.normalized() if facing != Vector2.ZERO else Vector2.LEFT


func _on_action_completed(action: GameAction) -> void:
	_on_action_terminal(action, "attack_finished")


func _on_action_cancelled(action: GameAction, _reason: String) -> void:
	_on_action_terminal(action, "attack_cancelled")


func _on_action_terminal(action: GameAction, reason: String) -> void:
	if action != current_action:
		return
	var root := owner as EntityRoot
	var sm := machine
	_clear_action(reason)
	if root != null and root.is_runtime_ready() and sm != null and sm.is_in("Enemy/Attack"):
		request_transition("Enemy/Idle", {"reason": reason})


func _clear_action(reason: String) -> void:
	var action := current_action
	current_action = null
	if action == null:
		return
	if action.completed.is_connected(_on_action_completed):
		action.completed.disconnect(_on_action_completed)
	if action.cancelled.is_connected(_on_action_cancelled):
		action.cancelled.disconnect(_on_action_cancelled)
	if not action.is_finished():
		action.cancel(reason)
