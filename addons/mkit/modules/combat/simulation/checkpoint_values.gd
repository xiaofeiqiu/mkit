extends RefCounted
# Primitive v1 encodings. Walk only the bounded schema, never copy, compare
# recursively or stringify a caller's unvalidated containers.

static func row(value: Variant, fields: Array) -> bool:
	if not value is Dictionary or value.size() != fields.size():
		return false
	for key: Variant in value:
		if not key is String or key not in fields:
			return false
	return true


static func names(value: Variant, ordered := true) -> bool:
	if not value is Array:
		return false
	var seen := {}
	var last := ""
	for item: Variant in value:
		if not item is String or item.strip_edges().is_empty() or seen.has(item) or (ordered and item <= last):
			return false
		seen[item] = true
		last = item
	return true


static func decimal(value: Variant) -> Variant:
	# Avoid an engine overflow diagnostic for malformed int64 input.
	if not value is String or value.length() > 20:
		return null
	var negative: bool = value.begins_with("-")
	var digits: String = value.substr(1) if negative else value
	var limit := "9223372036854775808" if negative else "9223372036854775807"
	if digits.length() > 19 or (digits.length() == 19 and digits > limit):
		return null
	return SaveData.read_decimal(value)


# All times and world sequences are nonnegative, so -1 is unambiguous.
static func natural(value: Variant) -> int:
	var n: Variant = decimal(value)
	return n if n != null and n >= 0 else -1


static func bits(value: float, single := false) -> String:
	var bytes := PackedByteArray()
	bytes.resize(4 if single else 8)
	if single:
		bytes.encode_float(0, value)
	else:
		bytes.encode_double(0, value)
	bytes.reverse()
	return bytes.hex_encode()


static func number(value: Variant, single := false) -> float:
	if not value is String or value.length() != (8 if single else 16):
		return NAN
	# is_valid_hex also permits a sign. hex_decode must never receive one.
	for c: String in value:
		if c not in "0123456789abcdef":
			return NAN
	var bytes: PackedByteArray = value.hex_decode()
	bytes.reverse()
	var decoded := bytes.decode_float(0) if single else bytes.decode_double(0)
	return decoded if is_finite(decoded) and bits(decoded, single) == value else NAN


static func components(v: Vector2) -> Array:
	return [bits(v.x, true), bits(v.y, true)]


static func vector(value: Variant) -> Vector2:
	if not value is Array or value.size() != 2:
		return Vector2(NAN, NAN)
	return Vector2(number(value[0], true), number(value[1], true))


static func corners(rect: Rect2) -> Array:
	return [components(rect.position), components(rect.size)]


static func rectangle(value: Variant) -> Rect2:
	if not value is Array or value.size() != 2:
		return Rect2()
	return Rect2(vector(value[0]), vector(value[1]))
