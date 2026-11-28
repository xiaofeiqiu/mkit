class_name RandomStreams
extends RefCounted
## Independent seeded random source and named streams, usable without services or a scene tree.
## Each owner must close its own container. Borrowed RNGs are not revoked by close;
## they must not be shared across owners or treated as live container state after close.

var _rng: RandomNumberGenerator = RandomNumberGenerator.new()
var _streams: Dictionary = {}
var _closed: bool = false

## True once this container has been permanently closed.
var is_closed: bool:
	get:
		return _closed
	set(_value):
		push_error("RandomStreams.is_closed is read-only")

## Current default RNG seed, read directly from the generator; 0 is an error placeholder after close.
var seed_value: int:
	get:
		if not _require_open():
			return 0
		return _rng.seed
	set(_value):
		push_error("RandomStreams.seed_value is read-only; use set_seed")

## Borrow the current default RNG while open; null after close. Cannot replace it.
## Simulation code must not randomize borrowed generators or share them across owners.
var rng: RandomNumberGenerator:
	get:
		if not _require_open():
			return null
		return _rng
	set(_value):
		push_error("RandomStreams.rng is read-only")


func _init(initial_seed: int = 0) -> void:
	_rng.seed = initial_seed


## Irreversibly close this owner and release all held RNG references.
func close() -> void:
	if _closed:
		return
	_closed = true
	_streams.clear()
	_rng = null


## Seed the default generator without replacing it or resetting named streams.
func set_seed(value: int) -> void:
	if not _require_open():
		return
	_rng.seed = value


func _require_open() -> bool:
	if _closed:
		push_error("RandomStreams: container is closed")
		return false
	return true


## 返回 0 到 1 之间的浮点随机数；使用服务持有的 RandomNumberGenerator。
func randf() -> float:
	if not _require_open():
		return NAN
	return _rng.randf()


## 返回闭区间内的整数随机数；min/max 由调用方提供。
func randi_range(from: int, to: int) -> int:
	if not _require_open():
		return 0
	return _rng.randi_range(from, to)


## 返回闭区间内的浮点随机数；min/max 由调用方提供。
func randf_range(from: float, to: float) -> float:
	if not _require_open():
		return NAN
	return _rng.randf_range(from, to)


## 按 probability 执行一次概率判定；0 永远失败，1 永远成功。
func chance(probability: float) -> bool:
	if not _require_open():
		return false
	return self.randf() < clamp(probability, 0.0, 1.0)


## 从带 weight 字段的条目中抽取一个结果；空列表或总权重为 0 时返回 null。
func weighted_pick(entries: Array, weight_property: String = "weight"):
	if not _require_open():
		return null
	var total := 0.0
	for entry in entries:
		if entry == null:
			continue
		var raw_weight: Variant = entry.get(weight_property)
		if raw_weight == null:
			continue
		total += max(0.0, float(raw_weight))
	if total <= 0.0:
		return null
	var roll := self.randf() * total
	var cursor := 0.0
	var fallback = null
	for entry in entries:
		if entry == null:
			continue
		var raw_weight: Variant = entry.get(weight_property)
		if raw_weight == null:
			continue
		var weight := max(0.0, float(raw_weight))
		if weight <= 0.0:
			continue
		fallback = entry
		cursor += weight
		if roll <= cursor:
			return entry
	return fallback


## Create a named sequence. An existing stream keeps its position.
## The returned RNG is an owner-local borrow; simulation code must not randomize it.
func create_stream(id: String, seed: int) -> RandomNumberGenerator:
	if not _require_open():
		return null
	if id.is_empty():
		return null
	if not _streams.has(id):
		var generator := RandomNumberGenerator.new()
		generator.seed = seed
		_streams[id] = generator
	return _streams[id]


## Look up a named generator without consuming a draw.
func stream(id: String) -> RandomNumberGenerator:
	if not _require_open():
		return null
	return _streams.get(id)


## Forget one sequence without touching other streams.
func remove_stream(id: String) -> void:
	if not _require_open():
		return
	_streams.erase(id)


## Preserve full 64-bit seeds and positions as decimal strings.
func to_save_data() -> Dictionary:
	if not _require_open():
		return {}
	var streams := {}
	for id in _streams:
		var generator: RandomNumberGenerator = _streams[id]
		streams[id] = {"seed": str(generator.seed), "state": str(generator.state)}
	return streams


## Verify all named states before replacing live generators.
func validate_save_data(data: Dictionary) -> Array[String]:
	if not _require_open():
		return ["RandomStreams: container is closed"]
	for id in data:
		var entry: Variant = data[id]
		if typeof(id) != TYPE_STRING or id.is_empty() or not entry is Dictionary:
			return ["Invalid random stream: %s" % id]
		if SaveData.read_decimal(entry.get("seed")) == null or SaveData.read_decimal(entry.get("state")) == null:
			return ["Invalid random seed/state: %s" % id]
	return []


## Restore previous positions. Preserve generator references for continuing consumers.
func from_save_data(data: Dictionary) -> void:
	if not _require_open():
		return
	for id in _streams.keys():
		if not data.has(id):
			remove_stream(id)
	for id in data:
		var generator := create_stream(id, 0)
		generator.seed = data[id].seed.to_int()
		generator.state = data[id].state.to_int()
