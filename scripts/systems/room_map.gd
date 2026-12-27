extends BlockManager

## RoomMap — a descent played on ONE folded map of rooms instead of a stack of strip blocks.
##
## Fills BlockManager's contract, so MainArena, DepthTracker, EventSpawnManager and the spawner run
## on it unchanged. Two meanings shift:
##   block_bounds   the map's rooms (LDtk Region entities), boss room last. Corridors lie between
##                  rooms and belong to none (section_at returns -1 there).
##   depth_at       how much of the walk to the exit is behind you. On a folded map "further down
##                  the screen" says nothing about progress.
##
## A biome has a file full of such maps, its layouts (LevelData "room_map" → "layouts"), and every run
## gets another one. They are laid out, checked and drawn by tools/room_layouts.py.
## Loaded by path (MainArena.RoomMapScript) rather than by a class name: a new global class only
## resolves once the editor has rescanned.

const CELL: int = 8

## The spawner is not offered points further than this on foot: a spot just off screen can be the
## far side of a wall. For scale, spawns on the crypt strip walk about 550px, 740 at the long end.
const MAX_SPAWN_WALK: float = 900.0

## Open floor a gateway needs on every side, for its arch, its keeper and a player who walks past: its
## door ends the run at a touch. More than half the width of a passage.
const GATEWAY_CLEARANCE: float = 40.0
## Its distance from the doors of the room and from whatever the player wants to walk up to in there.
const GATEWAY_KEEP_AWAY: float = 72.0
## Furthest above or below the player a gateway may open with its dome still on screen.
const GATEWAY_MAX_RISE: float = 110.0
## A spot in sight can lie across a hole. How much longer than the straight line the walk may be:
## nav distances go square, which alone is 1.41 on a diagonal.
const GATEWAY_DETOUR: float = 1.6

## block_bounds' names (the Region's id) and kinds, in the same order.
var room_ids: Array[String] = []
var room_kinds: Array[String] = []
## The room whose entry starts the miniboss fight (-1 = none), and where it stands. A stack ambushes
## the player at the halfway depth milestone instead.
var miniboss_section: int = -1
var miniboss_pos: Vector2 = Vector2.ZERO
## Where a reward is waiting when the run starts.
var loot_spots: Array[Vector2] = []
## Shut passages, {"area", "opener"}: the opener is the id of the room to beat (RoomDirector).
var gates: Array[Dictionary] = []
## Room index → where its chest stands. Like a gate, a chest names its room.
var chest_spots: Dictionary = {}

var _goals: Array[Vector2] = []    ## what the player walks up to: chests, merchant, altar, treasure, exit
var _steps_to_exit: PackedInt32Array = PackedInt32Array()   ## walking distance per cell, -1 = wall
var _cols: int = 0
var _spawn_steps: int = 1


## All the layouts in a biome's file.
static func read_layouts(path: String) -> Array:
	var file: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if file is Dictionary:
		return file.layouts
	push_error("[RoomMap] no layouts in %s, run tools/room_layouts.py" % path)
	return []


## Build one of read_layouts(). Returns the same dictionary as BlockManager.build_descent.
func build_map(ldtk_project_path: String, layout: Dictionary) -> Dictionary:
	var loader := LdtkLoader.new()
	loader.name = str(layout.get("identifier", "RoomMap"))
	add_child(loader)
	_loaders.append(loader)
	var level: Dictionary = loader.load_packed_level(ldtk_project_path, layout)
	var errors: Array = level.errors.duplicate()
	if level.ok:
		_read_level(level, errors)
	if errors.is_empty():
		_measure_walk(loader, errors)
	if errors.is_empty():
		_place_events(level)
		_setup_debug_overlay()
	return {
		"ok": errors.is_empty(),
		"errors": errors,
		"warnings": level.warnings,
		"player_spawn": _player_spawn_pos,
		"entrance_pos": _entrance_pos,
		"portal_pos": _portal_pos,
		"total_height": total_height,
		"level_width": level_width,
		"block_count": block_count,
	}


func _read_level(level: Dictionary, errors: Array) -> void:
	level_width = float(level.pxWid)
	total_height = float(level.pxHei)
	_player_spawn_pos = level.player_spawn_pos
	_portal_pos = level.level_exit_pos
	if is_nan(_player_spawn_pos.x) or is_nan(_portal_pos.x):
		errors.append("room map has no player spawn or no exit")

	var boss_room := Rect2()
	var boss_id: String = ""
	for region: Dictionary in level.regions:
		if region.kind == "Boss":
			boss_room = region.rect
			boss_id = region.id
			continue
		if region.kind == "PreBoss":
			miniboss_section = block_bounds.size()
		block_bounds.append(region.rect)
		room_ids.append(region.id)
		room_kinds.append(region.kind)
	if boss_room.has_area():
		block_bounds.append(boss_room)   ## last: MainArena springs the boss on the last section
		room_ids.append(boss_id)
		room_kinds.append("Boss")
	else:
		errors.append("room map has no Boss room")
	block_count = block_bounds.size()

	for zone: Dictionary in level.spawn_zones:
		_spawn_zones_collected.append({
			"rect": zone.rect,
			"phase": zone.phase,
			"density": zone.density,
			"pool_override": zone.enemy_pool_override,
			"min_distance_from_player": zone.min_distance_from_player,
		})


func _place_events(level: Dictionary) -> void:
	for marker: Dictionary in level.markers:
		if marker.tag == "Cinematic" and marker.id == "entrance":
			_entrance_pos = marker.position
		elif marker.tag == "LootSpawn":
			loot_spots.append(marker.position)
		elif marker.tag == "EventTrigger" and marker.payload == "miniboss":
			miniboss_pos = marker.position
		elif marker.tag == "EventTrigger" and marker.payload == "gate":
			gates.append({"area": _passage_at(marker.position), "opener": marker.id})
		elif marker.tag == "EventTrigger" and marker.payload == "chest":
			chest_spots[room_ids.find(marker.id)] = marker.position
		elif marker.tag == "EventTrigger":
			var anchor: Dictionary = marker.duplicate()
			anchor["block_index"] = section_at(marker.position)
			anchor["depth_ratio"] = depth_at(marker.position)
			_event_anchors.append(anchor)
			_goals.append(marker.position)
	_goals.append_array(loot_spots)
	_goals.append_array(chest_spots.values())
	_goals.append(_portal_pos)


## The stretch of passage a gate standing at `pos` has to fill, from wall to wall.
func _passage_at(pos: Vector2) -> Rect2:
	var across: Rect2 = _open_band(pos, Vector2.RIGHT)
	var down: Rect2 = _open_band(pos, Vector2.DOWN)
	return across if across.size.x <= down.size.y else down


## The open floor to both sides of `pos` along `dir`, three cells deep. Not less: a shot only stops
## once it is a cell inside a wall, so the fast ones would slip through a thin gate between two frames.
func _open_band(pos: Vector2, dir: Vector2) -> Rect2:
	var cell := Rect2((pos / CELL).floor() * CELL, Vector2(CELL, CELL))
	var side := Vector2(dir.y, dir.x) * CELL
	var band := Rect2(cell.position - side, cell.size + side * 2.0)
	for line: int in [-1, 0, 1]:
		for way: float in [-1.0, 1.0]:
			var at := Rect2(cell.position + side * line, cell.size)
			while _steps_from(at.get_center()) >= 0:
				band = band.merge(at)
				at.position += dir * way * CELL
	return band


# ─── Where the player is ──────────────────────────────────────────────────────

func section_at(pos: Vector2) -> int:
	for i: int in block_bounds.size():
		if block_bounds[i].has_point(pos):
			return i
	return -1


func depth_at(pos: Vector2) -> float:
	var steps: int = _steps_from(pos)
	if steps < 0:
		return 0.0   ## inside a wall; the tracker only ever keeps the deepest value
	return clampf(1.0 - float(steps) / float(_spawn_steps), 0.0, 1.0)


func _steps_from(pos: Vector2) -> int:
	var cell: int = int(pos.y / CELL) * _cols + int(pos.x / CELL)
	return _steps_to_exit[cell] if cell >= 0 and cell < _steps_to_exit.size() else -1


## Flood the walkable floor outward from the exit, once, at load.
func _measure_walk(loader: LdtkLoader, errors: Array) -> void:
	for layer: Dictionary in loader.nav_masks:
		if int(layer.gs) != CELL:
			continue   ## the 2px prop layer
		var solid: PackedByteArray = layer.mask
		_cols = layer.cw
		_steps_to_exit.resize(solid.size())
		_steps_to_exit.fill(-1)
		var start: int = int(_portal_pos.y / CELL) * _cols + int(_portal_pos.x / CELL)
		var queue := PackedInt32Array([start])
		_steps_to_exit[start] = 0
		var head: int = 0
		while head < queue.size():
			var at: int = queue[head]
			head += 1
			## The map is closed on all four sides, so a step never wraps onto the next row.
			for next: int in [at - 1, at + 1, at - _cols, at + _cols]:
				if solid[next] == 0 and _steps_to_exit[next] < 0:
					_steps_to_exit[next] = _steps_to_exit[at] + 1
					queue.append(next)
	_spawn_steps = _steps_from(_player_spawn_pos)
	if _spawn_steps <= 0:
		errors.append("room map: the exit cannot be walked to from the player spawn")


# ─── What the other systems are told ──────────────────────────────────────────

func register_nav_with(flow_field: Node2D) -> void:
	super(flow_field)
	## Rooms are separated by walls, so what happens behind one stays there: straight shots stop
	## at walls and enemies do not aim through them.
	flow_field.walls_block_sight = true


func register_spawn_zones_with(spawn_manager: Node) -> void:
	super(spawn_manager)
	spawn_manager.max_walk = MAX_SPAWN_WALK


## Where a gateway opens for a player who stands at `from`: always in a room, never in a passage, where
## nobody could get past it. Same shape as MainArena._pick_gateway_spot.
func pick_gateway_spot(from: Vector2, flow_field: FlowField, reach: float) -> Dictionary:
	var spot: Vector2 = _furthest_in_sight(from, flow_field, reach)
	if spot == Vector2.INF:
		spot = _nearest_on_foot(flow_field)
	return {} if spot == Vector2.INF else {"pos": spot, "face_left": spot.x > from.x}


## The furthest place for it within `reach` that the player can see in the room they are in: leaving is
## a run across the room, in plain sight, and not round a hole (the path grid measures walks to the
## player). INF when there is none, as in a passage.
func _furthest_in_sight(from: Vector2, flow_field: FlowField, reach: float) -> Vector2:
	var room: int = section_at(from)
	var best := Vector2.INF
	var best_dist: float = 0.0
	for dy: int in range(-int(GATEWAY_MAX_RISE), int(GATEWAY_MAX_RISE) + 1, CELL):
		for dx: int in range(-int(reach), int(reach) + 1, CELL):
			var offset := Vector2(dx, dy)
			var dist: float = offset.length()
			if dist > reach or dist <= best_dist:
				continue
			if flow_field.get_distance_cells(from + offset) * CELL > dist * GATEWAY_DETOUR + CELL:
				continue
			if _fits_gateway(from + offset, room, flow_field) and flow_field.has_line_of_sight(from, from + offset):
				best = from + offset
				best_dist = dist
	return best


## The place for it with the shortest walk, in whichever room that is.
func _nearest_on_foot(flow_field: FlowField) -> Vector2:
	var best := Vector2.INF
	var least: int = _steps_to_exit.size()
	for room: int in block_count:
		var box: Rect2 = block_bounds[room]
		for y: int in range(int(box.position.y), int(box.end.y), CELL * 2):
			for x: int in range(int(box.position.x), int(box.end.x), CELL * 2):
				var walk: int = flow_field.get_distance_cells(Vector2(x, y))
				if walk >= 0 and walk < least and _fits_gateway(Vector2(x, y), room, flow_field):
					best = Vector2(x, y)
					least = walk
	return best


func _fits_gateway(spot: Vector2, room: int, flow_field: FlowField) -> bool:
	for y: int in [-1, 0, 1]:
		for x: int in [-1, 0, 1]:
			if not flow_field.is_reachable(spot + Vector2(x, y) * GATEWAY_CLEARANCE):
				return false
			var further: Vector2 = spot + Vector2(x, y) * GATEWAY_KEEP_AWAY
			if section_at(further) != room and flow_field.is_reachable(further):
				return false
	return _goals.all(func(goal: Vector2) -> bool: return goal.distance_to(spot) >= GATEWAY_KEEP_AWAY)
