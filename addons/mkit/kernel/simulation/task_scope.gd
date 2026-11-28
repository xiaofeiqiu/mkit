class_name TaskScope
extends RefCounted
## Owner-local task group, created by a clock or an active parent. Cancelling a group
## retires all its descendants. Clock and parent back-references are weak.

var _clock_ref: WeakRef
var _parent_ref: WeakRef
var _children: Array[TaskScope] = []
var _task_ids: Dictionary = {}
var _queued_count: int = 0
var _closed: bool = false

## True after cancellation or when the owning clock no longer exists.
var is_closed: bool:
	get:
		return _closed or _clock() == null
	set(_value):
		push_error("TaskScope.is_closed is read-only")


func _init(clock: SimulationClock, parent: TaskScope = null) -> void:
	_clock_ref = weakref(clock)
	if parent != null:
		_parent_ref = weakref(parent)


## Create a child of this active scope; null on invalid or closed ownership.
func child() -> TaskScope:
	var clock := _clock()
	if clock == null:
		push_error("TaskScope: owning clock no longer exists")
		return null
	return clock._create_child(self)


## Close this scope and all descendants, cancelling every owned task. Idempotent.
func cancel() -> void:
	if _closed:
		return
	var clock := _clock()
	if clock != null:
		clock._cancel_scope(self)
	else:
		_closed = true
		_children.clear()
		_task_ids.clear()
		_queued_count = 0
		_parent_ref = null


## Number of queued tasks in this scope and descendants, excluding executing callbacks.
func pending_count() -> int:
	if is_closed:
		return 0
	var count: int = 0
	var stack: Array[TaskScope] = [self]
	while not stack.is_empty():
		var scope := stack.pop_back() as TaskScope
		count += scope._queued_count
		stack.append_array(scope._children)
	return count


func _clock() -> SimulationClock:
	return _clock_ref.get_ref() as SimulationClock if _clock_ref != null else null


func _parent() -> TaskScope:
	return _parent_ref.get_ref() as TaskScope if _parent_ref != null else null
