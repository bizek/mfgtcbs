class_name ClassModFactory
extends RefCounted

## ClassModFactory — the ONE seam that applies CLASS mods (ClassModData) to a character's combo
## kit at build time. Mirrors the ModComboFactory / WeaponFactory.build_combo_modifiers pattern:
## data in, kit mutations out, no bespoke per-mod code paths in the combat scripts.
##
## player._load_combo builds the kit (ChainFactory.build_kit) and skills (SkillFactory.build_kit_skills),
## then calls:
##   ClassModFactory.apply_to_kit(kit_id, kit, active_ids)         # mutates light/heavy/channel
##   ClassModFactory.apply_to_skills(kit_id, skills, active_ids)   # mutates skill_q/skill_e/…
##   for m in ClassModFactory.build_modifiers(kit_id, active_ids): modifier_component.add_modifier(m)
##
## `active_ids` are the class-mod ids the player has EQUIPPED for the current character AND that
## belong to this kit (ProgressionManager.get_active_class_mods filters both). All modifiers this
## factory produces carry the source prefix "classmod_" so the player can strip them on rebuild.


## Mutate the { "light","heavy","channel" } kit abilities in place.
static func apply_to_kit(kit_id: String, kit: Dictionary, active_ids: Array) -> void:
	_apply_to_abilities(kit_id, kit, active_ids)


## Mutate the { slot: AbilityDefinition } skills dict in place.
static func apply_to_skills(kit_id: String, skills: Dictionary, active_ids: Array) -> void:
	_apply_to_abilities(kit_id, skills, active_ids)


## Apply run-scoped ability upgrade dicts (from UpgradeManager) to the kit/skills.
## Takes raw dicts directly rather than class mod IDs, using the same _apply_op_to_phase internals.
## Called by player._load_combo after class mods so run upgrades stack on top each rebuild.
static func apply_upgrade_dicts_to_kit(kit_id: String, kit: Dictionary, dicts: Array) -> void:
	_apply_dicts_to_abilities(kit_id, kit, dicts)


static func apply_upgrade_dicts_to_skills(kit_id: String, skills: Dictionary, dicts: Array) -> void:
	_apply_dicts_to_abilities(kit_id, skills, dicts)


## ── Anim-target validation ───────────────────────────────────────────────────────────────────
##
## Every phase-targeting entry in ClassModData / AbilityUpgradeData names its phase by ANIMATION
## NAME, and nothing enforces that the name still exists. When a kit edit renames or removes a
## phase, the matcher just stops matching: no error, no warning, no visible symptom. The player
## takes a level-up that reads "+35% damage, +20% radius" and receives nothing at all.
##
## This is not hypothetical. A sweep on 2026-08-02 found SEVEN dead entries at once — the
## Verdant's shapeshift removal (0f5dfed) orphaned `beast_attack`, `hound_attack` and
## `owl_attack`, and the Demon's heavy phase had been renamed `hellfire` → `hellfire_2`. All
## seven are fixed. This exists so the NEXT kit edit reports itself instead of rotting quietly.
##
## Returns one human-readable line per dead entry; empty means everything resolves.
static func validate_anim_targets(weapon_data: Dictionary = {}) -> Array[String]:
	var problems: Array[String] = []
	## Kit ids come from the content itself rather than a hardcoded list, so a kit added later
	## is covered without touching this function.
	var kit_ids: Dictionary = {}
	for src: Dictionary in [ClassModData.ALL, ClassModData.EVOLUTIONS, AbilityUpgradeData.ALL]:
		for entry_id: String in src:
			var kit: String = (src[entry_id] as Dictionary).get("kit", "")
			if kit != "":
				kit_ids[kit] = true

	for kit_id: String in kit_ids:
		## Pristine kit — no mods, no upgrades. Phase animation names are what we're checking,
		## and no op renames a phase, so the unmutated build is the right reference.
		## Kit graphs and skills are merged into one dict here. The game applies them in two
		## calls (apply_to_kit / apply_to_skills), but for "does this target hit anything at
		## all" the union is equivalent — and it lets a graph-less target find a skill phase.
		var abilities: Dictionary = ChainFactory.build_kit(kit_id, weapon_data)
		var skills: Dictionary = SkillFactory.build_kit_skills(kit_id, weapon_data)
		for slot: String in skills:
			abilities[slot] = skills[slot]

		for src: Dictionary in [ClassModData.ALL, ClassModData.EVOLUTIONS, AbilityUpgradeData.ALL]:
			for entry_id: String in src:
				var entry: Dictionary = src[entry_id]
				if not ClassModData.applies_to_kit(entry, kit_id):
					continue
				var op: String = entry.get("op", "")
				## Same exclusions the apply paths use: these ops never touch a phase.
				## "self_status" joins them — it hangs a permanent status on the PLAYER
				## (player.apply_ability_upgrade), the same way the generic pool's procs do, and
				## never reaches a choreography phase.
				if op == "modifier" or op == "kit_flag" or op == "self_status" or op == "":
					continue
				var target: Dictionary = entry.get("target", {})
				if target.is_empty():
					problems.append("%s (%s): op '%s' targets a phase but has no target dict"
						% [entry_id, kit_id, op])
					continue
				if _for_each_targeted_phase(abilities, target, Callable()) == 0:
					problems.append("%s (%s): target %s matches no phase — this entry does nothing"
						% [entry_id, kit_id, str(target)])
					continue
				## Second failure shape, one level finer: the target resolves to real phases and
				## the entry is STILL inert because none of them carries the field the op turns.
				## Only extend_window has this property — every phase can take iframes, a status
				## or a scale, but only a "wait" phase has a window to widen.
				##
				## The counter is boxed in an Array because GDScript lambdas capture locals BY
				## VALUE; incrementing a plain int inside the callable would leave the outer copy
				## at zero and this check would fire on everything.
				## These three all read the targeted phase's own AreaDamageEffect to scale from.
				## A target that resolves to phases carrying none is resolvable and silently
				## inert — an echo with an empty payload, or a zero-damage ring/zone.
				if op in ["echo_aoe", "add_shockwave", "add_ground_zone"]:
					var with_aoe: Array[int] = [0]
					_for_each_targeted_phase(abilities, target,
						func(phase: ChoreographyPhase) -> void:
							for e in phase.effects:
								if e is AreaDamageEffect:
									with_aoe[0] += 1
									return)
					if with_aoe[0] == 0:
						problems.append(("%s (%s): op '%s' target %s matches no phase carrying "
							+ "an AreaDamageEffect — there is nothing to scale from")
							% [entry_id, kit_id, op, str(target)])
				## A scale_aoe param that reaches NOTHING. Distinct from the target check above:
				## the target resolves, the phase has effects, and the multiplier still lands on
				## no field — a radius_mult aimed at a phase whose only effect is a projectile,
				## say. The pick then ships as a card that reads "+35% blast radius" and does
				## nothing at all, which is exactly what WIZARD FIREBALL EXPANSION did until
				## 2026-09-12.
				##
				## Asks _scale_effects itself rather than re-deriving which fields it touches
				## (rmult = dmult = 1.0, so this mutates nothing and the pristine kit built above
				## stays pristine).
				if op == "scale_aoe":
					var reach: Array[Vector2i] = [Vector2i.ZERO]
					_for_each_targeted_phase(abilities, target,
						func(phase: ChoreographyPhase) -> void:
							reach[0] += _scale_effects(phase.effects, 1.0, 1.0))
					var p: Dictionary = entry.get("params", {})
					if float(p.get("radius_mult", 1.0)) != 1.0 and reach[0].x == 0:
						problems.append(("%s (%s): radius_mult targets %s, which carries no radius "
							+ "_scale_effects can reach — the pick does nothing")
							% [entry_id, kit_id, str(target)])
					if float(p.get("damage_mult", 1.0)) != 1.0 and reach[0].y == 0:
						problems.append(("%s (%s): damage_mult targets %s, which carries no damage "
							+ "_scale_effects can reach — the pick does nothing")
							% [entry_id, kit_id, str(target)])
				if op == "extend_window":
					var windowed: Array[int] = [0]
					_for_each_targeted_phase(abilities, target,
						func(phase: ChoreographyPhase) -> void:
							if phase.exit_type == "wait":
								windowed[0] += 1)
					if windowed[0] == 0:
						problems.append(("%s (%s): extend_window target %s matches only phases "
							+ "with no cancel window (exit_type != \"wait\") — nothing to widen")
							% [entry_id, kit_id, str(target)])
	return problems


## Player-level ModifierDefinitions for "modifier" class mods (kit-agnostic stat buffs while
## equipped). source_name prefixed "classmod_" so player.reload/switch can remove them cleanly.
static func build_modifiers(kit_id: String, active_ids: Array) -> Array[ModifierDefinition]:
	var result: Array[ModifierDefinition] = []
	var sources: Array = []                      ## [id, entry] so source_name stays traceable
	for mod_id: String in active_ids:
		sources.append([mod_id, ClassModData.ALL.get(mod_id, {})])
	for evo_id: String in ClassModData.active_evolutions(kit_id, active_ids):
		sources.append([evo_id, ClassModData.EVOLUTIONS[evo_id]])

	for pair: Array in sources:
		var src_id: String = pair[0]
		var mod: Dictionary = pair[1]
		if not ClassModData.applies_to_kit(mod, kit_id) or mod.get("op", "") != "modifier":
			continue
		var params: Dictionary = mod.get("params", {})
		var m := ModifierDefinition.new()
		m.target_tag  = params.get("stat", "damage")
		m.operation   = params.get("op", "bonus")
		m.value       = params.get("value", 0.0)
		m.source_name = "classmod_" + src_id
		result.append(m)
	return result


# ── Internals ────────────────────────────────────────────────────────────────────

## Same as _apply_to_abilities but takes raw dicts (ability upgrade entries) instead of IDs.
static func _apply_dicts_to_abilities(kit_id: String, abilities: Dictionary, dicts: Array) -> void:
	for mod: Dictionary in dicts:
		if not ClassModData.applies_to_kit(mod, kit_id):
			continue
		var op: String = mod.get("op", "")
		if op == "modifier" or op == "kit_flag" or op == "":
			continue   ## modifier → ModifierComponent; kit_flag → read by the entity. Not phases.
		var params: Dictionary = mod.get("params", {})
		_for_each_targeted_phase(abilities, mod.get("target", {}),
			func(phase: ChoreographyPhase) -> void: _apply_op_to_phase(op, phase, params))


## Apply every phase-targeting class mod in `active_ids` to the abilities in `abilities`
## ({ graph_key: AbilityDefinition }). A mod applies to an ability when its target.graph matches
## the key (or graph is omitted → any key), scanning phases for target.anim.
static func _apply_to_abilities(kit_id: String, abilities: Dictionary, active_ids: Array) -> void:
	## Equipped mods, then any EVOLUTION whose requirements they satisfy. Evolutions are ordinary
	## entries with a `requires` gate, so they run through the same op switch — the capstone layer
	## needed no new machinery, which is the point (see ClassModData.EVOLUTIONS).
	var entries: Array = []
	for mod_id: String in active_ids:
		entries.append(ClassModData.ALL.get(mod_id, {}))
	for evo_id: String in ClassModData.active_evolutions(kit_id, active_ids):
		entries.append(ClassModData.EVOLUTIONS[evo_id])

	for mod: Dictionary in entries:
		if not ClassModData.applies_to_kit(mod, kit_id):
			continue
		var op: String = mod.get("op", "")
		if op == "modifier":
			continue   ## handled by build_modifiers, not a phase mutation
		if op == "kit_flag":
			continue   ## routing-level; the entity reads the equipped id itself (player._load_combo)
		var params: Dictionary = mod.get("params", {})
		_for_each_targeted_phase(abilities, mod.get("target", {}),
			func(phase: ChoreographyPhase) -> void: _apply_op_to_phase(op, phase, params))


## The ONE place a `target` dict is resolved against a { graph_key: AbilityDefinition } dict.
## Calls `fn` on every phase the target selects and returns how many it matched.
##
## The return value is the whole point of factoring this out: a target that matches ZERO phases
## is dead content — _apply_op_to_phase simply never runs, so the mod or upgrade is silently
## inert. Both apply paths and validate_anim_targets() share this function so the validator can
## never disagree with what the game actually does.
static func _for_each_targeted_phase(abilities: Dictionary, target: Dictionary,
		fn: Callable) -> int:
	var want_graph: String = target.get("graph", "")
	var want_anim: String  = target.get("anim", "")
	var matched: int = 0
	for key: String in abilities.keys():
		if want_graph != "" and key != want_graph:
			continue
		var ability: AbilityDefinition = abilities[key]
		if ability == null or ability.choreography == null:
			continue
		for phase: ChoreographyPhase in ability.choreography.phases:
			if want_anim != "" and phase.animation != want_anim:
				continue
			matched += 1
			if fn.is_valid():
				fn.call(phase)
	return matched


static func _apply_op_to_phase(op: String, phase: ChoreographyPhase, params: Dictionary) -> void:
	match op:
		"scale_aoe":
			var rmult: float = params.get("radius_mult", 1.0)
			var dmult: float = params.get("damage_mult", 1.0)
			_scale_effects(phase.effects, rmult, dmult)
		"add_pull":
			phase.effects.append(_pull_effect(params))
		"add_status":
			var apply := _status_effect(params)
			if apply != null:
				phase.effects.insert(_status_slot(phase, params.get("before", "")), apply)
		"add_projectile_status":
			## Injects a status into projectile on_hit_effects rather than the phase AoE pool.
			## Use for ranged phases (SpawnProjectilesEffect) so bleed/burn lands on each enemy hit.
			var apply := _status_effect(params)
			if apply != null:
				for eff in phase.effects:
					if eff is SpawnProjectilesEffect and eff.projectile != null:
						eff.projectile.on_hit_effects.append(apply)
		"add_projectiles":
			## Adds extra projectiles to a SpawnProjectilesEffect (Fan the Hammer +2, etc.).
			var add_n: int = params.get("count", 1)
			for eff in _projectile_effects(phase):
				eff.count += add_n
		## ── Level-up-layer ops (2026-08-24) ──────────────────────────────────────────
		## Neither of these is used by a class mod and neither should be. They exist to give the
		## level-up layer a vocabulary the mod layer cannot express — see the seam note in
		## AbilityUpgradeData. A mod is chosen in the hub before the run and is the right place
		## for numbers; these two change how a phase FEELS to press, which is a mid-run decision.
		"extend_window":
			## Multiplies the cancel-and-branch window — the seconds the runner spends in "wait"
			## letting you buffer the next input. Bigger window = the same chain is easier to
			## confirm, which lowers the execution floor instead of raising a number.
			##
			## Only "wait" phases HAVE a window: for anim_finished / displacement_complete the
			## field is unread, so multiplying it is a silent no-op. validate_anim_targets()
			## rejects a target whose phases are all windowless rather than let that ship.
			if phase.exit_type == "wait":
				phase.wait_duration *= float(params.get("window_mult", 1.0))
		"echo_aoe":
			## Ancestral Call. Clones the phase's own AreaDamageEffects into an EchoAtNearbyEffect
			## so the copies are literally the same slam, at reduced damage, landing on other
			## enemies. Authoring them as clones rather than hand-written numbers means a later
			## balance pass on the phase carries into its echoes for free.
			##
			## vfx_shockwave is forced ON regardless of the source effect: the real slam is legible
			## because the character plays the cataclysm animation, but an echo happens somewhere
			## the player is NOT standing and has no body to sell it. Without a ring it would be
			## damage numbers appearing out of nowhere — the exact failure this kit already had.
			var echo := EchoAtNearbyEffect.new()
			echo.copies = int(params.get("copies", 2))
			echo.search_radius = float(params.get("radius", 170.0))
			echo.min_separation = float(params.get("separation", 40.0))
			var dmult2: float = float(params.get("damage_mult", 0.6))
			var payload: Array[Resource] = []
			for eff2 in phase.effects:
				if eff2 is AreaDamageEffect:
					var clone: AreaDamageEffect = eff2.duplicate(true)
					clone.base_damage *= dmult2
					## Centred on the echo target, never pushed along the caster's aim — the
					## offset is authored for a swing leaving the BODY and means nothing out there.
					clone.aoe_forward_offset = 0.0
					clone.vfx_shockwave = true
					clone.vfx_color = Color(1.0, 0.55, 0.10, 0.9)
					payload.append(clone)
			if not payload.is_empty():
				echo.effects = payload
				phase.effects.append(echo)
		"add_shockwave":
			## Appends a NEW, wider damaging ring to the phase — not a scale of the existing hit.
			## Deliberately its own AoE so the pick reads as "and then a shockwave goes out",
			## with its own radius and its own visible ring, rather than the same hit being
			## quietly bigger. Damage is scaled off the phase's own AoE so an equipped mod or a
			## later balance pass carries into it, the same reasoning as echo_aoe.
			var wave_base: float = 0.0
			var wave_type: String = "Physical"
			for e3 in phase.effects:
				if e3 is AreaDamageEffect:
					wave_base = e3.base_damage
					wave_type = e3.damage_type
					break
			var wave := AreaDamageEffect.new()
			wave.damage_type = wave_type
			wave.base_damage = wave_base * float(params.get("damage_mult", 0.5))
			wave.aoe_radius = float(params.get("radius", 110.0))
			wave.vfx_shockwave = true
			wave.vfx_color = params.get("color", Color(1.0, 0.55, 0.10, 0.9))
			phase.effects.append(wave)
		"add_ground_zone":
			## Leaves a lingering zone where the hit landed. GroundZoneVfx already draws every zone
			## in the game from vfx_element, so this is visible without new art.
			var zone_base: float = 0.0
			var zone_type: String = "Physical"
			for e4 in phase.effects:
				if e4 is AreaDamageEffect:
					zone_base = e4.base_damage
					zone_type = e4.damage_type
					break
			var zone := GroundZoneEffect.new()
			zone.zone_id = str(params.get("zone_id", "upgrade_zone"))
			zone.radius = float(params.get("radius", 60.0))
			zone.duration = float(params.get("duration", 4.0))
			zone.tick_interval = float(params.get("tick", 0.5))
			zone.target_faction = "enemy"
			zone.vfx_element = str(params.get("element", "fire"))
			## Optional palette shift on the shared tileable, the way Blood Eruption recolours the
			## poison sheet to arterial red (docs/asset_inventory.md). Without this a Cursed pool
			## placed by an upgrade would come out green next to the one her own E drops.
			if params.has("tint"):
				zone.vfx_tint = params["tint"]
			var ztick := DealDamageEffect.new()
			ztick.damage_type = str(params.get("damage_type", zone_type))
			ztick.base_damage = zone_base * float(params.get("damage_mult", 0.15))
			zone.tick_effects = [ztick]
			phase.effects.append(zone)
		"add_iframes":
			## Turns a committed phase into a defensive option. The field and the runner support
			## already exist (bosses use it for dodge-through windows); nothing had ever set it
			## from data. Deliberately a boolean with no magnitude — max_rank is 1 because a
			## second application would set an already-true flag and visibly do nothing.
			phase.set_invulnerable = true


## Scale a pool of effects in place. Recurses one level into a status the phase applies, so ops still
## reach abilities that keep their payload on a status rather than directly on the phase — the
## Necromancer's Bone Swirl holds its grind damage on an aura and its bone burst on that aura's
## expiry, and without this its two "scale_aoe" mods would silently do nothing.
##
## The status is DUPLICATED before mutation: `add_status` hands out shared StatusFactory singletons,
## and scaling one in place would leak the buff into every other user of that status for the session.
## Apply a scale_aoe to a phase's effects, and REPORT what it actually reached:
## Vector2i(radius fields touched, damage fields touched).
##
## The report exists so validate_anim_targets can prove a param is not inert without
## reimplementing these branches — called with rmult = dmult = 1.0 it mutates nothing and still
## returns honest counts. That matters because a hand-written copy of this logic WILL drift: the
## first survey written against it (2026-09-12) forgot the ApplyStatusEffectData branch and
## reported two working Necromancer entries as dead.
##
## Callers that only want the mutation can ignore the return value.
static func _scale_effects(effects: Array, rmult: float, dmult: float, depth: int = 0) -> Vector2i:
	var reach := Vector2i.ZERO                   ## x = radius fields, y = damage fields
	if depth > 2:
		return reach                             ## guard: a status that re-applies itself
	for i in effects.size():
		var eff: Resource = effects[i]
		if eff is AreaDamageEffect:
			eff.aoe_radius  *= rmult
			eff.base_damage *= dmult
			reach += Vector2i(1, 1)
		elif eff is DealDamageEffect:
			eff.base_damage *= dmult
			reach.y += 1
		elif eff is GroundZoneEffect:
			eff.radius *= rmult
			reach.x += 1
			## …and the burn itself. Without this a "damage_mult" op widened a zone but left every
			## tick at base — the Demonologist's Brimstone Circle and the Cleric's Word of Pain both
			## keep their real damage on tick_effects, not on the phase.
			reach += _scale_effects(eff.tick_effects, rmult, dmult, depth + 1)
		elif eff is SpawnProjectilesEffect:
			if eff.projectile != null:
				## The BLAST radii, not just the numbers. Until 2026-09-12 this branch scaled only
				## damage, so a radius_mult aimed at a projectile phase was silently inert — which
				## is the entire life story of WIZARD FIREBALL EXPANSION ("Fireball +35% blast
				## radius"), a pick that had never once done anything. impact_aoe_radius is where a
				## Fireball's blast actually lives.
				##
				## Safe to scale the config in place: apply_upgrade_dicts_to_kit rebuilds the kit
				## from the factories on every mod/upgrade change, so ranks never compound here.
				if eff.projectile.impact_aoe_radius > 0.0:
					eff.projectile.impact_aoe_radius *= rmult
					reach.x += 1
				if eff.projectile.on_bounce_aoe_radius > 0.0:
					eff.projectile.on_bounce_aoe_radius *= rmult
					reach.x += 1
				for hit in eff.projectile.on_hit_effects:
					if hit is DealDamageEffect:
						hit.base_damage *= dmult
						reach.y += 1
				for hit in eff.projectile.impact_aoe_effects:
					if hit is DealDamageEffect:
						hit.base_damage *= dmult
						reach.y += 1
		elif eff is ApplyStatusEffectData and eff.status != null:
			var st: StatusEffectDefinition = eff.status.duplicate(true)
			eff.status = st
			if st.aura_radius > 0.0:
				st.aura_radius *= rmult
				reach.x += 1
			reach += _scale_effects(st.aura_tick_effects, rmult, dmult, depth + 1)
			reach += _scale_effects(st.tick_effects, rmult, dmult, depth + 1)
			reach += _scale_effects(st.on_expire_effects, rmult, dmult, depth + 1)
	return reach


## Every SpawnProjectilesEffect a phase can loose — directly, or via the expiry of a status it
## applies (the Bone Swirl's outgoing bones). `count` on these is the dial "add_projectiles" turns.
static func _projectile_effects(phase: ChoreographyPhase) -> Array:
	var out: Array = []
	for eff in phase.effects:
		if eff is SpawnProjectilesEffect:
			out.append(eff)
		elif eff is ApplyStatusEffectData and eff.status != null:
			for x in eff.status.on_expire_effects:
				if x is SpawnProjectilesEffect:
					out.append(x)
	return out


## A toward-player displacement — sucks the phase's hit targets inward. Same i-frame-gated
## DisplacementEffect system as the Fighter Uppercut fling / Shield Bash shove (CLAUDE.md).
static func _pull_effect(params: Dictionary) -> DisplacementEffect:
	var d := DisplacementEffect.new()
	d.displaced   = "target"
	d.destination = "toward_source"          ## pull enemies toward the player
	d.motion      = "arc"
	d.duration    = params.get("duration", 0.2)
	d.arc_height  = params.get("arc_height", 6.0)
	d.distance    = params.get("distance", 60.0)
	return d


## Where add_status puts its status: ahead of the move's own `before` status, or at the end. Burning
## an enemy sets off the combo of whichever status it got first, so the order picks the combo.
static func _status_slot(phase: ChoreographyPhase, before: String) -> int:
	for i: int in phase.effects.size():
		var own: ApplyStatusEffectData = phase.effects[i] as ApplyStatusEffectData
		if own != null and own.status != null and own.status.status_id == before:
			return i
	return phase.effects.size()


## Append a status the phase applies on hit. params.status is a StatusFactory id; apply_to_self
## defaults false (debuff on the enemies hit). Returns null if the status id is unknown.
static func _status_effect(params: Dictionary) -> ApplyStatusEffectData:
	StatusFactory.build_all()
	var status_def: StatusEffectDefinition = StatusFactory.get_by_id(params.get("status", ""))
	if status_def == null:
		return null
	var apply := ApplyStatusEffectData.new()
	apply.status = status_def
	apply.stacks = params.get("stacks", 1)
	apply.apply_to_self = params.get("apply_to_self", false)
	return apply
