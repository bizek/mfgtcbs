extends Node2D

## The reward of a room on a map of rooms. It stands there from the start, shut until the room is
## beaten (RoomDirector); then it sparkles, and opening it offers one pick out of three big upgrades
## (LevelUpScreen.open_chest). The miniboss guards the great one with the dragon's head.
##
## Loaded by path like RoomMap (a new class name only resolves once the editor has rescanned).

signal opened

const INTERACT_RADIUS: float = 40.0
## From the lid coming up to the cards, so the chest is seen open.
const LID_TIME: float = 0.35

const SHEET: String = "res://assets/minifantasy/All_Exclusives_20260409/Addons/_Miscellany/Chests/Chests.png"
const SHADOWS: String = "res://assets/minifantasy/All_Exclusives_20260409/Addons/_Miscellany/Chests/ChestsShadows.png"
## Boxes of the first colour, shut; the open one is COLUMN px to its right. Eight colours: four side
## by side (COLOR_STEP.x), then four more below (COLOR_STEP.y).
const PLAIN := Rect2(0, 96, 24, 16)
const GREAT := Rect2(0, 112, 24, 24)
const COLUMN: float = 24.0
const COLOR_STEP := Vector2(72, 144)

const SPARKLE: String = "res://assets/minifantasy/Minifantasy_Spell_Effects_II_v1.0/Spell_Effects_II/Cartomancy_Magic_School/_Fate/Sun_Effect.png"
const SPARKLE_CELL: int = 32
const SPARKLE_FRAMES: int = 6
const SPARKLE_ROW: int = 1      ## the sheet's looping row
const SPARKLE_FPS: float = 8.0

const SEALED_TINT := Color(0.55, 0.55, 0.62)

var _player: Node2D = null
var _box := Rect2()
var _chest: Sprite2D = null
var _shadow: Sprite2D = null
var _sparkle: Sprite2D = null
var _prompt: RichTextLabel = null
var _sealed: bool = true
var _empty: bool = false
var _time: float = 0.0


## `color` counts along the sheet: brown, red, blue, green, purple, white, slate, teal.
func setup(pos: Vector2, color: int, great: bool, player: Node2D) -> void:
	global_position = pos
	z_index = -1
	_player = player
	_box = GREAT if great else PLAIN
	_box.position += Vector2(color % 4, floorf(color / 4.0)) * COLOR_STEP
	_shadow = _drawing(SHADOWS, _box)
	_chest = _drawing(SHEET, _box)
	_chest.modulate = SEALED_TINT
	_sparkle = _drawing(SPARKLE, Rect2(0, SPARKLE_ROW * SPARKLE_CELL, SPARKLE_CELL, SPARKLE_CELL))
	_sparkle.hide()

	_prompt = GlyphBar.rich_prompt(16, Color(1.0, 0.88, 0.5))
	_prompt.size = Vector2(120.0, 0.0)
	_prompt.position = Vector2(-60.0, 10.0)
	_prompt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_prompt.z_index = 5
	_prompt.hide()
	add_child(_prompt)
	_write_prompt(false)
	InputGlyphs.device_changed.connect(_write_prompt)


func unseal() -> void:
	_sealed = false
	_chest.modulate = Color.WHITE
	_sparkle.show()


func _process(delta: float) -> void:
	if _sealed or _empty:
		return
	_time += delta
	_sparkle.region_rect.position.x = int(_time * SPARKLE_FPS) % SPARKLE_FRAMES * SPARKLE_CELL
	_prompt.visible = _player.global_position.distance_to(global_position) <= INTERACT_RADIUS
	if _prompt.visible and Input.is_action_just_pressed("interact"):
		_open()


func _open() -> void:
	_empty = true
	_prompt.hide()
	_sparkle.hide()
	_chest.region_rect.position.x += COLUMN
	_shadow.region_rect.position.x += COLUMN
	AudioManager.play("sfx_chest_open", global_position)
	var tween := create_tween()
	tween.tween_interval(LID_TIME)
	tween.tween_callback(func() -> void:
		if _player.is_alive:
			opened.emit())


func _write_prompt(_is_joypad: bool) -> void:
	_prompt.text = "%s Open" % InputGlyphs.action_glyph_bb("interact")


func _drawing(sheet: String, box: Rect2) -> Sprite2D:
	var sprite := Sprite2D.new()
	sprite.texture = load(sheet)
	sprite.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	sprite.region_enabled = true
	sprite.region_rect = box
	add_child(sprite)
	return sprite
