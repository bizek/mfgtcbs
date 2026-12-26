class_name ProjectileManager
extends Node2D
## Centralized projectile manager. Parallel-array state and pooled rendering via _draw().
## Eliminates per-projectile Node2D overhead. All movement, hit detection, and
## rendering in one place. Owned by combat_manager. Consumes SpatialGrid for hit detection.

const POOL_SIZE := 256

## Deliberate-pacing rebalance 2026-06-23 — projectile travel-speed slowdown so
## shots can be read and dodged. Applied per faction at spawn time to the actual
## velocity/speed only; max_range is left untouched, so a projectile still covers
## the same distance (it just takes longer). Tuning these two numbers is the
## single lever for projectile readability. See docs/pacing_rebalance.md.
const PLAYER_PROJECTILE_SPEED_SCALE: float = 0.55   ## deliberate-pacing rebalance 2 2026-07-07 (was 0.65)
const ENEMY_PROJECTILE_SPEED_SCALE: float = 0.5      ## deliberate-pacing rebalance 2 2026-07-07 (was 0.6)

## 8-direction names indexed by angle sector.
const DIR_NAMES: Array[String] = ["e", "se", "s", "sw", "w", "nw", "n", "ne"]

## Degrees between the extra shots projectile_count grants on an "aimed_single" pattern.
const AIMED_EXTRA_FAN: float = 6.0

## How deep into a wall a straight shot gets before it stops (room maps only). Enough that a shot
## skimming along a wall is not eaten by it, and an arrow lands on the brick face, not at its foot.
const WALL_DEPTH: float = 8.0

## A shot that a reflecting elite sends back costs at most this share of the frailest character's health.
const RETURNED_MAX_SHARE: float = 0.5

## World bounds for expiry. Defaults to arena ±800 x ±600 with margin.
## Call set_world_bounds() when entering descent mode.
var BOUNDS_MIN_X := -850.0
var BOUNDS_MAX_X := 850.0
var BOUNDS_MIN_Y := -650.0
var BOUNDS_MAX_Y := 650.0


func set_world_bounds(min_pos: Vector2, max_pos: Vector2) -> void:
	BOUNDS_MIN_X = min_pos.x
	BOUNDS_MIN_Y = min_pos.y
	BOUNDS_MAX_X = max_pos.x
	BOUNDS_MAX_Y = max_pos.y

var spatial_grid: SpatialGrid
var combat_manager: Node2D

# --- Pool state ---
var _count: int = 0
var _free_list: Array[int] = []

# --- Parallel arrays: core state ---
var _positions: PackedVector2Array
var _velocities: PackedVector2Array
var _factions: PackedInt32Array
var _target_factions: PackedInt32Array
var _distances: PackedFloat32Array
var _hit_radius_sqs: PackedFloat32Array
var _alive: PackedByteArray
var _speeds: PackedFloat32Array
var _max_ranges: PackedFloat32Array
var _motion_types: PackedInt32Array  # 0=directional, 1=aimed, 2=homing

# --- References ---
var _configs: Array = []
var _sources: Array = []
var _abilities: Array = []
var _targets: Array = []

# --- Arc state ---
var _arc_starts: PackedVector2Array
var _arc_ends: PackedVector2Array
var _arc_times: PackedFloat32Array
var _arc_durations: PackedFloat32Array
var _arc_heights: PackedFloat32Array

# --- Pierce tracking ---
var _hit_lists: Array = []
## Per slot: the hit list shared by every projectile of one cast (ProjectileConfig.volley_shares_hits),
## or null. Separate from _hit_lists, which also counts pierce for its own projectile.
var _group_hits: Array = []
## Set by spawn_projectiles while it spawns one cast, so spawn() can hand each slot the cast's list.
var _cast_group = null
var _pierce_counts: PackedInt32Array

# --- Bounce tracking ---
var _bounce_counts: PackedInt32Array

# --- Combo state ---
var _initial_pierce_counts: PackedInt32Array  ## Phase Bolt: restore pierce to this on bounce
var _has_bounced: PackedByteArray             ## Ice Ball / Spiral Orbit: non-zero if bounced ≥ once

# --- Rendering state ---
var _textures: Array = []
var _visual_scales: PackedVector2Array
var _rotations: PackedFloat32Array

# --- Animation state ---
var _anim_frame_idx: PackedInt32Array
var _anim_frame_timer: PackedFloat32Array

# --- Impact VFX config ---
var _impact_sprite_frames: Array = []
var _impact_animations: Array = []

const MOTION_DIRECTIONAL := 0
const MOTION_AIMED := 1
const MOTION_HOMING := 2


func _ready() -> void:
	_init_pool()


func _init_pool() -> void:
	_positions.resize(POOL_SIZE)
	_velocities.resize(POOL_SIZE)
	_factions.resize(POOL_SIZE)
	_target_factions.resize(POOL_SIZE)
	_distances.resize(POOL_SIZE)
	_hit_radius_sqs.resize(POOL_SIZE)
	_alive.resize(POOL_SIZE)
	_speeds.resize(POOL_SIZE)
	_max_ranges.resize(POOL_SIZE)
	_motion_types.resize(POOL_SIZE)

	_arc_starts.resize(POOL_SIZE)
	_arc_ends.resize(POOL_SIZE)
	_arc_times.resize(POOL_SIZE)
	_arc_durations.resize(POOL_SIZE)
	_arc_heights.resize(POOL_SIZE)

	_pierce_counts.resize(POOL_SIZE)
	_bounce_counts.resize(POOL_SIZE)
	_initial_pierce_counts.resize(POOL_SIZE)
	_has_bounced.resize(POOL_SIZE)
	_visual_scales.resize(POOL_SIZE)
	_rotations.resize(POOL_SIZE)
	_anim_frame_idx.resize(POOL_SIZE)
	_anim_frame_timer.resize(POOL_SIZE)

	_configs.resize(POOL_SIZE)
	_sources.resize(POOL_SIZE)
	_abilities.resize(POOL_SIZE)
	_targets.resize(POOL_SIZE)
	_hit_lists.resize(POOL_SIZE)
	_group_hits.resize(POOL_SIZE)
	_textures.resize(POOL_SIZE)
	_impact_sprite_frames.resize(POOL_SIZE)
	_impact_animations.resize(POOL_SIZE)

	for i in POOL_SIZE:
		_alive[i] = 0
		_anim_frame_idx[i] = 0
		_anim_frame_timer[i] = 0.0
		_configs[i] = null
		_sources[i] = null
		_abilities[i] = null
		_targets[i] = null
		_hit_lists[i] = []
		_group_hits[i] = null
		_textures[i] = null
		_impact_sprite_frames[i] = null
		_impact_animations[i] = ""
		_initial_pierce_counts[i] = 0
		_has_bounced[i] = 0


func _claim_slot() -> int:
	if not _free_list.is_empty():
		return _free_list.pop_back()
	if _count < POOL_SIZE:
		var slot := _count
		_count += 1
		return slot
	push_warning("ProjectileManager: pool exhausted (%d slots)" % POOL_SIZE)
	return -1


func _release_slot(i: int) -> void:
	_alive[i] = 0
	_sources[i] = null
	_abilities[i] = null
	_targets[i] = null
	_configs[i] = null
	_textures[i] = null
	_hit_lists[i].clear()
	_group_hits[i] = null
	_impact_sprite_frames[i] = null
	_initial_pierce_counts[i] = 0
	_has_bounced[i] = 0
	_free_list.append(i)


# --- Spawning ---

func spawn(source: Node2D, ability, config: ProjectileConfig,
		direction: Vector2, tracking_target: Node2D, offset: Vector2) -> void:
	var i := _claim_slot()
	if i < 0:
		return

	var src_faction: int = int(source.faction)
	## Deliberate-pacing slowdown — slow the travel speed, keep max_range intact.
	var speed_scale: float = PLAYER_PROJECTILE_SPEED_SCALE if src_faction == 0 else ENEMY_PROJECTILE_SPEED_SCALE
	var scaled_speed: float = config.speed * speed_scale

	_alive[i] = 1
	_positions[i] = source.global_position + offset
	_speeds[i] = scaled_speed
	_max_ranges[i] = config.max_range
	_distances[i] = 0.0
	_hit_radius_sqs[i] = config.hit_radius * config.hit_radius
	_factions[i] = src_faction
	_target_factions[i] = 1 if src_faction == 0 else 0
	_velocities[i] = direction * scaled_speed
	if not config.use_directional_anims:
		_rotations[i] = direction.angle() + config.rotation_offset
	else:
		_rotations[i] = 0.0

	_configs[i] = config
	_sources[i] = source
	_abilities[i] = ability
	_targets[i] = tracking_target
	_hit_lists[i] = []
	_group_hits[i] = _cast_group
	_pierce_counts[i] = config.pierce_count
	_bounce_counts[i] = config.bounce_count
	_initial_pierce_counts[i] = config.pierce_count_base if config.pierce_resets_on_bounce else config.pierce_count
	_has_bounced[i] = 0

	match config.motion_type:
		"directional":
			_motion_types[i] = MOTION_DIRECTIONAL
		"aimed":
			_motion_types[i] = MOTION_AIMED
		"homing":
			_motion_types[i] = MOTION_HOMING
		_:
			_motion_types[i] = MOTION_DIRECTIONAL

	_arc_heights[i] = config.arc_height
	if config.arc_height > 0.0:
		_arc_starts[i] = _positions[i]
		if is_instance_valid(tracking_target):
			_arc_ends[i] = tracking_target.global_position
		else:
			var range_dist := config.max_range if config.max_range > 0.0 else 200.0
			_arc_ends[i] = _positions[i] + direction * range_dist
		var initial_dist := _positions[i].distance_to(_arc_ends[i])
		_arc_durations[i] = initial_dist / maxf(scaled_speed, 1.0)
		_arc_times[i] = 0.0

	_visual_scales[i] = config.visual_scale
	_anim_frame_idx[i] = 0
	_anim_frame_timer[i] = 0.0
	_textures[i] = _resolve_texture(config, direction)
	_impact_sprite_frames[i] = config.impact_sprite_frames
	_impact_animations[i] = config.impact_animation if config.impact_animation != "" else ""

	queue_redraw()


func _resolve_texture(config: ProjectileConfig, direction: Vector2) -> Texture2D:
	if not config.sprite_frames:
		return null
	var anim_name: String
	if config.use_directional_anims:
		anim_name = _direction_to_anim(direction)
	elif config.animation != "":
		anim_name = config.animation
	else:
		return null
	if not config.sprite_frames.has_animation(anim_name):
		return null
	if config.sprite_frames.get_frame_count(anim_name) == 0:
		return null
	return config.sprite_frames.get_frame_texture(anim_name, 0)


# --- Processing ---

func _advance_animation(i: int, delta: float) -> void:
	var config: ProjectileConfig = _configs[i]
	if not config:
		return
	var sf: SpriteFrames = config.sprite_frames
	if not sf:
		return
	var anim: String = config.animation
	if anim == "" or not sf.has_animation(anim):
		return
	var frame_count: int = sf.get_frame_count(anim)
	if frame_count <= 1:
		return
	var fps: float = sf.get_animation_speed(anim)
	if fps <= 0.0:
		return
	_anim_frame_timer[i] += delta
	var spf: float = 1.0 / fps
	while _anim_frame_timer[i] >= spf:
		_anim_frame_timer[i] -= spf
		_anim_frame_idx[i] = (_anim_frame_idx[i] + 1) % frame_count
		_textures[i] = sf.get_frame_texture(anim, _anim_frame_idx[i])


func _process(delta: float) -> void:
	var any_active := false
	for i in _count:
		if not _alive[i]:
			continue
		any_active = true
		_advance_animation(i, delta)
		if _arc_heights[i] > 0.0:
			_process_arc(i, delta)
		else:
			_process_linear(i, delta)
	if any_active:
		queue_redraw()


## Rotate `vel`'s heading toward `desired`, no faster than the config's turn-rate cap.
## An uncapped rate (0.0) returns `desired` outright — the legacy instant-snap every existing
## homing user (the Gravity mod combos) was built against, so they are untouched.
func _steer_toward(vel: Vector2, desired: Vector2, config: ProjectileConfig, delta: float) -> Vector2:
	if config == null or config.homing_turn_rate <= 0.0 or vel.length_squared() < 0.0001:
		return desired
	var cur: Vector2 = vel.normalized()
	var max_turn: float = deg_to_rad(config.homing_turn_rate) * delta
	return cur.rotated(clampf(cur.angle_to(desired), -max_turn, max_turn))


## Lock a seeking projectile onto the nearest live enemy inside its forward cone. Keeps an existing
## lock until that target dies OR has already been hit by this projectile, so a shot doesn't twitch
## between two enemies mid-flight — and a PIERCING shot moves on to the next body instead of
## circling back to the one it just went through. Until 2026-09-29 the lock held until death, so
## every seeking projectile with pierce (Scavenger arrows with Volley, the Deadeye's storm and fan
## bullets) orbited its first, still-living target until it expired: pierce never landed a second
## hit on any seeking shot (balance sim).
func _acquire_seek_target(i: int, config: ProjectileConfig) -> void:
	var cur = _targets[i]
	var hits: Array = _hit_lists[i]
	var group = _group_hits[i]   ## a volley's shared list: a sibling already hit these
	if is_instance_valid(cur) and cur.is_alive and not (cur in hits) \
			and not (group != null and cur in group):
		return
	_targets[i] = null
	if spatial_grid == null:
		return
	var heading: Vector2 = _velocities[i]
	if heading.length_squared() < 0.0001:
		return
	heading = heading.normalized()
	var radius_sq: float = config.seek_radius * config.seek_radius
	var cos_limit: float = cos(deg_to_rad(config.seek_cone))
	var best: Node2D = null
	var best_d: float = radius_sq
	for candidate in spatial_grid.get_nearby_in_range(_positions[i], _target_factions[i], radius_sq):
		if not is_instance_valid(candidate) or not candidate.is_alive or candidate in hits:
			continue
		if group != null and candidate in group:
			continue
		var to_c: Vector2 = candidate.global_position - _positions[i]
		var d: float = to_c.length_squared()
		if d < 1.0 or d >= best_d:
			continue
		if heading.dot(to_c / sqrt(d)) < cos_limit:
			continue   ## behind the arrow or too far off-axis — never whip backwards
		best_d = d
		best = candidate
	if best:
		_targets[i] = best


func _process_linear(i: int, delta: float) -> void:
	var cfg: ProjectileConfig = _configs[i]
	## Seeking (Scavenger arrows): a projectile with no live target looks for prey roughly AHEAD.
	## Runs for "directional" motion too, which is the whole point — it flies straight until it
	## finds something, so the shot still goes where it was pointed.
	var seeks: bool = cfg != null and cfg.seek_radius > 0.0
	if seeks:
		_acquire_seek_target(i, cfg)
	if _motion_types[i] == MOTION_HOMING or seeks:
		var config: ProjectileConfig = cfg
		## Bloodhound (Gravity + DOT): re-evaluate target each frame, prefer bleeding enemies
		if config and config.homing_prefers_bleeding and spatial_grid:
			var best: Node2D = null
			var best_score: float = INF
			for candidate in spatial_grid.get_nearby(_positions[i], _target_factions[i]):
				if not is_instance_valid(candidate) or not candidate.is_alive:
					continue
				var d: float = _positions[i].distance_to(candidate.global_position)
				## Bleeding targets get a 50% distance bonus (appear "closer" in scoring)
				var score: float = d * (0.5 if candidate.status_effect_component.has_status("bleed") else 1.0)
				if score < best_score:
					best_score = score
					best = candidate
			if best:
				_targets[i] = best
		var tgt = _targets[i]
		if is_instance_valid(tgt) and tgt.is_alive:
			var desired: Vector2 = (tgt.global_position - _positions[i]).normalized()
			var dir: Vector2 = _steer_toward(_velocities[i], desired, config, delta)
			_velocities[i] = dir * _speeds[i]
			if config and config.use_directional_anims:
				_textures[i] = _resolve_texture(config, dir)

	_positions[i] += _velocities[i] * delta
	_distances[i] += _speeds[i] * delta

	if _max_ranges[i] > 0.0 and _distances[i] >= _max_ranges[i]:
		_fire_on_expire(i)
		_release_slot(i)
		return

	var pos := _positions[i]
	if pos.x < BOUNDS_MIN_X or pos.x > BOUNDS_MAX_X or pos.y < BOUNDS_MIN_Y or pos.y > BOUNDS_MAX_Y:
		# Ricochet: reflect off arena walls instead of expiring
		if _bounce_counts[i] > 0:
			var vel := _velocities[i]
			if pos.x < BOUNDS_MIN_X or pos.x > BOUNDS_MAX_X:
				vel.x = -vel.x
				_positions[i].x = clampf(pos.x, BOUNDS_MIN_X, BOUNDS_MAX_X)
			if pos.y < BOUNDS_MIN_Y or pos.y > BOUNDS_MAX_Y:
				vel.y = -vel.y
				_positions[i].y = clampf(pos.y, BOUNDS_MIN_Y, BOUNDS_MAX_Y)
			_velocities[i] = vel
			_rotations[i] = vel.angle()
			_bounce_counts[i] -= 1
			_on_bounce(i)
		else:
			_fire_on_expire(i)
			_release_slot(i)
		return

	if _is_in_wall(pos, _velocities[i]):
		_execute_impact_aoe(i, null)
		_spawn_impact_vfx(i)
		_fire_on_expire(i)
		_release_slot(i)
		return

	_check_hits(i)


## Straight shots only: a lobbed one (_process_arc) goes over the wall.
func _is_in_wall(pos: Vector2, vel: Vector2) -> bool:
	var ff: FlowField = combat_manager.flow_field if combat_manager else null
	if ff == null or not ff.walls_block_sight or ff.is_walkable(pos):
		return false
	return not ff.is_walkable(pos - vel.normalized() * WALL_DEPTH)


func _process_arc(i: int, delta: float) -> void:
	_arc_times[i] += delta
	if _arc_durations[i] <= 0.0:
		_release_slot(i)
		return

	var tgt = _targets[i]
	if is_instance_valid(tgt) and tgt.is_alive:
		_arc_ends[i] = tgt.global_position

	var t := clampf(_arc_times[i] / _arc_durations[i], 0.0, 1.0)
	var start := _arc_starts[i]
	var end := _arc_ends[i]
	var arc_h := _arc_heights[i]

	var base_pos := start.lerp(end, t)
	var arc_offset := 4.0 * arc_h * t * (1.0 - t)
	_positions[i] = Vector2(base_pos.x, base_pos.y - arc_offset)

	var dx := end.x - start.x
	var dy := (end.y - start.y) - 4.0 * arc_h * (1.0 - 2.0 * t)
	_rotations[i] = atan2(dy, dx)

	if t >= 1.0:
		_check_hits(i)
		_spawn_impact_vfx(i)
		_release_slot(i)
		return

	var pos := _positions[i]
	if pos.x < BOUNDS_MIN_X or pos.x > BOUNDS_MAX_X or pos.y < BOUNDS_MIN_Y or pos.y > BOUNDS_MAX_Y:
		_release_slot(i)
		return

	_check_hits(i)


func _check_hits(i: int) -> void:
	if not spatial_grid:
		return
	var nearby: Array = spatial_grid.get_nearby(_positions[i], _target_factions[i])
	var hit_radius_sq: float = _hit_radius_sqs[i]
	var pos: Vector2 = _positions[i]
	var hits: Array = _hit_lists[i]
	var group = _group_hits[i]
	for tgt in nearby:
		if tgt in hits:
			continue
		if group != null and tgt in group:
			continue   ## a sibling from the same volley already hit it: fly on
		if not is_instance_valid(tgt):
			continue
		if pos.distance_squared_to(tgt.global_position) <= hit_radius_sq:
			## Reflecting elite: reverse projectile back toward player faction
			if _factions[i] == 0:
				var se_comp = tgt.get("status_effect_component")
				if se_comp != null and se_comp.has_status("elite_reflecting"):
					_velocities[i] = -_velocities[i].normalized() * _speeds[i]
					_rotations[i] = _velocities[i].angle()
					_target_factions[i] = 0
					_factions[i] = 1
					_sources[i] = tgt
					_hit_lists[i].clear()
					_configs[i] = _blunted(_configs[i])
					return
			_on_hit(i, tgt)
			if not _alive[i]:
				return


## The same shot for the way back. Its damage is meant for enemies with hundreds of health: the Spark's own
## fireball came back for 200 against 70.
func _blunted(config: ProjectileConfig) -> ProjectileConfig:
	var limit: float = CharacterData.lowest_base_hp() * RETURNED_MAX_SHARE
	var back: ProjectileConfig = config.duplicate()
	for list: String in ["on_hit_effects", "impact_aoe_effects"]:
		var effects: Array = []
		for effect: Resource in config.get(list):
			if effect is DealDamageEffect and effect.base_damage > limit:
				effect = effect.duplicate()
				effect.base_damage = limit
			effects.append(effect)
		back.set(list, effects)
	return back


func _on_hit(i: int, target_entity: Node2D) -> void:
	_hit_lists[i].append(target_entity)
	if _group_hits[i] != null:
		_group_hits[i].append(target_entity)
	_execute_effects(i, target_entity)
	_execute_impact_aoe(i, target_entity)
	_spawn_impact_vfx(i)
	## Ice Ball (Ricochet + Cryo): apply extra status on hits made after a bounce
	var config: ProjectileConfig = _configs[i]
	if config and _has_bounced[i] and config.bounced_hit_extra_apply != null:
		var source: Node2D = _sources[i]
		if is_instance_valid(source):
			EffectDispatcher.execute_effect(
					config.bounced_hit_extra_apply, source, target_entity,
					_abilities[i], combat_manager)
	var pierce: int = _pierce_counts[i]
	if pierce >= 0 and _hit_lists[i].size() > pierce:
		_fire_on_expire(i)
		_release_slot(i)


func _execute_effects(i: int, target_entity: Node2D) -> void:
	var config: ProjectileConfig = _configs[i]
	if not config:
		return
	var ability = _abilities[i]
	var raw_source = _sources[i]
	if not is_instance_valid(raw_source):
		return
	var source: Node2D = raw_source
	for effect in config.on_hit_effects:
		EffectDispatcher.execute_effect(effect, source, target_entity, ability, combat_manager)


func _execute_impact_aoe(i: int, primary_target: Node2D) -> void:
	var config: ProjectileConfig = _configs[i]
	if not config or config.impact_aoe_radius <= 0.0 or config.impact_aoe_effects.is_empty():
		return
	if not spatial_grid:
		return
	var ability = _abilities[i]
	var raw_source = _sources[i]
	if not is_instance_valid(raw_source):
		return
	var source: Node2D = raw_source
	var pos: Vector2 = _positions[i]
	var radius_sq: float = config.impact_aoe_radius * config.impact_aoe_radius
	var splash_targets: Array = spatial_grid.get_nearby_in_range(pos, _target_factions[i], radius_sq)
	for target in splash_targets:
		if target == primary_target:
			continue
		for effect in config.impact_aoe_effects:
			EffectDispatcher.execute_effect(effect, source, target, ability, combat_manager)


func _fire_on_expire(i: int) -> void:
	var config: ProjectileConfig = _configs[i]
	if not config or config.on_expire_effects.is_empty():
		return
	var source: Node2D = _sources[i]
	if not is_instance_valid(source):
		return
	var ability = _abilities[i]
	var expire_pos: Vector2 = _positions[i]
	# Calculate offset from source so sub-projectiles spawn at the expiry location
	var spawn_offset: Vector2 = expire_pos - source.global_position
	for effect in config.on_expire_effects:
		if effect is SpawnProjectilesEffect:
			var orig_offset: Vector2 = effect.spawn_offset
			effect.spawn_offset = spawn_offset
			spawn_projectiles(source, ability, effect, [])
			effect.spawn_offset = orig_offset
		else:
			EffectDispatcher.execute_effect(effect, source, null, ability, combat_manager)


func _on_bounce(i: int) -> void:
	## Called immediately after a wall bounce is processed.
	## Handles all mod combo effects that trigger on bounce.
	var config: ProjectileConfig = _configs[i]
	if not config:
		return
	var source: Node2D = _sources[i]
	var ability = _abilities[i]
	var bounce_pos: Vector2 = _positions[i]

	## Phase Bolt (Pierce + Ricochet): reset pierce counter to full on each bounce
	if config.pierce_resets_on_bounce:
		_pierce_counts[i] = _initial_pierce_counts[i]
		_hit_lists[i].clear()

	## Bouncing Grenade / Storm Breaker: fire impact AoE at the bounce position
	if config.explodes_on_bounce and config.impact_aoe_radius > 0.0 \
			and not config.impact_aoe_effects.is_empty() \
			and is_instance_valid(source) and spatial_grid:
		var r_sq := config.impact_aoe_radius * config.impact_aoe_radius
		var bounce_targets := spatial_grid.get_nearby_in_range(bounce_pos, _target_factions[i], r_sq)
		for bt in bounce_targets:
			if is_instance_valid(bt) and bt.is_alive:
				for eff in config.impact_aoe_effects:
					EffectDispatcher.execute_effect(eff, source, bt, ability, combat_manager)

	## Generic on-bounce AoE: apply effects to nearby enemies at bounce point
	## (Wildfire fire zones, Thunderball shock, Ricochet Razor bleed refresh, etc.)
	if config.on_bounce_aoe_radius > 0.0 and not config.on_bounce_aoe_effects.is_empty() \
			and is_instance_valid(source) and spatial_grid:
		var r_sq := config.on_bounce_aoe_radius * config.on_bounce_aoe_radius
		var nearby := spatial_grid.get_nearby_in_range(bounce_pos, _target_factions[i], r_sq)
		for nb in nearby:
			if is_instance_valid(nb) and nb.is_alive:
				for eff in config.on_bounce_aoe_effects:
					EffectDispatcher.execute_effect(eff, source, nb, ability, combat_manager)

	## Spiral Orbit (Gravity + Ricochet): re-acquire nearest enemy as homing target
	if config.re_home_after_bounce and spatial_grid:
		var best_tgt: Node2D = null
		var best_dist_sq: float = INF
		for candidate in spatial_grid.get_nearby(bounce_pos, _target_factions[i]):
			if is_instance_valid(candidate) and candidate.is_alive:
				var d_sq: float = bounce_pos.distance_squared_to(candidate.global_position)
				if d_sq < best_dist_sq:
					best_dist_sq = d_sq
					best_tgt = candidate
		_targets[i] = best_tgt

	_has_bounced[i] = 1


func _spawn_impact_vfx(i: int) -> void:
	var impact_sf: SpriteFrames = _impact_sprite_frames[i]
	if not impact_sf:
		return
	if not is_instance_valid(combat_manager):
		return
	var fx := VfxEffect.create(impact_sf, _impact_animations[i], false)
	fx.position = _positions[i]
	combat_manager.add_child(fx)


# --- Rendering ---

func _draw() -> void:
	for i in _count:
		if not _alive[i]:
			continue
		var tex: Texture2D = _textures[i]
		var pos := _positions[i]
		if not tex:
			# Procedural circle fallback for projectiles without textures
			var scl := _visual_scales[i]
			var r: float = 5.0 * scl.x
			var config: ProjectileConfig = _configs[i]
			var col: Color = config.fallback_color if config else Color(1.0, 0.5, 0.1, 0.9)
			draw_circle(pos, r * 1.6, Color(col.r, col.g, col.b, 0.22))
			draw_circle(pos, r, col)
			draw_circle(pos, r * 0.4, Color(1.0, 0.95, 0.75, 1.0))
			continue
		var rot := _rotations[i]
		var scl := _visual_scales[i]
		var size := tex.get_size()
		var half := size * 0.5
		## Per-projectile tint. Default WHITE = the sprite as authored, so every existing
		## projectile is untouched; the Ranger's quiver stance uses it to colour her own arrow
		## art per loaded head rather than substituting a different sheet (CLAUDE.md: wire the
		## pack's own pieces). Values above 1.0 are intentional — it's a heat, not a filter.
		var cfg_t: ProjectileConfig = _configs[i]
		var tint: Color = cfg_t.tint if cfg_t else Color.WHITE
		if rot == 0.0 and scl == Vector2.ONE:
			draw_texture(tex, pos - half, tint)
		else:
			draw_set_transform(pos, rot, scl)
			draw_texture(tex, -half, tint)
			draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


# --- Utility ---

static func _direction_to_anim(dir: Vector2) -> String:
	var angle := dir.angle()
	if angle < 0.0:
		angle += TAU
	var index := int(round(angle / (TAU / 8.0))) % 8
	return DIR_NAMES[index]


func spawn_projectiles(source: Node2D, ability,
		effect: Resource, targets: Array) -> void:
	## One cast, one shared hit list, when the config asks for it (a volley hits each enemy once).
	_cast_group = [] if effect.projectile != null and effect.projectile.volley_shares_hits else null
	match effect.spawn_pattern:
		"radial":
			_spawn_radial(source, ability, effect)
		"aimed_single":
			_spawn_aimed_single(source, ability, effect)
		"spread":
			_spawn_spread(source, ability, effect)
		"at_targets":
			_spawn_at_targets(source, ability, effect, targets)
	_cast_group = null


func _spawn_radial(source: Node2D, ability, effect: Resource) -> void:
	for i in effect.count:
		var angle := float(i) * TAU / float(effect.count)
		var dir := Vector2.from_angle(angle)
		spawn(source, ability, effect.projectile, dir, null, effect.spawn_offset)


func _spawn_spread(source: Node2D, ability, effect: Resource) -> void:
	## Spawn N projectiles in a cone aimed at the source's attack_target.
	var aim_target: Node2D = source.get("attack_target")
	if not is_instance_valid(aim_target) or not aim_target.is_alive:
		return
	var base_dir = (aim_target.global_position - (source.global_position + effect.spawn_offset)).normalized()
	var proj_count: int = effect.count
	var spread_rad: float = deg_to_rad(effect.spread_angle)
	var needs_target: bool = effect.projectile.motion_type == "homing" or effect.projectile.arc_height > 0.0
	for i in proj_count:
		var offset_angle: float = 0.0
		if proj_count > 1:
			offset_angle = -spread_rad * 0.5 + spread_rad * float(i) / float(proj_count - 1)
		var dir: Vector2 = base_dir.rotated(offset_angle)
		var proj_target: Node2D = aim_target if needs_target else null
		spawn(source, ability, effect.projectile, dir, proj_target, effect.spawn_offset)


func _spawn_aimed_single(source: Node2D, ability, effect: Resource) -> void:
	var aim_target: Node2D = source.get("attack_target")
	if not is_instance_valid(aim_target) or not aim_target.is_alive:
		return
	var dir = (aim_target.global_position - (source.global_position + effect.spawn_offset)).normalized()
	var needs_target: bool = effect.projectile.motion_type == "homing" or effect.projectile.arc_height > 0.0
	var proj_target: Node2D = aim_target if needs_target else null
	## `count` is normally 1 here, but the projectile_count stat (passive tree / upgrade nodes) is
	## folded into it before dispatch and this pattern used to DROP it — an aimed shot fired one
	## projectile no matter how many the build had earned. Shot #0 always flies dead on the aim
	## line; extras alternate out to either side in tight steps, so the stat adds shots without
	## ever vacating the line you pointed at (the mistake the old Double Shot fan made).
	for i in maxi(1, effect.count):
		@warning_ignore("integer_division")
		var rank: int = (i + 1) / 2         ## 0,1,1,2,2,... — deliberate integer division
		var side: int = rank * (1 if i % 2 == 1 else -1)
		var d: Vector2 = dir if side == 0 else dir.rotated(deg_to_rad(AIMED_EXTRA_FAN * float(side)))
		spawn(source, ability, effect.projectile, d, proj_target, effect.spawn_offset)


func _spawn_at_targets(source: Node2D, ability, effect: Resource,
		targets: Array) -> void:
	for t in targets:
		if not is_instance_valid(t) or not t.is_alive:
			continue
		var dir = (t.global_position - (source.global_position + effect.spawn_offset)).normalized()
		var homing_target: Node2D = t if effect.projectile.motion_type == "homing" else null
		spawn(source, ability, effect.projectile, dir, homing_target, effect.spawn_offset)


# --- Queries ---

func clear_tracking_target(entity: Node2D) -> void:
	for i in _count:
		if _alive[i] and _targets[i] == entity:
			_targets[i] = null


func get_active_count() -> int:
	var count := 0
	for i in _count:
		if _alive[i]:
			count += 1
	return count


func clear_all() -> void:
	for i in _count:
		if _alive[i]:
			_release_slot(i)
	_count = 0
	_free_list.clear()
