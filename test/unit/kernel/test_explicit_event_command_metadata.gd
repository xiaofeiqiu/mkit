extends GutTest


func test_explicit_metadata_is_preserved_without_using_legacy_factory() -> void:
	var data := {"value": 42}
	var event := DomainEvent.create_at("hit", "actor_1", "actor_2", data, "event_7", 0.013)
	assert_eq(event.event_type, "hit")
	assert_eq(event.event_id, "event_7")
	assert_eq(event.timestamp, 0.013)
	assert_eq(event.source_id, "actor_1")
	assert_eq(event.target_id, "actor_2")
	assert_eq(event.payload, data)
	var command := GameCommand.create_at("choose", "actor_1", "", data, "command_9", 0.0)
	assert_eq(command.command_type, "choose")
	assert_eq(command.command_id, "command_9")
	assert_eq(command.timestamp, 0.0)
	assert_eq(command.source_id, "actor_1")
	assert_eq(command.target_id, "")
	assert_eq(command.payload, data)
	assert_false(command.consumed)


func test_application_factories_keep_original_payload_and_metadata_convention() -> void:
	var data := {"value": 1}
	var event := DomainEvent.create("hit", "a", "b", data)
	var command := GameCommand.create("choose", "a", "b", data)
	assert_true(event.event_id.begins_with("hit_"))
	assert_true(command.command_id.begins_with("choose_"))
	data["value"] = 2
	assert_eq(event.payload["value"], 2)
	assert_eq(command.payload["value"], 2)
