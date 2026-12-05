extends GutTest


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
