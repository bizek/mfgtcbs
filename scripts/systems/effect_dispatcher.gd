class_name EffectDispatcher
extends RefCounted
## Stateless utility. Dispatches typed effect sub-resources to the appropriate system.
## All effect dispatch sites (abilities, status ticks, status procs, projectile impacts)
## delegate here instead of maintaining their own type-switch.

static func execute_effect(effect: Resource, source: Node2D, target: Node2D,
		ability, combat_manager: Node2D,
		fallback_source: Node2D = null, is_reaction: bool = false) -> void:
	## Dispatch a single effect to a single target.
	## is_reaction: a debuff's trigger set this off (TriggerComponent). Its hits carry the mark.
	var source_alive: bool = is_instance_valid(source) and source.is_alive
	var target_alive: bool = is_instance_valid(target) and target.is_alive

	var cm_rng: RandomNumberGenerator = combat_manager.rng if combat_manager and combat_manager.get("rng") else null

	if effect is DealDamageEffect:
		if not source_alive or not target_alive:
			return
		var hit := DamageCalculator.calculate_damage(source, target, ability, effect, cm_rng)
		hit.is_reaction = is_reaction
		if hit.is_dodged:
			return
		target.take_damage(hit)
		# Leech: heal source for a percentage of damage dealt
		if not source.health.is_dead and hit.amount > 0.0:
			var leech: float = source.modifier_component.sum_modifiers("leech", "bonus")
			if leech > 0.0:
				var heal_amount: float = hit.amount * leech
				if source.status_effect_component.has_status("curse"):
					var curse_hit := DamageCalculator.calculate_curse_damage(
							source, source, heal_amount)
					source.take_damage(curse_hit)
				else:
					source.health.apply_healing(heal_amount)
					EventBus.on_heal.emit(source, source, heal_amount)

	elif effect is HealEffect:
		if not source_alive or not target_alive:
			return
		var heal_amount := DamageCalculator.calculate_healing(source, target, effect, cm_rng)
		if heal_amount > 0.0:
			if target.status_effect_component.has_status("curse"):
				var curse_hit := DamageCalculator.calculate_curse_damage(source, target, heal_amount)
				target.take_damage(curse_hit)
			elif not target.health.is_dead:
				target.health.apply_healing(heal_amount)
				EventBus.on_heal.emit(source, target, heal_amount)

	elif effect is ApplyStatusEffectData:
		var actual_target: Node2D = source if effect.apply_to_self else target
		var actual_alive: bool = (is_instance_valid(actual_target) and actual_target.is_alive)
		if not actual_alive:
			return
		var src: Node2D = source if source_alive else fallback_source
		if src == null:
			return
		var _dur: float = effect.duration
		if _dur < 0.0 and effect.status.base_duration > 0.0 \
				and src != null and src.get("modifier_component") != null:
			var _bonus: float = src.modifier_component.sum_modifiers("status_duration", "bonus")
			if _bonus > 0.0:
				_dur = effect.status.base_duration * (1.0 + _bonus)
		elif _dur > 0.0 and src != null and src.get("modifier_component") != null:
			var _bonus: float = src.modifier_component.sum_modifiers("status_duration", "bonus")
			if _bonus > 0.0:
				_dur *= (1.0 + _bonus)
		actual_target.status_effect_component.apply_status(
				effect.status, src, effect.stacks, _dur)

	elif effect is ApplyShieldEffect:
		if not source_alive or not target_alive:
			return
		var attr_val: float = 0.0
		if effect.scaling_attribute != "":
			attr_val = source.modifier_component.sum_modifiers(effect.scaling_attribute, "add")
		var shield_amount: float = effect.base_shield * (
				1.0 + attr_val * effect.scaling_coefficient)
		if shield_amount > 0.0:
			var shield_source_name: String = ability.ability_name if ability else "status_effect"
			target.health.add_shield(shield_amount, shield_source_name)

	elif effect is CleanseEffect:
		if not target_alive:
			return
		var src: Node2D = source if source_alive else fallback_source
		if src == null:
			return
		if effect.target_status_id != "":
			target.status_effect_component.force_remove_status(effect.target_status_id, src)
		else:
			target.status_effect_component.cleanse(effect.count, effect.target_type, src)

	elif effect is SpawnProjectilesEffect:
		if not combat_manager or not combat_manager.get("projectile_manager"):
			return
		combat_manager.projectile_manager.spawn_projectiles(source, ability, effect, [])

	elif effect is SummonEffect:
		if not combat_manager or not combat_manager.has_method("spawn_summon"):
			return
		combat_manager.spawn_summon(source, ability, effect)

	elif effect is ConsumeStacksEffect:
		if not target_alive:
			return
		var sec: StatusEffectComponent = target.status_effect_component
		var consumed: int = sec.consume_stacks(effect.status_id, effect.stacks_to_consume)
		if consumed > 0 and not effect.per_stack_effects.is_empty():
			for _i in consumed:
				for sub_effect in effect.per_stack_effects:
					execute_effect(sub_effect, source, target, ability, combat_manager, source,
							is_reaction)

	elif effect is ResurrectEffect:
		if not combat_manager or not combat_manager.has_method("revive_entity"):
			return
		var corpse: Node2D = combat_manager.get_nearest_corpse(source.global_position, source.faction)
		if corpse:
			combat_manager.revive_entity(corpse, effect.hp_percent, source)

	elif effect is ApplyModifierEffectData:
		if not target_alive:
			return
		target.modifier_component.add_modifier(effect.modifier)

	elif effect is AreaDamageEffect:
		if not source_alive:
			return
		if not combat_manager or not combat_manager.get("spatial_grid"):
			return
		var aoe_targets: Array = _get_area_targets(effect, source, target, combat_manager)
		var dmg_effect := DealDamageEffect.new()
		dmg_effect.damage_type = effect.damage_type
		dmg_effect.scaling_attribute = effect.scaling_attribute
		dmg_effect.scaling_coefficient = effect.scaling_coefficient
		dmg_effect.base_damage = effect.base_damage
		## Debuff blasts of one kind that overlap count once (TriggerComponent.BLAST_WINDOW). The kind
		## is what they deal, not the resource: a kit that copies a status copies its blast as well.
		var blast_kind: String = "%s %s" % [effect.damage_type, effect.base_damage]
		var total_aoe_damage: float = 0.0
		for aoe_target in aoe_targets:
			if not aoe_target.is_alive:
				continue
			if is_reaction and not aoe_target.trigger_component.take_blast(blast_kind):
				continue
			var hit: HitData = DamageCalculator.calculate_damage(
					source, aoe_target, ability, dmg_effect, cm_rng)
			hit.is_reaction = is_reaction
			if hit.is_dodged:
				continue
			aoe_target.take_damage(hit)
			total_aoe_damage += hit.amount
			## Per-hit effects (e.g. Galvanized Bleed spread, Conductor chain slow)
			for sub_effect in effect.on_hit_effects:
				execute_effect(sub_effect, source, aoe_target, ability, combat_manager, source,
						is_reaction)
		## Leech: AoE damage also heals source (Lifesteal + Shock, Lifesteal + Explosive, etc.)
		if total_aoe_damage > 0.0 and source_alive and not source.health.is_dead:
			var leech: float = source.modifier_component.sum_modifiers("leech", "bonus")
			if leech > 0.0:
				var heal_amount: float = total_aoe_damage * leech
				source.health.apply_healing(heal_amount)
				EventBus.on_heal.emit(source, source, heal_amount)

	elif effect is SetMaxStacksEffect:
		if not target_alive:
			return
		if effect.required_talent_id != "":
			var picks = target.get("talent_picks")
			if picks == null or not picks.has(effect.required_talent_id):
				return
		if target.status_effect_component.has_status(effect.status_id):
			target.status_effect_component.set_max_stacks(effect.status_id)
		elif effect.status:
			target.status_effect_component.apply_status(
					effect.status, target, effect.status.max_stacks)

	elif effect is GroundZoneEffect:
		if not combat_manager:
			return
		var zone_pos: Vector2
		if is_instance_valid(target):
			zone_pos = target.global_position
		elif is_instance_valid(source):
			zone_pos = source.global_position
		else:
			return
		combat_manager.spawn_ground_zone(effect, source, zone_pos)

	elif effect is DisplacementEffect:
		if not combat_manager or not combat_manager.get("displacement_system"):
			return
		combat_manager.displacement_system.execute(source, ability, effect, [target] if target else [])

	elif effect is SpawnTelegraphEffect:
		if not combat_manager or not combat_manager.get("telegraph_manager"):
			return
		var tel_target: Node2D = target if is_instance_valid(target) else source
		combat_manager.telegraph_manager.spawn(effect, source, tel_target)


static func execute_effects(effects: Array, source: Node2D, targets: Array,
		ability, combat_manager: Node2D,
		fallback_source: Node2D = null) -> void:
	## Convenience: dispatch an array of effects to an array of targets.
	for effect in effects:
		if effect is SpawnProjectilesEffect:
			if combat_manager and combat_manager.get("projectile_manager"):
				combat_manager.projectile_manager.spawn_projectiles(source, ability, effect, targets)
		elif effect is SummonEffect:
			execute_effect(effect, source, null, ability, combat_manager, fallback_source)
		elif effect is ResurrectEffect:
			execute_effect(effect, source, null, ability, combat_manager, fallback_source)
		elif effect is GroundZoneEffect:
			var zone_target: Node2D = targets[0] if not targets.is_empty() and is_instance_valid(targets[0]) else null
			execute_effect(effect, source, zone_target, ability, combat_manager, fallback_source)
		elif effect is SpawnTelegraphEffect:
			var tel_target: Node2D = targets[0] if not targets.is_empty() and is_instance_valid(targets[0]) else null
			execute_effect(effect, source, tel_target, ability, combat_manager, fallback_source)
		elif effect is DisplacementEffect:
			if combat_manager and combat_manager.get("displacement_system"):
				combat_manager.displacement_system.execute(source, ability, effect, targets)
		elif effect is OverflowChainEffect:
			_execute_overflow_chain(effect, source, targets, ability, combat_manager)
		elif effect is EchoAtNearbyEffect:
			## Source-relative, not target-relative: it finds its own positions, so dispatching it
			## once per target would fire the whole echo set N times.
			_execute_echo_at_nearby(effect, source, ability, combat_manager, fallback_source)
		elif effect is ApplyStatusEffectData and effect.apply_to_self:
			execute_effect(effect, source, source, ability, combat_manager, fallback_source)
		elif effect is AreaDamageEffect and (effect.around_self or effect.telegraph_id != ""):
			## A blow with a place of its own lands once, whoever it was meant for and whether or
			## not they are still alive (a boss can aim at a summon that dies during the wind-up).
			execute_effect(effect, source, null, ability, combat_manager, fallback_source)
		else:
			for target in targets:
				if is_instance_valid(target) and target.is_alive:
					execute_effect(effect, source, target, ability, combat_manager, fallback_source)


## Everyone an AreaDamageEffect hits. Where it lands decides whom it spares: see the resource.
static func _get_area_targets(effect: AreaDamageEffect, source: Node2D, target: Node2D,
		combat_manager: Node2D) -> Array:
	var grid: SpatialGrid = combat_manager.spatial_grid
	var enemy_faction: int = _get_enemy_faction(source)

	if effect.telegraph_id != "":
		var ground: Telegraph2D = combat_manager.telegraph_manager.find(source, effect.telegraph_id)
		if ground == null:
			push_error("AreaDamageEffect: no warning '%s' was given, so there is nowhere to land"
					% effect.telegraph_id)
			return []
		return grid.get_all(enemy_faction).filter(func(e) -> bool:   ## untyped: may be freed by now
			return is_instance_valid(e) and ground.covers(e.global_position))

	var radius_sq: float = effect.aoe_radius * effect.aoe_radius
	if effect.around_self:
		return grid.get_nearby_in_range(source.global_position, enemy_faction, radius_sq)

	if not is_instance_valid(target):
		return []
	## Directional melee: push the circle out along the source's aim so the hit lands in FRONT
	## rather than all around (see AreaDamageEffect.aoe_forward_offset). Duck-typed — a source
	## with no aim (every enemy) keeps the centred circle exactly as before.
	var aoe_center: Vector2 = target.global_position
	if effect.aoe_forward_offset != 0.0 and source.has_method("get_aim_direction"):
		var aim: Vector2 = source.get_aim_direction()
		if aim.length_squared() > 0.0:
			aoe_center += aim.normalized() * effect.aoe_forward_offset
	## Draw before the damage is dealt so the ring is already expanding as the numbers pop.
	## Duck-typed on the SOURCE: the player owns the pack sheet and the tween, and an enemy
	## AoE simply does not draw — which is the existing behaviour for every enemy AoE in the
	## game, so this adds nothing to their frame cost.
	if effect.vfx_shockwave and source.has_method("spawn_shockwave_at"):
		source.spawn_shockwave_at(aoe_center, effect.aoe_radius, effect.vfx_color)
	var hit: Array = grid.get_nearby_in_range(aoe_center, enemy_faction, radius_sq)
	hit.erase(target)
	return hit


## Ancestral Call. Replays a payload at up to `copies` other enemies near the source.
##
## Chosen by nearest-first with a separation gate rather than "the N closest": in a tight pack the
## three closest enemies are often within a few pixels of each other, and three impacts landing on
## the same spot looks like one impact with bad framerate. Spreading them is the whole read.
##
## The source is never its own echo target and neither is anything already picked, so the copies
## always land somewhere the real slam did not.
static func _execute_echo_at_nearby(effect: EchoAtNearbyEffect, source: Node2D,
		ability, combat_manager: Node2D, fallback_source: Node2D) -> void:
	if not is_instance_valid(source) or not source.is_alive:
		return
	if effect.copies <= 0 or effect.effects.is_empty():
		return
	var grid: SpatialGrid = combat_manager.spatial_grid if combat_manager else null
	if grid == null:
		return

	var enemy_faction: int = _get_enemy_faction(source)
	var radius_sq: float = effect.search_radius * effect.search_radius
	var candidates: Array = grid.get_nearby_in_range(source.global_position, enemy_faction, radius_sq)

	## Nearest first, so the echoes stay in the fight rather than wandering to the edge of range.
	candidates.sort_custom(func(a: Node2D, b: Node2D) -> bool:
		return source.global_position.distance_squared_to(a.global_position) \
			< source.global_position.distance_squared_to(b.global_position))

	var sep_sq: float = effect.min_separation * effect.min_separation
	var chosen: Array = []
	for c in candidates:
		if chosen.size() >= effect.copies:
			break
		if not is_instance_valid(c) or not c.is_alive:
			continue
		var too_close: bool = false
		for picked in chosen:
			if picked.global_position.distance_squared_to(c.global_position) < sep_sq:
				too_close = true
				break
		if too_close:
			continue
		chosen.append(c)

	for c in chosen:
		for e in effect.effects:
			execute_effect(e, source, c, ability, combat_manager, fallback_source)


static func _execute_overflow_chain(effect: OverflowChainEffect, source: Node2D,
		targets: Array, ability, combat_manager: Node2D) -> void:
	if not is_instance_valid(source) or not source.is_alive:
		return
	var grid: SpatialGrid = combat_manager.spatial_grid if combat_manager else null
	if not grid:
		return

	var enemy_faction: int = _get_enemy_faction(source)
	var range_sq: float = effect.max_range * effect.max_range
	var hit_set: Dictionary = {}
	var overflow_queue: Array = []

	for t in targets:
		if not is_instance_valid(t):
			continue
		if not t.health.is_dead:
			continue
		var overkill: float = t.health.last_overkill
		if overkill > 0.0:
			overflow_queue.append({overkill = overkill, from_pos = t.global_position})

	var chains_used: int = 0
	var overflow_damage_dealt: float = 0.0
	while not overflow_queue.is_empty() and chains_used < effect.max_chains:
		var entry: Dictionary = overflow_queue.pop_front()
		var overkill: float = entry.overkill
		var from_pos: Vector2 = entry.from_pos

		var best: Node2D = null
		var best_dist_sq: float = INF
		var pool: Array = grid.get_all(enemy_faction)
		for e in pool:
			if hit_set.has(e):
				continue
			if not e.is_alive:
				continue
			var d_sq: float = from_pos.distance_squared_to(e.global_position)
			if d_sq <= range_sq and d_sq < best_dist_sq:
				best_dist_sq = d_sq
				best = e

		if not best:
			break

		hit_set[best] = true
		chains_used += 1
		var hit: HitData = HitData.create(overkill, effect.damage_type, source, best, null)
		best.take_damage(hit)
		overflow_damage_dealt += overkill

		if best.health.is_dead and best.health.last_overkill > 0.0:
			overflow_queue.append({overkill = best.health.last_overkill, from_pos = best.global_position})

	if effect.heal_percent > 0.0 and is_instance_valid(source) and not source.health.is_dead:
		var heal_amount: float = overflow_damage_dealt * effect.heal_percent
		if heal_amount > 0.0:
			if source.status_effect_component.has_status("curse"):
				var curse_hit: HitData = DamageCalculator.calculate_curse_damage(
						source, source, heal_amount)
				source.take_damage(curse_hit)
			else:
				source.health.apply_healing(heal_amount)
				EventBus.on_heal.emit(source, source, heal_amount)


static func _get_enemy_faction(entity: Node2D) -> int:
	## Returns the enemy faction index for the given entity.
	## Convention: 0 = player/allies, 1 = enemies.
	return 1 if int(entity.faction) == 0 else 0
