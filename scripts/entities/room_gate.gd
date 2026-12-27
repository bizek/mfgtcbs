extends StaticBody2D

## A shut passage on a map of rooms. RoomDirector puts the gates up when the run starts and opens
## them when the room they wait for is beaten.
##
## Shut, nothing gets through: the body stands on the wall layers, and the floor under it counts as
## wall for everything that asks the path grid (enemies, sight, straight shots, blinks, spawns).
## Open, it is gone for good. A gate never shuts again, so nobody is ever locked in.
##
## Loaded by path like RoomMap (a new class name only resolves once the editor has rescanned).

const SINK_TIME: float = 0.7
const HINT_RANGE: float = 56.0

## What each biome shuts its passages with, out of its own pack (LevelData "room_map" → "gate").
##   posts    the drawings on `sheet`; the shadow sheet has the same layout
##   gap      px from one post to the next
##   upright  other drawings for a gate that runs up the screen
##   frames   animated: the same drawing `frame_step` px further right. Such posts hang in the
##            passage and fade when it opens, the others stand on the floor and sink into it.
const LOOKS: Dictionary = {
	"skull_spears": {
		"sheet": "res://assets/minifantasy/Minifantasy_DeepCaves_v2.0/Minifantasy_DeepCaves_Assets/Props/CavesProps.png",
		"shadows": "res://assets/minifantasy/Minifantasy_DeepCaves_v2.0/Minifantasy_DeepCaves_Assets/Props/DeepCavesPropsShadows.png",
		"posts": [Rect2(8, 83, 8, 19), Rect2(25, 82, 7, 20), Rect2(41, 82, 7, 20), Rect2(56, 83, 8, 19)],
		"gap": 10.0,
	},
	"tentacles": {
		"sheet": "res://assets/minifantasy/Minifantasy_Crypt_Of_The_Forgotten_v1.0/Minifantasy_Crypt_Of_The_Forgotten_Assets/Props/Props.png",
		"shadows": "res://assets/minifantasy/Minifantasy_Crypt_Of_The_Forgotten_v1.0/Minifantasy_Crypt_Of_The_Forgotten_Assets/Props/Prop_Shadows.png",
		"posts": [Rect2(143, 14, 10, 19), Rect2(175, 14, 10, 19), Rect2(206, 14, 11, 19), Rect2(238, 14, 11, 19),
				Rect2(271, 14, 11, 19), Rect2(303, 14, 11, 19), Rect2(335, 14, 10, 19), Rect2(367, 14, 10, 19)],
		"gap": 11.0,
	},
	"columns": {
		"sheet": "res://assets/minifantasy/Minifantasy_Nightmare_Realm_v1.0/Minifantasy_Nightmare_Realm_Assets/Props/Props.png",
		"shadows": "res://assets/minifantasy/Minifantasy_Nightmare_Realm_v1.0/Minifantasy_Nightmare_Realm_Assets/Props/Shadows.png",
		"posts": [Rect2(16, 464, 8, 32), Rect2(32, 472, 8, 24)],
		"gap": 10.0,
	},
	"rifts": {
		"sheet": "res://assets/minifantasy/Minifantasy_Warp_Lands_v1.0/Minifantasy_ Warp_Lands_Assets/Tileset/Animated_Tiles/Animated_Rifts.png",
		"posts": [Rect2(73, 88, 38, 23)],
		"upright": [Rect2(17, 145, 22, 38)],
		"gap": 30.0,
		"frames": 8, "frame_step": 288.0,
	},
}
const FRAME_TIME: float = 0.12
## Standing posts take turns this far in front of and behind the middle, so the row reads as a thicket.
const STAGGER: float = 4.0
## Shadows fall to the side: how far they reach past their post on the sheet.
const SHADOW_REACH: float = 6.0

var opener: String = ""   ## id of the room whose defeat opens it

var _look: Dictionary = {}
var _posts: Array[Dictionary] = []   ## {box, sprite, shadow}
var _cells := PackedInt32Array()
var _flow_field: FlowField = null
var _player: Node2D = null
var _area := Rect2()
var _hint: Label = null
var _time: float = 0.0


## `area` is the stretch of passage it fills, from wall to wall.
func shut(area: Rect2, look: String, room_id: String, hint: String, flow_field: FlowField, player: Node2D) -> void:
	_area = area
	_look = LOOKS[look]
	opener = room_id
	_flow_field = flow_field
	_player = player
	global_position = area.get_center()
	z_index = -1
	collision_layer = LdtkLoader.WALL_COLLISION_LAYER
	collision_mask = 0
	var box := RectangleShape2D.new()
	box.size = area.size
	var shape := CollisionShape2D.new()
	shape.shape = box
	add_child(shape)
	_cells = flow_field.block_rect(area)
	_put_up_posts()
	_write_hint(hint)


func open() -> void:
	_flow_field.release_cells(_cells)
	collision_layer = 0
	_hint.hide()
	AudioManager.play("sfx_gate_open", global_position)
	var tween := create_tween()
	tween.tween_method(_sink, 0.0, 1.0, SINK_TIME)
	tween.tween_callback(queue_free)


func _process(delta: float) -> void:
	_hint.visible = collision_layer != 0 and _area.grow(HINT_RANGE).has_point(_player.global_position)
	if _look.has("frames"):
		_time += delta
		var frame: int = int(_time / FRAME_TIME) % int(_look.frames)
		for post: Dictionary in _posts:
			post.sprite.region_rect.position.x = post.box.position.x + frame * _look.frame_step


# ─── Looks ────────────────────────────────────────────────────────────────────

func _put_up_posts() -> void:
	var runs_up: bool = _area.size.y > _area.size.x
	var drawings: Array = _look.upright if runs_up and _look.has("upright") else _look.posts
	var stands: bool = not _look.has("frames")
	var length: float = maxf(_area.size.x, _area.size.y)
	var count: int = maxi(roundi(length / float(_look.gap)), 1)
	var spots: Array[Vector2] = []
	for i: int in count:
		var along: float = (i + 0.5) / count * length - length * 0.5
		var off: float = (STAGGER if i % 2 == 0 else -STAGGER) if stands else 0.0
		spots.append(Vector2(off, along) if runs_up else Vector2(along, off))
	spots.sort_custom(func(a: Vector2, b: Vector2) -> bool: return a.y < b.y)   ## nearer ones in front
	for i: int in count:
		var box: Rect2 = drawings[randi() % drawings.size()]
		var post: Dictionary = {"box": box, "sprite": _drawing(_look.sheet, box)}
		if _look.has("shadows"):
			post["shadow"] = _drawing(_look.shadows, box.grow_individual(SHADOW_REACH, 0.0, SHADOW_REACH, 0.0))
			post.shadow.position = spots[i] + Vector2(-box.size.x * 0.5 - SHADOW_REACH, box.size.y * -0.5)
		post.sprite.position = spots[i] - box.size * 0.5
		_posts.append(post)
	for post: Dictionary in _posts:
		if post.has("shadow"):
			add_child(post.shadow)   ## all shadows under all posts
	for post: Dictionary in _posts:
		add_child(post.sprite)


func _drawing(sheet: String, box: Rect2) -> Sprite2D:
	var sprite := Sprite2D.new()
	sprite.texture = load(sheet)
	sprite.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	sprite.centered = false
	sprite.region_enabled = true
	sprite.region_rect = box
	return sprite


## How far gone the posts are, 0 to 1. A standing one loses its foot, never its top: it goes down
## into the floor.
func _sink(gone: float) -> void:
	for post: Dictionary in _posts:
		if _look.has("frames"):
			post.sprite.modulate.a = 1.0 - gone
			continue
		var lost: float = roundf(post.box.size.y * gone)
		post.sprite.region_rect.size.y = post.box.size.y - lost
		post.sprite.offset.y = lost
		if post.has("shadow"):
			post.shadow.modulate.a = 1.0 - gone


func _write_hint(text: String) -> void:
	_hint = Label.new()
	_hint.text = text
	_hint.size = Vector2(240.0, 0.0)
	_hint.position = Vector2(-120.0, -_area.size.y * 0.5 - 30.0)
	_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_hint.add_theme_color_override("font_color", Color(1.0, 0.72, 0.55))
	_hint.z_index = 5
	_hint.hide()
	add_child(_hint)
