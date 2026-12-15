extends RefCounted
# Internal JSON boundary shared by temporary, primary and backup reads.

enum Format { DOCUMENT, SAVE_ENVELOPE }

var validate: Callable
var _format: Format


func _init(validator: Callable, format: Format = Format.DOCUMENT) -> void:
	validate = validator
	_format = format


# ValueSnapshot rejects non-value types, non-string keys, cycles and non-finite
# numbers. Normalize the independent tree to Godot's decoded JSON scalar types
# so the exact comparison also detects precision loss in the encoder.
func canonical_value(document: Dictionary) -> Variant:
	var snapshot: Variant = ValueSnapshot.copy_dictionary(document)
	if snapshot == null:
		return null
	var pending: Array = [snapshot]
	while not pending.is_empty():
		var container: Variant = pending.pop_back()
		for key: Variant in (container.keys() if container is Dictionary else range(container.size())):
			var value: Variant = container[key]
			match typeof(value):
				TYPE_INT:
					if SaveData.read_int(value) == null:
						if _format == Format.SAVE_ENVELOPE:
							continue
						return null
					container[key] = float(value)
				TYPE_STRING_NAME:
					container[key] = String(value)
				TYPE_ARRAY, TYPE_DICTIONARY:
					pending.append(value)
	return snapshot


static func encode(document: Dictionary, full_precision := true) -> PackedByteArray:
	var text := JSON.stringify(document, "", true, full_precision)
	# Godot leaves some control characters unescaped. Convert those to the
	# standard JSON spelling, including its non-standard vertical-tab escape.
	var escapes := RegEx.create_from_string(r'\\.|[\x00-\x1f]')
	var pieces := PackedStringArray()
	var start := 0
	for token in escapes.search_all(text):
		var literal := token.get_string()
		if literal.length() == 1 or literal == "\\v":
			pieces.append(text.substr(start, token.get_start() - start))
			pieces.append("\\u%04x" % (11 if literal == "\\v" else literal.unicode_at(0)))
			start = token.get_end()
	pieces.append(text.substr(start))
	return "".join(pieces).to_utf8_buffer()


func decode(bytes: PackedByteArray) -> Variant:
	var text := bytes.get_string_from_utf8()
	if text.to_utf8_buffer() != bytes:
		return null
	var parser := JSON.new()
	if parser.parse(text) != OK or not parser.data is Dictionary:
		return null
	# Godot also accepts trailing commas, non-JSON number spellings and raw
	# control characters. Count object members before/after decoding to catch
	# duplicate keys (including escape-equivalent keys) that it would collapse.
	var exact := {}
	var fields := _scan(text, exact)
	if fields < 0:
		return null
	var pending: Array = [parser.data]
	while not pending.is_empty():
		var value: Variant = pending.pop_back()
		if value is Dictionary:
			fields -= value.size()
			pending.append_array(value.values())
		elif value is Array:
			pending.append_array(value)
		elif value is float and not is_finite(value):
			return null
	if fields != 0:
		return null
	if not exact.is_empty():
		_restore_numbers(parser.data, exact)
	return parser.data


func _scan(text: String, exact: Dictionary) -> int:
	# The engine already checked nesting and separators. Only scan tokens
	# whose relaxed parsing or numeric conversion can hide invalid input.
	# Godot's old save writer left U+0001–0007 and U+000E–001F raw
	# inside strings. Accept only those literals, only for scene saves.
	# Outside strings both formats allow just the JSON whitespace controls.
	var forbidden := r'\x00\x08-\x0d' if _format == Format.SAVE_ENVELOPE else r'\x00-\x1f'
	var quoted := r'"(?:[^"\\%s]++|\\[^\x00-\x1f])*+"' % forbidden
	var token := RegEx.create_from_string(quoted + r'|["\x00-\x08\x0b\x0c\x0e-\x1f]|:|,\s*[}\]]|[-+0-9.][-+0-9.eE]*')
	var number := RegEx.create_from_string(r'^(-?)(0|[1-9][0-9]*)(?:\.([0-9]+))?(?:[eE]([+-]?[0-9]+))?$')
	var count := 0
	var ordinal := 0
	for match_token in token.search_all(text):
		var literal := match_token.get_string()
		if literal == ":":
			count += 1
		elif literal == '"' or literal.begins_with(",") or literal.unicode_at(0) < 32:
			return -1
		elif literal.begins_with('"'):
			# Godot replaces an escaped NUL with U+FFFD when parsing.
			if literal.contains("\\u0000") and literal.replace("\\\\", "").contains("\\u0000"):
				return -1
		else:
			var parts := number.search(literal)
			if parts == null:
				return -1
			# Short, non-exponent tokens already fit the parser's exact
			# integer range. Include long decimals such as MAX_SAFE_INT.0
			# whose fractional zero can still change Godot's rounding.
			if literal.length() >= 16 or literal.containsn("e"):
				var integer: Variant = _exact_integer(parts)
				if SaveData.read_int(integer) != null:
					exact[ordinal] = float(integer)
				elif _format == Format.SAVE_ENVELOPE and integer != null:
					exact[ordinal] = integer
				elif literal.is_valid_int():
					return -1 # Integer token outside this format's range.
				# Other decimal/exponent tokens retain the parsed finite float.
			ordinal += 1
	return count


# Read decimal digits directly. Equivalent decimal and exponent spellings
# must compare equal even when the engine would round them differently.
static func _exact_integer(parts: RegExMatch) -> Variant:
	var fraction := parts.get_string(3)
	var digits := (parts.get_string(2) + fraction).lstrip("0")
	if digits.is_empty():
		return 0
	var exponent := parts.get_string(4)
	if exponent.lstrip("+-0").length() > 10:
		return null # Exceeds any possible mantissa length.
	var shift := exponent.to_int() - fraction.length()
	if shift < 0:
		if digits.length() - digits.rstrip("0").length() < -shift:
			return null
		digits = digits.left(shift)
	elif digits.length() + shift > 19:
		return null
	else:
		digits += "0".repeat(shift)
	var sign := parts.get_string(1)
	var limit := "9223372036854775808" if sign == "-" else "9223372036854775807"
	if digits.length() > limit.length() or (digits.length() == limit.length() and digits > limit):
		return null
	return SaveData.read_decimal(sign + digits)


# JSON.parse preserves object insertion order. Only after checking duplicate
# keys, walk numeric leaves in that same order, without reserved strings or
# recursion. All ordinary JSON values retain the engine's representation.
static func _restore_numbers(document: Dictionary, exact: Dictionary) -> void:
	# Keep one cursor per open container instead of a frame per scalar.
	var pending: Array = [[document, document.keys(), 0]]
	var ordinal := 0
	while not pending.is_empty():
		var frame: Array = pending.back()
		var parent: Variant = frame[0]
		var index: int = frame[2]
		if index >= parent.size():
			pending.pop_back()
			continue
		frame[2] = index + 1
		var key: Variant = frame[1][index] if parent is Dictionary else index
		var value: Variant = parent[key]
		if value is Dictionary or value is Array:
			pending.append([value, value.keys() if value is Dictionary else [], 0])
		elif value is float:
			if exact.has(ordinal):
				parent[key] = exact[ordinal]
			ordinal += 1
