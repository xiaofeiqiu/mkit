class_name StatModifier
extends RefCounted
## 说明：`StatModifier` 是 属性系统 的公开 API 类型，负责承载该领域的可复用运行时数据或行为。
## 上游：通常由同领域服务、controller、组件或内容资源创建或调用。
## 下游：会连接 mkit 的服务、组件、资源或事件管线，不直接依赖具体游戏内容。
## 使用：当项目需要在属性系统中复用这段契约或状态时使用它。
## 示例：`var instance := StatModifier.new()`

## Stable non-empty modifier id within its source and stat.
var modifier_id: String = ""
## 引用的 StatDefinition id；为空字符串表示未绑定，使用前应由调用方处理缺失情况。
var stat_id: String = ""
## Stable source identity; StatBlock replaces or removes the entire source atomically.
var source_id: String = ""
## 属性修饰运算类型；决定 value 是加法、倍率还是覆盖等规则。
var operation: int = StatModifierDefinition.Operation.FLAT_ADD
## 属性或修饰器数值；具体含义由 operation 或所在定义决定。
var value: float = 0.0
## 属性修饰应用优先级；数值越小越早参与计算。
var priority: int = 0
## Scene-consumer duration metadata only; StatBlock never advances time.
var remaining_duration: float = -1.0
## True if the owning scene controller reconstructs this source from its own save record.
## StatsComponent must not persist it independently, even when its duration is nonpositive.
var restored_by_owner: bool = false
## 标签集合，用于条件筛选、事件追踪和 UI 分组；建议使用短小稳定的 String 标识。
var tags: Array[String] = []


## 执行 `from_definition` API；读取当前运行时状态，并通过返回值、signal 或事件报告结果。
static func from_definition(
	definition: StatModifierDefinition, source: String, duration: float = -1.0
) -> StatModifier:
	var m := StatModifier.new()
	m.modifier_id = definition.modifier_id
	m.stat_id = definition.stat_id
	m.source_id = source
	m.operation = definition.operation
	m.value = definition.value
	m.priority = definition.priority
	m.remaining_duration = duration
	m.tags = definition.tags.duplicate()
	return m


## Copy all input fields, including independent tags, for transfer to a StatBlock.
func copy() -> StatModifier:
	var m := StatModifier.new()
	m.modifier_id = modifier_id
	m.stat_id = stat_id
	m.source_id = source_id
	m.operation = operation
	m.value = value
	m.priority = priority
	m.remaining_duration = remaining_duration
	m.restored_by_owner = restored_by_owner
	m.tags = tags.duplicate()
	return m


## 导出当前运行时状态给 SaveService；只包含恢复该对象所需字段。
func to_save_data() -> Dictionary:
	var data := {
		"modifier_id": modifier_id,
		"stat_id": stat_id,
		"source_id": source_id,
		"operation": int(operation),
		"value": value,
		"priority": priority,
		"remaining_duration": remaining_duration,
		"tags": tags.duplicate()
	}
	if restored_by_owner:
		data["restored_by_owner"] = true
	return data


## Decode a saved modifier value record; malformed field types return null.
## Source identity may be empty in an unattached item affix, but StatBlock admission rejects it.
static func from_save_data(data: Dictionary) -> StatModifier:
	for key in ["modifier_id", "stat_id", "source_id"]:
		if typeof(data.get(key, "")) != TYPE_STRING:
			return null
	var operation_value: Variant = SaveData.read_int(data.get("operation", StatModifierDefinition.Operation.FLAT_ADD), 0, StatModifierDefinition.Operation.CLAMP_MAX)
	var priority_value: Variant = SaveData.read_int(data.get("priority", 0))
	var raw: Variant = data.get("value", 0.0)
	var duration: Variant = data.get("remaining_duration", -1.0)
	var raw_tags: Variant = data.get("tags", [])
	var owner_restore: Variant = data.get("restored_by_owner", false)
	if typeof(owner_restore) != TYPE_BOOL:
		return null
	if operation_value == null or priority_value == null or typeof(raw) not in [TYPE_INT, TYPE_FLOAT] or typeof(duration) not in [TYPE_INT, TYPE_FLOAT] or not is_finite(float(raw)) or not is_finite(float(duration)) or not raw_tags is Array:
		return null
	var m := StatModifier.new()
	m.modifier_id = data.get("modifier_id", "")
	m.stat_id = data.get("stat_id", "")
	m.source_id = data.get("source_id", "")
	m.operation = operation_value
	m.value = float(raw)
	m.priority = priority_value
	m.remaining_duration = float(duration)
	m.restored_by_owner = owner_restore
	for tag in raw_tags:
		if typeof(tag) != TYPE_STRING:
			return null
		m.tags.append(tag)
	return m
