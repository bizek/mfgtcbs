extends Node2D

## MainArena — Root scene. Wires all systems together and manages run lifecycle.
## Uses CombatOrchestrator for engine subsystem management (damage pipeline,
## status effects, projectiles, VFX, displacement, combat feedback).
## Extraction logic is delegated to handler classes in scripts/extraction/.

const ARENA_HALF_W: float = 800.0
const ARENA_HALF_H: float = 600.0

## Run-start walk-out (_run_entrance_intro). ENTRANCE_WALK clears the thickest painted wall band
## below its opening (the crypt's, ~20px under its doorway's centre); the inset is where the walk
## starts when the entry block has no painted opening.
const ENTRANCE_WALK: float = 36.0
const ENTRANCE_TOP_EDGE_INSET: float = 12.0

const LootDropScene      = preload("res://scenes/pickups/loot_drop.tscn")
const WeaponPickupScript = preload("res://scripts/pickups/weapon_pickup.gd")
const ModPickupScript    = preload("res://scripts/pickups/mod_pickup.gd")

## True once _ready() has built the level and placed the player. SceneTransition holds its black
## veil until then: the descent assembles its blocks across several awaited frames, and the veil
## used to lift after a fixed two frames — mid-build, with the player not yet at the spawn.
signal scene_ready
var is_scene_ready: bool = false

## Engine orchestrator — owns all combat subsystems
var orchestrator: CombatOrchestrator = null

@onready var player: CharacterBody2D = $Player
@onready var hud: CanvasLayer = $HUD
@onready var level_up_screen: CanvasLayer = $LevelUpScreen
@onready var game_over_screen: CanvasLayer = $GameOverScreen
@onready var extraction_success_screen: CanvasLayer = $ExtractionSuccessScreen
@onready var arena_floor: TextureRect = $ArenaFloor

## Extraction handlers
var _timed: TimedExtraction = null
## Descent's early exit. Lives only for the length of one extraction window.
## Instantiated via preload rather than its class_name (same pattern as RunReportManager below):
## a global class is only resolvable once the editor has rescanned, which makes a freshly added
## script unloadable until Godot restarts. Typed as Node2D so this file has no load-order
## dependency on the new class registering.
const GatewayScript := preload("res://scripts/extraction/gateway_extraction.gd")
var _gateway: Node2D = null
## Inset from the block's side wall, and how far to walk the probe inward looking for standable
## ground. Blocks are 648 wide, so 24px in from the edge is inside the room, not in the wall.
const GATEWAY_EDGE_MARGIN: float = 24.0
const GATEWAY_PROBE_STEPS: Array[float] = [0.0, 16.0, 32.0, 48.0, 72.0, 100.0, 140.0]
## Furthest the gateway may open from the player. A block is 648px wide and the viewport is 640,
## so "the side of the block" can be further away than the player can SEE — measured in a live
## descent, a player at x=316 got a gateway at x=624, putting it 12px from the screen edge. You
## cannot dash to something you cannot see. 230 keeps the whole dome (58px radius) comfortably
## on screen while still being most of a screen's width of open ground to cross.
const GATEWAY_MAX_DASH: float = 230.0
var _guarded: GuardedExtraction = null
var _locked: LockedExtraction = null
var _sacrifice: SacrificeExtraction = null

var arena_generator: ArenaGenerator = null
var _camera: Camera2D = null
var _active_channeling_type: String = ""
var _debug_all_extractions_active: bool = false

## ── Game-feel: hit-stop / screen shake tuning (each independently toggleable) ──
const HITSTOP_ENABLED: bool = true
const SHAKE_ENABLED: bool = true
const HITSTOP_TIME_SCALE: float = 0.0       ## true freeze; nothing in the codebase divides by delta
const HITSTOP_CRIT_FRAMES: int = 2          ## player crit
const HITSTOP_ELITE_KILL_FRAMES: int = 3    ## elite kill
const HITSTOP_BOSS_KILL_FRAMES: int = 4     ## miniboss/final-boss kill
const HITSTOP_FINISHER_FRAMES: int = 6      ## combo finisher landing — strongest in the game (design-audit D6)
## Rationing (2026-07-29). A stop that fires constantly stops reading as impact and starts reading
## as stutter — and hitstop here is a TRUE world freeze, so it is the most expensive feedback the
## game spends. Every kit's light chain marks node 2 is_finisher and loops back to node 0, so
## sustained mashing asked for a 6-frame (100 ms) freeze roughly every 0.66 s at the 0.22 s tap
## cadence: ~15% of combat time stopped dead, on top of a 2-frame stop on most crits.
## The fix is frequency, not magnitude — a finisher that lands after a lull still gets its full
## weight; it's the machine-gun repeats that get trimmed. A request bigger than the one that just
## fired is always let through at full (a boss kill right after a crit is a bigger moment, not a
## repeat). Timed in REAL seconds on purpose: this rations what the player's eye sees, and hitstop
## duration is itself real-time (its timer ignores time_scale).
const HITSTOP_MIN_INTERVAL_SEC: float = 0.25   ## below this, a non-bigger repeat is dropped entirely
const HITSTOP_REFRACTORY_SEC: float = 1.2      ## below this, a non-bigger repeat is capped
const HITSTOP_REPEAT_FRAMES: int = 2           ## what a capped repeat is worth
var _hitstop_locks: int = 0
var _last_hitstop_sec: float = -999.0
var _last_hitstop_frames: int = 0
## Ambient time scale hit-stop returns to (1.0 normally; the training room's slow-mo sets it).
var base_time_scale: float = 1.0

const SHAKE_SMALL_INTENSITY: float = 2.0    ## player takes damage
const SHAKE_SMALL_DURATION: float = 0.10
const SHAKE_MEDIUM_INTENSITY: float = 6.0   ## AoE/explosive kill
const SHAKE_MEDIUM_DURATION: float = 0.18
const SHAKE_LARGE_INTENSITY: float = 10.0   ## boss telegraph impact
const SHAKE_LARGE_DURATION: float = 0.30
const SHAKE_FINISHER_INTENSITY: float = 14.0 ## combo finisher landing
const SHAKE_FINISHER_DURATION: float = 0.35
const SHAKE_MAX_INTENSITY: float = 14.0     ## hard cap — chained explosions can't compound past this
var _active_shake_intensity: float = 0.0
var _shake_tween: Tween = null

## Extraction fanfare — must fit inside GameManager.EXTRACTION_FANFARE_DELAY
const EXTRACTION_FLASH_DURATION: float = 0.30
const EXTRACTION_ZOOM_IN_DURATION: float = 0.14
const EXTRACTION_ZOOM_OUT_DURATION: float = 0.22
const EXTRACTION_ZOOM_PUNCH: float = 1.10

## LDtk mode — set when use_ldtk_level_1 flag is active
var _using_ldtk: bool = false
var _using_descent: bool = false
var _ldtk_loader: LdtkLoader = null
var _ldtk_director: LdtkLevelDirector = null
var _ldtk_exit: LdtkExitZone = null
var _block_manager: BlockManager = null
## The same object as _block_manager when the level is one map of rooms; null on a stack of blocks.
const RoomMapScript := preload("res://scripts/systems/room_map.gd")
var _room_map: RoomMapScript = null
const RoomDirectorScript := preload("res://scripts/systems/room_director.gd")
var _rooms: RoomDirectorScript = null   ## a run on a room map: gates, chests, whose turn it is
var _depth_tracker: DepthTracker = null
## Unit Editor (F12, debug mode). Its own OS window; hidden rather than freed on close.
var _unit_editor: Window = null
var _event_spawn_manager: EventSpawnManager = null
var _depth_canvas_mod: CanvasModulate = null

## Descent climax — boss gate at the Portal block
var _portal_block_index: int = -1
var _descent_boss_spawn_pos: Vector2 = Vector2.ZERO
var _descent_boss_spawned: bool = false

## Descent miniboss — ambush at the halfway depth milestone, or waiting in its own room on a room map
var _descent_miniboss_spawned: bool = false
## The live miniboss, held so its death can be recognised (it earns the middle payout rung).
var _descent_miniboss: Node2D = null


func _ready() -> void:
	## Combat is manual cursor aim — swap the menu pointer for the reticle.
	GameCursor.use_aim()

	# Build engine status effect definitions
	StatusFactory.build_all()

	# Create engine orchestrator
	orchestrator = CombatOrchestrator.new()
	orchestrator.name = "CombatOrchestrator"
	add_child(orchestrator)

	# Register player with engine
	orchestrator.register_player(player)

	# Assign enemy scenes to EnemySpawnManager
	EnemySpawnManager.fodder_scene   = preload("res://scenes/enemies/fodder.tscn")
	EnemySpawnManager.swarmer_scene  = preload("res://scenes/enemies/swarmer.tscn")
	EnemySpawnManager.brute_scene    = preload("res://scenes/enemies/brute.tscn")
	EnemySpawnManager.caster_scene   = preload("res://scenes/enemies/caster.tscn")
	EnemySpawnManager.carrier_scene  = preload("res://scenes/enemies/carrier.tscn")
	EnemySpawnManager.stalker_scene  = preload("res://scenes/enemies/stalker.tscn")
	EnemySpawnManager.herald_scene   = preload("res://scenes/enemies/herald.tscn")
	EnemySpawnManager.guardian_scene = preload("res://scenes/enemies/guardian.tscn")

	# Configure level-specific spawn pool (must happen before start_spawning)
	EnemySpawnManager.configure_level(GameManager.current_level)

	# Camera
	_camera = Camera2D.new()
	_camera.zoom = Vector2(1, 1)
	_camera.position_smoothing_enabled = false
	_camera.limit_left = int(-ARENA_HALF_W)
	_camera.limit_right = int(ARENA_HALF_W)
	_camera.limit_top = int(-ARENA_HALF_H)
	_camera.limit_bottom = int(ARENA_HALF_H)
	player.add_child(_camera)

	# Listen to EventBus for loot drops and screen shake (replaces old CombatManager signals)
	EventBus.on_kill.connect(_on_entity_killed)
	EventBus.on_crit.connect(_on_player_crit)
	EventBus.on_hit_dealt.connect(_on_hit_dealt_for_feel)
	EventBus.on_finisher_hit.connect(_on_finisher_hit)

	# Wire UI to player
	hud.setup(player)
	level_up_screen.setup(player)
	var tree_panel := preload("res://scripts/ui/passive_tree_debug_panel.gd").new()
	add_child(tree_panel)
	tree_panel.setup(player)

	# Instability aura VFX — child of player so it follows movement
	var aura_script = load("res://scripts/entities/instability_aura.gd")
	if aura_script:
		var aura := Node2D.new()
		aura.set_script(aura_script)
		player.add_child(aura)

	# Extraction signals
	GameManager.extraction_window_opened.connect(_on_extraction_window_opened)
	GameManager.extraction_window_closed.connect(_on_extraction_window_closed)
	ExtractionManager.extraction_complete.connect(_on_any_extraction_complete)
	ExtractionManager.extraction_interrupted.connect(_on_any_extraction_interrupted)
	GameManager.phase_started.connect(_on_phase_advanced)

	# Wall collision layers (used by both paths)
	for wall_name in ["WallTop", "WallBottom", "WallLeft", "WallRight"]:
		var wall := get_node_or_null(wall_name)
		if wall is StaticBody2D:
			wall.collision_layer = LdtkLoader.WALL_COLLISION_LAYER
			wall.collision_mask = 0

	# Level setup — LDtk descent, LDtk single-level, or procedural
	## Training room uses the plain generated arena — a flat, open, predictable box is the point —
	## unless its MAP button put it on a room map (_setup_ldtk_descent builds just the place then).
	## Gated on "does this biome HAVE authored blocks", not on a level number. This read
	## `GameManager.current_level == 1` until 2026-08-12 — the same level-1 assumption that kept
	## 21 authored blocks unreachable, surviving one layer ABOVE the block pool that 3.1a moved
	## into LevelData. The Catacombs shipped complete and silently fell through to the flat arena
	## because of it: correct blocks, correct waves, correct enemies, wrong branch. Found by
	## actually launching a run rather than by checking the data.
	if GameManager.training_mode:
		_using_ldtk = GameManager.training_map_level > 0
	else:
		_using_ldtk = GameManager.debug_mode and GameManager.use_ldtk_level_1 \
				and LevelData.has_blocks(GameManager.current_level)
	_using_descent = _using_ldtk and GameManager.use_descent_mode
	if _using_descent:
		await _setup_ldtk_descent()
	elif _using_ldtk:
		_setup_ldtk_level()
	else:
		_setup_floor()
		arena_generator = ArenaGenerator.new()
		add_child(arena_generator)
		arena_generator.generate(2025)

	## Size the spatial grid and projectile pool to the level just built (all three modes).
	orchestrator.set_world_bounds(_get_level_bounds())

	# Pause menu (ESC)
	var PauseMenuScript := preload("res://scripts/ui/pause_menu.gd")
	var pause_menu: CanvasLayer = PauseMenuScript.new()
	add_child(pause_menu)

	# Insurance panel ([I] key — requires insurance_license Workshop upgrade)
	var InsurancePanelScript := preload("res://scripts/ui/insurance_panel.gd")
	var insurance_panel: CanvasLayer = InsurancePanelScript.new()
	add_child(insurance_panel)

	# Debug panel + entity inspector
	if GameManager.debug_mode:
		var DebugPanelScript := preload("res://scripts/ui/debug_panel.gd")
		var debug_panel: CanvasLayer = DebugPanelScript.new()
		add_child(debug_panel)
		debug_panel.setup(player)
		pause_menu._debug_panel_ref = debug_panel

		var InspectorScript := preload("res://scripts/ui/entity_inspector.gd")
		var entity_inspector: CanvasLayer = InspectorScript.new()
		add_child(entity_inspector)

		## Ben's Animation Lab (F10): trim/retime any anim + re-pin hit frames, saved to
		## data/anim_overrides.json and applied live.
		var AnimLabScript := preload("res://scripts/ui/anim_lab_panel.gd")
		var anim_lab: CanvasLayer = AnimLabScript.new()
		add_child(anim_lab)
		anim_lab.setup(player)

		## Unit Editor (F12): the balance-tuning app. Lives in its own OS window rather than
		## this 640x360 viewport — see the header of unit_editor_window.gd for why. Created
		## hidden; _unhandled_input below opens it, and it hides rather than frees on close
		## so state (selection, search, unsaved edits) survives being toggled.
		var UnitEditorScript := preload("res://scripts/debug/unit_editor/unit_editor_window.gd")
		_unit_editor = UnitEditorScript.new()
		add_child(_unit_editor)
		_unit_editor.setup(player)
		_unit_editor.hide()

	## Run telemetry — ALWAYS on, not debug-gated: it is the data source behind the results
	## screen (damage per ability, damage taken, healing, depth). Signal-driven with no _process,
	## so it costs nothing per frame. Its JSON dump is still debug-only, inside _finalize.
	var ReportManagerScript := preload("res://scripts/systems/run_report_manager.gd")
	var run_report: Node = ReportManagerScript.new()
	run_report.name = "RunReportManager"
	add_child(run_report)
	run_report.setup(player, _depth_tracker)

	# Start run
	GameManager.start_run()

	## Flow field target — with no terrain registered every query falls back
	## to straight-line, so this is safe in all three arena modes.
	orchestrator.flow_field.set_target(player)
	EnemySpawnManager.flow_field = orchestrator.flow_field

	## Training room: no wave spawning, no extraction zones — the training panel owns what
	## exists in the arena (dummies, on-demand packs).
	if GameManager.training_mode:
		if _using_descent:
			_block_manager.register_nav_with(orchestrator.flow_field)
		var TrainingScript := preload("res://scripts/ui/training_panel.gd")
		var training: CanvasLayer = TrainingScript.new()
		add_child(training)
		training.setup(player, self)
		_mark_scene_ready()
		return

	if _using_descent:
		## Descent mode: BlockManager already registered spawn zones. Spawning waits for the
		## entrance walk to hand over control — see _run_entrance_intro.
		var descent_bounds := Rect2(0.0, 0.0, _block_manager.level_width, _block_manager.total_height)
		_block_manager.register_nav_with(orchestrator.flow_field)
		if _room_map != null:
			_shut_rooms()
		_mark_scene_ready()
		_run_entrance_intro(descent_bounds)
		return
	elif _using_ldtk:
		## LDtk mode: extraction zones come from the level, exit zone already wired.
		## Do not call _setup_extraction_zones() — that code assumes ArenaGenerator.
		var ldtk_bounds: Rect2 = Rect2(0.0, 0.0,
				float(_ldtk_loader.get_meta("px_wid", ARENA_HALF_W * 2.0)),
				float(_ldtk_loader.get_meta("px_hei", ARENA_HALF_H * 2.0)))
		EnemySpawnManager.start_spawning(player, ldtk_bounds)
		orchestrator.flow_field.clear_blocks()
		BlockManager.register_loader_nav(orchestrator.flow_field,
				_ldtk_loader as LdtkLoader, _ldtk_loader.position)
		orchestrator.flow_field.finalize()
	else:
		_setup_extraction_zones()
		var bounds := Rect2(-ARENA_HALF_W, -ARENA_HALF_H, ARENA_HALF_W * 2.0, ARENA_HALF_H * 2.0)
		EnemySpawnManager.start_spawning(player, bounds)
	_mark_scene_ready()


func _mark_scene_ready() -> void:
	is_scene_ready = true
	scene_ready.emit()


## Run start in descent: the player walks out of the opening painted into the entry block's top
## wall, then gets control, and only then does the wave spawner start its grace timer — the run's
## hostile clock begins when the player can act, not while they are still in the dark.
##
## The opening is the block's own art, located by the Marker (tag Cinematic, id "entrance") placed
## on it in LDtk — so the walk always lines up with what is painted. An entry block without one
## (the Threshold's is open void at the top) walks out of the top edge above the spawn instead.
func _run_entrance_intro(spawn_bounds: Rect2) -> void:
	var spawn: Vector2 = player.global_position   ## BlockManager's entry-block spawn
	var from: Vector2 = _block_manager.get_entrance_position()
	if is_nan(from.x):
		var level_top: float = _block_manager.block_bounds[0].position.y \
				if not _block_manager.block_bounds.is_empty() else 0.0
		from = Vector2(spawn.x, level_top + ENTRANCE_TOP_EDGE_INSET)
	player.play_entrance_intro(from, _entrance_exit(from, spawn))
	await player.entrance_intro_finished
	if not is_instance_valid(player) or not player.is_alive:
		return
	EnemySpawnManager.start_spawning(player, spawn_bounds)


## Straight down from the opening to the first open floor at least ENTRANCE_WALK below it.
## Falls back to the loader's spawn, which is known-good floor: control is never handed over
## inside a wall.
func _entrance_exit(from: Vector2, fallback: Vector2) -> Vector2:
	var ff: FlowField = orchestrator.flow_field
	var exit: Vector2 = from + Vector2(0.0, ENTRANCE_WALK)
	for _step in 12:
		if ff.is_walkable(exit):
			return exit
		exit.y += FlowField.NAV_CELL
	return fallback


func _process(delta: float) -> void:
	if GameManager.current_state != GameManager.GameState.RUN_ACTIVE:
		return
	if not is_instance_valid(player):
		return

	# Register any new enemies with the orchestrator
	_register_new_enemies()

	# Tick engine orchestrator (rebuilds grid, ticks components, processes ground zones)
	orchestrator.tick(delta)

	var ppos: Vector2 = player.global_position

	# Tick guarded extraction
	if _guarded:
		_guarded.tick(delta, ppos)

	# Extraction proximity checks
	if _sacrifice == null or not _sacrifice.is_ui_open():
		_check_extraction_zones(ppos)

	# Depth atmosphere — lerp world modulate darker as player descends
	if _depth_tracker != null:
		var t: float = _depth_tracker.depth_progress
		GameManager.set_descent_depth(t)
		if _depth_canvas_mod != null:
			_depth_canvas_mod.color = Color(
				lerpf(1.0, 0.30, t),
				lerpf(1.0, 0.25, t),
				lerpf(1.0, 0.40, t))


func _register_new_enemies() -> void:
	## Register enemies that haven't been registered with the orchestrator yet.
	## Enemies self-add to the "enemies" group in _ready().
	for enemy in get_tree().get_nodes_in_group("enemies"):
		if not is_instance_valid(enemy):
			continue
		if enemy.get("combat_manager") == null or enemy.combat_manager == null:
			orchestrator.register_enemy(enemy)


# ═══════════════════════════════════════════════════════════════════════════════
# EXTRACTION ZONE SETUP & PROXIMITY
# ═══════════════════════════════════════════════════════════════════════════════

func _setup_ldtk_level() -> void:
	## Load Level_0 from the Caves biome LDtk project and wire all subsystems.
	const LDTK_PATH: String = "res://assets/Maps/Levels/Level 1 - Caves.ldtk"
	const LEVEL_ID: String = "Level_0"

	_ldtk_loader = LdtkLoader.new()
	_ldtk_loader.name = "LdtkLoader"
	add_child(_ldtk_loader)

	var result: Dictionary = _ldtk_loader.load_level(LDTK_PATH, LEVEL_ID)
	if not result.ok:
		push_error("[MainArena] LDtk load failed: " + str(result.errors))
		## Fall back to ArenaGenerator so the game is still runnable.
		_using_ldtk = false
		_setup_floor()
		arena_generator = ArenaGenerator.new()
		add_child(arena_generator)
		arena_generator.generate(2025)
		return

	for w in result.warnings:
		push_warning("[MainArena/LDtk] " + w)

	## Store level dimensions for start_spawning bounds (read via meta in _ready tail).
	_ldtk_loader.set_meta("px_wid", result.pxWid)
	_ldtk_loader.set_meta("px_hei", result.pxHei)

	## Hide the old tiled ArenaFloor — LDtk tile layers provide the floor now.
	if arena_floor:
		arena_floor.visible = false

	## Hide arena border ColorRects (visual overlays, not the physics walls).
	for border_name: String in ["ArenaBorderTop", "ArenaBorderBottom", "ArenaBorderLeft", "ArenaBorderRight"]:
		var border := get_node_or_null(border_name)
		if border != null:
			border.visible = false

	## Disable old boundary physics walls — LDtk collision tiles replace them.
	for wall_name: String in ["WallTop", "WallBottom", "WallLeft", "WallRight"]:
		var wall := get_node_or_null(wall_name)
		if wall is StaticBody2D:
			(wall as StaticBody2D).collision_layer = 0

	## Move player to the level-authored spawn point.
	if not is_nan(result.player_spawn_pos.x):
		player.global_position = result.player_spawn_pos

	## Camera limits: level strip instead of the fixed ±800×±600.
	if _camera != null:
		_camera.limit_left   = 0
		_camera.limit_right  = result.pxWid
		_camera.limit_top    = 0
		_camera.limit_bottom = result.pxHei

	## Register LDtk spawn zones with EnemySpawnManager.
	EnemySpawnManager.clear_spawn_zones()
	for sz in result.spawn_zones:
		EnemySpawnManager.register_spawn_zone(
			sz.rect,
			sz.phase,
			sz.density,
			sz.enemy_pool_override,
			sz.min_distance_from_player
		)

	## LevelDirector — PreBoss kill quota, boss-seal, exit-unlock signals.
	_ldtk_director = LdtkLevelDirector.new()
	_ldtk_director.name = "LdtkLevelDirector"
	add_child(_ldtk_director)
	_ldtk_director.boss_should_spawn.connect(_on_ldtk_boss_should_spawn)
	_ldtk_director.exit_should_unlock.connect(_on_ldtk_exit_should_unlock)
	_ldtk_director.activate(result.regions, result.boss_id, result.boss_spawn_pos, player)

	## Exit zone — proximity channeling trigger for the LevelExit point.
	if not is_nan(result.level_exit_pos.x):
		_ldtk_exit = LdtkExitZone.new()
		_ldtk_exit.name = "LdtkExitZone"
		add_child(_ldtk_exit)
		## boss_id == "" → unlocks immediately (boss-less level).
		_ldtk_exit.setup(result.level_exit_pos, result.boss_id == "")


func _setup_ldtk_descent() -> void:
	## Build the current level's descent: its stack of blocks, or its room map when one was asked for.
	## Stack sequence: [Entry] + [N shuffled inner] + [Portal]. Entry and Portal are fixed;
	## inner slots shuffle from the pool, with the Merchant placed at merchant_depth.
	##
	## The block list lives in LevelData beside the biome's waves, NOT here. It was
	## hardcoded in this function until 2026-08-09, which is the reason 21 finished
	## blocks for two other biomes were unreachable: they are registered in the same
	## LDtk project and nothing could name them.
	const LDTK_PATH: String = "res://assets/Maps/Levels/Level 1 - Caves.ldtk"

	var level_id: int = GameManager.training_map_level if GameManager.training_mode \
			else GameManager.current_level
	if not LevelData.has_blocks(level_id):
		## No authored blocks for this biome. Fall back rather than building a stack of
		## bookends with nothing between them — an empty pool is not an error the
		## BlockManager can see, so it has to be caught here.
		push_warning("[MainArena] Level %d (%s) has no descent blocks — falling back to the flat arena."
			% [level_id, LevelData.get_level_name(level_id)])
		_using_descent = false
		_using_ldtk = false
		_setup_floor()
		arena_generator = ArenaGenerator.new()
		add_child(arena_generator)
		arena_generator.generate(2025)
		return

	var room_cfg: Dictionary = {}
	if GameManager.use_room_map or GameManager.training_mode:
		room_cfg = LevelData.get_room_map(level_id)

	var result: Dictionary = {}
	if room_cfg.is_empty():
		var cfg: Dictionary = LevelData.get_blocks(level_id)
		var normal_block_ids: Array[String] = []
		for id: String in cfg.get("pool", []):
			normal_block_ids.append(id)

		_block_manager = BlockManager.new()
		_block_manager.name = "BlockManager"
		_block_manager.crowd_scale = float(cfg.get("crowd_scale", 1.0))
		add_child(_block_manager)

		result = await _block_manager.build_descent(
			LDTK_PATH, int(cfg.get("count", 10)), normal_block_ids,
			str(cfg.get("entry", "")), str(cfg.get("portal", "")),
			str(cfg.get("merchant", "")), float(cfg.get("merchant_depth", 0.5)))
	else:
		_room_map = RoomMapScript.new()
		_room_map.name = "BlockManager"
		_room_map.crowd_scale = float(room_cfg.get("crowd_scale", 1.0))
		_block_manager = _room_map
		add_child(_room_map)
		result = _room_map.build_map(LDTK_PATH, _pick_room_layout(level_id, str(room_cfg.layouts)))

	if not result.ok:
		push_error("[MainArena] Descent build failed: %s" % str(result.errors))
		_using_descent = false
		_using_ldtk = false
		_setup_floor()
		arena_generator = ArenaGenerator.new()
		add_child(arena_generator)
		arena_generator.generate(2025)
		return

	for w: String in result.warnings:
		push_warning("[MainArena/Descent] %s" % w)

	## Hide arena floor and borders — blocks provide the visuals.
	if arena_floor:
		arena_floor.visible = false
	for border_name: String in ["ArenaBorderTop", "ArenaBorderBottom", "ArenaBorderLeft", "ArenaBorderRight"]:
		var border := get_node_or_null(border_name)
		if border != null:
			border.visible = false
	for wall_name: String in ["WallTop", "WallBottom", "WallLeft", "WallRight"]:
		var wall := get_node_or_null(wall_name)
		if wall is StaticBody2D:
			(wall as StaticBody2D).collision_layer = 0

	## Player spawn
	player.global_position = result.player_spawn

	## Camera limits for the full descent
	if _camera != null:
		_camera.limit_left = 0
		_camera.limit_right = int(result.level_width)
		_camera.limit_top = 0
		_camera.limit_bottom = int(result.total_height)

	if not GameManager.training_mode:
		_setup_descent_run(result)


## A layout the player has not had yet. In the Training Room, the one its LAYOUT row stands on.
func _pick_room_layout(level_id: int, path: String) -> Dictionary:
	var layouts: Array = RoomMapScript.read_layouts(path)
	if layouts.is_empty():
		return {}
	if not GameManager.training_mode:
		GameManager.room_layout = ProgressionManager.next_room_layout(level_id, layouts.size())
	GameManager.room_layout = posmod(GameManager.room_layout, layouts.size())
	return layouts[GameManager.room_layout]


## What turns the place into a run: spawn zones, the exit and its boss, depth, events, atmosphere.
func _setup_descent_run(result: Dictionary) -> void:
	## Register spawn zones with EnemySpawnManager
	_block_manager.register_spawn_zones_with(EnemySpawnManager)

	## Exit zone at the portal position (bottom of descent).
	## Locked until the descent boss is defeated — reaching the Portal block
	## triggers the boss, and its death unlocks extraction (hard gate).
	_ldtk_exit = LdtkExitZone.new()
	_ldtk_exit.name = "LdtkExitZone"
	add_child(_ldtk_exit)
	_ldtk_exit.setup(result.portal_pos, false)

	## Boss climax — spawn The Heart of the Deep when the player reaches the
	## Portal block (last block). The boss spawns in the block above the exit so
	## the player has the descent column above as dodge room for its nova.
	_portal_block_index = int(result.block_count) - 1
	if not _block_manager.block_bounds.is_empty() and _portal_block_index >= 0:
		var portal_bounds: Rect2 = _block_manager.block_bounds[_portal_block_index]
		_descent_boss_spawn_pos = portal_bounds.position + portal_bounds.size * Vector2(0.5, 0.4)
	_descent_boss_spawned = false
	GameManager.final_boss_defeated.connect(_on_descent_boss_defeated)

	## Depth tracker — reads block bounds, drives HUD depth meter
	_depth_tracker = DepthTracker.new()
	_depth_tracker.name = "DepthTracker"
	add_child(_depth_tracker)
	_depth_tracker.setup(_block_manager, player)
	_depth_tracker.block_entered.connect(_on_descent_block_entered)
	_depth_tracker.depth_milestone_reached.connect(_on_descent_depth_milestone)
	hud.setup_depth_tracker(_depth_tracker)

	## Event spawn manager — places Merchant and SummonAltar at block anchors
	_event_spawn_manager = EventSpawnManager.new()
	_event_spawn_manager.name = "EventSpawnManager"
	add_child(_event_spawn_manager)
	_event_spawn_manager.setup(_block_manager, player, self)
	hud.set_depth_event_ticks(_event_spawn_manager.get_event_depths())
	if _room_map != null:
		_stock_vaults()

	## Depth atmosphere — world darkens as player descends (CanvasLayer HUD is unaffected).
	_depth_canvas_mod = CanvasModulate.new()
	_depth_canvas_mod.name = "DepthCanvasModulate"
	_depth_canvas_mod.color = Color(1.0, 1.0, 1.0)
	add_child(_depth_canvas_mod)


## A map of rooms is played in order: gates between the rooms, a chest in each. Needs the path grid.
func _shut_rooms() -> void:
	var level: int = GameManager.current_level
	var miniboss: EnemyDefinition = EnemyRegistry.get_def(LevelData.get_miniboss_id(level))
	_rooms = RoomDirectorScript.new()
	_rooms.name = "RoomDirector"
	add_child(_rooms)
	_rooms.setup(_room_map, LevelData.get_room_map(level), orchestrator.flow_field, player, miniboss.enemy_name)
	_rooms.room_beaten.connect(_on_room_beaten)
	_rooms.chest_opened.connect(level_up_screen.open_chest)


func _on_room_beaten(gates_opened: int) -> void:
	hud.flash_text("THE GATES OPEN" if gates_opened > 0 else "ROOM CLEARED", Color(1.0, 0.88, 0.5), 1.6)
	AudioManager.play_ui("sfx_room_beaten")
	_shake_camera(SHAKE_MEDIUM_INTENSITY, SHAKE_MEDIUM_DURATION)


func _on_ldtk_boss_should_spawn(boss_id: String, spawn_pos: Vector2) -> void:
	## Fired by LdtkLevelDirector when the PreBoss kill quota is met.
	## Descent boss spawning uses a separate path (_on_descent_block_entered).
	if EnemyRegistry.get_def(boss_id) == null:
		push_warning("[MainArena] boss_should_spawn: unknown boss_id '%s' — no boss spawned" % boss_id)
		return
	var bounds: Rect2 = _get_level_bounds()
	var clamped_pos := Vector2(
		clampf(spawn_pos.x, bounds.position.x, bounds.end.x),
		clampf(spawn_pos.y, bounds.position.y, bounds.end.y))
	if clamped_pos.distance_to(spawn_pos) > 1.0:
		push_warning("[MainArena] boss_should_spawn: spawn_pos %s outside level bounds — clamped to %s" \
				% [spawn_pos, clamped_pos])
	_boss_intro_beat(boss_id, clamped_pos)
	EnemySpawnManager.spawn_named_boss_at(boss_id, clamped_pos)


## Boss intro beat: camera nudge toward the spawn point + a 3×-scaled name banner (reuses
## HUD's existing flash_text, the same machinery as the final-boss "BOSS INCOMING" flash).
## No spawn-suppression window — EnemySpawnManager has no trivially-reachable pause toggle
## (would need real spawn-manager surgery; skipped per task scope).
func _boss_intro_beat(boss_id: String, spawn_pos: Vector2) -> void:
	var def: EnemyDefinition = EnemyRegistry.get_def(boss_id)
	var display_name: String = def.enemy_name if def and def.enemy_name != "" else boss_id.capitalize()
	if hud and hud.has_method("flash_text"):
		hud.flash_text("BOSS INCOMING - %s" % display_name.to_upper(), Color(1.0, 0.3, 0.25), 1.8)
	if _camera != null and is_instance_valid(_camera) and is_instance_valid(player):
		var dir: Vector2 = spawn_pos - player.global_position
		dir = dir.normalized() if dir.length() > 1.0 else Vector2.ZERO
		var nudge: Vector2 = dir * 14.0
		var nt := create_tween()
		nt.tween_property(_camera, "offset", nudge, 0.25).set_trans(Tween.TRANS_SINE)
		nt.tween_property(_camera, "offset", Vector2.ZERO, 0.35).set_trans(Tween.TRANS_SINE)
	_shake_camera(SHAKE_LARGE_INTENSITY * 0.6, 0.2)


func _get_level_bounds() -> Rect2:
	## Return the playable world rect for the current mode so spawn-position validation
	## uses actual level dimensions rather than the default ±800×±600 arena.
	## Keyed on the mode flags, not on which objects exist: a failed descent build leaves
	## _block_manager allocated while falling back to the flat arena.
	if _using_descent and _block_manager != null:
		return Rect2(0.0, 0.0, _block_manager.level_width, _block_manager.total_height)
	if _using_ldtk and _ldtk_loader != null:
		return Rect2(0.0, 0.0,
			float(_ldtk_loader.get_meta("px_wid", ARENA_HALF_W * 2.0)),
			float(_ldtk_loader.get_meta("px_hei", ARENA_HALF_H * 2.0)))
	return Rect2(-ARENA_HALF_W, -ARENA_HALF_H, ARENA_HALF_W * 2.0, ARENA_HALF_H * 2.0)


func _on_ldtk_exit_should_unlock() -> void:
	if _ldtk_exit != null:
		_ldtk_exit.unlock()


func _on_descent_block_entered(block_index: int) -> void:
	if _rooms != null:
		_rooms.enter(block_index)   ## first: it sets the phase the bosses are scaled by
	if _room_map != null and block_index == _room_map.miniboss_section:
		_spawn_descent_miniboss(_room_map.miniboss_pos)
	## Trigger the descent boss the first time the player reaches the Portal block.
	if _descent_boss_spawned:
		return
	if block_index < _portal_block_index:
		return
	_descent_boss_spawned = true
	EnemySpawnManager.spawn_final_boss_at(_descent_boss_spawn_pos)


func _on_descent_depth_milestone(percent: float) -> void:
	## Ambush the player with the Warped Colossus at the halfway depth mark —
	## replaces the old wall-clock Phase-3 trigger, which fired regardless of
	## how far the player had actually descended. Spawns just ahead of the
	## player (deeper into the descent column) instead of a descent-bounds edge.
	## A room map gives the miniboss a room of its own instead (_on_descent_block_entered).
	if _room_map != null or not is_equal_approx(percent, 0.5):
		return
	var bounds: Rect2 = _get_level_bounds()
	var spawn_pos := Vector2(player.global_position.x, player.global_position.y + 200.0)
	spawn_pos.x = clampf(spawn_pos.x, bounds.position.x + 20.0, bounds.end.x - 20.0)
	spawn_pos.y = clampf(spawn_pos.y, bounds.position.y + 20.0, bounds.end.y - 20.0)
	_spawn_descent_miniboss(spawn_pos)


func _spawn_descent_miniboss(spawn_pos: Vector2) -> void:
	if _descent_miniboss_spawned:
		return
	_descent_miniboss_spawned = true
	_boss_intro_beat(LevelData.get_miniboss_id(GameManager.current_level), spawn_pos)
	## Held so its death can be recognised — killing it is the middle rung of the payout curve
	## and earns a gateway that does not expire. See _on_entity_died_for_miniboss.
	_descent_miniboss = EnemySpawnManager.spawn_miniboss_at(spawn_pos)
	if _descent_miniboss != null and not EventBus.on_death.is_connected(_on_entity_died_for_miniboss):
		EventBus.on_death.connect(_on_entity_died_for_miniboss)


## The miniboss rung (Ben 2026-08-02: "they need an avenue to beating the first mini boss which
## should open an extraction possibilty"). Its death opens a gateway that ignores the extraction
## window — the free window gateway is a bus you catch or miss, this one you earned and it waits.
func _on_entity_died_for_miniboss(entity: Variant) -> void:
	if _descent_miniboss == null or entity != _descent_miniboss:
		return
	_descent_miniboss = null
	if EventBus.on_death.is_connected(_on_entity_died_for_miniboss):
		EventBus.on_death.disconnect(_on_entity_died_for_miniboss)
	## Replace any window gateway currently open — the earned one is strictly better.
	## Freed OUTRIGHT rather than played out through close_gateway(): that is a ~1.3s animation,
	## and during it the old node still holds the name "GatewayExtraction", so the replacement
	## gets auto-renamed by Godot and every lookup by name finds the corpse instead.
	if _gateway != null and is_instance_valid(_gateway):
		## remove_child BEFORE freeing: queue_free() defers removal to end of frame, so the old
		## node still owns the name "GatewayExtraction" when the replacement is added and Godot
		## silently auto-names the new one. Detaching first hands the name straight back.
		remove_child(_gateway)
		_gateway.queue_free()
		_gateway = null
	_open_gateway("miniboss", true)
	if _rooms != null:
		_rooms.beat(_room_map.miniboss_section)


func _on_descent_boss_defeated() -> void:
	## Boss death unlocks the portal extraction (hard gate cleared).
	if _ldtk_exit != null:
		_ldtk_exit.unlock()


func _setup_extraction_zones() -> void:
	var phase: int = GameManager.phase_number
	if arena_generator == null:
		return

	_guarded = GuardedExtraction.new()
	_guarded.build_zone(arena_generator.get_guarded_position())
	_guarded.guardian_health_updated.connect(
		func(hp: float, max_hp: float, show: bool):
			GameManager.guardian_state_changed.emit(hp, max_hp, show))
	add_child(_guarded)

	_locked = LockedExtraction.new()
	_locked.build_zone(arena_generator.get_locked_position())
	add_child(_locked)

	_sacrifice = SacrificeExtraction.new()
	_sacrifice.build_zone(arena_generator.get_sacrifice_position())
	add_child(_sacrifice)

	if phase >= 3 or _debug_all_extractions_active:
		_guarded.activate()
	if phase >= 2 or _debug_all_extractions_active:
		_sacrifice.activate_label()

	if ProgressionManager.has_extraction_intel():
		_timed = TimedExtraction.new()
		_timed.spawn_ghost(arena_generator.get_extraction_position())
		add_child(_timed)


func _check_extraction_zones(ppos: Vector2) -> void:
	if _timed != null and is_instance_valid(_timed) and _timed.is_window_open():
		if _active_channeling_type == "" and _timed.try_start_channel(ppos):
			_active_channeling_type = "timed"
			return
		elif _active_channeling_type == "timed" and not _timed.check_proximity(ppos):
			_timed.try_interrupt_channel(ppos)
			_active_channeling_type = ""
		if _timed.check_proximity(ppos):
			return

	if _guarded != null and _guarded.state == "active":
		if _active_channeling_type == "" and _guarded.try_start_channel(ppos):
			_active_channeling_type = "guarded"
			return
		elif _active_channeling_type == "guarded" and not _guarded.check_proximity(ppos):
			_guarded.try_interrupt_channel(ppos)
			_active_channeling_type = ""
		if _guarded.check_proximity(ppos):
			return

	var locked_phase_ok: bool = GameManager.phase_number >= 3 or _debug_all_extractions_active
	if _locked != null and locked_phase_ok:
		if _active_channeling_type == "" and _locked.try_start_channel(ppos):
			_active_channeling_type = "locked"
			return
		elif _active_channeling_type == "locked" and not _locked.check_proximity(ppos):
			_locked.try_interrupt_channel(ppos)
			_active_channeling_type = ""

	var sacrifice_ok: bool = GameManager.phase_number >= 2 or _debug_all_extractions_active
	if _sacrifice != null and sacrifice_ok:
		_sacrifice.try_open_ui(ppos)


# ═══════════════════════════════════════════════════════════════════════════════
# EXTRACTION SIGNAL HANDLERS
# ═══════════════════════════════════════════════════════════════════════════════

func _on_any_extraction_complete() -> void:
	if _locked:
		_locked.on_extraction_complete()
	_active_channeling_type = ""
	ExtractionManager.channel_duration = 4.0
	_extraction_fanfare()

func _on_any_extraction_interrupted() -> void:
	if _locked:
		_locked.on_extraction_interrupted()
	_active_channeling_type = ""
	ExtractionManager.channel_duration = 4.0

func _on_extraction_window_opened() -> void:
	if _using_descent:
		_open_gateway()
		return
	if _using_ldtk:
		return  ## LDtk mode: exit zone handles exit; skip timed-extraction overlay
	if GameManager.phase_number >= GameManager.MAX_PHASES:
		return
	var pos: Vector2 = arena_generator.get_extraction_position() if arena_generator else Vector2.ZERO
	if _timed != null and is_instance_valid(_timed):
		_timed.open_window()
	else:
		_timed = TimedExtraction.new()
		_timed.spawn_zone(pos)
		add_child(_timed)
		_timed.open_window()

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("town_portal"):
		_try_town_portal()
		return
	## F12 toggles the Unit Editor. Not an InputMap action on purpose — it is a dev tool, and
	## the other four (F1/F5/F10/F11) are raw keycodes for the same reason.
	if _unit_editor == null or not (event is InputEventKey):
		return
	var key: InputEventKey = event
	if key.pressed and not key.echo and key.keycode == KEY_F12:
		_unit_editor.toggle()
		get_viewport().set_input_as_handled()


## Spend a bought town portal. The free gateway is a bus — it arrives on the phase clock and you
## catch it or you miss it. This is the one you paid for, so it opens WHEN YOU SAY: at 90% depth,
## mid-miniboss, the moment the run turns. Mechanically it is the same gateway (same dome, same
## dash, same touch-to-leave) opened out of band and made persistent, because a portal you bought
## should not evaporate on a timer you do not control.
##
## Silent when you own none — T is not a key most players will have bound in their head, and
## beeping at someone who never bought one is noise. Every failure that happens WITH a portal in
## hand says why, and none of them consume it.
func _try_town_portal() -> void:
	if not GameManager.player_has_town_portal:
		return
	if GameManager.current_state != GameManager.GameState.RUN_ACTIVE:
		return
	if player == null or not is_instance_valid(player) or not player.is_alive:
		return

	if not _using_descent or _block_manager == null or _block_manager.block_bounds.is_empty():
		_town_portal_refused("NO ANCHOR TO OPEN A PORTAL HERE")
		return
	## Deliberately NOT overridden: the final-boss seal is an existing design statement about the
	## climax being a commitment, and a bought item should not be the thing that quietly repeals it.
	if not GameManager.is_extraction_allowed():
		_town_portal_refused("THE BOSS SEALS THE WAY OUT")
		return
	if _gateway != null and is_instance_valid(_gateway):
		_town_portal_refused("A GATEWAY IS ALREADY OPEN")
		return

	if not GameManager.consume_town_portal():
		return
	AudioManager.play_ui("sfx_ui_purchase")
	_open_gateway("gateway", true)
	if hud and hud.has_method("flash_text"):
		hud.flash_text("TOWN PORTAL OPENED", Color(0.62, 0.78, 1.0), 1.6)


func _town_portal_refused(reason: String) -> void:
	AudioManager.play_ui("sfx_ui_error")
	if hud and hud.has_method("flash_text"):
		hud.flash_text(reason, Color(1.0, 0.45, 0.35), 1.4)


## Descent's early exit: a gateway opens at one side of the block the player is standing in, a
## keeper steps out of it, and a dome holds the horde off the pocket around it. See
## GatewayExtraction — including why descent had no early exit at all before this.
func _open_gateway(payout_type: String = "gateway", persistent: bool = false) -> void:
	if _gateway != null and is_instance_valid(_gateway):
		return  ## already open this window
	if player == null or not is_instance_valid(player):
		return
	if _block_manager == null or _block_manager.block_bounds.is_empty():
		return

	var spot: Dictionary = _pick_gateway_spot()
	if spot.is_empty():
		return
	_gateway = GatewayScript.new()
	_gateway.name = "GatewayExtraction"
	add_child(_gateway)
	_gateway.open_at(spot["pos"], player, orchestrator.spatial_grid, bool(spot["face_left"]),
		payout_type, persistent)


## Choose the far side of the player's CURRENT block, so leaving is a run across the room rather
## than a step. Falls back inward along the row until it finds somewhere actually standable —
## block interiors are hand-painted and the literal edge is usually wall.
func _pick_gateway_spot() -> Dictionary:
	if _room_map != null:
		return _room_map.pick_gateway_spot(
				player.global_position, orchestrator.flow_field, GATEWAY_MAX_DASH)
	var idx: int = _block_manager.get_block_index_at_y(player.global_position.y)
	if idx < 0 or idx >= _block_manager.block_bounds.size():
		return {}
	var bounds: Rect2 = _block_manager.block_bounds[idx]
	var w: float = _block_manager.level_width

	## Far side = a real dash. Player left of centre -> gateway on the right, and vice versa.
	var on_right: bool = player.global_position.x < w * 0.5
	var y: float = clampf(player.global_position.y,
		bounds.position.y + GATEWAY_EDGE_MARGIN,
		bounds.position.y + bounds.size.y - GATEWAY_EDGE_MARGIN)

	## Toward the far side, but never further than the player can see (GATEWAY_MAX_DASH).
	var edge_x: float = (w - GATEWAY_EDGE_MARGIN) if on_right else GATEWAY_EDGE_MARGIN
	var px: float = player.global_position.x
	var target_x: float = clampf(edge_x, px - GATEWAY_MAX_DASH, px + GATEWAY_MAX_DASH)

	var ff = orchestrator.flow_field
	for step in GATEWAY_PROBE_STEPS:
		## Probe back toward the player, since that direction is always inside the block.
		var x: float = (target_x - step) if on_right else (target_x + step)
		var candidate := Vector2(x, y)
		## is_reachable, not just is_walkable: an unreachable pocket behind a wall would be a
		## gateway the player can see and never touch.
		if ff == null or not ff.is_active() or ff.is_reachable(candidate):
			return {"pos": candidate, "face_left": on_right}
	return {}


func _on_extraction_window_closed() -> void:
	if _active_channeling_type == "timed":
		ExtractionManager.interrupt_channel()
		_active_channeling_type = ""
	if _timed != null and is_instance_valid(_timed):
		_timed.close_window()
		_timed = null
	## The miniboss reward gateway is persistent — it outlives the window that happened to be
	## open when it appeared, because it was earned rather than granted.
	if _gateway != null and is_instance_valid(_gateway) and not _gateway.is_persistent:
		_gateway.close_gateway()
		_gateway = null

func _on_phase_advanced(phase: int) -> void:
	if _guarded:
		_guarded.reset_for_new_phase()
	if _guarded and phase >= 1:
		_guarded.activate()
	if _sacrifice and phase >= 2:
		_sacrifice.activate_label()
	if _timed != null and is_instance_valid(_timed):
		_timed.queue_free()
		_timed = null
	_active_channeling_type = ""
	ExtractionManager.channel_duration = 4.0

func debug_activate_all_extractions() -> void:
	_debug_all_extractions_active = true
	if _guarded and _guarded.state == "inactive":
		_guarded.activate()
	if _sacrifice:
		_sacrifice.activate_label()
	if not GameManager.player_has_keystone:
		GameManager.pickup_keystone()


# ═══════════════════════════════════════════════════════════════════════════════
# LOOT DROPS (now driven by EventBus.on_kill)
# ═══════════════════════════════════════════════════════════════════════════════

func _on_entity_killed(killer: Node, victim: Node) -> void:
	if not victim.is_in_group("enemies"):
		return
	## Boss kills get a heavier shake + a few bonus drops so it feels like a payoff.
	var is_elite_kill: bool = victim.get("is_elite") == true
	var is_explosive_kill: bool = victim.get("status_effect_component") \
			and (victim.status_effect_component.has_status("elite_exploding") \
			or victim.status_effect_component.has_status("void_touched"))
	if victim.is_in_group("final_boss"):
		_shake_camera(12.0, 1.0)
		_request_hitstop(HITSTOP_BOSS_KILL_FRAMES)
	elif victim.is_in_group("bosses"):
		_shake_camera(8.0, 0.6)
		_request_hitstop(HITSTOP_BOSS_KILL_FRAMES)
	elif is_explosive_kill:
		_shake_camera(SHAKE_MEDIUM_INTENSITY, SHAKE_MEDIUM_DURATION)
		if is_elite_kill:
			_request_hitstop(HITSTOP_ELITE_KILL_FRAMES)
	elif is_elite_kill:
		_shake_camera(3.0, 0.12)
		_request_hitstop(HITSTOP_ELITE_KILL_FRAMES)
	else:
		_shake_camera(3.0, 0.12)

	var pos: Vector2 = victim.global_position
	var is_elite: bool = victim.get("is_elite") == true
	var phase: int = GameManager.get_effective_phase()

	## Boss reward payouts.
	if victim.is_in_group("final_boss"):
		## Final boss — signature loot explosion (see _award_final_boss_rewards).
		_award_final_boss_rewards(pos)
		return
	elif victim.is_in_group("bosses"):
		## Miniboss — two bonus drops spread in a small arc around the body.
		for i in range(2):
			var ang: float = TAU * float(i) / 2.0 + randf() * 0.4
			var offset := Vector2(cos(ang), sin(ang)) * 24.0
			var rarity: String = LootTables.roll_rarity(clampi(phase + 1, 1, 5))
			if randf() < 0.5:
				_spawn_weapon_drop(pos + offset, rarity)
			else:
				_spawn_mod_drop(pos + offset, rarity)

	## Keystone drop — elite only, independent roll
	if is_elite and not GameManager.player_has_keystone and randf() < LootTables.KEYSTONE_ELITE_CHANCE:
		_spawn_keystone_drop(pos)

	## Loot Find bonus from player modifiers
	var loot_find_mult: float = 1.0
	if is_instance_valid(player) and player.modifier_component:
		loot_find_mult = 1.0 + player.modifier_component.sum_modifiers("loot_find", "bonus")

	## Roll against enemy loot table
	var rates: Dictionary = LootTables.get_drop_table(victim.loot_role)
	var resource_chance: float = rates.get("resource", 0.0) * loot_find_mult
	var weapon_mod_chance: float = rates.get("weapon_mod", 0.0) * loot_find_mult

	var roll: float = randf()
	if roll < weapon_mod_chance:
		## 50/50 weapon vs mod
		var rarity: String = LootTables.roll_rarity(phase)
		if randf() < 0.5:
			_spawn_weapon_drop(pos, rarity)
		else:
			_spawn_mod_drop(pos, rarity)
	elif roll < weapon_mod_chance + resource_chance:
		_spawn_loot_drop(pos, phase)


## What waits in a room map's vaults: one weapon or mod each, rolled a tier above their depth, the
## same step up the miniboss pays.
func _stock_vaults() -> void:
	for spot: Vector2 in _room_map.loot_spots:
		var tier: int = int(_room_map.depth_at(spot) * float(GameManager.MAX_PHASES)) + 2
		var rarity: String = LootTables.roll_rarity(clampi(tier, 1, GameManager.MAX_PHASES))
		if randf() < 0.5:
			_spawn_weapon_drop(spot, rarity)
		else:
			_spawn_mod_drop(spot, rarity)


func _spawn_keystone_drop(pos: Vector2) -> void:
	var KeystoneScript = load("res://scripts/pickups/keystone_pickup.gd")
	if KeystoneScript == null:
		return
	var pickup: Area2D = KeystoneScript.new()
	pickup.global_position = pos
	add_child(pickup)

func _spawn_loot_drop(pos: Vector2, phase: int) -> void:
	var drop: Area2D = LootDropScene.instantiate()
	drop.global_position = pos
	var size: String = LootTables.roll_resource_size(phase)
	drop.value = LootTables.get_resource_value(phase)
	drop.size = size
	add_child(drop)

func _spawn_mod_drop(pos: Vector2, rarity: String = "common") -> void:
	## One class-locked roster per character (2026-08-08). The generic layer retired, so the
	## droppable pool IS this character's eight class mods — there is nothing left that could roll
	## and then do nothing. No fallback: an unknown character id yields an empty pool and no drop,
	## which is correct, because there is no longer a universal mod to hand out instead.
	##
	## The rolled `rarity` now decides WHICH mod, not just what colour the pickup is. It used to
	## be a uniform pick out of all eight, so a phase-1 common and a phase-5 legendary handed out
	## the same thing and the roll was decoration.
	var char_id: String = ProgressionManager.selected_character
	var mod_ids: Array = ModApplicability.droppable_pool_of_rarity(char_id, rarity)
	if mod_ids.is_empty():
		return
	var mod_id: String = mod_ids[randi() % mod_ids.size()]
	var pickup: Area2D = ModPickupScript.new()
	pickup.mod_id          = mod_id
	## The MOD's own tier, not the roll that selected it — those differ whenever the sweep had to
	## walk outward, and the pickup must show what the player is actually picking up.
	pickup.rarity          = ClassModData.rarity_of(mod_id)
	pickup.global_position = pos
	add_child(pickup)

## Smart-loot gear drop (task 34). The incoming 5-tier `rarity` is mapped to a gear tier
## (green/blue/purple). A drop is either a universal trinket (TRINKET_DROP_SHARE) or a
## class weapon biased toward the class you're playing (ON_CLASS_BIAS; purples use the
## higher PURPLE_ON_CLASS_BIAS). Off-class weapons carry a target_char_id and bank to that
## character's stash as cargo. Name kept for existing call sites (kill/miniboss/final boss).
func _spawn_weapon_drop(pos: Vector2, rarity: String = "common") -> void:
	var gear_rarity: String = LootTables.gear_rarity_from(rarity)

	# Universal trinket branch (no class bias).
	if randf() < LootTables.TRINKET_DROP_SHARE:
		var trinket_ids: Array = TrinketData.ids_of_rarity(gear_rarity)
		if not trinket_ids.is_empty():
			var tid: String = trinket_ids[randi() % trinket_ids.size()]
			var tpick: Area2D = WeaponPickupScript.new()
			tpick.is_trinket     = true
			tpick.weapon_id      = tid
			tpick.rarity         = gear_rarity
			tpick.global_position = pos
			add_child(tpick)
			return
		# no trinket at this rarity → fall through to a weapon

	# Class-weapon branch — biased toward the current class.
	var cur_char: String = ProgressionManager.selected_character
	var bias: float = LootTables.PURPLE_ON_CLASS_BIAS if gear_rarity == "epic" else LootTables.ON_CLASS_BIAS
	var target_char: String = cur_char
	if randf() >= bias:
		target_char = _random_other_character(cur_char)

	var kit: String = CharacterData.ALL.get(target_char, {}).get("melee_kit", "")
	var weapon_id: String = WeaponData.get_class_weapon_for_rarity(kit, gear_rarity)
	if weapon_id.is_empty():
		return   ## class/tier line missing — skip rather than drop a bad item

	var pickup: Area2D = WeaponPickupScript.new()
	pickup.weapon_id       = weapon_id
	pickup.rarity          = gear_rarity
	## Off-class drops are cargo: they bank to the target character's stash on extraction.
	pickup.target_char_id  = "" if target_char == cur_char else target_char
	pickup.global_position = pos
	add_child(pickup)


## Picks a random unlocked character other than `exclude` for off-class cargo. Falls back to
## any roster character (so cargo can drop for a class you haven't unlocked yet — the pull).
func _random_other_character(exclude: String) -> String:
	var pool: Array = []
	for cid in CharacterData.ORDER:
		if cid != exclude:
			pool.append(cid)
	if pool.is_empty():
		return exclude
	return pool[randi() % pool.size()]

## ── Final boss reward payout ─────────────────────────────────────────────────

const FINAL_BOSS_SPRAY_COUNT: int = 4
const FINAL_BOSS_CURRENCY_MIN: int = 500
const FINAL_BOSS_CURRENCY_MAX: int = 900

func _award_final_boss_rewards(pos: Vector2) -> void:
	## Signature loot explosion for The Heart of the Deep. Everything is carry-out —
	## the player must survive to the portal and extract to keep any of it.
	##  • A 4-item spray of weapons/mods, rarity scaled by current Instability (risk).
	##  • A guaranteed mod from your class's roster that you do not own yet.
	##  • Nothing left to give (roster complete) → a hefty resource drop instead.
	##
	## The guaranteed slot used to be one fixed boss-exclusive generic mod ("abyssal_pull", The
	## Deep's Pull). That mod baked into a weapon ProjectileConfig no character fires, so the
	## game's single rarest reward did literally nothing. Retired 2026-08-08 with the rest of the
	## generic layer; the slot now completes your own roster, which is a reward that works and
	## reads better on a repeat clear with a different character.
	var inst: float = GameManager.instability

	for i in range(FINAL_BOSS_SPRAY_COUNT):
		var ang: float = TAU * float(i) / float(FINAL_BOSS_SPRAY_COUNT) + randf() * 0.4
		var offset := Vector2(cos(ang), sin(ang)) * 30.0
		var rarity: String = LootTables.roll_rarity_for_instability(inst)
		if randf() < 0.5:
			_spawn_weapon_drop(pos + offset, rarity)
		else:
			_spawn_mod_drop(pos + offset, rarity)

	var unowned: Array = []
	for mod_id: String in ModApplicability.class_mod_ids_for(ProgressionManager.selected_character):
		if not _player_owns_mod(mod_id):
			unowned.append(mod_id)
	if unowned.is_empty():
		var amount: int = randi_range(FINAL_BOSS_CURRENCY_MIN, FINAL_BOSS_CURRENCY_MAX)
		_spawn_resource_reward(pos, float(amount))
	else:
		_spawn_specific_mod_drop(pos, unowned[randi() % unowned.size()], "legendary")


func _player_owns_mod(mod_id: String) -> bool:
	## "Owns" = banked in inventory OR currently equipped. Equipping moves a mod out of owned_mods
	## into the character's slots, so both must be checked.
	if ProgressionManager.owned_mods.has(mod_id):
		return true
	for equipped: Variant in ProgressionManager.character_mods.values():
		if equipped is Array and (equipped as Array).has(mod_id):
			return true
	return false


func _spawn_specific_mod_drop(pos: Vector2, mod_id: String, rarity: String) -> void:
	if ModApplicability.get_mod(mod_id).is_empty():
		return
	var pickup: Area2D = ModPickupScript.new()
	pickup.mod_id          = mod_id
	pickup.rarity          = rarity
	pickup.global_position = pos
	add_child(pickup)


func _spawn_resource_reward(pos: Vector2, amount: float) -> void:
	var drop: Area2D = LootDropScene.instantiate()
	drop.global_position = pos
	drop.value = amount
	drop.size = "large"
	add_child(drop)


func _shake_camera(intensity: float = 3.0, duration: float = 0.12) -> void:
	if not SHAKE_ENABLED:
		return
	if _camera == null or not is_instance_valid(_camera):
		return
	if get_tree().paused:
		return
	## Cap so chained explosions can't compound past the strongest tier, and never let a
	## weaker shake interrupt/restart a stronger one already playing.
	var capped: float = minf(intensity, SHAKE_MAX_INTENSITY) * Settings.screen_shake
	if capped <= 0.0:
		return
	if _shake_tween != null and _shake_tween.is_valid() and capped <= _active_shake_intensity:
		return
	if _shake_tween != null and _shake_tween.is_valid():
		_shake_tween.kill()
	_active_shake_intensity = capped
	var shake_offset := Vector2(randf_range(-capped, capped), randf_range(-capped, capped))
	_shake_tween = create_tween()
	_shake_tween.tween_property(_camera, "offset", shake_offset, duration * 0.25)
	_shake_tween.tween_property(_camera, "offset", Vector2.ZERO, duration * 0.75)
	_shake_tween.tween_callback(func(): _active_shake_intensity = 0.0)


## ── Hit-stop: brief Engine.time_scale freeze. Lock-counted so overlapping requests (e.g. a
## crit landing during a finisher) don't restore early; _exit_tree is a safety net against a
## scene change interrupting the countdown and leaving time_scale stuck at 0.
## Returns the frame count actually applied (0 = the request was rationed away), so the policy is
## assertable from a test/probe instead of only observable as a feel.
func _request_hitstop(frames: int) -> int:
	if not HITSTOP_ENABLED or frames <= 0:
		return 0
	if get_tree().paused:
		return 0
	## Ration repeats (see the HITSTOP_* constants). "Bigger than the last one" always passes.
	## Timed on the PHYSICS-FRAME clock. Physics iterations run at a fixed rate in real time and keep
	## running through the freeze itself (time_scale 0 only zeroes their delta), so in play this is
	## the same real-time spacing the wall clock gave. It differs only where the wall clock is wrong:
	## the headless balance sim runs ~10x real time on --fixed-fps, and on the wall clock it dropped
	## most repeat freezes a real run keeps (2 frames per crit, 6 per finisher). Until 2026-10-01
	## the sim therefore read every kit's DPS a few percent high, and crit-heavy builds higher still.
	var now: float = float(Engine.get_physics_frames()) / float(Engine.physics_ticks_per_second)
	var since: float = now - _last_hitstop_sec
	if frames <= _last_hitstop_frames and since < HITSTOP_REFRACTORY_SEC:
		if since < HITSTOP_MIN_INTERVAL_SEC:
			return 0                                  ## too soon after the last — skip entirely
		frames = mini(frames, HITSTOP_REPEAT_FRAMES)  ## still inside the refractory — trim it
	else:
		_last_hitstop_sec = now
		_last_hitstop_frames = frames
	Engine.time_scale = HITSTOP_TIME_SCALE
	_hitstop_locks += 1
	var duration: float = float(frames) / 60.0
	## ignore_time_scale=true — must tick in real time while time_scale is dipped to 0.
	var timer := get_tree().create_timer(duration, true, false, true)
	timer.timeout.connect(_on_hitstop_expired)
	return frames


func _on_hitstop_expired() -> void:
	_hitstop_locks = maxi(_hitstop_locks - 1, 0)
	if _hitstop_locks == 0:
		## Restore to the ambient scale, not a hardcoded 1.0 — the training room's slow-mo
		## would otherwise be cancelled by the first crit that landed.
		Engine.time_scale = base_time_scale


func _exit_tree() -> void:
	Engine.time_scale = 1.0
	## The spawner is an autoload and outlives this scene. Nothing used to switch it off, so it
	## stayed enabled between runs holding a freed player — harmless only while the next arena
	## restarted it in the same frame, which the entrance walk no longer does.
	EnemySpawnManager.stop_spawning()


func _on_player_crit(source, _target, _hit_data) -> void:
	if source == player:
		_request_hitstop(HITSTOP_CRIT_FRAMES)


func _on_hit_dealt_for_feel(_source, target, _hit_data) -> void:
	## Small shake when the player takes damage.
	if target == player:
		_shake_camera(SHAKE_SMALL_INTENSITY, SHAKE_SMALL_DURATION)


func _on_finisher_hit(_entity: Node2D) -> void:
	## P1 (design-audit D6): the finisher landing in a crowd is the pitch moment — strongest
	## hit-stop + shake in the game.
	_request_hitstop(HITSTOP_FINISHER_FRAMES)
	_shake_camera(SHAKE_FINISHER_INTENSITY, SHAKE_FINISHER_DURATION)


## Public hook for boss telegraph impacts (large shake). Called by choreography/telegraph code
## when a boss attack's hit lands.
func on_boss_telegraph_impact() -> void:
	_shake_camera(SHAKE_LARGE_INTENSITY, SHAKE_LARGE_DURATION)


func _extraction_fanfare() -> void:
	if _camera == null or not is_instance_valid(_camera):
		return
	var flash_alpha: float = 0.55 * Settings.screen_flash_intensity
	if flash_alpha > 0.0:
		var flash := ColorRect.new()
		flash.color = Color(1.0, 1.0, 1.0, flash_alpha)
		flash.mouse_filter = Control.MOUSE_FILTER_IGNORE
		flash.set_anchors_preset(Control.PRESET_FULL_RECT)
		flash.z_index = 100
		flash.process_mode = Node.PROCESS_MODE_ALWAYS
		hud.add_child(flash)
		var ft := create_tween()
		ft.set_pause_mode(Tween.TWEEN_PAUSE_PROCESS)
		ft.tween_property(flash, "modulate:a", 0.0, EXTRACTION_FLASH_DURATION)
		ft.tween_callback(flash.queue_free)
	var base_zoom: Vector2 = _camera.zoom
	var zt := create_tween()
	zt.set_pause_mode(Tween.TWEEN_PAUSE_PROCESS)
	zt.tween_property(_camera, "zoom", base_zoom * EXTRACTION_ZOOM_PUNCH, EXTRACTION_ZOOM_IN_DURATION) \
			.set_trans(Tween.TRANS_SINE)
	zt.tween_property(_camera, "zoom", base_zoom, EXTRACTION_ZOOM_OUT_DURATION).set_trans(Tween.TRANS_SINE)


# ═══════════════════════════════════════════════════════════════════════════════
# FLOOR SETUP
# ═══════════════════════════════════════════════════════════════════════════════

func _setup_floor() -> void:
	var floor_path: String = LevelData.get_floor_path(GameManager.current_level)
	if floor_path.is_empty():
		## Fallback: Hellscape ground (used until each level has its own floor)
		floor_path = "res://assets/minifantasy/Minifantasy_Hellscape_v1.0/Minifantasy_Hellscape_Assets/_Premade Scene/Separate Layers/Premade_l-ground.png"
	var source := Image.load_from_file(ProjectSettings.globalize_path(floor_path))
	if source == null:
		push_warning("ArenaFloor: floor texture not found for level %d (%s) — floor will be blank." \
				% [GameManager.current_level, floor_path])
		return
	## Integer cover, never STRETCH_SCALE: the premade grounds are small pixel art (Deep Caves
	## 304x184, the Hellscape fallback 384x304) and the floor rect is 1600x1200, so a straight
	## stretch was ~5.3x wide by ~6.5x tall — non-uniform AND fractional, every source pixel a
	## different size. Upscale by the smallest whole factor that covers the rect (7x / 5x) with
	## nearest-neighbour, then draw it centred at native size; the overhang past ±800/±600 is
	## outside the camera limits and never seen. Flat arena / training room only — LDtk and
	## descent hide this node.
	var factor: int = maxi(1, ceili(maxf(
			arena_floor.size.x / float(source.get_width()),
			arena_floor.size.y / float(source.get_height()))))
	if factor > 1:
		source.resize(source.get_width() * factor, source.get_height() * factor,
				Image.INTERPOLATE_NEAREST)
	arena_floor.texture = ImageTexture.create_from_image(source)
	## IGNORE_SIZE: without it a TextureRect's minimum size is its texture, so the upscaled
	## floor would grow the rect from its top-left corner instead of overhanging evenly.
	arena_floor.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	arena_floor.stretch_mode = TextureRect.STRETCH_KEEP_CENTERED
	arena_floor.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
