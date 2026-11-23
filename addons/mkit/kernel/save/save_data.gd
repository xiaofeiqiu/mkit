class_name SaveData
extends RefCounted
## Numeric readers for portable JSON saves. Invalid input returns null.

## Largest consecutive integer exactly representable in a JSON double.
const MAX_SAFE_INT := 9007199254740991


## Accept integral JSON numbers within the inclusive bounds.
static func read_int(value: Variant, minimum: int = -MAX_SAFE_INT, maximum: int = MAX_SAFE_INT) -> Variant:
	if typeof(value) != TYPE_INT and typeof(value) != TYPE_FLOAT:
		return null
	if typeof(value) == TYPE_FLOAT and (not is_finite(value) or floor(value) != value):
		return null
	if value < -MAX_SAFE_INT or value > MAX_SAFE_INT or value < minimum or value > maximum:
		return null
	return int(value)


## Read a canonical signed 64-bit decimal string without floating point conversion.
static func read_decimal(value: Variant) -> Variant:
	if typeof(value) != TYPE_STRING or not value.is_valid_int():
		return null
	var decoded: int = value.to_int()
	return decoded if str(decoded) == value else null
