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
## Built by tools/block_compiler.py (`layout = rooms`), listed per level in LevelData ("room_map").
## Loaded by path (MainArena.RoomMapScript) rather than by a class name: a new global class only
## resolves once the editor has rescanned.

const CELL: int = 8

## The spawner is not offered points further than this on foot: a spot just off screen can be the
## far side of a wall. For scale, spawns on the crypt strip walk about 550px, 740 at the long end.
const MAX_SPAWN_WALK: float = 900.0

## Open floor the gateway's arch and its keeper need on every side.
const GATEWAY_CLEARANCE: float = 20.0
## Furthest above or below the player a gateway may open with its dome still on screen.
const GATEWAY_MAX_RISE: float = 110.0

## Enemy cap as a share of the stack's (LevelData room_map.crowd_scale).
var crowd_scale: float = 1.0

## The room whose entry starts the miniboss fight (-1 = none), and where it stands. A stack ambushes
## the player at the halfway depth milestone instead.
var miniboss_section: int = -1
var miniboss_pos: Vector2 = Vector2.ZERO
## Where a reward is waiting when the run starts.
var loot_spots: Array[Vector2] = []

var _steps_to_exit: PackedInt32Array = PackedInt32Array()   ## walking distance per cell, -1 = wall
var _cols: int = 0
var _spawn_steps: int = 1


## Load the map. Returns the same dictionary as BlockManager.build_descent.
func build_map(ldtk_project_path: String, level_id: String) -> Dictionary:
	var loader := LdtkLoader.new()
	loader.name = level_id
	add_child(loader)
	_loaders.append(loader)
	var level: Dictionary = loader.load_level(ldtk_project_path, level_id)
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
	for region: Dictionary in level.regions:
		if region.kind == "Boss":
			boss_room = region.rect
			continue
		if region.kind == "PreBoss":
			miniboss_section = block_bounds.size()
		block_bounds.append(region.rect)
	if boss_room.has_area():
		block_bounds.append(boss_room)   ## last: MainArena springs the boss on the last section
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
		elif marker.tag == "EventTrigger":
			var anchor: Dictionary = marker.duplicate()
			anchor["block_index"] = section_at(marker.position)
			anchor["depth_ratio"] = depth_at(marker.position)
			_event_anchors.append(anchor)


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
	## at walls and enemies do not aim through them. Everybody comes through doorways, so paths keep
	## clear of their corners.
	flow_field.walls_block_sight = true
	flow_field.keep_off_walls()


func register_spawn_zones_with(spawn_manager: Node) -> void:
	super(spawn_manager)
	spawn_manager.max_walk = MAX_SPAWN_WALK
	spawn_manager.crowd_scale = crowd_scale


## The furthest open floor within `reach` that the player can see from `from`: leaving is a run
## across the room, in plain sight. Same shape as MainArena._pick_gateway_spot; {} when boxed in.
func pick_gateway_spot(from: Vector2, flow_field: FlowField, reach: float) -> Dictionary:
	var best := Vector2.ZERO
	var best_dist: float = 0.0
	for dy: int in range(-int(GATEWAY_MAX_RISE), int(GATEWAY_MAX_RISE) + 1, CELL):
		for dx: int in range(-int(reach), int(reach) + 1, CELL):
			var offset := Vector2(dx, dy)
			var dist: float = offset.length()
			if dist > reach or dist <= best_dist:
				continue
			if _is_open(from + offset, flow_field) and flow_field.has_line_of_sight(from, from + offset):
				best = from + offset
				best_dist = dist
	if best_dist <= 0.0:
		return {}
	return {"pos": best, "face_left": best.x > from.x}


func _is_open(pos: Vector2, flow_field: FlowField) -> bool:
	for y: int in [-1, 0, 1]:
		for x: int in [-1, 0, 1]:
			if not flow_field.is_reachable(pos + Vector2(x, y) * GATEWAY_CLEARANCE):
				return false
	return true
