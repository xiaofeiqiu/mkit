class_name StatDefinition
extends ContentDefinition
## Declares a stat's identity, required initial value and effective domain.
## StatBlock copies the definition at configuration; edits to a Resource are not runtime mutations.
## Only optional definitions may supply a default instead of an explicit initial value.

## Policy for an effective value outside a bounded endpoint.
enum BoundaryPolicy { REJECT, CLAMP }

## Stable, non-empty content and attribute identifier.
@export var stat_id: String = ""
## Optional display label, not part of the calculation.
@export var display_name: String = ""
## Required attributes must have an explicit initial value.
@export var required: bool = true
## Optional default; NAN denotes no supplied default and is invalid for optional definitions.
@export var default_value: float = NAN
## Finite lower bound; -INF denotes no lower bound.
@export var min_value: float = -INF
## Finite upper bound; INF denotes no upper bound.
@export var max_value: float = INF
## Whether a finite lower endpoint is included.
@export var min_inclusive: bool = true
## Whether a finite upper endpoint is included.
@export var max_inclusive: bool = true
## Closed lower endpoints may clamp; open endpoints must reject.
@export var min_policy: BoundaryPolicy = BoundaryPolicy.REJECT
## Closed upper endpoints may clamp; open endpoints must reject.
@export var max_policy: BoundaryPolicy = BoundaryPolicy.REJECT
## Display metadata only.
@export var is_percent: bool = false


## Return the stable identifier registered with ContentService.
func get_content_id() -> String:
	return stat_id


## Return an empty string for a valid definition, otherwise a rejection reason.
func validate_domain() -> String:
	if stat_id.strip_edges().is_empty():
		return "empty_stat_id"
	if is_nan(min_value) or is_nan(max_value) or min_value == INF or max_value == -INF:
		return "invalid_domain"
	if min_value > max_value or (min_value == max_value and not (min_inclusive and max_inclusive)):
		return "empty_domain"
	if min_policy not in [BoundaryPolicy.REJECT, BoundaryPolicy.CLAMP] or max_policy not in [BoundaryPolicy.REJECT, BoundaryPolicy.CLAMP]:
		return "invalid_boundary_policy"
	if (min_policy == BoundaryPolicy.CLAMP and (not min_inclusive or not is_finite(min_value))) or (max_policy == BoundaryPolicy.CLAMP and (not max_inclusive or not is_finite(max_value))):
		return "clamp_requires_closed_finite_endpoint"
	if not required and not is_finite(default_value):
		return "missing_or_invalid_default"
	if not is_nan(default_value) and not contains(default_value):
		return "invalid_default"
	return ""


## Test an already-declared domain without clamping or accepting non-finite values.
func contains(value: float) -> bool:
	return is_finite(value) and not _below(value) and not _above(value)


## Resolve an effective value using the declared endpoint policies; null means rejected.
## Base and default values must use contains() instead and are never clamped.
func resolve_effective(value: float) -> Variant:
	if not is_finite(value):
		return null
	if _below(value):
		if min_policy != BoundaryPolicy.CLAMP:
			return null
		value = min_value
	if _above(value):
		if max_policy != BoundaryPolicy.CLAMP:
			return null
		value = max_value
	return value if contains(value) else null


func _below(value: float) -> bool:
	return value < min_value or (value == min_value and not min_inclusive)


func _above(value: float) -> bool:
	return value > max_value or (value == max_value and not max_inclusive)
