extends Control

## Credits — Auto-scrolling credits roll. Any key/click or the Skip button
## leaves immediately; otherwise it leaves by itself once the scroll finishes.
## Opened from the main menu it leads back there, after a win to the hub.

@onready var scroll: ScrollContainer = $Scroll
@onready var roll: VBoxContainer = $Scroll/Roll
@onready var skip_button: Button = $SkipButton

const SCROLL_SPEED: float = 24.0 ## pixels/sec
const MAIN_MENU: String = "res://scenes/main_menu.tscn"

var _part: float = 0.0 ## the part of a pixel still to scroll, see _process

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_SHOW_NEVER  ## the roll moves by itself
	skip_button.pressed.connect(_leave)
	skip_button.grab_focus.call_deferred()


## scroll_vertical takes whole pixels only, and at 60 fps one frame is worth 0.4. So the rest waits
## for the next frame. It is added to the current position, which keeps the mouse wheel working.
func _process(delta: float) -> void:
	_part += SCROLL_SPEED * delta
	scroll.scroll_vertical += int(_part)
	_part -= int(_part)
	var max_scroll: int = roll.size.y - scroll.size.y
	if max_scroll > 0 and scroll.scroll_vertical >= max_scroll:
		_leave()

## Not _unhandled_input: the full-screen controls swallow a click before it gets that far.
func _input(event: InputEvent) -> void:
	var click: bool = event is InputEventMouseButton \
			and event.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT]
	if event.is_pressed() and (click or event is InputEventKey or event is InputEventJoypadButton):
		_leave()

## No "already leaving" flag here: SceneTransition ignores a call while it is busy. A press during
## the fade-in was refused there but remembered here, and then nothing led out of the credits.
func _leave() -> void:
	SceneTransition.change_scene(MAIN_MENU if SceneTransition.came_from == MAIN_MENU \
			else "res://scenes/hub.tscn")
