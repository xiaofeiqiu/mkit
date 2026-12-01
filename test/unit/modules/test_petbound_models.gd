extends GutTest


func test_configured_damage_uses_selected_resistance_and_actual_hp_loss():
	var req := DamageRequest.new()
	req.pipeline = DamagePipeline.new()
	req.source_stats = _configured_block({"accuracy":1, "magic_power":30, "lifesteal":0.5})
	req.target_stats = _configured_block({"hp":200,"max_hp":200,"armor":10,"resist":20,
		"evade_chance":0.0, "block_chance":0.0, "block_reduction":0.0})
	req.attack_ratio = 0
	req.magic_ratio = 1
	req.hp_ratio = 0.05
	var service := CombatService.new()
	assert_eq(service.resolve(req).final_amount,27.0)
	req.damage_type = "magic"
	assert_eq(service.resolve(req).final_amount,20.0)
	req.min_target_hp = 190
	var capped := service.resolve(req)
	assert_eq(capped.final_amount,10.0)
	assert_eq(capped.lifesteal_amount,5.0)
	assert_eq(req.target_stats.set_base_batch({"evade_chance": 1.0}).status, StatBlock.Status.SUCCESS)
	assert_true(service.resolve(req).was_missed)
	req.can_evade = false
	req.min_target_hp = 0
	assert_eq(req.target_stats.set_base_batch({"block_chance":1.0,"block_reduction":0.5}).status, StatBlock.Status.SUCCESS)
	req.pipeline.modifiers.append(func(_request): return 1.5)
	assert_eq(service.resolve(req).final_amount,15.0)


func test_experience_and_rejected_transactions():
	var curve := ExperienceCurve.new()
	curve.max_level = 3
	curve.xp_thresholds.assign([10,15])
	assert_eq(curve.get_level_for_total_xp(9),1)
	assert_eq(curve.get_level_for_total_xp(10),2)
	assert_eq(curve.get_level_for_total_xp(999),3)
	assert_eq(curve.get_total_xp_for_level(8),25)
	var wallet := {"gold":8}
	var tx := AssetTransaction.new(wallet)
	tx.staged.gold = 3
	assert_ne(tx.commit(wallet,func(_s): return [],func(_s): return false),"")
	assert_eq(wallet.gold,8)
	var stale := AssetTransaction.new(wallet)
	wallet.gold = 9
	assert_ne(stale.commit(wallet,func(_s): return [],func(_s): return true),"")
	assert_eq(wallet.gold,9)


func test_warehouse_uses_one_stack_limit_for_placement_and_loading():
	var def := ItemDefinition.new()
	def.item_id = "ore"
	def.max_stack = 5
	var bag := InventoryModel.new()
	bag.setup(2)
	bag.stack_limit = func(_item): return 3
	assert_true(bag.insert(ItemInstance.create("ore",4),def))
	assert_eq(bag.slots[0].item.quantity,3)
	assert_eq(bag.slots[1].item.quantity,1)
	var bad := bag.to_save_data()
	bad.items[1].quantity = 5
	assert_false(bag.from_save_data(bad,func(_id): return def))
	assert_eq(bag.slots[1].item.quantity,1)


func _configured_block(values: Dictionary) -> StatBlock:
	var definitions: Array[StatDefinition] = []
	for id in values:
		var definition := StatDefinition.new()
		definition.stat_id = id
		definitions.append(definition)
	var block := StatBlock.new()
	assert_eq(block.configure(definitions, values).status, StatBlock.Status.SUCCESS)
	return block
