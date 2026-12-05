class_name HealthComponent
extends SaveableComponent
## 说明：`HealthComponent` 是 生命与资源系统 的实体组件，负责挂在实体场景下保存状态并暴露局部能力。
## 上游：通常由实体根节点、控制器、状态机或领域服务创建或调用。
## 下游：会连接EventService、SaveService、controller 或实体展示层，不直接依赖具体游戏内容。
## 使用：当项目实体需要持有可保存或可被 controller 查询的局部状态时使用它。
## 示例：`var instance := HealthComponent.new()`

## 当 `HealthComponent` 发生 `health changed` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal health_changed(current: float, max_value: float)
## Emitted for actual HP loss. Synchronous listeners read actual_amount and was_lethal
## for this application, including when an earlier listener reapplies the same result.
signal damaged(result: DamageResult)
## 当 `HealthComponent` 发生 `healed` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal healed(amount: float, source: Node)
## 当 `HealthComponent` 发生 `died` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal died(owner_entity: Node)

var _life := ActorLife.new()
var _configured := false

## Initial scene HP. Once bound, reads the authority and accepts only in-range finite assignments.
@export var current_hp: float = 100.0:
	get:
		return _life.current_hp() if _configured else current_hp
	set(value):
		if not _configured:
			current_hp = value
		elif ActorLife._valid_hp(value, get_max_hp()):
			_life._hp = value

## Free the owner after death notifications.
@export var destroy_on_death: bool = false
## True exactly when current HP is zero.
var dead: bool:
	get:
		return current_hp == 0.0

## Scene assembly reference to the entity's maximum-HP provider.
var stats: StatsComponent:
	set(value):
		if not _configured:
			stats = value


func _ready() -> void:
	if _configured:
		return
	if stats == null and owner != null:
		stats = EntityContract.get_component(owner, "StatsComponent") as StatsComponent
	var block: StatBlock
	if stats != null:
		if stats.initialize().status == StatBlock.Status.REJECTED:
			return
		block = stats._block
	else:
		# Standalone scene components historically use a maximum of 100.
		block = StatBlock.new()
		var definition := StatDefinition.new()
		definition.stat_id = "max_hp"
		block.configure([definition], {"max_hp": 100.0})
	var reading := block.query("max_hp")
	if reading.status != StatBlock.Status.SUCCESS or not is_finite(current_hp):
		return
	_configured = _life.configure(block, "max_hp", minf(current_hp, reading.value),
		ActorLife.MaxPolicy.KEEP_CURRENT, true)
	if _configured and stats != null:
		stats.stat_changed.connect(_on_stat_changed)


## Read the bound effective maximum. Invalid scene configuration returns NAN.
func get_max_hp() -> float:
	return _life.max_hp()


## Apply the unmodified, non-evaded result issued by CombatService for this target.
## The receiver must be the live component used for the target's life snapshot with the
## same entity and scene owner.
## Invalid results leave HP, RNG and events unchanged.
func apply_damage(result: DamageResult) -> void:
	if dead or result == null:
		return
	CombatService._apply_scene_result(result, self)


func _notify_damage(result: DamageResult, applied: Dictionary) -> void:
	var killer := result.source
	# Status and signal callbacks can synchronously apply this same result again.
	var damage_event := CombatEvents.damage_applied(result) if applied.actual > 0.0 else null
	_apply_on_hit_statuses(result)
	if damage_event != null:
		damaged.emit(result)
		health_changed.emit(current_hp, get_max_hp())
		var events := Mkit.events()
		if events != null:
			events.emit_domain_event(damage_event)
	if applied.lethal:
		_notify_death(killer)


func _apply_on_hit_statuses(result: DamageResult) -> void:
	if result.status_applications.is_empty():
		return
	var controller := EntityContract.get_controller(owner, "StatusEffectController") as StatusEffectController
	if controller == null:
		return
	for entry: Dictionary in result.status_applications:
		var status_id := str(entry.get("status_id", ""))
		if status_id == "":
			continue
		controller.apply_status(
			status_id, result.source, int(entry.get("stacks", 1)), float(entry.get("duration", -1.0))
		)


## Return the resolved healing record, including actual restored HP. Emit change
## notifications only when committed HP increased.
func heal(amount: float, source: Node = null) -> Dictionary:
	var result := _life.heal(amount)
	if result.success and result.actual > 0.0:
		healed.emit(result.actual, source)
		health_changed.emit(current_hp, get_max_hp())
	return result


## Kill a living actor once and notify observers after committing death.
func die(killer: Node = null) -> void:
	if not _configured or dead:
		return
	current_hp = 0.0
	_notify_death(killer)


func _notify_death(killer: Node) -> void:
	died.emit(owner)
	var entity_id := CombatEvents.entity_id_of(owner)
	var events := Mkit.events()
	if events != null:
		events.emit_domain_event(CombatEvents.entity_died(entity_id, owner, killer))
	if destroy_on_death and owner != null:
		owner.queue_free()


## 执行 `revive` API；读取当前运行时状态，并通过返回值、signal 或事件报告结果。
func revive(percent: float = 1.0) -> void:
	if not _configured or not is_finite(percent):
		return
	current_hp = get_max_hp() * clamp(percent, 0.0, 1.0)
	health_changed.emit(current_hp, get_max_hp())


## 导出当前运行时状态给 SaveService；只包含恢复该对象所需字段。
func to_save_data() -> Dictionary:
	return {"current_hp": current_hp, "dead": dead}


## 从 SaveService 读出的 payload 恢复运行时字段；缺失字段保留当前默认值。
func from_save_data(data: Dictionary) -> void:
	var hp: Variant = data.get("current_hp", current_hp)
	var saved_dead: Variant = data.get("dead", dead)
	if not _configured or not (hp is float or hp is int) or not is_finite(float(hp)) or not saved_dead is bool:
		return
	current_hp = 0.0 if saved_dead else clampf(float(hp), 0.0, get_max_hp())
	health_changed.emit(current_hp, get_max_hp())


func _on_stat_changed(stat_id: String, _old_value: float, new_value: float) -> void:
	if stat_id == "max_hp":
		health_changed.emit(current_hp, new_value)
