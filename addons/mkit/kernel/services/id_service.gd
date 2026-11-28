class_name IdService
extends IdSequence
## Core application-owned sequence for persistent instance IDs.
## Simulation-local IDs must use a separate IdSequence owned by the simulation.

## Core module registry key.
const SERVICE_ID: String = "ids"


func _on_services_shutdown() -> void:
	close()
