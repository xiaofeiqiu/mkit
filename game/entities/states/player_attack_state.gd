class_name PlayerAttackState
extends State

const ATTACK_SFX_ID := "sfx.demo.attack"

var current_action: GameAction = null


func enter(context: Dictionary = {}) -> void:
	var body := (owner as Node) as CharacterBody2D
	if body != null:
		body.velocity = Vector2.ZERO

	# Swing the hitbox toward the way the player is facing.
	var facing: Vector2 = blackboard.get_value("facing", Vector2.RIGHT)
	var hitbox := (owner as Node).get_node_or_null("Components/HitboxComponent") as HitboxComponent
	if hitbox != null:
		hitbox.position = facing.normalized() * 28.0
		_set_hitbox_indicator_visible(hitbox, true)

	_play_attack_sfx()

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
		request_transition("Player/Idle", {"reason": "start_rejected"})


func exit(context: Dictionary = {}) -> void:
	_clear_action("state_exit")
	_hide_hitbox_indicator()


func _play_attack_sfx() -> void:
	var audio := Mkit.audio()
	if audio != null:
		audio.play_sfx(ATTACK_SFX_ID)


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
	_hide_hitbox_indicator()
	if root != null and root.is_runtime_ready() and sm != null and sm.is_in("Player/Attack"):
		request_transition("Player/Idle", {"reason": reason})


func _hide_hitbox_indicator() -> void:
	if (owner as Node) == null:
		return
	var hitbox := (owner as Node).get_node_or_null("Components/HitboxComponent") as HitboxComponent
	if hitbox != null:
		_set_hitbox_indicator_visible(hitbox, false)


func _set_hitbox_indicator_visible(hitbox: HitboxComponent, visible: bool) -> void:
	var indicator := hitbox.get_node_or_null("DebugShape") as CanvasItem
	if indicator != null:
		indicator.visible = visible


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
