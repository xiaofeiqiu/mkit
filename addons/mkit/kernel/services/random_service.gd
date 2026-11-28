class_name RandomService
extends RandomStreams
## Application-owned random source. Simulation owners use RandomStreams directly.
## Core composition owns this service; shutdown closes only this instance.

## Core module registry key.
const SERVICE_ID: String = "random"


func _init() -> void:
	super(0)
	# Preserve the application service's non-deterministic default generator.
	randomize_seed()


## Use the system random source only for this application-owned default generator.
## Returns 0 as an error placeholder if the service has already closed.
func randomize_seed() -> int:
	if not _require_open():
		return 0
	_rng.randomize()
	_seed_value = _rng.seed
	return _seed_value


func _on_services_shutdown() -> void:
	close()
