extends Node
## Opt-in release smoke: activate the same menu buttons as a player.

var game


func _ready() -> void:
	game = get_parent()
	var steps: Array[Callable] = [
		_expect_state.bind("title"),
		_press.bind("CONTROLS & THE LANTERN"),
		_press.bind("BACK TO THE SHORE"),
		_expect_state.bind("title"),
		_press.bind("BEGIN THE VIGIL"),
		_expect_state.bind("play"),
		_pause,
		_press.bind("RESUME"),
		_expect_state.bind("play"),
		_pause,
		_press.bind("RESTART"),
		_expect_state.bind("play"),
		_pause,
		_press.bind("RETURN TO SHORE"),
		_expect_state.bind("title"),
		_press.bind("QUIT"),
	]
	for step in steps:
		await get_tree().process_frame
		if not step.call():
			return
	print("EXPORT SMOKE: passed")


func _pause() -> bool:
	game._pause_run()
	return _expect_state("paused")


func _expect_state(expected: String) -> bool:
	if game.state == expected:
		return true
	push_error("Export smoke expected %s, got %s" % [expected, game.state])
	get_tree().quit(1)
	return false


func _press(text: String) -> bool:
	for child in game.ui.panel.get_children():
		if child is Button and child.text == text and not child.disabled:
			child.pressed.emit()
			return true
	push_error("Export smoke could not activate menu button: " + text)
	get_tree().quit(1)
	return false
