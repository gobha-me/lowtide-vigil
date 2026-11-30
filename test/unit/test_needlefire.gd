extends GutTest
## Issue #15: Needlefire acquisition, bolt collisions, and run boundaries in the real scene.

const VIGIL = preload("res://scenes/vigil.tscn")
const NEEDLEFIRE := "Needlefire"


func _game() -> Node2D:
	var game: Node2D = VIGIL.instantiate()
	add_child_autoqfree(game)
	game.set_process(false)
	game._start_run()
	return game


func _apply_stacks(game: Node2D, count: int) -> Dictionary:
	for kindle: Dictionary in game.KINDLES:
		if kindle.name == NEEDLEFIRE:
			for _index in count:
				game._apply_kindle(kindle)
			return kindle
	fail_test("Needlefire is missing from the Kindle pool")
	return {}


func _button(game: Node2D, prefix: String) -> Button:
	for child in game.ui.panel.get_children():
		if child is Button and child.text.begins_with(prefix) and child.is_visible_in_tree():
			return child
	return null


func _root(game: Node2D, point: Vector2) -> VigilFoe:
	game._spawn_foe("root", point)
	return game.foes.back()


func _fire(game: Node2D, point: Vector2) -> VigilBolt:
	game.keeper.fired.emit(point, Vector2.RIGHT)
	return game.bolts.back()


func test_friendly_bolt_without_needlefire_spends_on_its_first_hit() -> void:
	var game := _game()
	var first := _root(game, Vector2(400, 400))
	var second := _root(game, Vector2(500, 400))
	var bolt := _fire(game, Vector2(390, 400))

	assert_eq(bolt.pierce, 0)
	game._step_bolts(0.2)

	assert_eq(first.hp, 2.0)
	assert_eq(second.hp, 3.0, "a zero-stack bolt spends before the next foe")
	assert_true(bolt.spent)
	assert_false(game.bolts.has(bolt))


func test_one_stack_skips_a_previously_hit_foe_and_spends_on_the_next_distinct_foe() -> void:
	var game := _game()
	_apply_stacks(game, 1)
	var first := _root(game, Vector2(400, 400))
	var second := _root(game, Vector2(500, 400))
	var third := _root(game, Vector2(600, 400))
	var bolt := _fire(game, Vector2(390, 400))

	game._step_bolts(0.025)
	assert_eq(first.hp, 2.0)
	assert_false(bolt.spent, "one stack lets the bolt continue after the first hit")
	game._step_bolts(0.025)
	assert_eq(first.hp, 2.0, "the bolt is still crossing the first foe's hit radius")
	assert_false(bolt.spent, "a repeat overlap does not consume the remaining hit")

	game._step_bolts(0.125)
	assert_eq(first.hp, 2.0)
	assert_eq(second.hp, 2.0)
	assert_true(bolt.spent)
	assert_false(game.bolts.has(bolt))
	game._step_bolts(0.2)
	assert_eq(third.hp, 3.0)

	_fire(game, Vector2(390, 400))
	game._step_bolts(0.025)
	assert_eq(first.hp, 1.0, "a different bolt can still damage the first foe")


func test_three_is_the_stack_cap_and_a_capped_bolt_hits_four_distinct_foes() -> void:
	var game := _game()
	_apply_stacks(game, 4)
	assert_eq(game.upgrades.count(NEEDLEFIRE), 3, "the fourth award adds no upgrade")
	var targets: Array[VigilFoe] = []
	for index in 5:
		targets.append(_root(game, Vector2(400 + index * 70, 400)))
	targets[0].hp = 1.0
	var bolt := _fire(game, Vector2(380, 400))

	game._step_bolts(0.5)
	assert_true(targets[0].dead, "the bolt continues when the first hit removes a foe")
	for index in range(1, 4):
		assert_eq(targets[index].hp, 2.0, "hit on foe %d" % (index + 1))
	assert_eq(targets[4].hp, 3.0, "the capped bolt spends before the fifth foe")
	assert_true(bolt.spent)
	assert_false(game.bolts.has(bolt))


func test_only_new_friendly_bolts_gain_an_acquired_stack() -> void:
	var game := _game()
	var old_first := _root(game, Vector2(400, 340))
	var old_second := _root(game, Vector2(500, 340))
	var new_first := _root(game, Vector2(400, 460))
	var new_second := _root(game, Vector2(500, 460))
	_fire(game, Vector2(390, 340))
	_apply_stacks(game, 1)
	_fire(game, Vector2(390, 460))

	game._step_bolts(0.2)
	assert_eq(old_first.hp, 2.0)
	assert_eq(old_second.hp, 3.0, "the shot already in flight keeps its original budget")
	assert_eq(new_first.hp, 2.0)
	assert_eq(new_second.hp, 2.0)
	assert_true(game.bolts.is_empty())


func test_hostile_bolts_still_ignore_foes_and_spend_on_the_keeper() -> void:
	var game := _game()
	_apply_stacks(game, 3)
	game.keeper.position = Vector2(440, 400)
	var before_keeper := _root(game, Vector2(400, 400))
	var after_keeper := _root(game, Vector2(470, 400))
	game._fire_hostile(Vector2(360, 400), Vector2.RIGHT, 640.0)
	var bolt: VigilBolt = game.bolts.back()

	game._step_bolts(0.2)
	assert_eq(game.keeper.hp, 4)
	assert_eq(before_keeper.hp, 3.0)
	assert_eq(after_keeper.hp, 3.0)
	assert_true(bolt.spent)
	assert_false(game.bolts.has(bolt))


func test_remaining_pierce_does_not_outlast_expiry(
	expiry = use_parameters(["lifetime", "bounds"])
) -> void:
	var game := _game()
	_apply_stacks(game, 2)
	var origin := Vector2(400 if expiry == "lifetime" else 1160, 400)
	var first := _root(game, origin + Vector2(10, 0))
	var second := _root(game, origin + Vector2(50, 0))
	var bolt := _fire(game, origin)
	if expiry == "lifetime":
		bolt.lifetime = 0.05

	game._step_bolts(0.025)
	assert_eq(first.hp, 2.0)
	assert_eq(second.hp, 3.0)
	assert_false(bolt.spent)
	game._step_bolts(0.1)
	assert_true(bolt.spent)
	assert_false(game.bolts.has(bolt))
	assert_eq(second.hp, 3.0, "expiry takes precedence over contact on the final step")


func test_reward_and_shop_offer_needlefire_until_the_third_acquisition(
	source = use_parameters(["KINDLE", "ORDEAL", "SHOP"])
) -> void:
	var game := _game()
	var needlefire := _apply_stacks(game, 2)
	game.embers = 40
	game._enter_room(source)
	var shop: bool = source == "SHOP"
	if not shop:
		for foe: VigilFoe in game.foes.duplicate():
			foe.take_hit(foe.hp)
	assert_eq(game.state, "shop" if shop else "reward")
	var refresh := "_show_shop" if shop else "_show_kindles"
	var choice: Button
	var roll_seed := 15
	# Find a reproducible roll that presents Needlefire, then replay it at the cap.
	for offset in 64:
		roll_seed = 15 + offset
		seed(roll_seed)
		game.call(refresh)
		choice = _button(game, NEEDLEFIRE + "  /")
		if choice != null:
			break
	assert_not_null(choice, "%s should offer the third stack" % source)
	if choice == null:
		randomize()
		return
	assert_false(choice.disabled)
	choice.pressed.emit()
	assert_eq(game.upgrades.count(NEEDLEFIRE), 3, "%s grants exactly one stack" % source)
	assert_string_contains(game.ui.hud.text, NEEDLEFIRE)

	seed(roll_seed)
	game.call(refresh)
	randomize()
	assert_null(_button(game, NEEDLEFIRE + "  /"), "%s omits a capped upgrade" % source)
	if shop:
		assert_eq(game.offered.size(), 6, "the six original Kindles remain in shop stock")
		assert_eq(game.embers, 22)
		game._buy_kindle(needlefire)
		assert_eq(game.embers, 22, "a stale capped purchase must not charge the keeper")
		assert_false(game.shop_bought)


func test_restart_and_return_to_shore_clear_needlefire(
	action = use_parameters(["RESTART", "RETURN TO SHORE"])
) -> void:
	var game := _game()
	_apply_stacks(game, 2)
	assert_eq(_fire(game, Vector2(390, 400)).pierce, 2)
	game._pause_run()
	var action_button := _button(game, action)
	assert_not_null(action_button)
	if action_button == null:
		return
	action_button.pressed.emit()
	assert_eq(game.pierce_stacks, 0, "%s clears stacks immediately" % action)
	assert_true(game.bolts.is_empty())
	if action == "RETURN TO SHORE":
		assert_eq(game.state, "title")
		var begin := _button(game, "BEGIN THE VIGIL")
		assert_not_null(begin)
		if begin == null:
			return
		begin.pressed.emit()
	assert_eq(game.state, "play")
	assert_false(NEEDLEFIRE in game.ui.hud.text)
	assert_eq(_fire(game, Vector2(390, 400)).pierce, 0)
