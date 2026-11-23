class_name AssetTransaction
extends RefCounted
## Stages a single synchronous profile revision; publishing follows validation and durable writing.

## Independent copy on which inventory, wallet and quest changes can be composed.
var staged: Dictionary
var _before: Dictionary
var _closed := false


func _init(current: Dictionary) -> void:
	_before = current.duplicate(true)
	staged = current.duplicate(true)


## Commit once. A stale revision, rejected payload or failed writer leaves current intact.
func commit(current: Dictionary, validate: Callable, write: Callable) -> String:
	if _closed or current != _before:
		return "档案已更新，请重试"
	_closed = true
	var errors: Array = validate.call(staged)
	if not errors.is_empty():
		return ", ".join(errors)
	if not write.call(staged):
		return "写盘失败，本次变更已撤回"
	current.assign(staged.duplicate(true))
	return ""
