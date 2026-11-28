class_name TaskHandle
extends RefCounted
## Weak reference to a single scheduled task. Invalid, completed or closed handles are inert.

var _clock_ref: WeakRef
var _task_id: int = 0


func _init(clock: SimulationClock = null, task_id: int = 0) -> void:
	if clock != null:
		_clock_ref = weakref(clock)
		_task_id = task_id


## Cancel a queued or executing task. An executing Callable returns naturally.
func cancel() -> void:
	var clock := _clock()
	if clock != null:
		clock._cancel_task(_task_id)


## True only while the task is queued, not while its callback is executing.
func is_pending() -> bool:
	var clock := _clock()
	return clock != null and clock._is_task_pending(_task_id)


func _clock() -> SimulationClock:
	return _clock_ref.get_ref() as SimulationClock if _clock_ref != null else null
