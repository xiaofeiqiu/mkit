class_name AbilityController
extends SaveableComponent
## 说明：`AbilityController` 是 能力系统 的实体控制器，负责协调实体组件、服务和运行时状态。
## 上游：通常由 EntityRoot、CommandReceiver、状态机、玩家输入或 AI 创建或调用。
## 下游：会连接组件、ActionService、EffectService、ContentService 和 EventService，不直接依赖具体游戏内容。
## 使用：当项目实体需要把输入、状态机和组件能力组合成可调用行为时使用它。
## 示例：`var instance := AbilityController.new()`

## 当 `AbilityController` 发生 `ability registered` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal ability_registered(ability_id: String)
## 当 `AbilityController` 发生 `ability cast started` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal ability_cast_started(ability_id: String)
## 当 `AbilityController` 发生 `ability cast finished` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal ability_cast_finished(ability_id: String)
## 当 `AbilityController` 发生 `ability failed` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal ability_failed(ability_id: String, reason: String)
## 当 `AbilityController` 发生 `cooldown started` 事件时发出，供 UI、音频、VFX、任务或测试订阅。
signal cooldown_started(ability_id: String, duration: float)
## 初始化时授予实体的 AbilityDefinition id 列表；每项需已在 ContentService 注册。
@export var starting_ability_ids: Array[String] = []
## 已实例化的能力表；key 为 ability id，value 为 AbilityInstance。
var abilities: Dictionary = {}
## 当前未结束的施放动作列表；施放完成或取消后移除。
var active_cast_actions: Array[GameAction] = []


var _root: EntityRoot
var _ready_for_casts: bool = false
var _closing: bool = false
var _casting: bool = false
var _grants_initialized: bool = false
var _cast_entries: Dictionary = {}


func _enter_tree() -> void:
	_root = EntityContract.resolve_entity_root(self)
	_closing = false
	_ready_for_casts = false


func _ready() -> void:
	var success := _initialization_attachment_valid()
	if success and not _grants_initialized:
		for id in starting_ability_ids:
			if id.strip_edges().is_empty():
				continue
			if not register_ability(id):
				_report_initialization_failure("ability_registration_failed: " + id)
				success = false
				break
			if not _initialization_attachment_valid() or not has_ability(id):
				_report_initialization_failure("scene_ability_grant_interrupted: " + id)
				success = false
				break
		_grants_initialized = success
	if not success:
		_report_initialization_failure("ability_controller_initialization_interrupted")
	_ready_for_casts = success


func _initialization_attachment_valid() -> bool:
	if _closing or not EntityContract.is_live_node(self):
		return false
	return _root == null or (
		is_instance_valid(_root) and _canonical_source() == _root and _root.is_runtime_initializing()
	)


func _report_initialization_failure(reason: String) -> void:
	if is_instance_valid(_root):
		_root.fail_runtime_initialization(reason)


## 外部装配的 definition grants 准入；仅在场景 grants 已完整完成且当前 attachment 仍有效时允许。
func can_grant_initial_abilities() -> bool:
	return _ready_for_casts and _grants_initialized and is_instance_valid(_root) and _initialization_attachment_valid()


func _exit_tree() -> void:
	if is_instance_valid(_root):
		_root.begin_runtime_closing()
	close_casts()
	_ready_for_casts = false
	request_ready()


func _process(delta: float) -> void:
	if _closing or not _ready_for_casts:
		return
	for instance: AbilityInstance in abilities.values():
		if instance != null:
			instance.tick(delta)


## 关闭新施法并撤销本 controller 的在途动作。
## 同步 cast 尚未返回时先关闭准入，由该次操作完成接受/取消后清理。
func close_casts() -> void:
	_closing = true
	_report_initialization_failure("ability_controller_closed_during_initialization")
	if not _casting:
		_close_pending_casts()


func _close_pending_casts() -> void:
	for action: GameAction in _cast_entries.keys():
		_forget_action(action)
		if not action.is_finished():
			action.cancel("entity_exit")


func _canonical_source() -> EntityRoot:
	return EntityContract.resolve_entity_root(self)


func _source_failure(context: GameplayContext) -> String:
	if context == null:
		return "missing_context"
	var source := _canonical_source()
	if not _ready_for_casts or _closing or not EntityContract.is_live_node(self):
		return "controller_not_ready"
	if not is_instance_valid(source) or source != _root:
		return "missing_canonical_source"
	if not is_instance_valid(context.source) or context.source != source:
		return "source_mismatch"
	return EntityContract.source_lifecycle_failure(source)


## 从 ContentService 读取 AbilityDefinition，创建 AbilityInstance 并挂到 `abilities`；
## ability id 为空或 definition 缺失时返回 false，重复注册视为成功并保留原实例。
func register_ability(ability_id: String) -> bool:
	if ability_id.strip_edges() == "":
		push_warning("AbilityController.register_ability: ability_id is empty")
		return false
	if abilities.has(ability_id):
		return true
	var definition := get_definition(ability_id)
	if definition == null:
		push_warning("AbilityController: definition not found: %s" % ability_id)
		return false
	var instance := AbilityInstance.new()
	instance.setup(definition, _canonical_source())
	abilities[ability_id] = instance
	ability_registered.emit(ability_id)
	return true


## 移除已学习 ability；之后 can_cast、cast 和 cooldown 查询会按未注册处理。
func unregister_ability(ability_id: String) -> void:
	abilities.erase(ability_id)


## 检查 ability id 是否已经实例化到 `abilities`。
func has_ability(ability_id: String) -> bool:
	return abilities.has(ability_id)


## 验证 context、注册状态、enabled、definition、cooldown、cost 和 conditions；通过时返回 true。
func can_cast(ability_id: String, context: GameplayContext) -> bool:
	return get_cast_failure_reason(ability_id, context) == ""


## 返回施法准入、能力、资源及条件的失败原因；成功写入 ability_id。
## 失败值包括 missing_context、not_registered、disabled、missing_definition、on_cooldown、insufficient_* 或 condition reason。
func get_cast_failure_reason(ability_id: String, context: GameplayContext) -> String:
	if _casting:
		return "cast_in_progress"
	return _validate_cast(ability_id, context)


func _validate_cast(ability_id: String, context: GameplayContext) -> String:
	var lifecycle_failure := _source_failure(context)
	if not lifecycle_failure.is_empty():
		return lifecycle_failure
	if not abilities.has(ability_id):
		return "not_registered: %s" % ability_id
	var instance := abilities[ability_id] as AbilityInstance
	if instance == null:
		return "invalid_ability_instance: %s" % ability_id
	if not instance.enabled:
		return "disabled: %s" % ability_id
	var definition := get_definition(ability_id)
	if definition == null:
		return "missing_definition: %s" % ability_id
	if not instance.is_cooldown_ready():
		return "on_cooldown: %s" % ability_id
	if not _has_enough_cost(definition):
		return "insufficient_%s" % definition.cost_type
	context.payload["ability_id"] = ability_id
	var condition_failures := ConditionEvaluator.collect_failures(definition.conditions, context)
	if not condition_failures.is_empty():
		return ", ".join(condition_failures)
	return ""


## 施法返回 true 表示费用/无费接受已提交，包含随后同步取消。
## 拒绝不扣费、不发 started；instant 和 delayed 共用同步 commit。
func cast(ability_id: String, context: GameplayContext) -> bool:
	if _casting:
		return false
	_casting = true
	var root := _canonical_source()
	var held := is_instance_valid(root) and root.begin_runtime_operation()
	var accepted := _cast_impl(ability_id, context)
	if _closing:
		_close_pending_casts()
	_casting = false
	if held and is_instance_valid(root):
		root.end_runtime_operation()
	return accepted


func _cast_impl(ability_id: String, context: GameplayContext) -> bool:
	var failure := _validate_cast(ability_id, context)
	if not failure.is_empty():
		ability_failed.emit(ability_id, failure)
		return false
	var definition := get_definition(ability_id)
	var instance := abilities.get(ability_id) as AbilityInstance
	if definition == null or instance == null:
		ability_failed.emit(ability_id, "invalid_ability_data")
		return false
	var runner: ActionService
	var action: GameAction
	if definition.cast_time > 0.0:
		runner = _get_action_runner()
		if not is_instance_valid(runner):
			ability_failed.emit(ability_id, "missing_action_runner")
			return false
		var delayed := CastAction.new()
		delayed.duration = definition.cast_time
		action = delayed
	else:
		action = GameAction.new()
	action.on_complete_effects = definition.effects
	var action_ctx := _build_action_context(context, definition)
	_cast_entries[action] = {"definition": definition, "instance": instance}
	action.completed.connect(_on_cast_completed)
	action.cancelled.connect(_on_cast_cancelled)
	var commit := _commit_cast.bind(action, ability_id, definition, instance, action_ctx)
	var accepted := false
	if definition.cast_time > 0.0:
		accepted = runner.start_action(action, action_ctx, commit) != null
	elif action._reserve_context(action_ctx):
		var outcome: int = commit.call()
		if outcome == ActionService.CommitOutcome.REJECTED:
			action._release_reservation()
		else:
			accepted = true
			action._accept_reserved()
			var reason := action.source_failure_reason()
			if outcome == ActionService.CommitOutcome.ACCEPTED_CANCELLED or not reason.is_empty():
				action._cancel_unstarted(reason if not reason.is_empty() else "commit_cancelled")
			else:
				action._start_reserved()
				if not action.is_finished():
					if not _source_failure(action_ctx).is_empty():
						action.cancel("source_or_controller_closed")
					else:
						action.complete()
	if not accepted:
		var entry := _forget_action(action)
		ability_failed.emit(ability_id, str(entry.get("rejection_reason", "action_rejected")))
		return false
	if not action.is_finished() and not _source_failure(action_ctx).is_empty():
		action.cancel("source_or_controller_closed")
	return true


func _commit_cast(
	action: GameAction, ability_id: String, definition: AbilityDefinition,
	instance: AbilityInstance, context: ActionContext
) -> int:
	# Recheck the final admission and cost without rerunning condition side effects.
	var failure := _source_failure(context)
	if not failure.is_empty():
		return _reject_commit(action, failure)
	if abilities.get(ability_id) != instance or get_definition(ability_id) != definition:
		return _reject_commit(action, "ability_changed_during_cast")
	if not instance.enabled or not instance.is_cooldown_ready():
		return _reject_commit(action, "ability_unavailable_during_cast")
	if not _has_enough_cost(definition):
		return _reject_commit(action, "insufficient_%s" % definition.cost_type)
	if not _pay_cost(definition):
		return _reject_commit(action, "cost_spend_failed")
	# spend commits the resource before its synchronous notifications return.
	active_cast_actions.append(action)
	ability_cast_started.emit(ability_id)
	if not _source_failure(context).is_empty():
		return ActionService.CommitOutcome.ACCEPTED_CANCELLED
	return ActionService.CommitOutcome.ACCEPTED


func _reject_commit(action: GameAction, reason: String) -> int:
	var entry: Dictionary = _cast_entries[action]
	entry["rejection_reason"] = reason
	return ActionService.CommitOutcome.REJECTED


func _forget_action(action: GameAction) -> Dictionary:
	var entry: Dictionary = _cast_entries.get(action, {})
	_cast_entries.erase(action)
	active_cast_actions.erase(action)
	if action.completed.is_connected(_on_cast_completed):
		action.completed.disconnect(_on_cast_completed)
	if action.cancelled.is_connected(_on_cast_cancelled):
		action.cancelled.disconnect(_on_cast_cancelled)
	return entry


func _on_cast_completed(action: GameAction) -> void:
	var entry := _forget_action(action)
	if entry.is_empty() or not is_inside_tree() or not is_instance_valid(_root):
		return
	var definition := entry["definition"] as AbilityDefinition
	var instance := entry["instance"] as AbilityInstance
	if abilities.get(definition.ability_id) == instance:
		_start_cooldown(instance, definition)
	ability_cast_finished.emit(definition.ability_id)


func _on_cast_cancelled(action: GameAction, reason: String) -> void:
	var entry := _forget_action(action)
	if entry.is_empty() or not is_inside_tree() or not is_instance_valid(_root):
		return
	var definition := entry["definition"] as AbilityDefinition
	ability_failed.emit(definition.ability_id, "cast_cancelled:%s" % reason)


## 检查 ability 是否存在且当前可用次数或 cooldown 已恢复；未注册时返回 false。
func is_cooldown_ready(ability_id: String) -> bool:
	if not abilities.has(ability_id):
		return false
	return (abilities[ability_id] as AbilityInstance).is_cooldown_ready()


## 返回 ability 剩余 cooldown 秒数；未注册或已就绪时返回 0。
func get_cooldown_remaining(ability_id: String) -> float:
	if not abilities.has(ability_id):
		return 0.0
	return (abilities[ability_id] as AbilityInstance).cooldown_remaining


## 从 Mkit.content() 按 ability id 读取 AbilityDefinition；ContentService 缺失或 id 未注册时返回 null。
func get_definition(ability_id: String) -> AbilityDefinition:
	var content := Mkit.content()
	if content == null:
		return null
	return content.get_resource(ability_id) as AbilityDefinition


## 导出已学习 ability、cooldown、charges 和 recharge_durations，供 EntitySaveAgent/SaveService 写入组件状态。
func to_save_data() -> Dictionary:
	var learned: Array[String] = []
	var cooldowns: Dictionary = {}
	var charges: Dictionary = {}
	var recharge_durations: Dictionary = {}
	for ability_id in abilities.keys():
		var key := str(ability_id)
		learned.append(key)
		var instance := abilities[key] as AbilityInstance
		if instance != null and instance.cooldown_remaining > 0.0:
			cooldowns[key] = instance.cooldown_remaining
		if instance != null:
			charges[key] = instance.current_charges
			if instance.get_recharge_duration() > 0.0:
				recharge_durations[key] = instance.get_recharge_duration()
	learned.sort()
	return {"learned": learned, "cooldowns": cooldowns, "charges": charges, "recharge_durations": recharge_durations}


## 从存档恢复已学习 ability、cooldown 和 charges；缺失 definition 的 ability 会在 register_ability 中跳过。
func from_save_data(data: Dictionary) -> void:
	abilities.clear()
	for ability_id in data.get("learned", []):
		register_ability(str(ability_id))
	var cooldowns: Dictionary = data.get("cooldowns", {})
	for ability_id in cooldowns.keys():
		var key := str(ability_id)
		if abilities.has(key):
			var instance := abilities[key] as AbilityInstance
			if instance != null:
				var remaining := max(0.0, float(cooldowns[ability_id]))
				instance.cooldown_remaining = remaining
				instance.set_recharge_duration(_restore_recharge_duration(key, data, remaining))
				if remaining > 0.0:
					instance.current_charges = 0
	var charges: Dictionary = data.get("charges", {})
	for ability_id in charges.keys():
		var key := str(ability_id)
		if abilities.has(key):
			var instance := abilities[key] as AbilityInstance
			var definition := get_definition(key)
			if instance != null and definition != null:
				instance.current_charges = clampi(int(charges[ability_id]), 0, max(1, definition.charges))


func _build_action_context(context: GameplayContext, definition: AbilityDefinition) -> ActionContext:
	var ctx := ActionContext.from_context(context)
	ctx.payload["ability_id"] = definition.ability_id
	return ctx


func _restore_recharge_duration(
	ability_id: String, data: Dictionary, fallback_remaining: float
) -> float:
	var recharge_durations: Dictionary = data.get("recharge_durations", {})
	if recharge_durations.has(ability_id):
		return max(0.0, float(recharge_durations[ability_id]))
	var definition := get_definition(ability_id)
	if definition != null and fallback_remaining > 0.0:
		return max(0.0, definition.cooldown)
	return 0.0


func _start_cooldown(instance: AbilityInstance, definition: AbilityDefinition) -> void:
	if instance == null or definition == null:
		return
	var stats: StatsComponent = null
	var source := _canonical_source()
	if source != null:
		stats = source.get_component("StatsComponent") as StatsComponent
	var cdr := 0.0
	if stats != null and stats.has_stat("cooldown_reduction"):
		cdr = stats.get_stat_value("cooldown_reduction")
	instance.start_cooldown(definition, cdr)
	cooldown_started.emit(definition.ability_id, instance.cooldown_remaining)


func _get_action_runner() -> ActionService:
	return Mkit.actions()


func _has_enough_cost(definition: AbilityDefinition) -> bool:
	if definition == null:
		return false
	if definition.cost_type == "none" or definition.cost_amount <= 0:
		return true
	var source := _canonical_source()
	if source == null:
		return false
	var resources := source.get_component("ResourcePoolComponent") as ResourcePoolComponent
	if resources == null:
		return false
	return resources.has_resource(definition.cost_type, definition.cost_amount)


func _pay_cost(definition: AbilityDefinition) -> bool:
	if definition == null:
		return false
	if definition.cost_type == "none" or definition.cost_amount <= 0:
		return true
	var source := _canonical_source()
	if source == null:
		return false
	var resources := source.get_component("ResourcePoolComponent") as ResourcePoolComponent
	return resources != null and resources.spend(definition.cost_type, definition.cost_amount)
