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
	action.cancelled.connect(_on_action_cancelled)
	if runner == null or runner.start_action(action, ctx) == null:
		_clear_action("start_rejected")
		request_transition("Player/Idle", {"reason": "start_rejected"})


func exit(context: Dictionary = {}) -> void:
	_clear_action("state_exit")


func _on_action_completed(action: GameAction) -> void:
	_on_action_terminal(action, "dash_finished")


func _on_action_cancelled(action: GameAction, _reason: String) -> void:
	_on_action_terminal(action, "dash_cancelled")


func _on_action_terminal(action: GameAction, reason: String) -> void:
	if action != current_action:
		return
	var root := owner as EntityRoot
	var sm := machine
	_clear_action(reason)
	if root != null and root.is_runtime_ready() and sm != null and sm.is_in("Player/Dash"):
		request_transition("Player/Idle", {"reason": reason})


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
