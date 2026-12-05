extends RefCounted

const ForestCombat = preload("res://game/whispering_forest/scripts/combat.gd")
const GaleMotion = preload("res://game/whispering_forest/scripts/combat/gale_motion.gd")

# This finite input reaches the forest policy's overflow check after a staged crit roll.
const OVERFLOW_DAMAGE := 1.0e307


static func run(world: Node, check: Callable) -> void:
	world._change_area("dungeon")
	world.wave = 1
	world.player.ground = Vector2(50, 85)
	world.player.stats_component.set_base_stat("crit_chance", 0.5)
	var enemy: WFActor = world._actor("goblin", Vector2(75, 85), 100)
	world.enemies.append(enemy)
	var combat := Mkit.combat() as ForestCombat
	var rng := combat._owned_random.stream(ForestCombat.STREAM_ID)
	rng.seed = 777
	_check_water(world, enemy, rng, check)
	_check_wind(world, enemy, rng, check)
	_check_enemy_strike(world, enemy, rng, check)
	_check_fire_bolt(world, enemy, rng, check)


static func _check_water(world: Node, enemy: WFActor, rng: RandomNumberGenerator, check: Callable) -> void:
	var victims := {}
	var data := {"damage": OVERFLOW_DAMAGE, "radius": 10.0, "freeze": 0.6, "level": 1}
	var event := {"delay": 0.0, "kind": "water", "points": [enemy.ground], "data": data, "victims": victims}
	enemy.frozen_for = 0.2
	enemy.windup = 0.4
	var hp := enemy.health.current_hp
	var state := rng.state
	world.spells.pending.append(event)
	world.spells.advance_live(0.0)
	check.call(enemy.health.current_hp == hp and rng.state == state, "rejected ice preserves HP and the damage RNG cursor")
	check.call(enemy.frozen_for == 0.2 and enemy.windup == 0.4 and victims.is_empty(), "rejected ice preserves freeze, windup and the cast's victim record")

	# Another area of the same cast may still hit this target.
	data.damage = 10.0
	world.spells.pending.append(event)
	world.spells.advance_live(0.0)
	check.call(enemy.health.current_hp < hp and rng.state != state, "valid ice applies damage and commits its crit draw")
	check.call(enemy.frozen_for == 0.6 and enemy.windup == 0.0 and victims.has(enemy.get_instance_id()), "valid ice freezes, interrupts and records the victim")


static func _check_wind(world: Node, enemy: WFActor, rng: RandomNumberGenerator, check: Callable) -> void:
	enemy.call("reset_performance")
	enemy.windup = 0.4
	var hits := {}
	var data := {"damage": OVERFLOW_DAMAGE, "radius": 10.0, "level": 1}
	world.spells.tornadoes.append({
		"at": enemy.ground, "direction": Vector2.RIGHT, "life": 1.0, "bounces": 0,
		"hits": hits, "data": data, "visual": null, "motion": GaleMotion.new(7),
	})
	var hp := enemy.health.current_hp
	var state := rng.state
	world.spells.advance_live(0.01)
	check.call(enemy.health.current_hp == hp and rng.state == state, "rejected wind preserves HP and the damage RNG cursor")
	check.call(enemy.windup == 0.4 and hits.is_empty(), "rejected wind preserves windup and the tornado's hit cooldown")

	data.damage = 10.0
	world.spells.advance_live(0.01)
	check.call(enemy.health.current_hp < hp and rng.state != state, "valid wind applies damage and commits its crit draw")
	check.call(enemy.windup == 0.0 and hits.get(enemy.get_instance_id(), 0.0) > world.spells.clock, "valid wind interrupts and sets the hit cooldown")
	world.spells.tornadoes.clear()


static func _check_enemy_strike(world: Node, enemy: WFActor, rng: RandomNumberGenerator, check: Callable) -> void:
	enemy.call("reset_performance")
	var enemy_hp := enemy.health.current_hp
	# Inject a corrupt life reading below the validated scene setter.
	enemy.health._life._hp = enemy.health.get_max_hp() + 1.0
	enemy.attack_target = world.player.ground
	enemy.windup = 0.01
	world.player.invincible = 0.0
	world.screen_shake = 0.5
	var hp: float = world.player.health.current_hp
	var state := rng.state
	world._update_enemy(enemy, 0.02)
	check.call(world.player.health.current_hp == hp and rng.state == state, "rejected enemy strike preserves player HP and damage RNG")
	check.call(world.player.invincible == 0.0 and world.screen_shake == 0.5, "rejected enemy strike grants no invulnerability or impact shake")

	enemy.health.current_hp = enemy_hp
	enemy.windup = 0.01
	world._update_enemy(enemy, 0.02)
	check.call(world.player.health.current_hp < hp and world.player.invincible == 0.35 and world.screen_shake == 3.0, "valid enemy strike damages the player and grants the original impact effects")


static func _check_fire_bolt(world: Node, enemy: WFActor, rng: RandomNumberGenerator, check: Callable) -> void:
	var neighbor: WFActor = world._actor("goblin", enemy.ground + Vector2(25, 0), 100)
	world.enemies.append(neighbor)
	var enemy_hp := enemy.health.current_hp
	var invalid_hp := enemy.health.get_max_hp() + 1.0
	enemy.health._life._hp = invalid_hp
	world.projectiles.append({
		"at": enemy.ground, "direction": Vector2.RIGHT, "speed": 1.0,
		"life": 1.0, "element": "fire", "damage": 10.0,
	})
	var state := rng.state
	var hp := neighbor.health.current_hp
	world._update_projectiles(0.01)
	check.call(enemy.health.current_hp == invalid_hp and neighbor.health.current_hp == hp and rng.state == state, "rejected fire contact leaves both targets and the damage RNG unchanged")
	check.call(world.projectiles.size() == 1, "rejected fire contact does not consume the projectile as a successful hit")

	enemy.health.current_hp = enemy_hp
	world._update_projectiles(0.01)
	check.call(enemy.health.current_hp < enemy_hp and neighbor.health.current_hp < hp and world.projectiles.is_empty(), "valid fire contact consumes the projectile and applies splash damage")
