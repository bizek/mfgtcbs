class_name TriggerComponent
extends Node
## Manages this entity's event listeners (from statuses, talents, upgrades).
## Connects to EventBus signals, evaluates trigger conditions, dispatches effects.

class ActiveListener:
	var definition: TriggerListenerDefinition
	var source_id: String
	var source_entity: Node2D  ## deals the effects (StatusEffectComponent._trigger_dealer)
	var last_fired_time: float = -9999.0  ## monotonic seconds; -9999 = never fired

var _listeners: Dictionary = {}  ## event_name -> Array[ActiveListener]
var _event_refcounts: Dictionary = {}
## Listeners whose effects are executing right now. Dispatch is synchronous: a listener's effects
## run inside the EventBus emit that fired it, so if those effects raise the SAME event again
## (an on-crit lightning AoE that itself crits) the listener would fire again from inside its own
## dispatch — and again, until the GDScript stack overflows. That is exactly what Static Discharge
## did with a crit build in a pack (balance sim, 2026-09-27: >1,000 frames deep, every frame).
## A listener already on this set is skipped, so a proc can never re-trigger itself through its
## own consequences, directly or through a cycle of other procs. Separate triggering events still
## fire it every time; other procs can still react to its hits (Static Discharge's bolts can still
## apply Serrated Strikes' bleed).
var _dispatching: Dictionary = {}  ## ActiveListener -> true
## Seconds of game time before the same debuff blast can hurt this body again. A spell that burns a
## chilled pack sets off one blast per enemy at the same moment, and without this every enemy took
## all of those in reach: x6 damage for the Demon against 19 tightly packed enemies, x8 against 37,
## with 46 ms frames (measured 2026-12-23). Keep it well below the time between two shots of the
## fastest kit, or more attack speed would make blasts fizzle.
const BLAST_WINDOW: float = 0.1
var _blasts_taken: Dictionary = {}  ## blast kind -> game time it last hurt this body
var combat_manager: Node2D = null


func register_listener(source_id: String, listener: TriggerListenerDefinition,
		source_entity: Node2D) -> void:
	var event: String = listener.event
	if not _listeners.has(event):
		_listeners[event] = []
	var active := ActiveListener.new()
	active.definition = listener
	active.source_id = source_id
	active.source_entity = source_entity
	_listeners[event].append(active)

	var count: int = _event_refcounts.get(event, 0)
	if count == 0:
		_connect_event(event)
	_event_refcounts[event] = count + 1


## The status was applied again, maybe by someone else: they deal its effects from now on. Updates
## the running listeners, because registering new ones would reset their cooldowns.
func set_source_entity(source_id: String, source_entity: Node2D) -> void:
	for event in _listeners:
		for active: ActiveListener in _listeners[event]:
			if active.source_id == source_id:
				active.source_entity = source_entity


func unregister_listeners_for_source(source_id: String) -> void:
	var events_to_clean: Array[String] = []
	for event in _listeners:
		var list: Array = _listeners[event]
		var i: int = list.size() - 1
		while i >= 0:
			if list[i].source_id == source_id:
				list.remove_at(i)
				_event_refcounts[event] -= 1
			i -= 1
		if list.is_empty():
			events_to_clean.append(event)
	for event in events_to_clean:
		_disconnect_event(event)
		_listeners.erase(event)
		_event_refcounts.erase(event)


func cleanup() -> void:
	for event in _event_refcounts:
		_disconnect_event(event)
	_listeners.clear()
	_event_refcounts.clear()


## EffectDispatcher asks before a debuff's blast hurts this body. True, and remembered, unless one
## of the same kind already did within BLAST_WINDOW.
func take_blast(kind: String) -> bool:
	var now: float = combat_manager.run_time if combat_manager else 0.0
	if now - float(_blasts_taken.get(kind, -9999.0)) < BLAST_WINDOW:
		return false
	_blasts_taken[kind] = now
	return true


# --- EventBus signal handlers ---

## A debuff's blast counts as the player's hit, but it sets off none of their on-hit or on-crit
## effects. One that burns or shocks on hit would light the next blast on everything this one
## touched, and so on: x28 damage for the Demon with Stormcore and Hellfire against 19 enemies.
static func _is_reaction(hit_data) -> bool:
	return hit_data is HitData and hit_data.is_reaction

func _on_hit_dealt(source: Node2D, target: Node2D, hit_data) -> void:
	if not _is_reaction(hit_data):
		_evaluate_and_dispatch("on_hit_dealt", source, target, hit_data)

func _on_hit_received(source: Node2D, target: Node2D, hit_data) -> void:
	_evaluate_and_dispatch("on_hit_received", source, target, hit_data)

func _on_kill(killer: Node2D, victim: Node2D) -> void:
	_evaluate_and_dispatch("on_kill", killer, victim, null)

func _on_crit(source: Node2D, target: Node2D, hit_data) -> void:
	if not _is_reaction(hit_data):
		_evaluate_and_dispatch("on_crit", source, target, hit_data)

func _on_block(source: Node2D, target: Node2D, hit_data, _mitigated: float) -> void:
	_evaluate_and_dispatch("on_block", source, target, hit_data)

func _on_dodge(source: Node2D, target: Node2D, hit_data) -> void:
	_evaluate_and_dispatch("on_dodge", source, target, hit_data)

func _on_heal(source: Node2D, target: Node2D, _amount: float) -> void:
	_evaluate_and_dispatch("on_heal", source, target, null)

func _on_death(entity: Node2D) -> void:
	_evaluate_and_dispatch("on_death", entity, entity, null)

func _on_status_applied(source: Node2D, target: Node2D, status_id: String,
		_stacks: int) -> void:
	_evaluate_and_dispatch("on_status_applied", source, target, {"status_id": status_id})

func _on_status_expired(entity: Node2D, status_id: String) -> void:
	_evaluate_and_dispatch("on_status_expired", entity, entity, {"status_id": status_id})

func _on_absorb(entity: Node2D, hit_data, _absorbed: float) -> void:
	_evaluate_and_dispatch("on_absorb", entity, entity, hit_data)

func _on_displacement_resisted(resisted_by: Node2D, attempted_by: Node2D) -> void:
	_evaluate_and_dispatch("on_displacement_resisted", resisted_by, attempted_by, null)

func _on_overkill(killer: Node2D, victim: Node2D, _overkill_amount: float) -> void:
	_evaluate_and_dispatch("on_overkill", killer, victim, null)

func _on_revive(source: Node2D, target: Node2D) -> void:
	_evaluate_and_dispatch("on_revive", source, target, null)

func _on_status_resisted(source: Node2D, target: Node2D, status_id: String) -> void:
	_evaluate_and_dispatch("on_status_resisted", source, target, {"status_id": status_id})

func _on_summon(summoner: Node2D, summon: Node2D) -> void:
	_evaluate_and_dispatch("on_summon", summoner, summon, null)

func _on_summon_death(summoner: Node2D, summon: Node2D) -> void:
	_evaluate_and_dispatch("on_summon_death", summoner, summon, null)

func _on_ability_used(source: Node2D, ability) -> void:
	_evaluate_and_dispatch("on_ability_used", source, source, null)


## --- Combo events (2026-08-24) -------------------------------------------------
## These three have been emitted by player.gd since the combo-cadence pass but nothing in the
## gameplay layer could hear them — only AudioManager's pitch ladder, the HUD pulse and
## main_arena. Wiring them here is what lets a level-up react to how the chain is being PLAYED
## rather than to how big its numbers are, which is the whole seam between the level-up layer
## and the (pre-run, loadout-defined) class mod layer.
##
## source and target are both the comboing entity: these are self-events, so a listener with
## target_self, target_event_source, or neither all resolve to the same node. That is deliberate —
## it means an authored entry cannot pick the wrong one.
##
## on_combo_step still carries its depth as a Dictionary, matching how the status events pass
## {"status_id": ...}, but NOTHING reads it any more: TriggerConditionComboDepth was deleted on
## 2026-09-05 with the two upgrades that used it. Chain depth is no longer a design surface — it
## is not the number on screen, and content that wants to gate on combo should gate on the
## COUNT (player.get_combo_count()). The payload stays because it costs nothing and the event
## would be lying without it.

func _on_finisher_hit(entity: Node2D) -> void:
	_evaluate_and_dispatch("on_finisher_hit", entity, entity, null)

func _on_combo_step(entity: Node2D, depth: int, is_finisher: bool) -> void:
	_evaluate_and_dispatch("on_combo_step", entity, entity,
			{"depth": depth, "is_finisher": is_finisher})

func _on_combo_dropped(entity: Node2D, depth: int) -> void:
	_evaluate_and_dispatch("on_combo_dropped", entity, entity, {"depth": depth})


# --- Core evaluation + dispatch ---

func _evaluate_and_dispatch(event: String, source: Node2D, target: Node2D,
		hit_data) -> void:
	if not _listeners.has(event):
		return
	var entity: Node2D = get_parent()
	if not entity.is_alive:
		return

	## A listener that uses up its status leaves this list, and the walk then skips the next one:
	## burning an enemy that is both chilled and frozen sets off one blast, not two. Don't just fix
	## that. The Scavenger's strongest build depends on it, because the chill it spares feeds
	## Superconductor on the next hit (2,509 damage per second in a pack, 1,915 without, 2026-12-23).
	for active_listener in _listeners[event]:
		if _dispatching.has(active_listener):
			continue
		var def: TriggerListenerDefinition = active_listener.definition
		if not _check_trigger_conditions(def.conditions, entity, source, target, hit_data):
			continue
		## Chance gate
		if def.chance < 1.0 and randf() >= def.chance:
			continue
		## Internal cooldown gate — on the orchestrator's GAME clock, like every other combat timer.
		## It read Time.get_ticks_msec() until 2026-10-01, so an ICD kept running through hitstop and
		## pause and ran 4x short in the Training Room's slow-mo; in the headless balance sim (~10x
		## real time) a 0.25s ICD gated for ~2.5s of play, so Volatile Remains, Glacial Guard, Pyre
		## and Bulwark were all measured far below what they do in a run.
		if def.internal_cooldown > 0.0:
			var now: float = combat_manager.run_time if combat_manager else 0.0
			if now - active_listener.last_fired_time < def.internal_cooldown:
				continue
			active_listener.last_fired_time = now
		## The registered source deals the effects: the wearer for a buff, whoever applied it for a
		## debuff. Until 2026-12-23 it was always the wearer, so the blast of a chilled enemy hurt
		## the player and spared the pack. If they are gone nobody deals damage, but the listener
		## still uses up its status.
		var effect_source: Node2D = null
		if is_instance_valid(active_listener.source_entity):
			effect_source = active_listener.source_entity
		var is_reaction: bool = effect_source != entity
		var effect_target: Node2D
		if def.target_self:
			effect_target = entity
		elif def.target_event_source:
			effect_target = source if is_instance_valid(source) else entity
		else:
			effect_target = target if is_instance_valid(target) else entity
		_dispatching[active_listener] = true
		for effect in def.effects:
			EffectDispatcher.execute_effect(effect, effect_source, effect_target,
					null, combat_manager, entity, is_reaction)
		_dispatching.erase(active_listener)


func _check_trigger_conditions(conditions: Array, entity: Node2D,
		source: Node2D, target: Node2D, hit_data) -> bool:
	for condition in conditions:
		if condition is TriggerConditionSourceIsSelf:
			if source != entity:
				return false
		elif condition is TriggerConditionTargetIsSelf:
			if target != entity:
				return false
		elif condition is TriggerConditionNotCrit:
			if hit_data is HitData and hit_data.is_crit:
				return false
		elif condition is TriggerConditionEventEntityFaction:
			var check_entity: Node2D
			match condition.entity_role:
				"source":
					check_entity = source
				"target":
					check_entity = target
				_:
					return false
			if not is_instance_valid(check_entity):
				return false
			var expected_faction: int
			match condition.faction:
				"enemy":
					expected_faction = 1 if int(entity.faction) == 0 else 0
				"ally":
					expected_faction = int(entity.faction)
				_:
					return false
			if int(check_entity.faction) != expected_faction:
				return false
		elif condition is TriggerConditionStatusId:
			if not (hit_data is Dictionary and hit_data.has("status_id")):
				return false
			if hit_data["status_id"] != condition.status_id:
				return false
		elif condition is TriggerConditionHpThreshold:
			var hp_pct: float = entity.health.current_hp / entity.health.max_hp
			match condition.direction:
				"below":
					if hp_pct >= condition.threshold:
						return false
				"above":
					if hp_pct <= condition.threshold:
						return false
				_:
					return false
		elif condition is TriggerConditionAbilityId:
			if hit_data is HitData and hit_data.ability != null:
				if hit_data.ability.ability_id != condition.ability_id:
					return false
			else:
				return false
		elif condition is TriggerConditionTargetHitByTag:
			if not is_instance_valid(target):
				return false
			var tag_time: float = target._last_hit_time_by_tag.get(condition.tag, -1e18)
			var current_time: float = combat_manager.run_time if combat_manager else 0.0
			if (current_time - tag_time) > condition.window:
				return false
		elif condition is TriggerConditionTargetHasAnyStatus:
			if not is_instance_valid(target):
				return false
			var sec: StatusEffectComponent = target.get("status_effect_component")
			if sec == null or not sec.has_any_active_status():
				return false
	return true


# --- Signal connection management ---

func _connect_event(event: String) -> void:
	match event:
		"on_hit_dealt":
			EventBus.on_hit_dealt.connect(_on_hit_dealt)
		"on_hit_received":
			EventBus.on_hit_received.connect(_on_hit_received)
		"on_kill":
			EventBus.on_kill.connect(_on_kill)
		"on_crit":
			EventBus.on_crit.connect(_on_crit)
		"on_block":
			EventBus.on_block.connect(_on_block)
		"on_dodge":
			EventBus.on_dodge.connect(_on_dodge)
		"on_heal":
			EventBus.on_heal.connect(_on_heal)
		"on_death":
			EventBus.on_death.connect(_on_death)
		"on_status_applied":
			EventBus.on_status_applied.connect(_on_status_applied)
		"on_status_expired":
			EventBus.on_status_expired.connect(_on_status_expired)
		"on_absorb":
			EventBus.on_absorb.connect(_on_absorb)
		"on_displacement_resisted":
			EventBus.on_displacement_resisted.connect(_on_displacement_resisted)
		"on_overkill":
			EventBus.on_overkill.connect(_on_overkill)
		"on_revive":
			EventBus.on_revive.connect(_on_revive)
		"on_status_resisted":
			EventBus.on_status_resisted.connect(_on_status_resisted)
		"on_summon":
			EventBus.on_summon.connect(_on_summon)
		"on_summon_death":
			EventBus.on_summon_death.connect(_on_summon_death)
		"on_ability_used":
			EventBus.on_ability_used.connect(_on_ability_used)
		"on_finisher_hit":
			EventBus.on_finisher_hit.connect(_on_finisher_hit)
		"on_combo_step":
			EventBus.on_combo_step.connect(_on_combo_step)
		"on_combo_dropped":
			EventBus.on_combo_dropped.connect(_on_combo_dropped)
		_:
			push_warning("TriggerComponent: unsupported event type '%s'" % event)


func _disconnect_event(event: String) -> void:
	match event:
		"on_hit_dealt":
			if EventBus.on_hit_dealt.is_connected(_on_hit_dealt):
				EventBus.on_hit_dealt.disconnect(_on_hit_dealt)
		"on_hit_received":
			if EventBus.on_hit_received.is_connected(_on_hit_received):
				EventBus.on_hit_received.disconnect(_on_hit_received)
		"on_kill":
			if EventBus.on_kill.is_connected(_on_kill):
				EventBus.on_kill.disconnect(_on_kill)
		"on_crit":
			if EventBus.on_crit.is_connected(_on_crit):
				EventBus.on_crit.disconnect(_on_crit)
		"on_block":
			if EventBus.on_block.is_connected(_on_block):
				EventBus.on_block.disconnect(_on_block)
		"on_dodge":
			if EventBus.on_dodge.is_connected(_on_dodge):
				EventBus.on_dodge.disconnect(_on_dodge)
		"on_heal":
			if EventBus.on_heal.is_connected(_on_heal):
				EventBus.on_heal.disconnect(_on_heal)
		"on_death":
			if EventBus.on_death.is_connected(_on_death):
				EventBus.on_death.disconnect(_on_death)
		"on_status_applied":
			if EventBus.on_status_applied.is_connected(_on_status_applied):
				EventBus.on_status_applied.disconnect(_on_status_applied)
		"on_status_expired":
			if EventBus.on_status_expired.is_connected(_on_status_expired):
				EventBus.on_status_expired.disconnect(_on_status_expired)
		"on_absorb":
			if EventBus.on_absorb.is_connected(_on_absorb):
				EventBus.on_absorb.disconnect(_on_absorb)
		"on_displacement_resisted":
			if EventBus.on_displacement_resisted.is_connected(_on_displacement_resisted):
				EventBus.on_displacement_resisted.disconnect(_on_displacement_resisted)
		"on_overkill":
			if EventBus.on_overkill.is_connected(_on_overkill):
				EventBus.on_overkill.disconnect(_on_overkill)
		"on_revive":
			if EventBus.on_revive.is_connected(_on_revive):
				EventBus.on_revive.disconnect(_on_revive)
		"on_status_resisted":
			if EventBus.on_status_resisted.is_connected(_on_status_resisted):
				EventBus.on_status_resisted.disconnect(_on_status_resisted)
		"on_summon":
			if EventBus.on_summon.is_connected(_on_summon):
				EventBus.on_summon.disconnect(_on_summon)
		"on_summon_death":
			if EventBus.on_summon_death.is_connected(_on_summon_death):
				EventBus.on_summon_death.disconnect(_on_summon_death)
		"on_ability_used":
			if EventBus.on_ability_used.is_connected(_on_ability_used):
				EventBus.on_ability_used.disconnect(_on_ability_used)
		"on_finisher_hit":
			if EventBus.on_finisher_hit.is_connected(_on_finisher_hit):
				EventBus.on_finisher_hit.disconnect(_on_finisher_hit)
		"on_combo_step":
			if EventBus.on_combo_step.is_connected(_on_combo_step):
				EventBus.on_combo_step.disconnect(_on_combo_step)
		"on_combo_dropped":
			if EventBus.on_combo_dropped.is_connected(_on_combo_dropped):
				EventBus.on_combo_dropped.disconnect(_on_combo_dropped)
