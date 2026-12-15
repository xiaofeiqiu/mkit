class_name CountedBalances
extends RefCounted
## Caller-owned counts with atomic, ordered updates and portable JSON saves.
##
## Each instance starts empty. Keys are nonempty Strings with exact case and
## whitespace. Balances range from zero to [constant SaveData.MAX_SAFE_INT].
## Use on a single thread. The caller owns resource definitions and persistence.

## Stable outcome codes for [method apply_deltas].
enum Code {
	## All entries committed, including an empty batch.
	OK = 0,
	## The batch was not an Array.
	INVALID_BATCH = 1,
	## An entry was not a two-element Array.
	INVALID_ENTRY = 2,
	## The key was empty or not a String.
	INVALID_KEY = 3,
	## The change was zero or not an int.
	INVALID_DELTA = 4,
	## This step would leave a negative balance.
	INSUFFICIENT_BALANCE = 5,
	## This step would exceed [constant SaveData.MAX_SAFE_INT].
	BALANCE_OVERFLOW = 6,
}

## Private storage. Use [method to_save_data] for an independent snapshot.
var _balances: Dictionary = {}


## Return zero for missing or invalid keys, including StringName, without inserting them.
func get_balance(key: Variant) -> int:
	return _balances.get(key, 0) if _valid_key(key) else 0


## Apply an Array of [code][key, delta][/code] Arrays in order. Each key must
## be a nonempty String. Each delta must be a nonzero int, so even integral
## floats are rejected. Negative values reduce the count. Each intermediate balance
## must be valid, even when later entries change the same key.
## Return a fresh Dictionary with a [code]code[/code] from [enum Code] and the
## zero-based [code]index[/code] of the first failure (-1 for OK or INVALID_BATCH).
## Failure leaves all balances unchanged. The input is never modified or retained.
func apply_deltas(deltas: Variant) -> Dictionary:
	if typeof(deltas) != TYPE_ARRAY:
		return {"code": Code.INVALID_BATCH, "index": -1}
	var staged := _balances.duplicate()
	for index in deltas.size():
		var entry: Variant = deltas[index]
		if typeof(entry) != TYPE_ARRAY or entry.size() != 2:
			return {"code": Code.INVALID_ENTRY, "index": index}
		if not _valid_key(entry[0]):
			return {"code": Code.INVALID_KEY, "index": index}
		if typeof(entry[1]) != TYPE_INT or entry[1] == 0:
			return {"code": Code.INVALID_DELTA, "index": index}

		var key: String = entry[0]
		var delta: int = entry[1]
		var current: int = staged.get(key, 0)
		# Compare before adding. Negating delta itself could overflow at INT64_MIN.
		if delta < -current:
			return {"code": Code.INSUFFICIENT_BALANCE, "index": index}
		if delta > SaveData.MAX_SAFE_INT - current:
			return {"code": Code.BALANCE_OVERFLOW, "index": index}
		var updated := current + delta
		if updated == 0:
			staged.erase(key)
		else:
			staged[key] = updated
	_balances = staged
	return {"code": Code.OK, "index": -1}


## Return an independent Dictionary of String keys and positive ints. Zero balances are omitted.
func to_save_data() -> Dictionary:
	return _balances.duplicate()


## Check a decoded Dictionary without modifying it. Keys must be nonempty
## Strings. Values must be positive integers through [constant SaveData.MAX_SAFE_INT],
## including integral JSON floats. Return an empty Array on success or a
## diagnostic on failure.
static func validate_save_data(data: Variant) -> Array[String]:
	return _decode(data, {})


## Replace all balances with an independent integer copy if [method validate_save_data]
## accepts the entire input. An empty Dictionary clears all balances. On failure
## return false and keep the previous state.
func from_save_data(data: Variant) -> bool:
	var decoded := {}
	if not _decode(data, decoded).is_empty():
		return false
	_balances = decoded
	return true


static func _valid_key(key: Variant) -> bool:
	return typeof(key) == TYPE_STRING and not key.is_empty()


static func _decode(data: Variant, decoded: Dictionary) -> Array[String]:
	if typeof(data) != TYPE_DICTIONARY:
		return ["Expected a balance dictionary."]
	for key in data:
		if not _valid_key(key):
			return ["Expected a nonempty String key."]
		var amount: Variant = SaveData.read_int(data[key], 1, SaveData.MAX_SAFE_INT)
		if amount == null:
			return ["Invalid balance for '%s'." % key]
		decoded[key] = amount
	return []
