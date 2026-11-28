class_name PlayerDashState
extends State

var current_action: GameAction = null


func enter(context: Dictionary = {}) -> void:
	var command := context.get("command") as GameCommand
	var direction := Vector2.ZERO
	if command != null:
		direction = command.get_vector2("direction")
	if direction == Vector2.ZERO:
		direction = blackboard.get_value("facing", Vector2.RIGHT)
	if direction != Vector2.ZERO:
		blackboard.set_value("facing", direction)

	var action := DashAction.new()
	action.duration = 0.18
	action.speed = 520.0

	var ctx := ActionContext.new()
	ctx.source = (owner as Node)
	ctx.direction = direction

	var runner := Mkit.actions()
	current_action = action
	action.completed.connect(_on_action_completed)
	if runner == null or runner.start_action(action, ctx) == null:
		_clear_action("start_rejected")
		request_transition("Player/Idle", {"reason": "start_rejected"})


func exit(context: Dictionary = {}) -> void:
	_clear_action("state_exit")


func _on_action_completed(action: GameAction) -> void:
	var root := owner as EntityRoot
	if action != current_action or root == null or not root.is_runtime_ready():
		return
	var sm := machine
	if sm == null or not sm.is_in("Player/Dash"):
		return
	_clear_action("completed")
	request_transition("Player/Idle", {"reason": "dash_finished"})


func _clear_action(reason: String) -> void:
	var action := current_action
	current_action = null
	if action == null:
		return
	if action.completed.is_connected(_on_action_completed):
		action.completed.disconnect(_on_action_completed)
	if not action.is_finished():
		action.cancel(reason)
