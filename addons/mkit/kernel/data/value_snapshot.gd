class_name ValueSnapshot
extends RefCounted
## Copies plain finite value dictionaries for synchronous policy inputs and simulation events.


static func _frame(source: Variant, dest: Variant) -> Dictionary:
	return {
		"source": source,
		"dest": dest,
		"keys": source.keys() if source is Dictionary else [],
		"index": 0,
	}


## Copy finite, acyclic value data, or return null on invalid keys or values.
## Containers are independent copies. With read_only set, every copied container is frozen.
## Repeated acyclic references are copied independently; traversal does not use recursion.
static func copy_dictionary(payload: Dictionary, read_only: bool = false) -> Variant:
	var result: Dictionary = {}
	var stack: Array[Dictionary] = [_frame(payload, result)]
	while not stack.is_empty():
		var frame: Dictionary = stack.back()
		var source: Variant = frame["source"]
		var dest: Variant = frame["dest"]
		var index: int = frame["index"]
		var dictionary: bool = source is Dictionary
		if index >= source.size():
			if read_only:
				dest.make_read_only()
			stack.pop_back()
			continue
		var key: Variant = frame["keys"][index] if dictionary else index
		if dictionary and typeof(key) != TYPE_STRING and typeof(key) != TYPE_STRING_NAME:
			return null
		var value: Variant = source[key]
		frame["index"] = index + 1
		var copied: Variant = value
		var nested: bool = false
		match typeof(value):
			TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING, TYPE_STRING_NAME:
				pass
			TYPE_FLOAT:
				if not is_finite(float(value)):
					return null
			TYPE_ARRAY, TYPE_DICTIONARY:
				for ancestor: Dictionary in stack:
					if is_same(value, ancestor["source"]):
						return null
				copied = {} if value is Dictionary else []
				nested = true
			_:
				return null
		if dictionary:
			dest[key] = copied
		else:
			dest.append(copied)
		if nested:
			stack.append(_frame(value, copied))
	return result


# Compare live data against an acyclic snapshot previously produced by copy_dictionary().
# Traversal follows the snapshot, so even cyclic live data cannot recurse indefinitely.
static func _matches_dictionary(payload: Dictionary, snapshot: Dictionary) -> bool:
	var pending: Array[Array] = [[payload, snapshot]]
	while not pending.is_empty():
		var pair: Array = pending.pop_back()
		var live: Variant = pair[0]
		var saved: Variant = pair[1]
		if typeof(live) != typeof(saved):
			return false
		if saved is Dictionary:
			if live.size() != saved.size():
				return false
			for key: Variant in saved:
				if not live.has(key):
					return false
				pending.append([live[key], saved[key]])
		elif saved is Array:
			if live.size() != saved.size():
				return false
			for index in range(saved.size()):
				pending.append([live[index], saved[index]])
		elif not is_same(live, saved):
			return false
	return true
