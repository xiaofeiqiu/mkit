extends EntityRoot
## 村庄示例的玩家状态由实体在完整初始化时构建。

func _requires_state_machine() -> bool:
	return true


func _configure_state_machine() -> bool:
	var sm := StateMachine.new(self)
	return (
		sm.add_state(State.new("Player", "Idle"))
		and sm.add_state(PlayerIdleState.new("Idle"), "Player")
		and sm.add_state(PlayerMoveState.new("Move"), "Player")
		and sm.add_state(PlayerAttackState.new("Attack"), "Player")
		and sm.add_state(PlayerCastAbilityState.new("CastAbility"), "Player")
		and sm.add_state(PlayerDashState.new("Dash"), "Player")
		and start_state_machine(sm, "Player/Idle")
	)


func _on_runtime_stopping() -> void:
	var abilities := get_controller("AbilityController") as AbilityController
	if is_instance_valid(abilities):
		abilities.close_casts()
