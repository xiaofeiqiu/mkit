class_name ApplyStatModifierEffect
extends GameEffect
## Scene effect that supplies one explicit source to StatsComponent.
## Repeated applications either use distinct source slots or replace this effect's fixed source.
## This selection is a caller policy, not a rule in StatBlock.

## Target attribute id; it must already be declared by the receiver.
@export var stat_id: String = ""
## Operation applied by the shared stat calculation.
@export var operation: StatModifierDefinition.Operation = StatModifierDefinition.Operation.FLAT_ADD
## Finite raw modifier value; multiplicative operations use a nonnegative factor.
@export var value: float = 0.0
## Scene duration metadata; a negative value is persistent. The stat core never ticks it.
@export var duration: float = -1.0
## True to give each application a distinct source; false to replace this effect's fixed source.
@export var stack_each_application: bool = true
## True to apply to context.source, false to context.target.
@export var apply_to_source: bool = true


## Resolve the receiver and submit one complete source, reporting the actual mutation outcome.
func _apply_impl(context: GameplayContext) -> EffectResult:
	if stat_id.strip_edges().is_empty() or effect_id.strip_edges().is_empty():
		return EffectResult.fail(effect_id, "Missing stat_id or effect_id")
	var receiver := context.source if apply_to_source else context.target
	if receiver == null:
		return EffectResult.fail(effect_id, "Missing receiver for stat modifier")
	var stats := EntityContract.get_component(receiver, "StatsComponent") as StatsComponent
	if stats == null:
		return EffectResult.fail(effect_id, "Receiver has no StatsComponent")
	var source_id := "effect_fixed:" + effect_id
	if stack_each_application:
		# Source slots are local to this receiver, not actor or operation identities.
		# Existing live/saved sources occupy their slots; failed applications consume none.
		var index := 1
		source_id = "effect_stack:%s:%d" % [effect_id, index]
		while not stats.source_snapshot(source_id).is_empty():
			index += 1
			source_id = "effect_stack:%s:%d" % [effect_id, index]
	var mod_def := StatModifierDefinition.new()
	mod_def.modifier_id = effect_id
	mod_def.stat_id = stat_id
	mod_def.operation = operation
	mod_def.value = value
	var modifier := StatModifier.from_definition(mod_def, source_id, duration)
	var result := stats.replace_source(source_id, [modifier])
	if result.status == StatBlock.Status.REJECTED:
		return EffectResult.fail(effect_id, result.reason)
	return EffectResult.ok(effect_id, {"stat_id": stat_id, "value": value, "duration": duration})
