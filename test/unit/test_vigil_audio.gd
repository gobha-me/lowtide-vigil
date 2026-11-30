extends GutTest
## Exercise Level 1 audio through the main scene with Godot's real Master bus and players.

const VIGIL = preload("res://scenes/vigil.tscn")
const SETTINGS_PATH := "user://audio.cfg"

var _master_bus: int
var _saved_bus_db: float
var _saved_bus_mute: bool
var _settings_file: String
var _settings_backup: String
var _settings_isolated: bool
var _saved_input_events: Dictionary = {}
var _cues: Array[StringName] = []


func before_each() -> void:
	_master_bus = AudioServer.get_bus_index(&"Master")
	_saved_bus_db = AudioServer.get_bus_volume_db(_master_bus)
	_saved_bus_mute = AudioServer.is_bus_mute(_master_bus)
	_saved_input_events.clear()
	for action in InputMap.get_actions():
		_saved_input_events[action] = InputMap.action_get_events(action)
	_cues.clear()
	_settings_file = ProjectSettings.globalize_path(SETTINGS_PATH)
	_settings_backup = ""
	_settings_isolated = false
	if FileAccess.file_exists(_settings_file):
		# Move the original intact, including empty or malformed settings files.
		var backup := "%s.gut-%d-%d" % [_settings_file, OS.get_process_id(), Time.get_ticks_usec()]
		var error := DirAccess.rename_absolute(_settings_file, backup)
		assert_eq(error, OK, "back up the existing audio settings before changing them")
		if error != OK:
			return
		_settings_backup = backup
	_settings_isolated = true


func after_each() -> void:
	AudioServer.set_bus_volume_db(_master_bus, _saved_bus_db)
	AudioServer.set_bus_mute(_master_bus, _saved_bus_mute)
	for action in InputMap.get_actions():
		if not _saved_input_events.has(action):
			InputMap.erase_action(action)
			continue
		var saved_events: Array = _saved_input_events[action]
		for event in InputMap.action_get_events(action):
			if not saved_events.has(event):
				InputMap.action_erase_event(action, event)
	if not _settings_backup.is_empty():
		var error := DirAccess.rename_absolute(_settings_backup, _settings_file)
		assert_eq(error, OK, "restore the original audio settings from " + _settings_backup)
	elif _settings_isolated and FileAccess.file_exists(_settings_file):
		assert_eq(DirAccess.remove_absolute(_settings_file), OK, "remove test audio settings")


func _game() -> Node2D:
	var viewport := SubViewport.new()
	viewport.size = Vector2i(1280, 800)
	viewport.handle_input_locally = true
	add_child_autoqfree(viewport)
	var game: Node2D = VIGIL.instantiate()
	viewport.add_child(game)
	game.set_process(false)
	return game


func _press(game: Node2D, label: String) -> void:
	for child in game.ui.panel.get_children():
		if child is Button and child.text == label and child.is_visible_in_tree():
			child.pressed.emit()
			return
		fail_test("missing visible button " + label)


func _push_m(game: Node2D, pressed: bool, echo: bool = false) -> bool:
	var event := InputEventKey.new()
	event.physical_keycode = KEY_M
	event.pressed = pressed
	event.echo = echo
	var viewport := game.get_viewport()
	viewport.push_input(event, true)
	return viewport.is_input_handled()


func _assert_master(volume: float, muted: bool) -> void:
	assert_almost_eq(db_to_linear(AudioServer.get_bus_volume_db(_master_bus)), volume, 0.001)
	assert_eq(AudioServer.is_bus_mute(_master_bus), muted)


func _watch_cues(game: Node2D) -> void:
	var audio: VigilAudio = game.audio
	audio.cue_played.connect(_record_cue.bind(audio))


func _record_cue(cue: StringName, audio: VigilAudio) -> void:
	_cues.append(cue)
	var stream: AudioStream = audio.streams.get(cue)
	assert_not_null(stream, "missing synthesized stream for %s" % cue)
	if stream == null:
		return
	assert_gt(stream.get_length(), 0.0, "empty stream for %s" % cue)
	for player in audio.get_children():
		if player is AudioStreamPlayer and player.playing and player.stream == stream:
			assert_eq(player.bus, &"Master", "cue %s must play on Master" % cue)
			return
	fail_test("no active AudioStreamPlayer for %s" % cue)


func _tap_action(game: Node2D, action: StringName) -> void:
	Input.action_press(action)
	game._process(0.0)
	Input.action_release(action)


func _hit_keeper(game: Node2D) -> void:
	game._fire_hostile(game.keeper.position - Vector2(0, 20), Vector2.DOWN, 400.0)
	game._step_bolts(0.1)


func test_controls_and_m_hotkey_update_master_and_persist_across_scene_restart() -> void:
	if not _settings_isolated:
		return
	var game := _game()
	_assert_master(0.85, false)
	assert_true(_push_m(game, true), "M toggles mute even on the title screen")
	_assert_master(0.85, true)
	assert_false(_push_m(game, true, true), "M repeat must be ignored")
	assert_false(_push_m(game, false), "M release must be ignored")
	_assert_master(0.85, true)

	_press(game, "CONTROLS & THE LANTERN")
	var ui: VigilInterface = game.ui
	assert_eq(ui.volume_label.text, "MASTER 85%")
	assert_eq(ui.mute_button.text, "SOUND: MUTED [M]")
	ui.volume_slider.value = 37.0
	assert_eq(ui.volume_label.text, "MASTER 37%")
	_assert_master(0.37, true)
	ui.mute_button.pressed.emit()
	assert_eq(ui.mute_button.text, "SOUND: ON [M]")
	_assert_master(0.37, false)
	assert_true(_push_m(game, true), "M updates mute with the controls panel open")
	assert_eq(ui.mute_button.text, "SOUND: MUTED [M]")
	_assert_master(0.37, true)

	game.queue_free()
	await game.tree_exited
	# Set a different bus state so a missing reload cannot pass on leftover state.
	AudioServer.set_bus_volume_db(_master_bus, 0.0)
	AudioServer.set_bus_mute(_master_bus, false)
	var restarted := _game()
	_assert_master(0.37, true)
	_press(restarted, "CONTROLS & THE LANTERN")
	assert_eq(restarted.ui.volume_slider.value, 37.0)
	assert_eq(restarted.ui.mute_button.text, "SOUND: MUTED [M]")
	restarted.ui.mute_button.pressed.emit()
	_assert_master(0.37, false)


func test_zero_slider_volume_silences_master_even_when_mute_is_off() -> void:
	if not _settings_isolated:
		return
	var game := _game()
	_press(game, "CONTROLS & THE LANTERN")
	var ui: VigilInterface = game.ui
	ui.volume_slider.value = 0.0
	assert_eq(ui.volume_label.text, "MASTER 0%")
	assert_eq(ui.mute_button.text, "SOUND: ON [M]")
	_assert_master(0.0, true)
	ui.mute_button.pressed.emit()
	ui.mute_button.pressed.emit()
	_assert_master(0.0, true)
	ui.volume_slider.value = 42.0
	_assert_master(0.42, false)


func test_loaded_audio_settings_validate_types_and_clamp_numeric_volume() -> void:
	if not _settings_isolated:
		return
	var config := ConfigFile.new()
	config.set_value("audio", "master_volume", 4.0)
	config.set_value("audio", "muted", true)
	assert_eq(config.save(SETTINGS_PATH), OK)
	var clamped_game := _game()
	_assert_master(1.0, true)
	assert_eq(clamped_game.audio.master_volume, 1.0)
	clamped_game.queue_free()
	await clamped_game.tree_exited

	# Wrong types must not be coerced into seemingly valid settings.
	config = ConfigFile.new()
	config.set_value("audio", "master_volume", "0.25")
	config.set_value("audio", "muted", "false")
	assert_eq(config.save(SETTINGS_PATH), OK)
	AudioServer.set_bus_volume_db(_master_bus, 0.0)
	AudioServer.set_bus_mute(_master_bus, true)
	var defaults_game := _game()
	assert_eq(defaults_game.audio.master_volume, 0.85)
	assert_false(defaults_game.audio.muted)
	_assert_master(0.85, false)


func test_loaded_integer_volume_is_clamped_and_zero_mutes_master() -> void:
	if not _settings_isolated:
		return
	var config := ConfigFile.new()
	config.set_value("audio", "master_volume", -3)
	config.set_value("audio", "muted", false)
	assert_eq(config.save(SETTINGS_PATH), OK)
	var game := _game()
	assert_eq(game.audio.master_volume, 0.0)
	_assert_master(0.0, true)


func test_unknown_or_empty_cue_requests_do_not_start_players_or_emit_signal() -> void:
	if not _settings_isolated:
		return
	var game := _game()
	_watch_cues(game)
	game.audio.play_cue(&"not_a_cue")
	game.audio.play_cue(&"")
	assert_eq(_cues, [])
	for player: AudioStreamPlayer in game.audio.voices:
		assert_false(player.playing, "invalid cues must not consume a voice")


func test_title_confirm_pause_and_resume_play_cues() -> void:
	if not _settings_isolated:
		return
	var game := _game()
	_watch_cues(game)
	_press(game, "BEGIN THE VIGIL")
	assert_eq(game.state, "play")
	assert_eq(_cues, [&"menu_confirm"])
	_tap_action(game, &"pause_run")
	assert_eq(game.state, "paused")
	assert_eq(_cues, [&"menu_confirm", &"pause"])
	for player: AudioStreamPlayer in game.audio.voices:
		player.stop()
	_tap_action(game, &"pause_run")
	assert_eq(game.state, "play")
	assert_eq(_cues, [&"menu_confirm", &"pause", &"pause"])


func test_accepted_dash_plays_a_cue_and_cooldown_rejects_the_next_dash() -> void:
	if not _settings_isolated:
		return
	var game := _game()
	_press(game, "BEGIN THE VIGIL")
	_watch_cues(game)
	_tap_action(game, &"dash")
	assert_gt(game.keeper.dash_cooldown, 0.0)
	assert_eq(_cues, [&"dash"])
	_tap_action(game, &"dash")
	assert_eq(_cues, [&"dash"], "a dash rejected during cooldown must be silent")


func test_only_a_friendly_bolt_that_hits_a_foe_plays_the_hit_cue() -> void:
	if not _settings_isolated:
		return
	var game := _game()
	_press(game, "BEGIN THE VIGIL")
	game._spawn_foe("root", Vector2(640, 400))
	var foe: VigilFoe = game.foes[0]
	var hp := foe.hp
	_watch_cues(game)
	game._fire_bolt(Vector2(740, 450), Vector2.UP)
	game._step_bolts(0.1)
	assert_eq(foe.hp, hp)
	assert_eq(_cues.size(), 0, "a missed bolt must be silent")
	game._fire_bolt(Vector2(640, 450), Vector2.UP)
	game._step_bolts(0.1)
	assert_lt(foe.hp, hp)
	assert_eq(_cues, [&"friendly_hit"])


func test_keeper_hurt_cue_requires_damage_and_last_flame_plays_loss() -> void:
	if not _settings_isolated:
		return
	var game := _game()
	_press(game, "BEGIN THE VIGIL")
	_watch_cues(game)
	game.keeper.dash_left = VigilKeeper.DASH_TIME
	_hit_keeper(game)
	assert_eq(game.keeper.hp, 5)
	assert_eq(_cues.size(), 0, "a hit during a dash must be silent")
	game.keeper.dash_left = 0.0
	_hit_keeper(game)
	assert_eq(game.keeper.hp, 4)
	assert_eq(_cues, [&"keeper_hurt"])
	_hit_keeper(game)
	assert_eq(game.keeper.hp, 4)
	assert_eq(_cues, [&"keeper_hurt"], "a hit during invulnerability must be silent")

	for player: AudioStreamPlayer in game.audio.voices:
		player.stop()
	game.keeper.invulnerable = 0.0
	game.keeper.hp = 1
	_hit_keeper(game)
	assert_eq(game.state, "lost")
	assert_eq(_cues, [&"keeper_hurt", &"keeper_hurt", &"loss"])
	game.keeper.invulnerable = 0.0
	game.keeper.hurt()
	assert_eq(_cues, [&"keeper_hurt", &"keeper_hurt", &"loss"], "no cue after the last flame")


func test_signed_door_plays_reward_and_boss_defeat_plays_victory() -> void:
	if not _settings_isolated:
		return
	var game := _game()
	_press(game, "BEGIN THE VIGIL")
	game.room = 4
	game._clear_room()
	game._open_doors()
	var door: VigilDoor = game.doors[0]
	game.keeper.position = door.position + Vector2(0, 20)
	game.room_time = 1.0
	_watch_cues(game)
	game._process(0.0)
	assert_eq(game.reward, "THE DROWNED TOLLING")
	assert_eq(_cues, [&"reward"])
	assert_eq(game.foes.size(), 1)
	if game.foes.size() != 1:
		return
	var boss: VigilFoe = game.foes[0]
	boss.take_hit(boss.hp)
	assert_eq(game.state, "won")
	assert_eq(_cues, [&"reward", &"win"])
