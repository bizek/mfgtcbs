extends SceneTree

## Headless smoke test: load blocks through LdtkLoader exactly like the game does.
## Run after compiling blocks (catches registration/path/parse errors the PNG
## preview cannot) and after storing room layouts (tools/room_layouts.py):
##
##   E:\Godot\Godot_v4.6.1-stable_win64.exe --headless --path . \
##       --script res://tools/test_block_load.gd [-- BlockA BlockB ... | rooms]
##
## With no arguments, tests every level registered in the Caves project and every
## stored room layout. `rooms`: only the layouts.

const LDTK_PATH: String = "res://assets/Maps/Levels/Level 1 - Caves.ldtk"

## Not in _init: RoomMap needs the autoloads, and they only exist by now.
func _initialize() -> void:
	var blocks: Array[String] = []
	for a in OS.get_cmdline_user_args():
		blocks.append(a)
	var all_ok: bool = true
	if blocks != ["rooms"]:
		all_ok = _test_blocks(blocks)
	if blocks.is_empty() or blocks == ["rooms"]:
		all_ok = _test_room_layouts() and all_ok
	print("[TEST] ALL_OK=%s" % all_ok)
	quit(0 if all_ok else 1)


func _test_blocks(names: Array[String]) -> bool:
	var loader_script: GDScript = load("res://scripts/systems/ldtk_loader.gd")
	var blocks: Array[String] = names.duplicate()
	if blocks.is_empty():
		var f := FileAccess.open(LDTK_PATH, FileAccess.READ)
		var project: Dictionary = JSON.parse_string(f.get_as_text())
		for lv: Dictionary in project["levels"]:
			blocks.append(lv["identifier"])

	var all_ok: bool = true
	for block_id in blocks:
		var loader: Node2D = loader_script.new()
		get_root().add_child(loader)
		var result: Dictionary = loader.load_level(LDTK_PATH, block_id)
		var ok: bool = result.get("ok", false)
		print("[TEST] %-30s ok=%s errors=%s" % [block_id, ok, str(result.get("errors", []))])
		if not ok:
			all_ok = false
		loader.queue_free()
	return all_ok


## That a map can be played to its end is checked when it is laid out (block_compiler.validate_rooms).
## This catches what only the game can get wrong: one that does not load, or that comes out shifted.
func _test_room_layouts() -> bool:
	var level_data: GDScript = load("res://data/factories/level_data.gd")
	var map_script: GDScript = load("res://scripts/systems/room_map.gd")
	var all_ok: bool = true
	for level_id: int in level_data.LEVELS:
		var cfg: Dictionary = level_data.get_room_map(level_id)
		if cfg.is_empty():
			continue
		var layouts: Array = map_script.read_layouts(cfg.layouts)
		var errors: Array[String] = []
		for i: int in layouts.size():
			var map: Node = map_script.new()
			get_root().add_child(map)
			var result: Dictionary = map.build_map(LDTK_PATH, layouts[i])
			for error: String in (_misplaced(map) if result.ok else result.errors):
				errors.append("%d: %s" % [i + 1, error])
			map.free()
		var ok: bool = errors.is_empty() and not layouts.is_empty()
		print("[TEST] %-30s ok=%s errors=%s" % ["level %d, %d room layouts" % [level_id, layouts.size()], ok, str(errors)])
		all_ok = all_ok and ok
	return all_ok


func _misplaced(map: Node) -> Array:
	var wrong: Array = []
	for gate: Dictionary in map.gates:
		for room: Rect2 in map.block_bounds:
			if room.intersects(gate.area):
				wrong.append("a gate opened by %s stands in a room" % gate.opener)
	for i: int in map.room_ids.size():
		## Some stand in an alcove of the wall, just outside the room's box.
		var reach: Rect2 = map.block_bounds[i].grow(64.0)
		if map.room_kinds[i] in ["Maze", "PreBoss"] and not reach.has_point(map.chest_spots.get(i, Vector2.INF)):
			wrong.append("no chest in %s" % map.room_ids[i])
	return wrong
