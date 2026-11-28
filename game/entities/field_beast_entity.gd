extends EntityRoot
## 村庄示例敌人的状态图。

const IdleState = preload("res://game/entities/states/enemy_idle_state.gd")
const MoveState = preload("res://game/entities/states/enemy_move_state.gd")
const AttackState = preload("res://game/entities/states/enemy_attack_state.gd")


func _requires_state_machine() -> bool:
	return true


func _configure_state_machine() -> bool:
	var sm := StateMachine.new(self)
	return (
		sm.add_state(State.new("Enemy", "Idle"))
		and sm.add_state(IdleState.new("Idle"), "Enemy")
		and sm.add_state(MoveState.new("Move"), "Enemy")
		and sm.add_state(AttackState.new("Attack"), "Enemy")
		and start_state_machine(sm, "Enemy/Idle")
	)
