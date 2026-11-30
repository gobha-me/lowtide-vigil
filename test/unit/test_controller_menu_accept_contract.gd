extends GutTest
## Keep controller A available to Godot's real GUI accept action.

const Snapshot = preload("res://test/helpers/native_input_snapshot.gd")

var snapshot: RefCounted
var original_accept_events: Array[InputEvent]
var original_accept_deadzone := 0.0


func before_each() -> void:
	snapshot = Snapshot.new()
	snapshot.capture()
	original_accept_events = InputMap.action_get_events("ui_accept").duplicate(true)
	original_accept_deadzone = InputMap.action_get_deadzone("ui_accept")
	VigilControls.configure()


func after_each() -> void:
	snapshot.restore()


func test_controller_a_is_added_to_ui_accept_without_removing_existing_bindings() -> void:
	assert_true(InputMap.has_action("ui_accept"))
	var actual: Array[InputEvent] = InputMap.action_get_events("ui_accept")
	var controller_a_count := 0
	for event: InputEvent in actual:
		if event is InputEventJoypadButton and event.button_index == JOY_BUTTON_A:
			controller_a_count += 1
	assert_eq(controller_a_count, 1, "A is a single native GUI accept binding")
	assert_eq(InputMap.action_get_deadzone("ui_accept"), original_accept_deadzone)
	for original: InputEvent in original_accept_events:
		assert_true(actual.has(original), "configure must retain existing ui_accept event %s" % original)
