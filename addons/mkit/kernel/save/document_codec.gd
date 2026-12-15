extends RefCounted
# Internal JSON boundary shared by temporary, primary and backup reads.


# ValueSnapshot rejects non-value types, non-string keys, cycles and non-finite
# numbers. Normalize the independent tree to Godot's decoded JSON scalar types
# so the exact comparison also detects precision loss in the encoder.
static func canonical_value(document: Dictionary) -> Variant:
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
						return null
					container[key] = float(value)
				TYPE_STRING_NAME:
					container[key] = String(value)
				TYPE_ARRAY, TYPE_DICTIONARY:
					pending.append(value)
	return snapshot


static func encode(document: Dictionary) -> PackedByteArray:
	var text := JSON.stringify(document, "", true, true)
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


static func decode(bytes: PackedByteArray) -> Variant:
	var text := bytes.get_string_from_utf8()
	if text.to_utf8_buffer() != bytes:
		return null
	var parser := JSON.new()
	if parser.parse(text) != OK or not parser.data is Dictionary:
		return null
	# Godot also accepts trailing commas, non-JSON number spellings and raw
	# control characters. Count object members before/after decoding to catch
	# duplicate keys (including escape-equivalent keys) that it would collapse.
	var fields := _count_fields(text)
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
	return parser.data if fields == 0 else null


static func _count_fields(text: String) -> int:
	# The engine already checked nesting and separators. Only scan tokens
	# whose relaxed parsing or numeric conversion can hide invalid input.
	var token := RegEx.create_from_string(r'"(?:[^"\\\x00-\x1f]++|\\.)*+"|"|:|,\s*[}\]]|[-+0-9.][-+0-9.eE]*')
	var number := RegEx.create_from_string(r'^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?$')
	var count := 0
	for match_token in token.search_all(text):
		var literal := match_token.get_string()
		if literal == ":":
			count += 1
		elif literal == '"' or literal.begins_with(","):
			return -1
		elif literal.begins_with('"'):
			# Godot replaces an escaped NUL with U+FFFD when parsing.
			if literal.contains("\\u0000") and literal.replace("\\\\", "").contains("\\u0000"):
				return -1
		else:
			if number.search(literal) == null:
				return -1
			if literal.is_valid_int() and (literal.length() > 17 or SaveData.read_int(literal.to_int()) == null):
				return -1
	return count
