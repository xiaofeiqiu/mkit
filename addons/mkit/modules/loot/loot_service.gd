class_name LootService
extends RefCounted
## 应用服务按权重生成物品实例和奖励选项。独立模拟可直接调用静态方法
## [method roll_independent]，只生成无身份的掉落值，无需注册服务。

## 服务注册 id，供 GameBootstrap、ServiceRegistry 和 Mkit 查找 `LootService`。
const SERVICE_ID: String = "loot"

## 独立掉落行的完整 String 键集合。
const _ROW_KEYS := ["content_id", "quantity", "chance"]
## randi() 的 32 位原始字总数，也是允许的最大分母。
const _WORD_COUNT := 1 << 32


## 按输入顺序独立判定各行。调用期间由调用方独占表和流，先检查流，再按行验证整表。
## 首错返回 [code]{"status": "REJECTED", "reason": ...}[/code]，不取随机字。
## [br]只接受原版 [RandomStreams] 和无脚本的原生 RNG，派生容器或带脚本的 RNG 报
## [code]unsupported_stream[/code]。空或关闭的容器、非 String 或空串的 [param stream_id]
## 及缺失的同名流报 [code]missing_stream[/code]。每次按原名借用当前流，不创建、不回退。
## [br][param rows] 须为 Array（invalid_table），可为空。每行须为恰含以下三个 String 键
## 的 Dictionary（invalid_row）。依次检查实际类型和值，不转换。
## [br]content_id（invalid_content_id）为去除首尾空白后非空的 String，保留原文。
## [br]quantity（invalid_quantity）为 1 到 [constant SaveData.MAX_SAFE_INT] 的 int。
## [br]chance（invalid_chance）为 String "always"（必给，零消耗）或两个 int 组成的
## Array [code][a, b][/code]，要求互质且 0 < a < b ≤ 2^32。每个分数行从指定流连续取
## randi() 原始字，舍弃 x ≥ 2^32 − (2^32 % b)，首个接受字满足 x % b < a 时命中。
## [br]成功返回 [code]{"status": "OK", "drops": [...]}[/code]，按序列出每个命中的
## [code]{"index": 从零起的原行下标, "content_id": 原值, "quantity": 原值}[/code]。
## 同内容不合并，全落空也成功。所有返回容器均新建可写，键、状态和原因为 String。
## 只有指定流的位置可能变化。调用方负责内容准入、身份分配、交付及同版同序复验。
static func roll_independent(rows: Variant, random: RandomStreams, stream_id: Variant) -> Dictionary:
	if random == null:
		return _reject("missing_stream")
	# Keep both receivers statically typed so get_script() cannot dispatch to an override.
	if random.get_script() != RandomStreams:
		return _reject("unsupported_stream")
	if random.is_closed or typeof(stream_id) != TYPE_STRING or stream_id.is_empty():
		return _reject("missing_stream")
	var generator: RandomNumberGenerator = random.stream(stream_id)
	if generator == null:
		return _reject("missing_stream")
	if generator.get_script() != null:
		return _reject("unsupported_stream")

	if typeof(rows) != TYPE_ARRAY:
		return _reject("invalid_table")
	for row: Variant in rows:
		var reason := _row_error(row)
		if not reason.is_empty():
			return _reject(reason)

	var drops := []
	for index in rows.size():
		var row: Dictionary = rows[index]
		if typeof(row.chance) == TYPE_ARRAY and not _hit(row.chance, generator):
			continue
		drops.append({"index": index, "content_id": row.content_id, "quantity": row.quantity})
	return {"status": "OK", "drops": drops}


static func _reject(reason: String) -> Dictionary:
	return {"status": "REJECTED", "reason": reason}


static func _row_error(row: Variant) -> String:
	if typeof(row) != TYPE_DICTIONARY or row.size() != _ROW_KEYS.size():
		return "invalid_row"
	# Dictionary lookups alone also accept StringName aliases.
	for key: Variant in row:
		if typeof(key) != TYPE_STRING or not _ROW_KEYS.has(key):
			return "invalid_row"
	if typeof(row.content_id) != TYPE_STRING or row.content_id.strip_edges().is_empty():
		return "invalid_content_id"
	if typeof(row.quantity) != TYPE_INT or row.quantity < 1 or row.quantity > SaveData.MAX_SAFE_INT:
		return "invalid_quantity"
	if not _valid_chance(row.chance):
		return "invalid_chance"
	return ""


static func _valid_chance(chance: Variant) -> bool:
	if typeof(chance) == TYPE_STRING:
		return chance == "always"
	if typeof(chance) != TYPE_ARRAY or chance.size() != 2:
		return false
	if typeof(chance[0]) != TYPE_INT or typeof(chance[1]) != TYPE_INT:
		return false
	var a: int = chance[0]
	var b: int = chance[1]
	if a <= 0 or a >= b or b > _WORD_COUNT:
		return false
	while a != 0:
		var remainder := b % a
		b = a
		a = remainder
	return b == 1


static func _hit(chance: Array, generator: RandomNumberGenerator) -> bool:
	var denominator: int = chance[1]
	# Accept only whole groups of denominator words so every ticket has equal mass.
	var limit := _WORD_COUNT - (_WORD_COUNT % denominator)
	var word := generator.randi()
	while word >= limit:
		word = generator.randi()
	return word % denominator < chance[0]


## 根据权重或随机服务生成结果；返回值、signal 或事件会表达实际执行结果。
func roll_table(table_id: String, context: GameplayContext, stream: RandomNumberGenerator = null) -> LootRollResult:
	if table_id.strip_edges() == "":
		push_warning("LootService.roll_table: table_id is empty")
		return LootRollResult.new()
	var content := Mkit.content()
	if content == null:
		push_warning("LootService.roll_table: missing ContentService service")
		return LootRollResult.new()
	var table := content.get_resource(table_id) as LootTableDefinition
	if table == null:
		push_warning("LootService.roll_table: table not found: %s" % table_id)
		return LootRollResult.new()
	return roll(table, GameplayContext.from_context(context), stream)


## 根据权重或随机服务生成结果；返回值、signal 或事件会表达实际执行结果。
func roll(table: LootTableDefinition, context: GameplayContext, stream: RandomNumberGenerator = null) -> LootRollResult:
	var result := LootRollResult.new()
	if table == null:
		push_warning("LootService.roll: table is null")
		return result
	if table.rolls <= 0:
		return result
	var ctx := GameplayContext.from_context(context)
	var random: Variant = stream if stream != null else Mkit.random()
	for _i in range(table.rolls):
		var candidates := _get_valid_entries(table, ctx)
		var total_weight := table.empty_weight if table.allow_empty else 0.0
		for entry in candidates:
			total_weight += max(0.0, entry.weight)
		if total_weight <= 0:
			continue
		var r: float = (
			random.randf_range(0.0, total_weight)
			if random != null
			else randf_range(0.0, total_weight)
		)
		if table.allow_empty and r < table.empty_weight:
			result.debug_rolls.append({"roll": r, "result": "empty"})
			continue
		var cursor := table.empty_weight if table.allow_empty else 0.0
		for entry in candidates:
			cursor += max(0.0, entry.weight)
			if r <= cursor:
				var quantity := _roll_quantity(entry, random)
				if quantity > 0 and entry.content_id.strip_edges() != "":
					result.item_instances.append(ItemInstance.create(entry.content_id, quantity))
					result.debug_rolls.append(
						{"roll": r, "result": entry.content_id, "quantity": quantity}
					)
				else:
					result.debug_rolls.append({"roll": r, "result": "invalid_entry"})
				break
	return result


func _get_valid_entries(table: LootTableDefinition, context: GameplayContext) -> Array[LootEntry]:
	var result: Array[LootEntry] = []
	for entry in table.entries:
		if entry == null:
			continue
		if entry.content_id.strip_edges() == "":
			continue
		if ConditionEvaluator.evaluate_all(entry.conditions, context):
			result.append(entry)
	return result


func _roll_quantity(entry: LootEntry, random: Variant) -> int:
	if entry == null:
		return 0
	var min_quantity := min(entry.min_quantity, entry.max_quantity)
	var max_quantity := max(entry.min_quantity, entry.max_quantity)
	if min_quantity == max_quantity:
		return max(0, min_quantity)
	if random != null:
		return max(0, random.randi_range(min_quantity, max_quantity))
	return max(0, randi_range(min_quantity, max_quantity))


## 读取配置资源生成运行时对象或结果；输入为空或无效时返回空结果。
func generate_options(
	pool_ids: Array[String], count: int, context: GameplayContext
) -> Array[RewardOption]:
	if count <= 0 or pool_ids.is_empty():
		return []
	var content := Mkit.content()
	if content == null:
		push_warning("LootService.generate_options: missing ContentService service")
		return []
	var ctx := GameplayContext.from_context(context)
	var candidates: Array[RewardDefinition] = []
	for id in pool_ids:
		if id.strip_edges() == "":
			continue
		var definition := content.get_resource(id) as RewardDefinition
		if definition != null and ConditionEvaluator.evaluate_all(definition.conditions, ctx):
			candidates.append(definition)
	var result: Array[RewardOption] = []
	while result.size() < count and not candidates.is_empty():
		var selected := _weighted_pick_reward(candidates)
		if selected == null:
			break
		candidates.erase(selected)
		result.append(_build_reward_option(selected))
	return result


## 将传入 payload 或 effect 应用到目标对象；返回值、signal 或 event 表示实际结果。
func apply_selected(option: RewardOption, context: GameplayContext) -> bool:
	if option == null:
		return false
	var ctx := GameplayContext.from_context(context)
	var executor := Mkit.effects()
	if executor == null:
		return false
	var results := executor.execute_many(option.effects, ctx, true)
	for result in results:
		if not result.success:
			return false
	var events := Mkit.events()
	if events != null:
		events.emit_domain_event(
			LootEvents.reward_selected(
				option.reward_id, ctx.source.name if ctx.source != null else ""
			)
		)
	return true


func _weighted_pick_reward(candidates: Array[RewardDefinition]) -> RewardDefinition:
	if candidates.is_empty():
		return null
	var random: RandomService = Mkit.random()
	if random == null:
		return candidates[0]
	var picked := random.weighted_pick(candidates) as RewardDefinition
	return picked if picked != null else candidates[0]


func _build_reward_option(definition: RewardDefinition) -> RewardOption:
	var option := RewardOption.new()
	if definition == null:
		return option
	option.reward_id = definition.reward_id
	option.display_name = definition.display_name
	option.description = definition.description
	option.icon = definition.icon
	option.rarity = definition.rarity
	option.effects = definition.effects.duplicate()
	return option
