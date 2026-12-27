extends Node

## EnemySpawnManager — Wave composition, spawn timing, difficulty scaling.
## All enemy types are spawned from their .tscn scene (for sprites/collision) and
## configured via EnemyDefinition data factories (for stats/behavior).
##
## Phase composition (WAVE_COMPOSITION drives _spawn_single_enemy):
##   Phase 1  →  80% Fodder, 20% Swarmer
##   Phase 2  →  50% Fodder, 40% Swarmer, 6% Brute, 4% Caster
##   Phase 3  →  25% each: Fodder, Swarmer, Brute, Caster
##   Phase 4  →  13% Fodder, 27% Swarmer, 33% Stalker, 27% Guardian  (+Carrier via timer)
##   Phase 5  →  12% Swarmer, 14% Brute, 14% Caster, 10% each of Stalker, Guardian and 4 Warped variants
##                (+Carrier+Herald via timers)
##
## Per-phase HP/damage/spawn multipliers stack on top of time-based difficulty scaling.
## Elite modifier: a wave enemy has a time+phase-scaling chance to spawn as an Elite (2× HP, 1.5× touch
##   damage, +3 armor, 2.5× XP, one of seven powers and its glow). Which types may: _may_be_elite.

signal enemy_spawned(enemy: Node)

## ── Scene references — assigned by main_arena.gd in _ready() ─────────────────
@export var fodder_scene:   PackedScene
@export var swarmer_scene:  PackedScene
@export var brute_scene:    PackedScene
@export var caster_scene:   PackedScene
@export var carrier_scene:  PackedScene
@export var stalker_scene:  PackedScene
@export var herald_scene:   PackedScene
@export var guardian_scene:  PackedScene

## ── Phase stat multipliers (index = phase_number - 1) ────────────────────────
const PHASE_HP_MULT: Array    = [1.0, 1.5, 2.5, 4.0, 6.0]
const PHASE_DMG_MULT: Array   = [1.0, 1.2, 1.4, 1.7, 2.0]
const PHASE_SPAWN_MULT: Array = [1.0, 1.2, 1.5, 1.8, 2.2]

## How much harder an elite's touch hits than the same enemy's without the modifier.
const ELITE_TOUCH_MULT: float = 1.5

## ── Kills that beat the 1st, 2nd, 3rd, ... fight on a map of rooms ───────────
## The player is never told. Rooms after the last entry use the last entry.
const ROOM_KILLS: Array = [35.0, 50.0, 65.0, 80.0]

## ── Per-phase wave composition weights (index = phase_number - 1) ────────────
## Carrier and Herald have dedicated timers that supplement these weights.
## "swarmer" entries spawn as packs of 3–5 (see _spawn_single_enemy).
## All weights per phase must sum to 1.0.
const WAVE_COMPOSITION: Array = [
	## Phase 1 — pure swarm, teach movement
	{"fodder": 0.80, "swarmer": 0.20},
	## Phase 2 — first variety introduced
	{"fodder": 0.50, "swarmer": 0.40, "brute": 0.06, "caster": 0.04},
	## Phase 3 — tanky + ranged threats
	{"fodder": 0.25, "swarmer": 0.25, "brute": 0.25, "caster": 0.25},
	## Phase 4 — specialist-dominant; carrier timer adds ~25% threat on top
	{"fodder": 0.13, "swarmer": 0.27, "stalker": 0.33, "guardian": 0.27},
	## Phase 5 — boss-tier density; herald+carrier timers active; 40% warped variants
	{"swarmer": 0.12, "brute": 0.14, "caster": 0.14, "stalker": 0.10, "guardian": 0.10,
		"warped_fodder": 0.10, "warped_swarmer": 0.10, "warped_brute": 0.10, "warped_caster": 0.10},
]

## ── Level-specific overrides (set by configure_level) ────────────────────────
## When non-empty, _pick_enemy_type uses these instead of WAVE_COMPOSITION.
## _level_scene_map is checked first in _get_scene_for_id before base scenes.
var _level_wave_composition: Array = []
var _level_scene_map: Dictionary = {}
var _level_scene_cache: Dictionary = {}  ## Lazy-loaded PackedScene cache

## ── Carrier pacing — 1 per interval early, 2 per interval late ───────────────
const CARRIER_INTERVAL: float = 55.0  ## Seconds between carrier spawns
var _carrier_timer: float = CARRIER_INTERVAL * 0.8  ## First carrier slightly early

## ── Herald pacing — heralds should always arrive with a pack ─────────────────
const HERALD_INTERVAL: float = 65.0
var _herald_timer: float = HERALD_INTERVAL

## ── Boss spawn delays (one-shot per phase) ───────────────────────────────────
const MINIBOSS_SPAWN_DELAY: float = 10.0   ## seconds after phase 3 start
const FINAL_BOSS_SPAWN_DELAY: float = 7.0  ## seconds after phase 5 start
var _miniboss_spawn_delay: float = -1.0
var _miniboss_spawned_this_phase: bool = false
var _final_boss_spawn_delay: float = -1.0
var _final_boss_spawned_this_phase: bool = false

## ── Core spawn loop ──────────────────────────────────────────────────────────
var spawn_timer: float = 0.0
## Deliberate-pacing rebalance (2026-06-23, pass 2 2026-07-07) — stretched so the
## screen fills more slowly to match the movement slowdown. Enemies were also made
## relatively faster than the player (enemy ×0.5 vs player ×~0.45), so the longer
## interval does not make waves trivially kiteable. See docs/pacing_rebalance.md.
var base_spawn_interval: float = 5.25   ## was 4.5
var enemies_per_spawn: int = 2
## Most enemies alive at once in the open. A level with walls plays with a share of it (crowd_scale).
const MAX_ENEMIES: int = 90
var max_enemies: int = MAX_ENEMIES
var active_enemies: int = 0
var arena_bounds: Rect2 = Rect2(-320, -240, 640, 480)
var player_ref: Node2D = null
var spawn_enabled: bool = false
## Debug-panel kill switch. Overrides spawn_enabled so it survives phase/run
## transitions that re-enable spawning; manual debug_spawn* calls still work.
var debug_spawning_disabled: bool = false

## ── LDtk zone-based spawning ─────────────────────────────────────────────────
## Each entry: {rect, phase, density, pool_override, min_distance_from_player}
## When non-empty, _get_spawn_position() prefers zone-based picks over the
## fixed-radius circle. Falls back to circle/edge when no eligible zone found.
var _spawn_zones: Array = []

## Set by MainArena after orchestrator is ready. When null or inactive, every
## walkability query returns true — preserving open-arena behavior exactly.
var flow_field: FlowField = null

const _DENSITY_WEIGHTS: Dictionary = {"Low": 1.0, "Medium": 2.0, "High": 4.0}

## ── Spawn locality (2026-09-23) ──────────────────────────────────────────────
## Zone spawns used to pick from EVERY registered zone in the level, weighted by density alone,
## with only a minimum distance from the player. In descent that is ten block-sized zones over a
## ~4800px stack, so roughly 70% of spawns landed two or more blocks away and spent the next
## minute walking the flow field toward the player — occupying the enemy cap while being nowhere
## near the fight. Spawns now land in a RING around the camera view: outside the view (plus
## OFFSCREEN_MARGIN, so nothing pops in on screen) and within SPAWN_REACH beyond it.
const OFFSCREEN_MARGIN: float = 24.0
const SPAWN_REACH: float = 220.0
const ZONE_SPAWN_ATTEMPTS: int = 24
## Wave enemies this far from the player are moved to a fresh ring spawn point instead of
## trudging back — the standard survivor-like leash, so the cap measures pressure near the
## player. Only enemies spawned by the wave loop are eligible (meta WAVE_SPAWN_META); bosses,
## carriers, summons, altar elites and debug spawns keep their positions.
const RECYCLE_DISTANCE: float = 720.0
const RECYCLE_INTERVAL: float = 1.0

## ── Set by the level ─────────────────────────────────────────────────────────
## BlockManager / RoomMap set these when they register their zones; configure_level resets them.
var crowd_scale: float = 1.0     ## share of the enemy cap this level plays with (LevelData)
## On a map of rooms, "just off screen" can be the far side of a wall and a long walk round.
var max_walk: float = 0.0        ## furthest a wave enemy may spawn from the player on foot; 0 = any
## How much further than max_walk an enemy may fall behind before it is recycled.
const RECYCLE_WALK_SLACK: float = 300.0
const WAVE_SPAWN_META: StringName = &"wave_spawn"
var _recycle_timer: float = RECYCLE_INTERVAL

## ── Rooms (RoomDirector) ─────────────────────────────────────────────────────
## On a map of rooms the enemies belong to the room being fought over, and between two fights nobody
## comes. A room is about one screen, so there is no "just outside the view": they come up out of its
## floor, and a mark on the floor announces each of them.
const ARRIVAL_TIME: float = 0.75       ## from the mark to the enemy standing there
const ROOM_SPAWN_GAP: float = 130.0    ## never closer to the player than this
const ROOM_SPAWN_ATTEMPTS: int = 40
const ARRIVAL_MARK: String = "res://assets/minifantasy/Minifantasy_Spell_Effects_II_v1.0/Spell_Effects_II/Arcane_Magic_School/Arcane_Burst/_Standalone_Effects/Burst_Cast_Only.png"
const ARRIVAL_PUFF: String = "res://assets/minifantasy/Minifantasy_Enchanted_Companions_v1.0/Minifantasy_Enchanted_Companions_Assets/Summon_And_Banish_Effect/Summon_Companion.png"
var by_rooms: bool = false
var _room := Rect2()                   ## the room being fought over; empty between two fights
var _room_crowd: float = 1.0           ## share of the enemy cap that room plays with
var _room_least: int = 0               ## fewer enemies than this left: the next wave does not wait
var _arrivals: Array[Dictionary] = []  ## announced, not here yet: {left, id, scene, pos, elite, wave}


func register_spawn_zone(rect: Rect2, phase: String, density: String,
		pool_override: String, min_dist: float) -> void:
	_spawn_zones.append({
		"rect": rect,
		"phase": phase,
		"density": density,
		"pool_override": pool_override,
		"min_distance_from_player": min_dist,
	})


func clear_spawn_zones() -> void:
	_spawn_zones.clear()

## Cached definitions
var _defs: Dictionary = {}


func _ready() -> void:
	EnemyRegistry.build_all()
	_defs = EnemyRegistry.get_all()


func _process(delta: float) -> void:
	if not spawn_enabled or debug_spawning_disabled or not is_instance_valid(player_ref):
		return
	if GameManager.current_state != GameManager.GameState.RUN_ACTIVE:
		return
	if by_rooms:
		_tick_arrivals(delta)
		if not _room.has_area():
			return

	## ── Main wave timer ──────────────────────────────────────────────────────
	spawn_timer -= delta
	if _crowd() < _room_least:
		spawn_timer = 0.0
	if spawn_timer <= 0.0:
		_spawn_wave()
		var difficulty: float = GameManager.difficulty_multiplier
		var channel_pressure: float = 2.0 if ExtractionManager.is_channeling else 1.0
		spawn_timer = base_spawn_interval / (difficulty * channel_pressure)

	_recycle_timer -= delta
	if _recycle_timer <= 0.0:
		_recycle_timer = RECYCLE_INTERVAL
		_recycle_stragglers()

	## ── Carrier spawn (solo runs, scarce) ────────────────────────────────────
	var effective_phase_now: int = GameManager.get_effective_phase()
	if effective_phase_now >= 3 and carrier_scene != null:
		_carrier_timer -= delta
		if _carrier_timer <= 0.0:
			var carrier_count: int = 2 if effective_phase_now >= 4 else 1
			for _i in range(carrier_count):
				_spawn_enemy_at_edge("carrier", carrier_scene, false)
			_carrier_timer = CARRIER_INTERVAL

	## ── Herald spawn (always arrives with a pack) ────────────────────────────
	if effective_phase_now >= 3 and herald_scene != null:
		_herald_timer -= delta
		if _herald_timer <= 0.0:
			_spawn_herald_pack()
			_herald_timer = HERALD_INTERVAL

	## ── Phase 3 miniboss (one-shot per run-of-phase-3) ───────────────────────
	if _miniboss_spawn_delay > 0.0 and not _miniboss_spawned_this_phase:
		_miniboss_spawn_delay -= delta
		if _miniboss_spawn_delay <= 0.0:
			_spawn_miniboss()
			_miniboss_spawned_this_phase = true

	## ── Phase 5 final boss (one-shot) ────────────────────────────────────────
	if _final_boss_spawn_delay > 0.0 and not _final_boss_spawned_this_phase:
		_final_boss_spawn_delay -= delta
		if _final_boss_spawn_delay <= 0.0:
			_spawn_final_boss()
			_final_boss_spawned_this_phase = true

## Called by main_arena before start_spawning. Loads level-specific wave
## composition and scene map from LevelData. Safe to call with any level_id;
## unconfigured levels fall back to the generic WAVE_COMPOSITION.
func configure_level(level_id: int) -> void:
	max_walk = 0.0
	crowd_scale = 1.0
	by_rooms = false
	rest()
	_level_scene_cache.clear()
	if LevelData.is_configured(level_id):
		_level_wave_composition = LevelData.get_wave_composition(level_id)
		_level_scene_map = LevelData.get_scene_map(level_id)
		_report_unbuilt_enemies(level_id)
	else:
		_level_wave_composition = []
		_level_scene_map = {}


## A wave id without a scene or data comes out as plain fodder, and in play nobody can tell: half of the
## Cave's last phase was an enemy that had never been built. So say it as soon as the level loads.
func _report_unbuilt_enemies(level_id: int) -> void:
	for weights: Dictionary in _level_wave_composition:
		for enemy_id: String in weights:
			var path: String = _level_scene_map.get(enemy_id, "")
			var has_scene: bool = ResourceLoader.exists(path) if path != "" \
					else _get_scene_for_id(enemy_id) != null
			if not has_scene or not _defs.has(enemy_id):
				push_error("[EnemySpawnManager] level %d sends '%s', which has no scene or no data"
						% [level_id, enemy_id])


func start_spawning(player: Node2D, bounds: Rect2) -> void:
	apply_balance_overrides()
	player_ref = player
	arena_bounds = bounds
	spawn_enabled = true
	spawn_timer = 3.0  ## Grace period before first wave
	active_enemies = 0
	## Every death, not just every kill: on_kill stays silent when whoever dealt the blow is gone
	## already, and an enemy that was never taken off the count would hold its place in the cap for
	## the rest of the run.
	if not EventBus.on_death.is_connected(_on_entity_died):
		EventBus.on_death.connect(_on_entity_died)
	## Reset carrier/herald pacing on each new phase
	if not GameManager.phase_started.is_connected(_on_phase_started):
		GameManager.phase_started.connect(_on_phase_started)
	_carrier_timer = CARRIER_INTERVAL * 0.8
	_herald_timer  = HERALD_INTERVAL

func stop_spawning() -> void:
	spawn_enabled = false

func _on_phase_started(phase: int) -> void:
	_carrier_timer = CARRIER_INTERVAL * 0.8
	_herald_timer = HERALD_INTERVAL
	## Arm miniboss on Phase 3 entry — but NOT in descent mode, where the miniboss is
	## triggered by reaching 50% depth (see MainArena._on_descent_depth_milestone).
	if phase == 3 and not GameManager.use_descent_mode:
		_miniboss_spawn_delay = MINIBOSS_SPAWN_DELAY
		_miniboss_spawned_this_phase = false
	elif phase != 3:
		_miniboss_spawn_delay = -1.0
	## Arm final boss on Phase 5 entry — but NOT in descent mode, where the boss is
	## triggered by reaching the Portal block (see MainArena), not the phase timer.
	if phase == 5 and not GameManager.use_descent_mode:
		_final_boss_spawn_delay = FINAL_BOSS_SPAWN_DELAY
		_final_boss_spawned_this_phase = false
	else:
		_final_boss_spawn_delay = -1.0

func _on_entity_died(entity: Node) -> void:
	if entity.is_in_group("enemies"):
		active_enemies -= 1
	if entity.is_in_group("final_boss"):
		GameManager.final_boss_alive = false
		GameManager.final_boss_defeated.emit()

## For non-combat despawns (e.g. carrier escaping arena bounds)
func on_enemy_despawned() -> void:
	active_enemies -= 1


## ── Spawn from definition ────────────────────────────────────────────────────

func _spawn_from_def(enemy_id: String, scene: PackedScene, pos: Vector2,
		difficulty: float, can_be_elite: bool) -> Node2D:
	## Instantiate a scene and configure it from an EnemyDefinition.
	if scene == null or active_enemies >= max_enemies:
		return null
	var def: EnemyDefinition = _defs.get(enemy_id)
	var enemy: Node2D = scene.instantiate()
	if def:
		enemy.setup_from_enemy_def(def)
	enemy.global_position = pos
	if enemy.has_method("apply_difficulty_scaling"):
		enemy.apply_difficulty_scaling(difficulty, _get_touch_multiplier())
	if can_be_elite and randf() < _get_elite_chance():
		if enemy.has_method("apply_elite_modifier"):
			enemy.apply_elite_modifier()
	get_tree().current_scene.add_child(enemy)
	active_enemies += 1
	enemy_spawned.emit(enemy)
	return enemy


## ── Wave composition ───────────────────────────────────────���─────────────────

func _spawn_wave() -> void:
	var difficulty: float = GameManager.difficulty_multiplier
	var phase_idx: int = clampi(GameManager.get_effective_phase() - 1, 0, 4)
	for _i in range(int(enemies_per_spawn * difficulty * _spawn_mult(phase_idx))):
		if _is_full():
			break
		_spawn_single_enemy()


## Everybody alive, and everybody already announced.
func _crowd() -> int:
	return active_enemies + _arrivals.size()


func _is_full() -> bool:
	return _crowd() >= roundi(max_enemies * _room_crowd)


## Every enemy the waves send comes through here. In the open it is simply there, outside the view;
## on a map of rooms it is announced first.
func _send(enemy_id: String, scene: PackedScene, pos: Vector2, can_be_elite: bool, in_wave: bool) -> void:
	var arrival: Dictionary = {"left": ARRIVAL_TIME, "id": enemy_id, "scene": scene, "pos": pos,
			"elite": can_be_elite, "wave": in_wave}
	if by_rooms:
		_arrivals.append(arrival)
		VFXHelpers.play_sheet(get_tree().current_scene, ARRIVAL_MARK, pos, 32, ARRIVAL_TIME, -1)
	else:
		_arrive(arrival)


func _arrive(arrival: Dictionary) -> void:
	var enemy: Node2D = _spawn_from_def(arrival.id, arrival.scene, arrival.pos,
			_get_effective_difficulty(), arrival.elite)
	if arrival.wave:
		_mark_wave(enemy)


func _tick_arrivals(delta: float) -> void:
	for i: int in range(_arrivals.size() - 1, -1, -1):
		var arrival: Dictionary = _arrivals[i]
		arrival.left -= delta
		if arrival.left <= 0.0:
			_arrivals.remove_at(i)
			_arrive(arrival)
			VFXHelpers.play_sheet(get_tree().current_scene, ARRIVAL_PUFF, arrival.pos, 32, 0.4)


## ── Rooms ────────────────────────────────────────────────────────────────────

## The fight over `room` begins: `opening` enemies now, then waves until rest(). `crowd` is the share
## of the enemy cap to play with. With fewer than `least` left the next wave comes at once.
func wake_room(room: Rect2, opening: int, crowd: float, least: int) -> void:
	_room = room
	_room_crowd = crowd
	_room_least = least
	spawn_timer = base_spawn_interval / GameManager.difficulty_multiplier
	for _i in range(opening):
		if _arrivals.size() >= opening or _is_full():
			break
		_spawn_single_enemy()


## Nobody else comes until the next room wakes.
func rest() -> void:
	_room = Rect2()
	_room_crowd = 1.0
	_room_least = 0
	_arrivals.clear()


## How many kills beat the fight that comes after `beaten` others.
func room_kills(beaten: int) -> int:
	var i: int = mini(beaten, ROOM_KILLS.size() - 1)
	return roundi(BalanceOverrides.difficulty("room_kills_%d" % i, float(ROOM_KILLS[i])))


## Open floor of the room, away from the player. (NAN, NAN) when there is none: nobody comes then.
func _get_room_spawn_position() -> Vector2:
	for _attempt in range(ROOM_SPAWN_ATTEMPTS):
		var candidate := Vector2(randf_range(_room.position.x, _room.end.x),
				randf_range(_room.position.y, _room.end.y))
		if candidate.distance_to(player_ref.global_position) >= ROOM_SPAWN_GAP and _is_valid_spawn(candidate):
			return candidate
	return Vector2(NAN, NAN)


func _pick_enemy_type() -> String:
	var phase_idx: int = clampi(GameManager.get_effective_phase() - 1, 0, 4)
	## Use level-specific composition when available; fall back to generic.
	var composition: Array = _level_wave_composition if not _level_wave_composition.is_empty() \
			else WAVE_COMPOSITION
	var weights: Dictionary = composition[clampi(phase_idx, 0, composition.size() - 1)]
	var roll: float = randf()
	var cumulative: float = 0.0
	for enemy_id: String in weights:
		cumulative += weights[enemy_id]
		if roll < cumulative:
			return enemy_id
	return weights.keys()[-1]

func _spawn_single_enemy() -> void:
	if player_ref == null:
		return

	var spawn_pos: Vector2 = _get_spawn_position()
	if is_nan(spawn_pos.x):
		return
	var enemy_id: String = _pick_enemy_type()
	var scene: PackedScene = _get_scene_for_id(enemy_id)

	if scene == null:
		## Never built (_report_unbuilt_enemies has said so): send fodder rather than nobody.
		if fodder_scene != null:
			_send("fodder", fodder_scene, spawn_pos, true, true)
		return

	## Swarmer-role IDs always spawn as packs of 3–5.
	var is_swarmer_role: bool = enemy_id.ends_with("swarmer")
	var can_elite: bool = _may_be_elite(enemy_id)
	if is_swarmer_role:
		var pack_size: int = randi_range(3, 5)
		for _j in range(pack_size):
			if _is_full():
				break
			_send(enemy_id, scene, _pick_pack_offset(spawn_pos, 22.0), can_elite, true)
	else:
		_send(enemy_id, scene, spawn_pos, can_elite, true)


func _mark_wave(enemy: Node2D) -> void:
	if enemy != null:
		enemy.set_meta(WAVE_SPAWN_META, true)


## Move wave enemies that have fallen RECYCLE_DISTANCE behind to a fresh ring spawn point.
## Both ends are off-screen, so the jump is never seen. Stats, HP and elite status carry over —
## it is the same enemy, just brought back into the fight.
func _recycle_stragglers() -> void:
	var ppos: Vector2 = player_ref.global_position
	var limit_sq: float = RECYCLE_DISTANCE * RECYCLE_DISTANCE
	var seen: Rect2 = _view_rect().grow(OFFSCREEN_MARGIN)
	for e in get_tree().get_nodes_in_group("enemies"):
		if not is_instance_valid(e) or not e.get("is_alive") or not e.has_meta(WAVE_SPAWN_META):
			continue
		var lost: bool = e.global_position.distance_squared_to(ppos) > limit_sq
		if not lost and max_walk > 0.0 and not seen.has_point(e.global_position):
			lost = not _is_within_walk(e.global_position, max_walk + RECYCLE_WALK_SLACK)
		if not lost:
			continue
		var pos: Vector2 = _get_zone_spawn_position() if not _spawn_zones.is_empty() \
				else Vector2(NAN, NAN)
		if is_nan(pos.x):
			continue  ## no ring point this pass — try again next interval
		e.global_position = pos
		if e is CharacterBody2D:
			(e as CharacterBody2D).velocity = Vector2.ZERO


func _spawn_enemy_at_edge(enemy_id: String, scene: PackedScene, can_be_elite: bool) -> void:
	if _is_full():
		return
	var spawn_pos: Vector2 = _get_edge_spawn_position()
	if not is_nan(spawn_pos.x):
		_send(enemy_id, scene, spawn_pos, can_be_elite, false)


## ── Boss spawn helpers ───────────────────────────────────────────────────────

func _spawn_boss_bypass_cap(enemy_id: String, scene: PackedScene, pos: Vector2) -> Node2D:
	## One-shot spawns (bosses, the altar's elite) — bypass max_enemies so a saturated arena
	## doesn't silently swallow them. All other wiring mirrors _spawn_from_def.
	if scene == null:
		return null
	var def: EnemyDefinition = _defs.get(enemy_id)
	var enemy: Node2D = scene.instantiate()
	if def:
		enemy.setup_from_enemy_def(def)
	enemy.global_position = _nearest_valid_spawn(pos)
	var difficulty: float = _get_effective_difficulty()
	if enemy.has_method("apply_difficulty_scaling"):
		enemy.apply_difficulty_scaling(difficulty, _get_touch_multiplier())
	get_tree().current_scene.add_child(enemy)
	active_enemies += 1
	enemy_spawned.emit(enemy)
	return enemy

func _spawn_miniboss() -> void:
	## Phase 3 miniboss. Classic arena mode only (wall-clock trigger); descent
	## mode spawns it via spawn_miniboss_at() instead, near the player's actual
	## block (see MainArena._on_descent_depth_milestone).
	spawn_miniboss_at(_get_edge_spawn_position())

func spawn_miniboss_at(pos: Vector2) -> Node2D:
	## Spawn the current level's miniboss (LevelData miniboss_id; Ancient Troll in
	## the caves, Warped Colossus fallback) at a given world position. Used by both
	## the Phase 3 timer (classic arena) and the descent depth-milestone trigger.
	var boss_id: String = LevelData.get_miniboss_id(GameManager.current_level)
	var scene: PackedScene = _get_scene_for_id(boss_id)
	if scene == null:
		scene = brute_scene
	if scene == null:
		return null
	return _spawn_boss_bypass_cap(boss_id, scene, pos)

func _spawn_final_boss() -> void:
	## Phase 5 final boss (classic arena) — spawns at arena center for drama.
	spawn_final_boss_at(Vector2.ZERO)


func spawn_final_boss_at(pos: Vector2) -> Node2D:
	## Spawn the current level's final boss (LevelData final_boss_id; Goblin King
	## in the caves, Heart of the Deep fallback) at a given world position; flips
	## GameManager.final_boss_alive so extraction gates until it dies. Used by
	## both the Phase 5 timer (classic) and the descent Portal trigger.
	var boss_id: String = LevelData.get_final_boss_id(GameManager.current_level)
	var scene: PackedScene = _get_scene_for_id(boss_id)
	if scene == null:
		scene = brute_scene
	if scene == null:
		return null
	GameManager.final_boss_alive = true
	var boss: Node2D = _spawn_boss_bypass_cap(boss_id, scene, pos)
	if boss != null:
		var disp_name: String = boss_id.capitalize()
		var def: EnemyDefinition = _defs.get(boss_id)
		if def != null and def.enemy_name != "":
			disp_name = def.enemy_name
		GameManager.final_boss_spawned.emit(disp_name)
	return boss


func spawn_add(enemy_id: String, pos: Vector2) -> Node2D:
	## Spawn a single enemy as a boss add (SummonEffect → CombatOrchestrator).
	## Goes through _spawn_from_def, so it respects the active-enemy cap and
	## current difficulty scaling; adds never roll elite.
	var scene: PackedScene = _get_scene_for_id(enemy_id)
	if scene == null:
		return null
	return _spawn_from_def(enemy_id, scene, _nearest_valid_spawn(pos), _get_effective_difficulty(), false)


func spawn_named_boss_at(boss_id: String, pos: Vector2) -> Node2D:
	## Spawn any registered boss by id at a world position, bypassing the active-enemy
	## cap. Sets GameManager.final_boss_alive and emits final_boss_spawned for bosses
	## whose EnemyDefinition.groups includes "final_boss".
	var def: EnemyDefinition = _defs.get(boss_id)
	if def == null:
		push_warning("[EnemySpawnManager] spawn_named_boss_at: unknown boss_id '%s'" % boss_id)
		return null
	var scene: PackedScene = _get_scene_for_id(boss_id)
	if scene == null:
		push_warning("[EnemySpawnManager] spawn_named_boss_at: no scene mapped for '%s'" % boss_id)
		return null
	if def.groups.has("final_boss"):
		GameManager.final_boss_alive = true
	var boss: Node2D = _spawn_boss_bypass_cap(boss_id, scene, pos)
	if boss != null and def.groups.has("final_boss"):
		var disp_name: String = def.enemy_name if def.enemy_name != "" else boss_id
		GameManager.final_boss_spawned.emit(disp_name)
	return boss


## Herald always spawns with a small pack of fodder or swarmers
func _spawn_herald_pack() -> void:
	if _is_full() or herald_scene == null:
		return
	var herald_pos: Vector2 = _get_spawn_position()
	if is_nan(herald_pos.x):
		return
	## Spawn herald first
	_send("herald", herald_scene, herald_pos, false, true)
	## Then 4–6 companions near it
	var pack_scene: PackedScene = swarmer_scene if swarmer_scene != null else fodder_scene
	var pack_id: String = "swarmer" if swarmer_scene != null else "fodder"
	if pack_scene == null:
		return
	var pack_size: int = randi_range(4, 6)
	var base_pos: Vector2 = _get_spawn_position()
	if is_nan(base_pos.x):
		return
	for _i in range(pack_size):
		if _is_full():
			break
		_send(pack_id, pack_scene, _pick_pack_offset(base_pos, 30.0), false, true)


## Spawn a guaranteed-elite enemy at a specific world position.
## Used by SummonAltar. Bypasses the probabilistic elite roll in _spawn_from_def, and the enemy
## cap: the player asked for this one.
func spawn_forced_elite_at(enemy_id: String, pos: Vector2) -> Node2D:
	var scene: PackedScene = _get_scene_for_id(enemy_id)
	if scene == null:
		push_warning("[EnemySpawnManager] spawn_forced_elite_at: no scene for '%s'" % enemy_id)
		return null
	var enemy: Node2D = _spawn_boss_bypass_cap(enemy_id, scene, pos)
	if enemy != null and enemy.has_method("apply_elite_modifier"):
		enemy.apply_elite_modifier()
	return enemy


## ── Debug helpers ─────────────────────────────────────────────────────────────

## Spawn a specific enemy type near the player. Used by the debug panel.
func debug_spawn(scene: PackedScene, as_elite: bool = false) -> void:
	if player_ref == null or scene == null:
		return
	var offset := Vector2(randf_range(-80.0, 80.0), randf_range(-80.0, 80.0)).normalized() * 80.0
	var enemy: Node2D = scene.instantiate()
	enemy.global_position = player_ref.global_position + offset
	if as_elite and enemy.has_method("apply_elite_modifier"):
		enemy.apply_elite_modifier()
	get_tree().current_scene.add_child(enemy)
	active_enemies += 1
	enemy_spawned.emit(enemy)

## Spawn by enemy_id (data-driven debug spawn)
func debug_spawn_by_id(enemy_id: String, as_elite: bool = false) -> void:
	if player_ref == null:
		return
	var scene: PackedScene = _get_scene_for_id(enemy_id)
	if scene == null:
		return
	var offset := Vector2(randf_range(-80.0, 80.0), randf_range(-80.0, 80.0)).normalized() * 80.0
	var pos: Vector2 = player_ref.global_position + offset
	var enemy: Node2D = _spawn_from_def(enemy_id, scene, pos, 1.0, as_elite)
	if enemy == null:
		return


func _get_scene_for_id(enemy_id: String) -> PackedScene:
	## Level-specific scene map takes priority over base scenes.
	if _level_scene_map.has(enemy_id):
		if _level_scene_cache.has(enemy_id):
			return _level_scene_cache[enemy_id]
		var path: String = _level_scene_map[enemy_id]
		if ResourceLoader.exists(path):
			var scene: PackedScene = load(path)
			_level_scene_cache[enemy_id] = scene
			return scene

	## Base scene fallback — shared across all levels.
	match enemy_id:
		"fodder": return fodder_scene
		"swarmer": return swarmer_scene
		"brute": return brute_scene
		"caster": return caster_scene
		"carrier": return carrier_scene
		"stalker": return stalker_scene
		"herald": return herald_scene
		"guardian": return guardian_scene
		## Phase-Warped: reuse base scenes; stats/behavior come from EnemyDefinition
		"warped_fodder": return fodder_scene
		"warped_swarmer": return swarmer_scene
		"warped_brute": return brute_scene
		"warped_caster": return caster_scene
		## Bosses reuse brute_scene; scale comes from EnemyDefinition.sprite_scale
		"warped_colossus": return brute_scene
		"heart_of_the_deep": return brute_scene
	return null


## ── Difficulty helper ────────────────────────────────────────────────────────

## The phase's HP multiplier is in here, and enemy.apply_difficulty_scaling takes a share of the
## result for speed as well, so speed climbs with the HP curve too: nearly three times its base
## value at the end of an 8 minute run. Touch damage has its own rule below.
func _get_effective_difficulty() -> float:
	var phase_idx: int = clampi(GameManager.get_effective_phase() - 1, 0, 4)
	return GameManager.difficulty_multiplier * GameManager.get_instability_multiplier() * _hp_mult(phase_idx)


## What one touch on the player is worth: the design's damage table for the phase, times the
## instability bonus on all stats (docs/core_framework_decisions.md, "Enemy Stat Scaling"). The clock
## stays out of it on purpose. Shots and slams never scale.
func _get_touch_multiplier() -> float:
	var phase_idx: int = clampi(GameManager.get_effective_phase() - 1, 0, 4)
	return _dmg_mult(phase_idx) * GameManager.get_instability_multiplier()


## ── Balance-override accessors ───────────────────────────────────────────────
## The PHASE_* constants are the shipped curve; the run reads it through here so the Unit
## Editor's DIFFICULTY section reaches it.

func _hp_mult(phase_idx: int) -> float:
	var i: int = clampi(phase_idx, 0, PHASE_HP_MULT.size() - 1)
	return BalanceOverrides.difficulty("hp_mult_%d" % i, float(PHASE_HP_MULT[i]))


func _dmg_mult(phase_idx: int) -> float:
	var i: int = clampi(phase_idx, 0, PHASE_DMG_MULT.size() - 1)
	return BalanceOverrides.difficulty("dmg_mult_%d" % i, float(PHASE_DMG_MULT[i]))


func _spawn_mult(phase_idx: int) -> float:
	var i: int = clampi(phase_idx, 0, PHASE_SPAWN_MULT.size() - 1)
	return BalanceOverrides.difficulty("spawn_mult_%d" % i, float(PHASE_SPAWN_MULT[i]))


## Re-read the tunables that are plain vars rather than reads-per-use. Called at run start
## and by the Unit Editor's live-apply.
func apply_balance_overrides() -> void:
	max_enemies = roundi(crowd_scale * float(
			BalanceOverrides.get_int(BalanceOverrides.difficulty_path("max_enemies"), MAX_ENEMIES)))


## ── Spawn position helpers ────────────────────────────────────────────────────

func _is_valid_spawn(pos: Vector2) -> bool:
	## Returns true when the flow field is absent/inactive (open arena) so that
	## every candidate passes, preserving existing behavior exactly.
	if flow_field == null or not flow_field.is_active():
		return true
	return flow_field.is_walkable(pos) and flow_field.is_reachable(pos) \
			and (max_walk <= 0.0 or _is_within_walk(pos, max_walk))


func _is_within_walk(pos: Vector2, limit: float) -> bool:
	if flow_field == null or not flow_field.is_active():
		return true
	var cells: int = flow_field.get_distance_cells(pos)
	return cells >= 0 and float(cells) * FlowField.NAV_CELL <= limit


func _nearest_valid_spawn(from: Vector2) -> Vector2:
	## `from` if a body has room there (always, in an open arena), otherwise the closest spot where
	## it does. For everything placed at a fixed offset instead of picked from the ring.
	return from if flow_field == null else flow_field.nearest_clear(from)


func _pick_pack_offset(base: Vector2, spread: float) -> Vector2:
	## Return a random offset from base that passes walkability+reachability.
	## Falls back to base itself (which was already validated) if all attempts fail.
	for _i in range(8):
		var candidate: Vector2 = base + Vector2(randf_range(-spread, spread), randf_range(-spread, spread))
		if _is_valid_spawn(candidate):
			return candidate
	return base


func _get_spawn_position() -> Vector2:
	if by_rooms:
		return _get_room_spawn_position()
	## Prefer zone-based when zones are registered.
	if not _spawn_zones.is_empty():
		var zone_pos: Vector2 = _get_zone_spawn_position()
		if not is_nan(zone_pos.x):
			return zone_pos
	## Fallback: jittered-radius circle clamped to arena bounds, up to 12 attempts.
	const SPAWN_RADIUS: float = 340.0
	const RADIUS_JITTER: float = 40.0
	const INNER_MARGIN: float = 20.0
	var center: Vector2 = player_ref.global_position if player_ref else Vector2.ZERO
	var safe_bounds := Rect2(
		arena_bounds.position + Vector2(INNER_MARGIN, INNER_MARGIN),
		arena_bounds.size - Vector2(INNER_MARGIN * 2.0, INNER_MARGIN * 2.0)
	)
	var last_candidate: Vector2 = center
	for _attempt in range(12):
		var angle: float = randf() * TAU
		var radius: float = SPAWN_RADIUS + randf_range(-RADIUS_JITTER, RADIUS_JITTER)
		var candidate: Vector2 = center + Vector2(cos(angle), sin(angle)) * radius
		candidate.x = clampf(candidate.x, safe_bounds.position.x, safe_bounds.end.x)
		candidate.y = clampf(candidate.y, safe_bounds.position.y, safe_bounds.end.y)
		last_candidate = candidate
		if _is_valid_spawn(candidate):
			return candidate
	## Final fallback: snap to nearest walkable+reachable cell so spawning never hard-fails.
	return _nearest_valid_spawn(last_candidate)


func _get_zone_spawn_position() -> Vector2:
	## The ring: inside `outer`, outside `inner`. See "Spawn locality" at the top of the file.
	var view: Rect2 = _view_rect()
	var inner: Rect2 = view.grow(OFFSCREEN_MARGIN)
	var outer: Rect2 = inner.grow(SPAWN_REACH)

	## Weighted list of phase-eligible zones that reach into the ring. Weight is density times
	## the overlap area, so a zone barely clipping the ring doesn't draw as often as one filling it.
	var phase_tag: String = "Phase" + str(GameManager.get_effective_phase())
	var eligible: Array = []
	var total_weight: float = 0.0
	for z in _spawn_zones:
		var zphase: String = z.phase
		if zphase != "Any" and zphase != phase_tag:
			continue
		var zrect: Rect2 = z.rect
		for slice: Rect2 in _ring_slices(zrect.intersection(outer), inner):
			var w: float = _DENSITY_WEIGHTS.get(z.density, 2.0) * slice.get_area()
			eligible.append({"zone": z, "weight": w, "rect": slice})
			total_weight += w
	var ppos: Vector2 = player_ref.global_position if player_ref else Vector2.ZERO
	while not eligible.is_empty():
		## Weighted random select.
		var roll: float = randf() * total_weight
		var cumulative: float = 0.0
		var picked: Dictionary = eligible[0]
		for entry in eligible:
			cumulative += entry.weight
			if roll <= cumulative:
				picked = entry
				break

		## Random points in that slice (already wholly off-screen), checking the zone's own min
		## distance and walkability.
		var rect: Rect2 = picked.rect
		var min_dist: float = picked.zone.min_distance_from_player
		for _attempt in range(ZONE_SPAWN_ATTEMPTS):
			var candidate := Vector2(
				randf_range(rect.position.x, rect.end.x),
				randf_range(rect.position.y, rect.end.y)
			)
			if candidate.distance_to(ppos) >= min_dist and _is_valid_spawn(candidate):
				return candidate

		## Nothing standable in that slice — all wall, or on a room map too long a walk round.
		## Try the rest of the ring before giving up on it: the caller's fallback is a plain
		## circle that ignores zones and can land in view.
		eligible.erase(picked)
		total_weight -= picked.weight

	return Vector2(NAN, NAN)


## The parts of `r` lying outside `hole`, as up to four non-overlapping strips (full-width
## above and below, then left and right within hole's rows). Sampling these directly means no
## draw is wasted inside the view, which in a one-screen-wide descent is most of any zone.
func _ring_slices(r: Rect2, hole: Rect2) -> Array[Rect2]:
	var out: Array[Rect2] = []
	if r.get_area() <= 0.0:
		return out
	if not r.intersects(hole):
		out.append(r)
		return out
	if r.position.y < hole.position.y:
		out.append(Rect2(r.position.x, r.position.y, r.size.x, hole.position.y - r.position.y))
	if r.end.y > hole.end.y:
		out.append(Rect2(r.position.x, hole.end.y, r.size.x, r.end.y - hole.end.y))
	var band_top: float = maxf(r.position.y, hole.position.y)
	var band_h: float = minf(r.end.y, hole.end.y) - band_top
	if band_h > 0.0:
		if r.position.x < hole.position.x:
			out.append(Rect2(r.position.x, band_top, hole.position.x - r.position.x, band_h))
		if r.end.x > hole.end.x:
			out.append(Rect2(hole.end.x, band_top, r.end.x - hole.end.x, band_h))
	return out


## What the player can currently see, in world space. Falls back to a viewport-sized rect on
## the player when there is no active camera (headless tests, scene teardown).
func _view_rect() -> Rect2:
	var ppos: Vector2 = player_ref.global_position if player_ref else Vector2.ZERO
	var vp: Viewport = player_ref.get_viewport() if player_ref and player_ref.is_inside_tree() else null
	if vp == null:
		return Rect2(ppos - Vector2(320.0, 180.0), Vector2(640.0, 360.0))
	var size: Vector2 = vp.get_visible_rect().size
	var cam: Camera2D = vp.get_camera_2d()
	if cam == null:
		return Rect2(ppos - size * 0.5, size)
	size /= cam.zoom
	return Rect2(cam.get_screen_center_position() - size * 0.5, size)


## Edge spawn: pick a random point near one of the 4 arena walls (for Carriers).
## Retries up to 8 times to find a walkable+reachable edge cell.
func _get_edge_spawn_position() -> Vector2:
	if by_rooms:
		return _get_room_spawn_position()
	## Level zones (descent / LDtk): the "arena edge" is the far end of a ~4800px stack, so a
	## carrier placed there never reaches the player. Use the same off-screen ring as waves.
	if not _spawn_zones.is_empty():
		var ring_pos: Vector2 = _get_zone_spawn_position()
		if not is_nan(ring_pos.x):
			return ring_pos
	const EDGE_INSET: float = 16.0
	var last_candidate := Vector2.ZERO
	for _attempt in range(8):
		var edge: int = randi() % 4
		var x: float
		var y: float
		match edge:
			0:  ## Top
				x = randf_range(arena_bounds.position.x + 20.0, arena_bounds.end.x - 20.0)
				y = arena_bounds.position.y + EDGE_INSET
			1:  ## Bottom
				x = randf_range(arena_bounds.position.x + 20.0, arena_bounds.end.x - 20.0)
				y = arena_bounds.end.y - EDGE_INSET
			2:  ## Left
				x = arena_bounds.position.x + EDGE_INSET
				y = randf_range(arena_bounds.position.y + 20.0, arena_bounds.end.y - 20.0)
			_:  ## Right
				x = arena_bounds.end.x - EDGE_INSET
				y = randf_range(arena_bounds.position.y + 20.0, arena_bounds.end.y - 20.0)
		last_candidate = Vector2(x, y)
		if _is_valid_spawn(last_candidate):
			return last_candidate
	return last_candidate

## Any type in the waves may come as an elite, except two: one that hides, because nobody would see the
## glow before it strikes, and one whose elite touch would kill the frailest character from full health in
## a calm run. This was a list of ids until 2026-12-25, and enemies added later never got onto it: apart
## from the Cave, no biome sent a single elite from phase 3 on.
func _may_be_elite(enemy_id: String) -> bool:
	var def: EnemyDefinition = _defs.get(enemy_id)
	if def == null or "Stealth" in def.tags:
		return false
	var phase_idx: int = clampi(GameManager.get_effective_phase() - 1, 0, 4)
	return def.contact_damage * _dmg_mult(phase_idx) * ELITE_TOUCH_MULT < CharacterData.lowest_base_hp()


## Elite chance: 5% base, +0.4% every 30 seconds, +3% per phase beyond phase 1,
## +instability tier bonus (up to +20% at Critical), soft cap 50%
func _get_elite_chance() -> float:
	var phase_bonus: float = (GameManager.get_effective_phase() - 1) * 0.03
	var instability_bonus: float = GameManager.get_instability_elite_bonus()
	return clampf(0.05 + (GameManager.run_time / 30.0) * 0.004 + phase_bonus + instability_bonus, 0.05, 0.50)
