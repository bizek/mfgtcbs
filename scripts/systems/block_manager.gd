class_name BlockManager
extends Node

## BlockManager — assembles a descent from modular LDtk block variants.
##
## Scene-owned child of MainArena (not an autoload). Created when descent_mode
## is active for the current level.
##
## Usage:
##   var bm := BlockManager.new()
##   add_child(bm)
##   var result := bm.build_descent(ldtk_project_path, block_count, block_level_ids)
##   # result.ok, result.player_spawn, result.total_height, etc.

signal block_entered(block_index: int)

## No BLOCK_PREFIX const here any more. It was `"Block_Caves_"`, it had zero readers, and
## alongside the hardcoded list in main_arena it made this look biome-locked when it is not:
## build_descent() takes whatever ids it is handed. Blocks are declared per biome in
## LevelData now (see LevelData.get_blocks).

var block_bounds: Array[Rect2] = []
var block_count: int = 0
var total_height: float = 0.0
var level_width: float = 648.0
## Share of the usual enemy cap this level plays with (LevelData crowd_scale).
var crowd_scale: float = 1.0

var _loaders: Array[Node2D] = []
var _event_anchors: Array[Dictionary] = []
var _spawn_zones_collected: Array[Dictionary] = []
var _extractions_collected: Array[Dictionary] = []
var _player_spawn_pos: Vector2 = Vector2.ZERO
## The entry block's painted opening the run starts in — its `Marker` tagged Cinematic with id
## "entrance" (MainArena._run_entrance_intro). NAN when the entry block has none.
var _entrance_pos: Vector2 = Vector2(NAN, NAN)
var _portal_pos: Vector2 = Vector2.ZERO
## Solid bands above the first block and below the last (_add_edge_caps).
var _edge_caps: Array[StaticBody2D] = []

var _debug_overlay_visible: bool = false
var _debug_draw_node: Node2D = null


func build_descent(ldtk_project_path: String, desired_block_count: int,
		available_block_ids: Array[String],
		entry_block_id: String = "",
		portal_block_id: String = "",
		merchant_block_id: String = "",
		merchant_depth_ratio: float = 0.5) -> Dictionary:
	block_bounds.clear()
	_loaders.clear()
	_event_anchors.clear()
	_spawn_zones_collected.clear()
	_extractions_collected.clear()
	block_count = desired_block_count
	_entrance_pos = Vector2(NAN, NAN)
	for cap: StaticBody2D in _edge_caps:
		cap.queue_free()
	_edge_caps.clear()

	var sequence: Array[String] = _build_block_sequence(
		available_block_ids, desired_block_count,
		entry_block_id, portal_block_id, merchant_block_id, merchant_depth_ratio)

	var y_offset: float = 0.0
	var errors: Array[String] = []
	var warnings: Array[String] = []

	for i in range(sequence.size()):
		var block_id: String = sequence[i]
		var loader := LdtkLoader.new()
		loader.name = "Block_%d" % i
		## A block is a fragment of a descent stack, not a standalone level — suppresses the
		## "no Region entities" warning, which does not apply here (see _validate_regions).
		loader.is_block_fragment = true
		add_child(loader)

		var result: Dictionary = loader.load_level(ldtk_project_path, block_id)
		if not result.ok:
			errors.append("Block %d (%s) failed: %s" % [i, block_id, str(result.errors)])
			loader.queue_free()
			continue

		for w: String in result.warnings:
			warnings.append("Block %d: %s" % [i, w])

		loader.position.y = y_offset
		_loaders.append(loader)

		var block_h: float = float(result.pxHei)
		var block_w: float = float(result.pxWid)
		level_width = block_w
		block_bounds.append(Rect2(0.0, y_offset, block_w, block_h))

		if i == 0:
			if not is_nan(result.player_spawn_pos.x):
				_player_spawn_pos = result.player_spawn_pos
			else:
				_player_spawn_pos = Vector2(block_w * 0.5, 24.0)

		for sz: Dictionary in result.spawn_zones:
			var offset_rect: Rect2 = sz.rect
			offset_rect.position.y += y_offset
			_spawn_zones_collected.append({
				"rect": offset_rect,
				"phase": sz.phase,
				"density": sz.density,
				"pool_override": sz.get("enemy_pool_override", ""),
				"min_distance_from_player": sz.get("min_distance_from_player", 300.0),
			})

		for marker: Dictionary in result.markers:
			if i == 0 and marker.tag == "Cinematic" and marker.id == "entrance":
				_entrance_pos = Vector2(marker.position.x, marker.position.y + y_offset)
			elif marker.tag == "EventTrigger":
				var anchor := marker.duplicate()
				anchor.position = Vector2(marker.position.x, marker.position.y + y_offset)
				anchor["block_index"] = i
				anchor["depth_ratio"] = 0.0  ## fixed up after loop when total_height is known
				_event_anchors.append(anchor)

		for ext: Dictionary in result.extractions:
			var offset_ext := ext.duplicate()
			offset_ext.position = Vector2(ext.position.x, ext.position.y + y_offset)
			offset_ext["block_index"] = i
			_extractions_collected.append(offset_ext)

		y_offset += block_h
		await get_tree().process_frame

	total_height = y_offset

	## Fix up depth_ratios now that total_height is known
	for anchor: Dictionary in _event_anchors:
		anchor["depth_ratio"] = anchor["position"].y / maxf(total_height, 1.0)

	_portal_pos = Vector2(level_width * 0.5, total_height - 24.0)

	_add_edge_caps()

	_setup_debug_overlay()

	return {
		"ok": errors.is_empty(),
		"errors": errors,
		"warnings": warnings,
		"player_spawn": _player_spawn_pos,
		"entrance_pos": _entrance_pos,
		"portal_pos": _portal_pos,
		"total_height": total_height,
		"level_width": level_width,
		"block_count": block_bounds.size(),
	}


## Close the stack's two outer ends. Every block keeps its top and bottom three rows open — the
## seam contract that lets any block stitch to any other (docs/block_sketch_workflow.md) — so the
## first block's top edge and the last block's bottom edge were open too, and with the flat arena's
## boundary walls disabled in descent nothing stopped the player walking off the map there (the
## Threshold's entry, and every compiled Portal block). Enforced here, where the stack is known,
## rather than in the sketches: the seam rule is what keeps blocks interchangeable.
##
## Same layer as the loader's wall bodies. EDGE_CAP_THICKNESS is deliberately far thicker than one
## physics step at dash speed. The flow field needs nothing: cells outside the stack are already
## unwalkable (FlowField.is_walkable returns false off-grid).
const EDGE_CAP_THICKNESS: float = 32.0

func _add_edge_caps() -> void:
	if block_bounds.is_empty():
		return
	var top: float = block_bounds[0].position.y
	var bands: Dictionary = {
		"EdgeCapTop": Rect2(0.0, top - EDGE_CAP_THICKNESS, level_width, EDGE_CAP_THICKNESS),
		"EdgeCapBottom": Rect2(0.0, total_height, level_width, EDGE_CAP_THICKNESS),
	}
	for cap_name: String in bands:
		var band: Rect2 = bands[cap_name]
		var body := StaticBody2D.new()
		body.name = cap_name
		body.position = band.get_center()
		body.collision_layer = LdtkLoader.WALL_COLLISION_LAYER
		body.collision_mask = 0
		var col := CollisionShape2D.new()
		var shape := RectangleShape2D.new()
		shape.size = band.size
		col.shape = shape
		body.add_child(col)
		add_child(body)
		_edge_caps.append(body)


func get_event_anchors() -> Array[Dictionary]:
	return _event_anchors


func get_extractions() -> Array[Dictionary]:
	return _extractions_collected


func register_spawn_zones_with(spawn_manager: Node) -> void:
	spawn_manager.clear_spawn_zones()
	for sz: Dictionary in _spawn_zones_collected:
		spawn_manager.register_spawn_zone(
			sz.rect,
			sz.phase,
			sz.density,
			sz.pool_override,
			sz.min_distance_from_player,
		)
	spawn_manager.crowd_scale = crowd_scale


func register_nav_with(flow_field: Node2D) -> void:
	## Mirror of register_spawn_zones_with: feed every block's walkability mask
	## (plus obstacle colliders) into the FlowField, then finalize the nav grid.
	flow_field.clear_blocks()
	for loader in _loaders:
		register_loader_nav(flow_field, loader as LdtkLoader, loader.position)
	flow_field.finalize()


static func register_loader_nav(flow_field: Node2D, loader: LdtkLoader, world_offset: Vector2) -> void:
	## Shared with MainArena's single-level LDtk path. Registers every layer
	## mask the loader retained (Collision + PropCollision, distinct grid sizes).
	if loader == null or loader.nav_masks.is_empty():
		return
	for m: Dictionary in loader.nav_masks:
		flow_field.register_block(m.mask, m.cw, m.ch, m.gs, world_offset)
	for c: Dictionary in loader.nav_circles:
		flow_field.register_solid_circle(world_offset + (c.pos as Vector2), float(c.radius))


func get_block_index_at_y(world_y: float) -> int:
	for i in range(block_bounds.size()):
		var bounds: Rect2 = block_bounds[i]
		if world_y >= bounds.position.y and world_y < bounds.end.y:
			return i
	if world_y >= total_height and not block_bounds.is_empty():
		return block_bounds.size() - 1
	return 0


## Which section of the level `pos` is in; -1 = between sections (a room map's corridors).
func section_at(pos: Vector2) -> int:
	return get_block_index_at_y(pos.y)


## How deep into the descent `pos` is, 0.0 to 1.0.
func depth_at(pos: Vector2) -> float:
	var idx: int = section_at(pos)
	var bounds: Rect2 = block_bounds[idx]
	var within: float = clampf(
		(pos.y - bounds.position.y) / maxf(bounds.size.y, 1.0), 0.0, 1.0)
	return (float(idx) + within) / float(block_bounds.size())


func get_portal_position() -> Vector2:
	return _portal_pos


## World position of the entry block's painted opening, or NAN when it has no entrance marker.
func get_entrance_position() -> Vector2:
	return _entrance_pos


func toggle_debug_overlay() -> void:
	_debug_overlay_visible = not _debug_overlay_visible
	if _debug_draw_node != null:
		_debug_draw_node.visible = _debug_overlay_visible
		_debug_draw_node.queue_redraw()


func _build_block_sequence(available: Array[String], count: int,
		entry_id: String, portal_id: String,
		merchant_id: String, merchant_depth: float) -> Array[String]:
	## Build the ordered sequence:
	##   [entry] + [inner shuffled/merchant] + [portal]
	## entry and portal are fixed; inner slots are shuffled from available.

	var normal_ids: Array[String] = []
	for bid: String in available:
		if bid != merchant_id and bid != entry_id and bid != portal_id:
			normal_ids.append(bid)

	if normal_ids.is_empty():
		push_error("[BlockManager] No normal block IDs available")
		return []

	## How many inner (shuffled) slots exist
	var inner_count: int = count
	if entry_id != "":
		inner_count -= 1
	if portal_id != "":
		inner_count -= 1
	inner_count = maxi(inner_count, 0)

	## Merchant goes at a fixed inner slot index (avoid slot 0 = right after entry)
	var merchant_slot: int = -1
	if merchant_id != "" and inner_count > 2:
		merchant_slot = clampi(int(inner_count * merchant_depth), 1, inner_count - 2)

	var sequence: Array[String] = []

	## Entry always first
	if entry_id != "":
		sequence.append(entry_id)

	## Shuffle inner slots
	var prev_id: String = entry_id
	for i in range(inner_count):
		if i == merchant_slot:
			sequence.append(merchant_id)
			prev_id = merchant_id
			continue

		var candidates: Array[String] = []
		for nid: String in normal_ids:
			if nid != prev_id:
				candidates.append(nid)
		if candidates.is_empty():
			candidates = normal_ids.duplicate()

		var chosen: String = candidates[randi() % candidates.size()]
		## Weight Open variants higher in first 3 inner slots
		if i < 3 and normal_ids.size() > 1:
			var open_id: String = ""
			for nid: String in candidates:
				if "Open" in nid:
					open_id = nid
					break
			if open_id != "" and randf() < 0.5:
				chosen = open_id

		sequence.append(chosen)
		prev_id = chosen

	## Portal always last
	if portal_id != "":
		sequence.append(portal_id)

	return sequence


func _setup_debug_overlay() -> void:
	if _debug_draw_node != null:
		_debug_draw_node.queue_free()

	_debug_draw_node = Node2D.new()
	_debug_draw_node.name = "BlockDebugOverlay"
	_debug_draw_node.z_index = 100
	_debug_draw_node.visible = _debug_overlay_visible
	add_child(_debug_draw_node)

	var draw_script := GDScript.new()
	draw_script.source_code = _get_debug_draw_source()
	draw_script.reload()
	_debug_draw_node.set_script(draw_script)
	_debug_draw_node.set("block_bounds", block_bounds)
	_debug_draw_node.set("event_anchors", _event_anchors)
	_debug_draw_node.set("portal_pos", _portal_pos)


func _get_debug_draw_source() -> String:
	return """extends Node2D

var block_bounds: Array = []
var event_anchors: Array = []
var portal_pos: Vector2 = Vector2.ZERO

func _draw() -> void:
	var colors: Array = [
		Color(1, 0, 0, 0.3), Color(0, 1, 0, 0.3), Color(0, 0, 1, 0.3),
		Color(1, 1, 0, 0.3), Color(1, 0, 1, 0.3), Color(0, 1, 1, 0.3),
	]
	for i in range(block_bounds.size()):
		var bounds: Rect2 = block_bounds[i]
		var col: Color = colors[i % colors.size()]
		draw_rect(Rect2(bounds.position.x, bounds.position.y, bounds.size.x, 2), col.lightened(0.3))
		draw_rect(Rect2(bounds.position.x, bounds.end.y - 2, bounds.size.x, 2), col.lightened(0.3))
		var label_pos := Vector2(4, bounds.position.y + 12)
		draw_string(ThemeDB.fallback_font, label_pos, "B" + str(i), HORIZONTAL_ALIGNMENT_LEFT, -1, 10, col.lightened(0.5))

	for anchor in event_anchors:
		var pos: Vector2 = anchor["position"]
		draw_circle(pos, 6, Color(1, 0.8, 0, 0.7))
		draw_string(ThemeDB.fallback_font, pos + Vector2(8, 4), str(anchor.get("payload", "?")), HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Color(1, 0.8, 0))

	if portal_pos != Vector2.ZERO:
		draw_circle(portal_pos, 8, Color(0, 1, 0.5, 0.8))
		draw_string(ThemeDB.fallback_font, portal_pos + Vector2(10, 4), "PORTAL", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Color(0, 1, 0.5))
"""
