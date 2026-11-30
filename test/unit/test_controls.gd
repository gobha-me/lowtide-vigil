extends GutTest
## The single-call native keyboard, mouse, and controller action contract.

# Key and mouse signatures end with the modifier mask. Controller signatures end with device ID.
const BINDINGS := {
	"move_left": ["key:%d:0:0" % KEY_A, "axis:%d:-1.0:0" % JOY_AXIS_LEFT_X],
	"move_right": ["key:%d:0:0" % KEY_D, "axis:%d:1.0:0" % JOY_AXIS_LEFT_X],
	"move_up": ["key:%d:0:0" % KEY_W, "axis:%d:-1.0:0" % JOY_AXIS_LEFT_Y],
	"move_down": ["key:%d:0:0" % KEY_S, "axis:%d:1.0:0" % JOY_AXIS_LEFT_Y],
	"aim_left": ["key:%d:0:0" % KEY_LEFT, "axis:%d:-1.0:0" % JOY_AXIS_RIGHT_X],
	"aim_right": ["key:%d:0:0" % KEY_RIGHT, "axis:%d:1.0:0" % JOY_AXIS_RIGHT_X],
	"aim_up": ["key:%d:0:0" % KEY_UP, "axis:%d:-1.0:0" % JOY_AXIS_RIGHT_Y],
	"aim_down": ["key:%d:0:0" % KEY_DOWN, "axis:%d:1.0:0" % JOY_AXIS_RIGHT_Y],
	"dash":
	[
		"key:%d:0:0" % KEY_SPACE,
		"key:%d:0:0" % KEY_SHIFT,
		"button:%d:0" % JOY_BUTTON_A,
		"button:%d:0" % JOY_BUTTON_RIGHT_SHOULDER,
		"mouse:%d:0" % MOUSE_BUTTON_RIGHT,
	],
	"pause_run":
	[
		"key:%d:0:0" % KEY_ESCAPE,
		"key:%d:0:0" % KEY_P,
		"button:%d:0" % JOY_BUTTON_START,
	],
	"toggle_fullscreen": ["key:%d:0:0" % KEY_F11],
}

var _saved_actions: Dictionary = {}


func before_each() -> void:
	_saved_actions.clear()
	for action: String in BINDINGS:
		if InputMap.has_action(action):
			_saved_actions[action] = {
				"deadzone": InputMap.action_get_deadzone(action),
				"events": InputMap.action_get_events(action),
			}
			InputMap.erase_action(action)
	# Only one configure call: re-entry behaviour belongs to the separate fix issue.
	VigilControls.configure()


func after_each() -> void:
	for action: String in BINDINGS:
		if InputMap.has_action(action):
			InputMap.erase_action(action)
		if _saved_actions.has(action):
			InputMap.add_action(action, _saved_actions[action].deadzone)
			for event: InputEvent in _saved_actions[action].events:
				InputMap.action_add_event(action, event)
	_saved_actions.clear()


func _assert_bindings(action: String) -> void:
	var default_key_device := InputEventKey.new().device
	var default_mouse_device := InputEventMouseButton.new().device
	var signatures: Array[String] = []
	for event: InputEvent in InputMap.action_get_events(action):
		if event is InputEventKey:
			assert_eq(event.location, KEY_LOCATION_UNSPECIFIED, "restricted key location: " + action)
			assert_eq(event.device, default_key_device, "wrong keyboard device: " + action)
			var modifiers: int = event.get_modifiers_mask()
			signatures.append("key:%d:%d:%d" % [event.physical_keycode, event.keycode, modifiers])
		elif event is InputEventJoypadMotion:
			signatures.append("axis:%d:%.1f:%d" % [event.axis, event.axis_value, event.device])
		elif event is InputEventJoypadButton:
			signatures.append("button:%d:%d" % [event.button_index, event.device])
		elif event is InputEventMouseButton:
			assert_eq(event.device, default_mouse_device, "wrong mouse device: " + action)
			signatures.append("mouse:%d:%d" % [event.button_index, event.get_modifiers_mask()])
		else:
			signatures.append("unexpected:" + event.get_class())
	signatures.sort()
	var expected: Array = BINDINGS[action].duplicate()
	expected.sort()
	assert_eq(signatures, expected, "missing, extra, or wrong binding for " + action)


func test_managed_action_has_exact_bindings_and_deadzone(action = use_parameters(BINDINGS.keys())):
	assert_true(InputMap.has_action(action), "missing managed action: " + action)
	if not InputMap.has_action(action):
		return
	assert_almost_eq(InputMap.action_get_deadzone(action), 0.22, 0.0001, action)
	_assert_bindings(action)
