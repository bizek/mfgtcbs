extends CharacterBody2D

## Player — Movement, stats, health, leveling, and passive abilities.
## Uses engine component system for stats, damage pipeline, and status effects.
## Weapon firing through BehaviorComponent → EffectDispatcher pipeline.

signal health_changed(current: float, maximum: float)
signal xp_changed(current: float, needed: float)
signal leveled_up(new_level: int)
signal died
## The run-start walk out of the cave mouth has finished and input is live (play_entrance_intro).
signal entrance_intro_finished

## Engine entity interface
var faction: int = 0  ## 0 = player/allies, 1 = enemies
var is_alive: bool = true
var is_attacking: bool = false
var is_channeling: bool = false
var is_invulnerable: bool = false
var is_untargetable: bool = false
var attack_target: Node2D = null
var last_hit_by: Node2D = null
var last_hit_time: float = -1e18
var _last_hit_time_by_tag: Dictionary = {}
var talent_picks: Array[String] = []
var combat_manager: Node2D = null
var spatial_grid: SpatialGrid = null
var combat_role: String = "MELEE"

## Base stats — the values every character starts from, before CharacterData and the
## balance-override layer speak. A `const` rather than a plain initializer so the shipped
## numbers stay readable as data: BalanceRegistry reads this table to build the Unit
## Editor's player-stat section and to show what each stat's value is in source. Godot 4
## makes const collections read-only, so nothing can scribble on it by accident.
const BASE_STATS: Dictionary = {
	"max_hp":          100.0,
	"damage":          18.0,
	"attack_speed":    1.0,
	"crit_chance":     0.05,
	"crit_multiplier": 2.0,    ## the WHOLE crit multiplier (raw x this); crit-damage picks add to it. Ben 2026-09-27 (was 1.5)
	"move_speed":      54.0,   ## deliberate-pacing rebalance 2 2026-07-07 (was 66, orig 120); overridden per-character by CharacterData.base_move_speed in _load_character_stats
	"pickup_radius":   50.0,
	"melee_range":     1.0,    ## multiplier on melee-combo hit radius + swing-effect size (mod/upgrade hook)
	"projectile_count": 1,
	"pierce":          0,
	"projectile_size": 1.0,
	## Dash (modifier-driven so the passive tree / upgrades can scale them).
	## Read via get_stat() — a +1 charge or -20% cooldown upgrade is just a ModifierDefinition.
	"dash_speed":      520.0,  ## impulse speed at dash start (px/s)
	"dash_cooldown":   1.6,    ## per-charge refill time (s)
	"dash_charges":    1.0,    ## max charges (clamped to int >= 1 at read time)
	## How many enemies the Ravager's Pile Driver can carry at once. A stat rather than a constant
	## so AVALANCHE (class mod) and GREATER PILE (level-up) raise it through the normal modifier
	## path — see _pile_capacity(). Inert for every other character.
	"pile_capacity":   6.0,
	## ── Combo (2026-09-04) ────────────────────────────────────────────────────────────────
	## All three are stats rather than constants for the same reason pile_capacity is: mods and
	## level-up picks reach them through the ordinary ModifierComponent path and nothing bespoke
	## is needed per entry.
	##
	## combo_window  — multiplier on every phase's cancel window, i.e. the BAR bottom-centre.
	##                 ChoreographyRunner reads it through combo_window_scale().
	## combo_timeout — seconds of no landed hit before the combo COUNTER resets. Was a HUD const
	##                 (COMBO_TIMEOUT 2.5) until the counter moved onto the player.
	## combo_lock    — >= 1 freezes the counter: it never decays. The legendary's whole payload.
	## Move-speed bonus while holding a light-chain CHANNEL — the Sellsword's Whirlwind is the
	## only one in the game today. FLAT, not percent: get_stat is add*(1+bonus), so a stat whose
	## base is 0.0 would swallow a percent modifier whole (0 * 1.25 is still 0).
	##
	## Worth recording because the ask assumed otherwise (Ben, 2026-09-05, "whirlwind doesnt have
	## a movement penalty"): there is no penalty to remove. Whirlwind already moves at full speed.
	## The only combo movement modifier in the kit is the Taunt channel's -20% (source
	## "combo_taunt"), so this is purely a bonus on top of normal speed.
	"whirl_speed":     0.0,
	## Per-Whirlwind-tick chance that a bolt falls on a random nearby enemy. Flat, for the same
	## reason whirl_speed is: get_stat is add*(1+bonus) and a percent modifier on a 0.0 base is 0.
	"whirl_bolt_chance": 0.0,
	## ── Warden (2026-09-06) ───────────────────────────────────────────────────────────────
	## All five FLAT and 0.0-based, for the reason whirl_speed records: get_stat is
	## add*(1+bonus), so a percent modifier on a zero base resolves to zero.
	##
	## The first three reach the hammerdin spiral — HolyHammer *entities* spawned by
	## _spawn_holy_hammers, not effects on the Hammer phase. That distinction is the whole
	## reason these stats exist: no phase op can touch a hammer, which is why every Warden
	## upgrade that claimed to improve Holy Hammer was really scaling the small dmg*0.8 r30
	## slam the throw is wrapped in, and not the thing the player is watching.
	"hammer_count":     0.0,  ## EXTRA hammers per throw (the base throw is always 1)
	"hammer_damage":    0.0,  ## bonus on each hammer's damage_mult
	"hammer_burst":     0.0,  ## >0: a hammer detonates where its spiral runs out
	## Reckoning (RMB-hold dome) and Aegis Shield (Q) are both host-side pools with hard-coded
	## constants; these are the modifier seam onto them. Added to the constant, not multiplied,
	## so the pick reads as a stated number (x1.5 -> x2.25) rather than a percentage of a
	## percentage.
	"reckoning_reflect": 0.0, ## + DOME_REFLECT_MULT
	"aegis_bonus":       0.0, ## + ABSORB_SHIELD_FRAC
	## -- Spark (2026-09-12) -----------------------------------------------------------------
	## Flat and 0.0-based like every other host-side kit stat (get_stat is add*(1+bonus), so a
	## percent modifier on a zero base is zero).
	##
	## All four reach things no phase op can: Storm Call's per-enemy strike is dealt right here in
	## _storm_strike, the familiar is an entity, the ice aura was a pure VFX child, and the blink
	## is a position change. The `storm_cast` phase the old TEMPEST CALL pick scaled carries only a
	## dmg*0.2 r40 self-pulse that exists to make choreo_fire_effects run the host hook - so that
	## pick was moving about 2% of the ability it was named after.
	"storm_damage":     0.0,  ## + STORM_CALL_DAMAGE_MULT
	"storm_waves":      0.0,  ## EXTRA full-field strikes after the first
	"storm_linger":     0.0,  ## seconds the sky keeps picking single targets after the last wave
	"familiar_count":   0.0,  ## EXTRA familiars per summon
	"familiar_life":    0.0,  ## + FireFamiliar.LIFETIME seconds
	"ice_aura_damage":  0.0,  ## fraction of damage, per tick, to anything inside the shard ring
	"blink_nova":       0.0,  ## fraction of damage detonated where the blink STARTED
	## -- Cursed (2026-09-12) ----------------------------------------------------------------
	## Flat, 0.0-based, same reasoning as every other host-side kit stat.
	##
	## The Cursed had the worst roster in the game before this pass: THREE of six picks
	## duplicated a class mod outright, and two more were named after things a phase op cannot
	## reach - THRALL scaled the summon CAST's dmg*0.4 r24 puff rather than the BloodElemental,
	## and GLUTTONY ("Consume drains +40% harder") scaled the consume beat's dmg*0.15 burst while
	## the drain itself - VAMP_HEAL_FRAC, the thing that makes Vampirize a drain - went untouched.
	"thrall_damage":    0.0,  ## + BloodElemental.DAMAGE_MULT
	"thrall_feed_cap":  0.0,  ## + BloodElemental.FEED_MAX (kills it can keep growing on)
	"thrall_count":     0.0,  ## EXTRA elementals per summon
	"thrall_immortal":  0.0,  ## >0: the vessel stops aging
	"pool_heal":        0.0,  ## + BLOOD_POOL_HEAL_FRAC per enemy dying in a blood pool
	"vamp_heal":        0.0,  ## + VAMP_HEAL_FRAC per consume beat
	"blood_cost":       0.0,  ## + BLOOD_COST_FRAC (negative makes Extract Power cheaper)
	## -- Demon (2026-09-14) -----------------------------------------------------------------
	## Flat, 0.0-based, same reasoning as every other host-side kit stat.
	##
	## The Demon's old roster was the class-mod list in miniature: FIVE of six picks duplicated a
	## mod on the same anim with the same op, four of them strictly worse (CONFLAGRATION and
	## SEARING HELLFIRE were the same scale_aoe on hellfire_2 with 1.35 and 1.20 assigned to
	## opposite parameters). Meanwhile nothing in either layer touched the bound demon, the Hell
	## Breach fissure was pure decoration, and Ashen Step's burning trail had no pick either.
	"demon_damage":     0.0,  ## + AngryDemon.damage_mult
	"demon_life":       0.0,  ## + AngryDemon.lifetime seconds
	"demon_count":      0.0,  ## EXTRA bound demons per ritual
	"demon_rage":       0.0,  ## >0: the pact inverts - your wounds enrage it instead of staggering it
	"demon_burst":      0.0,  ## fraction of damage detonated where the binding ends
	"fissure_damage":   0.0,  ## fraction of damage along the Hell Breach crack (0 = pure VFX)
	"ashen_power":      0.0,  ## + ASHENSTEP_TICK_MULT on the dash trail's burn
	## -- Shade (2026-09-21) -----------------------------------------------------------------
	## Flat, 0.0-based, same reasoning as every other host-side kit stat.
	##
	## The Shade is the roster's swarm summoner and NOT ONE of its six picks reached a skeleton:
	## RISEN HORROR and LEGION SWELL both scaled the dmg*0.3 cast pulse that exists to make
	## choreo_fire_effects run the spawn hook, exactly like the Warden's HAMMER STORM. Soul
	## Harvest - the kit's own resource, banking kills into heals and empowered summons - had
	## nothing in either layer.
	"squad_size":       0.0,  ## + RISE_CORPSE_SQUAD (persistent champions per Q)
	"champion_damage":  0.0,  ## + SkeletalChampion.damage_mult on the persistent squad
	"legion_size":      0.0,  ## + the Bone Legion's volatile count
	"legion_blast":     0.0,  ## + SkeletalChampion.detonate_mult on volatile skeletons
	"legion_chain":     0.0,  ## >0: a volatile blast raises a successor (finite, see chain_raises)
	"soul_heal":        0.0,  ## + SOUL_HARVEST_HEAL per soul reaped
	"soul_threshold":   0.0,  ## - SOUL_HARVEST_THRESHOLD (negative = empower sooner)
	## -- Ravager (2026-09-21) ---------------------------------------------------------------
	## Flat, 0.0-based, same reasoning as every other host-side kit stat.
	##
	## Pile Driver is the most physical thing in the game - he picks six people up and throws
	## them - and every number in it was a const. Guard was worse: it blocks a frontal hit
	## OUTRIGHT and deals nothing back, so holding it was pure defence with no pick attached,
	## the same "cosmetic-only system" the Spark's ice aura and the Demon's fissure were.
	"pile_body_damage": 0.0,  ## + PILE_BODY_DAMAGE, dealt to each THROWN body on impact
	"pile_burst":       0.0,  ## + PILE_PER_BODY_BONUS, added to the landing burst per body
	"pile_blast":       0.0,  ## >0: each thrown body detonates where it comes to rest
	"guard_riposte":    0.0,  ## fraction of damage thrown back at whoever the sword stopped
	"guard_arc":        0.0,  ## + GUARD_BLOCK_ARC radians of frontal cover
	## -- Verdant / Devout / Scavenger (2026-09-21) --------------------------------------------
	## Flat, 0.0-based. Three more kits whose companions no phase op could reach: the Druid's
	## bear and hounds, the Cleric's Spirit Guardian, and the Ranger's Mirror Archer. Every old
	## pick aimed at one of them was scaling the summon CAST's pulse instead.
	"bear_damage":      0.0,  ## + the bear's species damage_mult
	"bear_count":       0.0,  ## EXTRA bears per call (SECOND GROVE breaks the single-elite rule)
	"hound_damage":     0.0,  ## + a hound's species damage_mult
	"hound_count":      0.0,  ## + DRUID_HOUND_PAIR
	"companion_life":   0.0,  ## + either species' lifetime, in seconds
	"guardian_damage":  0.0,  ## + SpiritGuardian.DAMAGE_MULT
	"guardian_life":    0.0,  ## + SpiritGuardian.LIFETIME seconds
	"guardian_count":   0.0,  ## EXTRA guardians per prayer
	"archer_damage":    0.0,  ## + MirrorArcher.damage_mult
	"archer_life":      0.0,  ## + MirrorArcher.lifetime seconds
	"archer_count":     0.0,  ## EXTRA mirror archers
	## -- Whisper (2026-09-21) ---------------------------------------------------------------
	## Blade Storm is a HELD channel and the Whisper is the roster's crit assassin, but nothing
	## in either layer connected those two facts - her mods just add crit all the time. This is
	## crit that only exists while the storm is up, which is a reason to hold it.
	"storm_crit":       0.0,  ## + crit_chance while the blade storm is held
	"combo_window":    1.0,
	"combo_timeout":   2.5,
	"combo_lock":      0.0,
}

## The live working copy, seeded from the read-only table above. `_load_character_stats()`
## then overwrites entries from CharacterData and BalanceOverrides.
var _base_stats: Dictionary = BASE_STATS.duplicate(true)

## XP and leveling
var xp: float = 0.0
var level: int = 1
var xp_base: float = 10.0
var xp_growth: float = 0.3

## Weapon (engine AbilityDefinition)
var _weapon_id: String = ""
var _weapon_data: Dictionary = {}
## Status ids applied by class-gear uniques (task 34) — tracked so a re-apply can strip them.
var _gear_unique_status_ids: Array = []
var _weapon_ability: AbilityDefinition = null

## Mod system. `_active_mods` (the generic weapon-mod list) retired 2026-08-08 — mods are class
## mods now and are read from ProgressionManager.get_active_class_mods in _load_combo.
var _has_instability_siphon: bool = false   ## necro_soul_tithe; set by _load_combo

## Cached base projectile stats (read from built ProjectileConfig, used for live stat sync)
var _base_proj_pierce: int = 0
var _base_proj_scale: Vector2 = Vector2.ONE
var _base_proj_hit_radius: float = 8.0

## Character passive
var _passive_id: String = "none"
var _bloodrage_on: bool = false   ## Ravager Bloodrage: tracked so the modifier only toggles on threshold crossings
var _calm_hands_on: bool = false  ## Deadeye Calm Hands: same threshold-toggle pattern, top of the health bar
var _bastion_armor: float = 0.0   ## Warden Last Bastion: the extra armor granted right now (0 = above half HP)
var _time_since_hit: float = 999.0   ## Verdant Primal Vigor: seconds since last damage (regen-while-safe gate)
const VERDANT_REGEN_DELAY: float = 3.0   ## Primal Vigor: regen kicks in this long after being hit
const VERDANT_REGEN_FRAC: float = 0.04   ## …then restores this fraction of max HP per second
const DEVOUT_KILL_HEAL: float = 4.0      ## Devout Last Rites: flat HP restored per kill

## State
var god_mode: bool = false

## Hit iframes
var _iframes_timer: float = 0.0
const IFRAME_DURATION: float = 0.55
var _hit_flash_tween: Tween = null

## Animation state flags — prevent walk/idle logic from clobbering one-shot anims
var _attack_anim_active: bool = false
## Locomotion set the walk/idle block plays: "" = "walk"/"idle"; "carry" = "carry_walk"/"carry_idle".
## Set by choreo_on_phase_recovery from ChoreographyPhase.recovery_locomotion, so a phase whose
## pose must outlive its body anim (the Ravager carrying a pile) walks in that pose instead of
## dropping his arms. Cleared whenever a phase anim reclaims the sprite and when the graph ends.
var _locomotion_prefix: String = ""
var _damage_anim_active: bool = false
var _is_dying: bool = false

## Pending fire — ability + targets stored at swing-start, executed at swing-end
var _pending_ability: AbilityDefinition = null
var _pending_targets: Array = []
## Manual-aim direction locked in at swing-start (Vector2.ZERO = auto-fire / not manual).
## When set, the shot aims/renders toward the cursor instead of the resolved enemy.
var _pending_aim_dir: Vector2 = Vector2.ZERO

## Controller right-stick aim. When the stick is deflected past its InputMap deadzone, aiming
## switches to the stick direction and holds it while the stick is idle (a combo/swing needs a
## stable facing, not a snap back to center). Mouse motion switches aiming back to the cursor.
var _controller_aim_dir: Vector2 = Vector2.ZERO
var _using_controller_aim: bool = false
const CONTROLLER_AIM_DISTANCE: float = 350.0  ## world units; ~matches on-screen mouse reach

## Auto-aim (Settings.auto_aim). Opt-in accessibility/controller mode: the aim point stops
## following cursor or stick and locks onto an acquired enemy, so light/heavy/Q/E all fire at
## something with movement as the only stick the player touches. Implemented entirely inside
## _get_aim_world_position, which is the single seam every attack, skill, VFX and facing
## calculation already reads — nothing downstream needs to know auto-aim exists.
const AUTO_AIM_ACQUIRE_RANGE: float = 300.0  ## roughly the 640x360 viewport half-diagonal — on-screen only
const AUTO_AIM_RETAIN_RANGE: float = 400.0   ## drop the lock only once the target is clearly gone
## Hysteresis: a rival must be this much closer (score-wise) than the held target before the lock
## swaps. Without it two enemies at matched distance flip the lock every frame and the swing
## direction strobes.
const AUTO_AIM_SWAP_MARGIN: float = 0.72
## Steering: an enemy in the direction you're running scores as if it were this fraction closer,
## so the movement stick still chooses WHICH enemy you hit without ever aiming.
const AUTO_AIM_STEER_BIAS: float = 0.30
## Floor on the aim point's distance from the player — see _get_aim_world_position.
const AUTO_AIM_MIN_REACH: float = 16.0
var _auto_target: Node2D = null
var _auto_aim_reticle: Node2D = null  ## lazily built lock indicator (auto_aim_reticle.gd)

## Knockback
var knockback_velocity: Vector2 = Vector2.ZERO

## Manual fire is the DEFAULT: hold the "fire" action (left-click) to shoot toward the mouse
## cursor at the weapon's normal cadence (per-class aim in _resolve_manual_targets). The F1
## debug panel can flip this off to restore legacy auto-fire (aim at nearest enemy) for
## A/B testing. See docs/manual_fire.md.
var manual_fire_mode: bool = true
var _aim_marker: Node2D = null

## Dash — snappy, high-speed impulse with i-frames, charges + per-charge cooldown.
## Distance/cooldown/charge COUNT are modifier-driven (see _base_stats: dash_speed,
## dash_cooldown, dash_charges); the timing constants below are fixed feel values.
const DASH_DURATION: float = 0.16        ## active dash window in seconds (~80px at dash_speed 520)
const DASH_EASE_OUT: float = 0.25        ## tail deceleration amount (0 = constant speed, 1 = stops dead)
var _dash_timer: float = 0.0             ## counts down the active dash; >0 means dashing
var _dash_dir: Vector2 = Vector2.ZERO    ## locked-in dash direction
var _dash_speed_current: float = 0.0     ## dash_speed snapshotted at dash start
var _dash_charges: int = 1               ## currently available charges
var _dash_cooldown_timer: float = 0.0    ## counts down to the next charge refill
var _dash_anim_timer: float = 0.0        ## dash anim (Dodge roll / teleport_in) holds walk/idle off
var _last_move_dir: Vector2 = Vector2.RIGHT  ## fallback dash direction when no input is held

## Passive tree keystone flags (set in _apply_passive_tree, cleared on re-apply)
var _has_slipstream_keystone: bool = false
var _has_berserkers_cadence_keystone: bool = false
var _berserkers_cadence_last_trigger: float = -99.0  ## monotonic seconds; ICD for channel finishers

## Orbit orbs (Lightning Orb weapon)
var _orbit_orbs: Array = []
const OrbitOrbScript     := preload("res://scripts/entities/orbit_orb.gd")
const WeaponPickupScript := preload("res://scripts/pickups/weapon_pickup.gd")
const AimMarkerScript    := preload("res://scripts/entities/aim_marker.gd")
const AutoAimReticleScript := preload("res://scripts/entities/auto_aim_reticle.gd")

@onready var sprite: AnimatedSprite2D = $Sprite
@onready var pickup_area: Area2D = $PickupCollector
@onready var pickup_shape: CollisionShape2D = $PickupCollector/CollisionShape

## Engine components (created at runtime)
var health: HealthComponent = null
var modifier_component: ModifierComponent = null
var ability_component: AbilityComponent = null
var behavior_component: BehaviorComponent = null
var status_effect_component: StatusEffectComponent = null
var trigger_component: TriggerComponent = null

## Melee combo system (docs/combat_chain_architecture.md). _combo_ability is null for ranged
## characters — all combo plumbing below is inert until a melee-combo weapon/character sets it.
var choreography_runner: ChoreographyRunner = null
var _combat_input: CombatInputBuffer = null
## Melee-kit entry abilities (null for non-melee characters). LMB → light, RMB tap → heavy
## (Uppercut→Cataclysm), RMB hold → channel (Taunt). _combo_ability == light gates the whole system.
var _combo_ability: AbilityDefinition = null
var _combo_heavy: AbilityDefinition = null
var _combo_channel: AbilityDefinition = null
## Ranger quiver stance (the Scavenger's E, Ben 2026-07-31). "" | "fire" | "frost" — see
## ChainFactory.QUIVER_*. Unarmed, RMB tap is the melee-knife string (_combo_heavy); armed, it is
## the elemental shot string (_combo_heavy_elemental) and every arrow the kit looses converts to
## the head's damage type and plants its status. Null/"" on every other kit, which is what keeps
## all of this inert for the other eleven.
var _combo_heavy_elemental: AbilityDefinition = null
var _ranger_quiver: String = ""
## SPLIT QUIVER (class mod): the loaded head also rides the LIGHT chain, and every armed arrow
## carries the OFF-hand status underneath its own — a Fire arrow lands Chilled then Burning, which
## trips the Frostfire listener chilled already ships. Set from the equipped class mods at kit build.
var _quiver_all_chains: bool = false
## Warden hammer class mods. Neither can be a phase op: a Holy Hammer is a HolyHammer entity this
## host spawns at the hit frame, not an effect sitting on the phase, so there is nothing for
## _apply_op_to_phase to mutate. Same kit_flag shape as SPLIT QUIVER above — set at kit build.
var _hammer_bound_spiral: bool = false   ## BOUND SPIRAL — spirals track the moving Warden
var _hammer_splinters: bool = false      ## SHATTERING HAMMERS — first connect sheds splinters
## Combo cadence feedback (docs/combo_feedback_spec.md): pitch-ladder depth, channel-tick
## suppression, and the cancel-window pulse tween.
var _combo_step_depth: int = 0        ## light-chain hits fired this run (1-based ladder depth)

## ── Combo counter ────────────────────────────────────────────────────────────────────────────
## The number the player actually sees, top-right. Lived entirely in hud.gd when Ben added it
## (0fed49f) and moved here on 2026-09-04, because a mod cannot reach UI-layer state: the whole
## point of combo_timeout / combo_lock is that content tunes them.
##
## This is NOT _combo_step_depth. Depth counts light-chain NODES (one per phase that lands);
## this counts every enemy damaged by any ability, so one Tempest into five enemies is depth +1
## and combo +5. They diverged the moment the pip row was replaced by the counter, and anything
## player-facing should key off THIS one — it is the number on screen.
var combo_count: int = 0
var _combo_decay: float = 0.0
var _combo_last_hit_phase: int = -1   ## last phase index that fired — a repeat = channel self-loop tick
var _combo_pulse_tween: Tween = null
## Swing-effect overlay (the white slash), centered on the player and scaled per-node so the white's
## outer edge lands on that node's actual hit-zone radius — the visual IS the hitbox guide.
var _combo_fx: AnimatedSprite2D = null
## Ground layer for packs' "Base" sheets — same frames, drawn UNDER the character (z -1).
var _combo_base: AnimatedSprite2D = null
## Whirlwind's second blade — see _sync_whirl_mirror.
var _whirl_fx: AnimatedSprite2D = null
const FX_NATIVE_RADIUS: float = 14.0   ## radius (px) the white slash reaches inside the 32px frame
## Frame-matched full-body overlays that must play at NATIVE scale — never stretched to the
## hit radius (stretching a pack's frame-matched effect sheet reads as pixel mush; the
## shockwave ring marks the zone for these instead). The generic white swing slashes stay
## radius-scaled — for those the stretch IS the hitbox guide.
const NATIVE_FX_ANIMS: Array[String] = [
	"sunder", "bash", "dictum", "dome",
]
## Fx overlays that read as a directional wave LEAVING the character, so they may be rotated to the
## exact cursor angle instead of snapping to their sheet's nearest row (see choreo_on_phase_anim).
## Only list an anim whose art travels outward — a projectile, shove, or slash. Rotating a full-body
## halo, a ground dome, or a stationary cast tilts the pack's oblique perspective and reads broken.
const AIM_ROTATED_FX_ANIMS: Array[String] = [
	"bash",   ## Shield Bash ships 4 CARDINAL rows, so a diagonal aim snapped up to 45 deg off-cursor
]
## How far an AIM_ROTATED_FX_ANIMS overlay is pushed OUT along the aim, in px at 1x reach (scales
## with melee_range). These waves leave the character, so drawing them centred on it under-sells the
## node's reach — the wedge tip sat ~14px out while Shield Bash now bites to 44. Pushing beats
## scaling here: stretching a frame-matched pack effect up to a big hit radius reads as pixel mush
## (Ben 2026-07-19), and at 3x integer viewport scaling a fractional sprite scale shimmers.
const AIM_FX_PUSH: float = 12.0
## Four-way facing driven by the aim cursor. The True Heroes rows are DIAGONAL facings
## (down_left / down_right / up_left / up_right — Minifantasy oblique style);
## CharacterSpriteFactory slices them as "<anim>_<facing>" and _play_anim picks the variant.
var _facing: String = "down_left"
var _aim_dir: Vector2 = Vector2.DOWN   ## last aim/travel vector — picks the fallback facing side
var _has_dir_anims: bool = false
## Wizard kit (The Spark): Teleport blink range.
const TELEPORT_RANGE: float = 100.0
## ── Barbarian Pile Driver (E) ────────────────────────────────────────────────────────────────
## Two presses: grab a chain of bodies out of the crowd and carry them overhead, then hurl the
## pile at the cursor. Replaced Throw Things (a cropped slab of scenery) on 2026-08-16 — see
## SkillFactory.build_barbarian_pile_driver for the design and the phase/host split.
const THROW_RANGE: float = 120.0        ## how far the pile can be hurled, clamped from the cursor
## The chain. Starting from the nearest enemy, every body within PILE_LINK_RADIUS of an
## already-grabbed body joins, breadth-first, until the pile is full. That radius is deliberately
## tight — about a body and a half — so this reads as "they were touching", not as a vacuum.
const PILE_SEED_RADIUS: float = 46.0    ## how far he can reach for the FIRST body
const PILE_LINK_RADIUS: float = 26.0    ## body-to-body hop distance for every one after it
## The cap is a STAT (_base_stats.pile_capacity), not a constant, so class mods and level-up picks
## can raise it through the ordinary modifier path. Uncapped this would grab a whole phase-4 pile
## (dozens of bodies) and delete the encounter, which is the thing Ben flagged first.
const PILE_CARRY_SLOW: float = -0.35    ## he is carrying six people; move_speed bonus while held
## The ball. Carried bodies are packed into a flat DISC (sunflower / golden-angle layout — even
## density, no gaps), upright, animations frozen: a plain cartoon circle of goblins, not a
## rendered sphere (Clerveu, 2026-08-17 — a 3D Fibonacci ball with tangent-rotated bodies was
## built and cut: at 7-8px, sprites rotated to arbitrary angles turn to mush, and the sphere read
## as the wrong visual language for this game). The radius grows with the SQUARE root of the
## count so the disc's AREA tracks the bodies and its silhouette stays saturated as it grows.
## Sprites overlap heavily on purpose; a fixed draw order (outer bodies first, centre last) keeps
## that overlap steady so it reads as one mass. Body size is MEASURED from each grabbed enemy's
## art at grab time (_pile_measure_body_r): a fodder goblin is 7px and a brute is three times
## that — one constant cannot seat both.
## PILE_PACK sets neighbour spacing: the sunflower puts one body per (pi R^2 / n), so neighbours
## sit ~R*sqrt(pi/n) = PACK*sqrt(pi)*body_r apart. 1.05 → 1.86 body radii → ~12% overlap between
## neighbours, which is the most Clerveu wants (was 0.8 → ~30%: read as a smear past 8 bodies).
const PILE_PACK: float = 1.05           ## R = PILE_PACK * body_r * sqrt(n); lower = tighter disc
const PILE_BODY_R_FALLBACK: float = 4.0 ## body radius if a sprite's art can't be read back
## The ball rests ON HIS HANDS. Its anchor is found from the art each frame (_pile_hands_anchor:
## the topmost opaque pixels of the current carry/hoist/hurl frame), so it rides the carry idle's
## hand bob and any redraw of the sheet for free — nothing is keyed by hand here. The centre sits
## R + body_r + PILE_HANDS_LIFT above that anchor: the bottom body touching his palms.
const PILE_HANDS_LIFT: float = 1.0
const PILE_HANDS_FALLBACK: Vector2 = Vector2(0.0, -8.0)   ## Throw_Things f8 hands, if the art can't be read
const PILE_GATHER_TIME: float = 0.2     ## the scoop: grab-to-overhead, = hoist f4→f8 at 20 fps
const PILE_FEET_Y: float = 3.0          ## his feet below the origin (cell row 19) — the ground for the shadow
## The throw. The disc turns about its centre as it flies — in the rolling direction, but at a
## deliberately un-physical, slower-than-intuitive rate (PILE_ROLL_TURNS total, no distance term:
## "basic and cartoony", Clerveu). The bodies themselves flip in QUARTER turns with it: 90-degree
## rotations of pixel art are lossless (pixels land on pixels), anything finer is not at this
## size. Set PILE_TUMBLE_QUARTER false to keep them upright throughout. A drop shadow slides along
## the ground beneath the disc for depth.
const PILE_THROW_TIME: float = 0.42     ## flight time of the hurled pile (was 0.34; more hang time)
const PILE_THROW_ARC: float = 66.0      ## arc height of that flight (was 26 → 44 → 66: "I wanna see some air")
const PILE_ROLL_TURNS: float = 0.8      ## full turns of the disc over the whole flight
const PILE_TUMBLE_QUARTER: bool = true  ## bodies flip in 90-degree snaps with the disc (else stay upright)
const PILE_LAND_SQUASH: float = 0.4     ## touchdown centre = ground - R * this: it slaps onto the floor
const PILE_TUMBLE_RATE: Vector2 = Vector2(9.0, 15.0)   ## per-body extra spin on the BOUNCE, rad/s (sign random)
## The bounce. On touchdown every body pops back up off the floor and out from the impact point on
## a small parabola with jittered direction/distance/height, tumbling, and comes to rest upright
## — so the landing reads impact → scatter, and they never re-form a perfect ring on the ground.
const PILE_BOUNCE_DIST: Vector2 = Vector2(13.5, 25.5) ## radial travel range, px (was 9-17)
const PILE_BOUNCE_HEIGHT: Vector2 = Vector2(7.0, 13.0) ## apex range, px
const PILE_BOUNCE_TIME: Vector2 = Vector2(0.24, 0.32)  ## airtime range, s
const PILE_BOUNCE_JITTER: float = 0.6   ## ± radians on the radial direction
const PILE_DROP_TIME: float = 0.16      ## a lapsed hold: the ball slumps to the floor over this
const PILE_Z_BASE: int = 3              ## carried bodies draw over the Ravager; + depth rank within the ball
## Damage. The crowd hit at the landing point is the phase's own AreaDamageEffect (mods scale it);
## these two are the parts that scale with how many he caught, which no static effect can know.
const PILE_BODY_DAMAGE: float = 0.9     ## × damage, dealt to each THROWN body on impact
const PILE_PER_BODY_BONUS: float = 0.25 ## × damage added to the landing burst per carried body
## Barbarian Guard (RMB-hold channel): sword up — ALL damage from the frontal arc is blocked
## outright (take_damage), with the pack's BlockImpact flashing on each stopped hit.
const GUARD_BLOCK_ARC: float = 2.62   ## ~150° frontal arc (radians)
## Warden Reckoning (Dome redesign, Ben 2026-07-19): the channel drinks incoming hits into a
## pool; release (or the cap) detonates stored × REFLECT around the Warden.
const DOME_ABSORB_CAP: float = 0.30    ## fraction of max HP the dome can hold before bursting
const DOME_REFLECT_MULT: float = 1.5   ## stored damage → detonation damage
const DOME_BURST_RADIUS: float = 70.0  ## detonation hit zone (scales with melee_range)
var _dome_absorbed: float = 0.0
## Warden Aegis Shield (Q, Ben 2026-07-20): a STANDING absorb pool — soaks incoming hits whole
## until it's SPENT (no timer — it stays on the Warden until the absorb is used up, Ben's call),
## with the pack's DomeCycle bubble looping over him the whole time. Distinct from Reckoning
## (which stores hits to detonate); this one just protects.
const ABSORB_SHIELD_FRAC: float = 0.25   ## pool = 25% max HP
const DOME_CYCLE_SHEET: String = "res://assets/minifantasy/Minifantasy_True_Heroes_II_v1.0/Minifantasy_True_Heroes_II_Assets/Paladin/Special_Animations/Dictums/Dome_Of_Rightfulness/DomeCycle.png"
var _absorb_shield: float = 0.0
var _shield_bubble: AnimatedSprite2D = null
var _active_choreo_id: String = ""     ## ability_id of the running choreography ("" = none)
## Gunslinger Desert Storm: the pack's directional barrage strips (8 files, 16f @ 96px cells)
## blaze ahead of the Deadeye toward the cursor while the channel pours, torrent-style.
const STORM_FX_DIR: String = "res://assets/minifantasy/Minifantasy_True_Heroes_IV_v1.1/Minifantasy_True_Heroes_IV_Assets/Tech-Augmented_Gunslinger/Special_Animations/Desert_Storm/Projectile_Impacts/"
const STORM_FX_FILES: Dictionary = {
	"e": "DS_Projectile_Impact_E.png", "se": "DS_Projectile_Impact_S-E.png",
	"s": "DS_Projectile_Impact_S.png", "sw": "DS_Projectile_Impact_S-W.png",
	"w": "DS_Projectile_Impact_W.png", "nw": "DS_Projectile_Impact_N-W.png",
	"n": "DS_Projectile_Impact_N.png", "ne": "DS_Projectile_Impact_N-E.png",
}
const STORM_FORWARD: float = 52.0
var _storm_fx: AnimatedSprite2D = null
## The Spark's familiars. An ARRAY since 2026-09-12 (EMBER BROOD) — it was a single slot before.
var _fire_familiars: Array[Node2D] = []
## Spark Q/E overhaul (Ben 2026-07-20): Frost Burst leaves a looping ring of ice shards; Storm
## Call drops a two-bolt lightning strike over every enemy on the field. Sheets from the shared
## Spell Effects pack (32px cells; Aura sheets = row0 start / row1 loop / row2 end).
const SPELLFX_DIR: String = "res://assets/minifantasy/Minifantasy_Spell Effects_v1.0/Minifantasy_Spell_Effects_Assets/"
const AURA_ELECTRIC_SHEET: String = SPELLFX_DIR + "Electric/Aura/Aura_Electric.png"
const BURST_ELECTRIC_SHEET: String = SPELLFX_DIR + "Electric/Burst/Burst_Electric.png"
const BURST_ICE_SHEET: String = SPELLFX_DIR + "Ice/Burst/Burst_Ice.png"
const AURA_ICE_SHEET: String = SPELLFX_DIR + "Ice/Aura/Aura_Ice.png"
const STORM_CALL_DAMAGE_MULT: float = 1.6   ## per-enemy Lightning chunk (of weapon damage)
const STORM_CALL_RANGE: float = 1400.0       ## covers the whole arena (±800 × ±600)
## Rolling Thunder (Fighter). Borrows the Spark's Electric aura sheet for the strike, because the
## Sellsword's own pack has no lightning and the Spark's already reads as "the sky hit that".
## Range is LOCAL, not Storm Call's arena-wide 1400 — this is the spin reaching out, not a cast.
## Damage is well under Storm Call's 1.6 because it procs about once a second while held rather
## than once per press.
const WHIRL_BOLT_RANGE: float = 220.0
const WHIRL_BOLT_DAMAGE_MULT: float = 0.9
## Spark level-up seams (2026-09-12).
## ROLLING FRONT staggers its extra field-wide strikes rather than stacking them on one frame: at
## 0 gap every bolt sprite spawns in the same tick and reads as one brighter flash instead of a
## storm rolling over the field.
const STORM_WAVE_GAP: float = 0.28
## EYE OF THE STORM's afterglow: one bolt on one random enemy at this cadence, which is slow
## enough to read as individual strikes and not a strobe (the same reasoning as WHIRL_BOLT_RANGE's).
const STORM_LINGER_GAP: float = 0.30
const BURST_FIRE_SHEET: String = SPELLFX_DIR + "Fire/Burst/Burst_Fire.png"
## SHARDSTORM: the Frost Burst aura is a VFX child of the player, so its bite is centred on him.
const ICE_AURA_RADIUS: float = 34.0
const ICE_AURA_BITE_GAP: float = 0.5
## FLASHPOINT: the nova left behind at the departure point.
const BLINK_NOVA_RADIUS: float = 46.0
var _storm_linger_left: float = 0.0
var _storm_linger_gap: float = 0.0
var _storm_linger_ability: AbilityDefinition = null
var _ice_bite_gap: float = 0.0
const ICE_AURA_TIME: float = 10.0            ## shards loop this long, then deteriorate (row2)
var _ice_aura: AnimatedSprite2D = null
var _ice_aura_timer: float = 0.0
## Blood Mage kit (The Cursed): Extract Power HP cost, Vampirize heal-per-drink, and the
## Vampirize/Blood_Spikes loose effect sheets (drawn host-side, not body anims).
const BLOOD_COST_FRAC: float = 0.05      ## Extract Power costs 5% max HP (never lethal)
const VAMP_HEAL_FRAC: float = 0.02       ## Consume beat heals 2% max HP if the drain connected
const SPIKES_AOE_SHEET: String = "res://assets/minifantasy/Minifantasy_True_Heroes_IV_v1.1/Minifantasy_True_Heroes_IV_Assets/Blood_Mage/Special_Animations/Blood_Spikes/Blood_Spikes_AOE.png"
const FLOATING_BLOOD_SHEET: String = "res://assets/minifantasy/Minifantasy_True_Heroes_IV_v1.1/Minifantasy_True_Heroes_IV_Assets/Blood_Mage/Special_Animations/Vampirize/Floating_Blood.png"
const DRAIN_WISP_SHEET: String = "res://assets/minifantasy/Minifantasy_True_Heroes_IV_v1.1/Minifantasy_True_Heroes_IV_Assets/Blood_Mage/Special_Animations/Vampirize/Drain_Effect.png"
## The Cursed's vessels. An ARRAY since 2026-09-12 (SECOND VESSEL) — a single slot before.
var _blood_elementals: Array[Node2D] = []
var _vamp_fx: AnimatedSprite2D = null
var _vamp_hit: bool = false              ## last extract beat found blood to drink
## Druid kit (The Verdant) + Cleric kit (The Devout): the Root/Word-of-Pain ground decals and the
## Cleric's summoned Spirit Guardian companion (pet standard, mirrors BloodElemental).
const ROOT_DECAL_SHEET: String = "res://assets/minifantasy/Minifantasy_TrueHeroes_v1.0/Minifantasy_TrueHeroes_Assets/Druid/Special_Animations/Root_Summoning/Minifantasy_TrueHeroesDruidRootAttack.png"
const PAIN_DECAL_SHEET: String = "res://assets/minifantasy/Minifantasy_True_Heroes_II_v1.0/Minifantasy_True_Heroes_II_Assets/Cleric/Special_Animations/Prayers/Word_Of_Pain/WordOfPain.png"
## The Devout's guardians. An ARRAY since 2026-09-21 (CHOIR OF SPEARS) — a single slot before.
var _spirit_guardians: Array[Node2D] = []
## Necromancer kit (The Shade): the persistent Skeletal Champion companion (pet standard) + Soul
## Harvest state — kills bank souls that heal and, every SOUL_HARVEST_THRESHOLD, empower the next summon.
## Rise Corpse (Q) raises a whole squad — the Shade is up against hordes, so one skeleton isn't
## enough. Resummon replaces the squad (the old one is banished). Empowered summons add one more.
const RISE_CORPSE_SQUAD: int = 4
var _skeletal_champions: Array[Node2D] = []
const SOUL_HARVEST_HEAL: float = 2.0        ## HP restored per soul reaped
const SOUL_HARVEST_THRESHOLD: int = 3       ## souls banked → next Rise Corpse / Bone Legion is empowered
var _soul_charges: int = 0
var _next_summon_empowered: bool = false
## Necromancer world-VFX sheets (Bone_Swirl orbit/rise, corpse-rise + ground layer, Plane Shift bursts).
## Spawned world-anchored via _spawn_pack_fx, NOT sliced into the character SpriteFrames.
const NECRO_SPECIAL_DIR: String = "res://assets/minifantasy/Minifantasy_True_Villains_I_v1.0/_Minifantasy_True_Villains_Assets/Supreme_Necromancer/Special_Animations/"
const NECRO_SWIRL_SHEET: String = NECRO_SPECIAL_DIR + "Bone_Swirl/Bone_Swirl.png"            ## 64px, 3 rows (row 0 = full), orbit loop
const NECRO_SWIRL_RISE_SHEET: String = NECRO_SPECIAL_DIR + "Bone_Swirl/Bone_Swirl_Rise.png"  ## 64px, 1 row, bones erupt around caster
## Bone_Swirl_Rise is NOT one continuous eruption: frames 0-12 are the bones clawing up, and frames
## 13-28 are two verbatim copies of the 8-frame Bone_Swirl orbit loop (verified pixel-identical —
## rise f13 == orbit f0). So the rise's fps sets the ORBIT SPIN RATE, not just a gesture speed, and
## running it at the body cast's 26 fps span the bones at 3.25 rev/s ("helicopter blades", Ben
## 2026-07-25). One 8-frame loop = one full revolution (-45°/frame), so fps/8 IS revolutions/sec.
## We therefore play only the eruption and hand off to the loop at the SAME fps — the seam is
## invisible because the frames are the same art, and the spin rate never changes.
const NECRO_SWIRL_FPS: float = 12.0          ## 1.5 rev/s — pack-native is 10 fps (1.25 rev/s)
const NECRO_SWIRL_RISE_LAST: int = 12        ## last eruption frame; 13+ is the orbit loop inlined
## Must equal ChainFactory.SWIRL_ORBIT_TIME — the bones have to leave the screen on the same frame
## the status expires and fires them outward as projectiles.
const NECRO_SWIRL_ORBIT_LIFE: float = 1.35
const NECRO_SWIRL_ORBIT_FADE: float = 0.08   ## short — the bones don't dissolve, they launch
## Bone count → orbit rings. The sheet's three rows hold exactly 3, 2 and 1 bones, so any count
## decomposes into rows with no leftovers: 5 bones = one 3-row + one 2-row, spread around the circle.
const NECRO_SWIRL_BASE_BONES: int = 3
const NECRO_SWIRL_MAX_RINGS: int = 5         ## sanity cap (15 bones) so a stacked build can't spam sprites
var _swirl_rise_fx: AnimatedSprite2D = null
var _swirl_orbit_fx: Array[AnimatedSprite2D] = []
var _swirl_rings: Array[int] = []            ## sheet row per ring, resolved at cast time
var _swirl_chain_tween: Tween = null
const NECRO_RISE_GROUND_SHEET: String = NECRO_SPECIAL_DIR + "Rise_Corpse/Stand_Alone_Rise_Corpse_Ground.png"  ## 32px 2-row, ground scar below bodies (decoupled decal)
## Rise_Skeletal_Champion (the emerge body) now lives on the SkeletalChampion's own "spawn" state, so
## it's welded to the entity — see skeletal_champion.gd. Stand_Alone_Rise_Corpse (the generic fleshy
## corpse) is reserved for a future non-skeletal minion; our summons are skeletal → they use the
## matching champion emerge, per Ben's "the animation must match the skeleton" note (2026-07-23).
const NECRO_PLANESHIFT_OUT_SHEET: String = NECRO_SPECIAL_DIR + "Plane_Shift/Plane_Shift_Out.png"                ## 32px, 4 facing rows, dematerialize
const NECRO_PLANESHIFT_IN_SHEET: String = NECRO_SPECIAL_DIR + "Plane_Shift/Plane_Shift_In.png"                  ## 32px, 4 facing rows, rematerialize
## Demonologist kit (The Demon): the bound Angry Demon companion (pet standard) + the pack's
## world-anchored VFX. Spawned via _spawn_pack_fx, NOT sliced into the character SpriteFrames.
const DEMON_SPECIAL_DIR: String = "res://assets/minifantasy/Minifantasy_True_Villains_I_v1.0/_Minifantasy_True_Villains_Assets/Demonologist/Special_Animations/"
## Standalone_Summon: the pact sigil WITHOUT a demon in it (32px, 1 row, 18f) — the circle draws
## itself, catches fire, and gutters out. Dropped under the Brimstone Circle finisher as a ground
## decal (z -1) scaled to the zone radius.
const BRIMSTONE_SIGIL_SHEET: String = DEMON_SPECIAL_DIR + "Summon_Demon/Standalone_Summon.png"
## The pack's authored rate (Summon_Demon/AnimationInfo.txt: 100ms per frame for every animation in
## the folder), so 18 frames run in 1.8s.
##
## This used to be computed as FRAMES / BRIMSTONE_ZONE_TIME so the sigil guttered out on the exact
## frame the ground zone stopped burning — which meant playing an 18-frame animation across 4
## seconds, i.e. 4.5fps. Ben called it out on 2026-07-30: the circle visibly stepped rather than
## burned. The stretch was never needed, because the zone already draws its own footprint —
## CombatOrchestrator._spawn_ground_zone_vfx builds a GroundZoneVfx from vfx_element ("fire" here)
## that plays intro → LOOP → outro for the whole duration. The sigil is the one-shot flourish on
## top of that, not the thing carrying the burn.
const BRIMSTONE_SIGIL_FPS: float = 10.0
const BRIMSTONE_SIGIL_FRAMES: int = 18
## Archdemon_Call_Spell: 32px, 1 row, 27f — the pentagram opens, the archdemon puts its head
## through, bites, and sinks back. World-anchored at the cursor over the Archdemon's Call zone.
const ARCHDEMON_SPELL_SHEET: String = DEMON_SPECIAL_DIR + "Archdemon_Call/Archdemon_Call_Spell.png"
const ARCHDEMON_SPELL_FRAMES: int = 27
## The rate leads and the lifetime follows. This used to be a hand-set LIFE of 2.45s with the fps
## computed as FRAMES / LIFE — which happened to land on 11fps, near the sheet's authored 10, purely
## by coincidence. That coincidence was one balance tweak away from breaking: retuning the E skill's
## zone duration would have silently retimed the art, which is precisely how the Brimstone sigil
## ended up at 4.5fps. 11.0 keeps today's timing to the frame (27 / 11 = 2.4545s ≈ the old 2.45).
## Must stay equal to SkillFactory.ARCHDEMON_SPELL_TIME.
const ARCHDEMON_SPELL_FPS: float = 11.0
const ARCHDEMON_SPELL_LIFE: float = float(ARCHDEMON_SPELL_FRAMES) / ARCHDEMON_SPELL_FPS
## Hell_Breach_Spell: 64px, 17f, and its four rows are CARDINAL directions, not the pack's usual
## diagonal facings — measured off the sheet, each row's fissure grows a different way from the
## cell centre (row 0 east, 1 west, 2 south, 3 north). Spawned at the leap's landing point.
## Hell Breach is now the LIGHT CHAIN's second beat, not the dash (Ben 2026-07-26) — the chain
## phase carries the damage, so this host hook only owns the lunge and the fissure art.
const HELLBREACH_FISSURE_SHEET: String = DEMON_SPECIAL_DIR + "Hell_Breach/Hell_Breach_Spell.png"
const HELLBREACH_FISSURE_ROWS: Array[int] = [0, 1, 2, 3]   ## e / w / s / n
## Those four rows' AUTHORED angles (screen space, +y down). The sheet ships cardinals only, so the
## row alone snapped the crack to 90 degree steps; carrying the residual off the nearest row gives
## true 360 degree aim with the art never more than 45 degrees from how it was drawn. Same treatment
## as the Warden's Shield Bash (Ben 2026-07-30).
const HELLBREACH_FISSURE_ANGLES: Array[float] = [0.0, PI, PI * 0.5, -PI * 0.5]
## Locked to the BODY's rate, not picked independently. Hell_Breach/AnimationInfo.txt authors both
## sheets at 100ms/frame and then tells you to composite them:
##   "start Hell_Breach_Spell aligned with the Demonologist Character after the jump landing in
##    the Hell_Breach animation"
## — so this is one animation in two files, and the two halves have to share a rate. At the old flat
## 20.0 the fissure ran 17% slow against a body playing at 24 (characters.gd "hell_breach"), which
## matched nothing: not the pack (10), not the body it sits on, and not its two sibling world-FX
## rates in this same kit (BRIMSTONE_SIGIL_FPS 10, archdemon ~11). 24 restores the authored 1:1
## relationship at the kit's own cadence — 17f = 0.71s, ending 0.92s after the beat starts, so the
## crack still outlives the slam exactly as authored. Keep this equal to the "hell_breach" fps.
const HELLBREACH_FISSURE_FPS: float = 24.0
## The crack opens where the STAFF lands, not under his boots (Ben 2026-07-30). Pushed along the aim
## by this much; ChainFactory.HELLBREACH_FORWARD moves the phase's damage by the same amount so the
## bite and the art stay on top of each other.
const HELLBREACH_FISSURE_PUSH: float = 20.0
## SUNDERED EARTH's bite, centred on the fissure sprite rather than the body. Wider than the
## HELLBREACH_RADIUS slam because the crack is the long, thin part of the move that reaches past
## where he landed — the pick is "the crack reaches people the slam did not".
const HELLBREACH_FISSURE_BITE_RADIUS: float = 58.0
const HELLBREACH_RADIUS: float = 54.0       ## the fissure's bite; == ChainFactory.HELLBREACH_RADIUS
## Ashen Step (the Demon's dash, replacing Hell Breach): he hops clear on the pack's unused Jump
## sheet and the ground he left keeps burning, so disengaging also denies the ground. A ground
## zone rather than a flat AoE — it is a zoning tool, not a damage tool.
const ASHENSTEP_ZONE_RADIUS: float = 26.0
const ASHENSTEP_ZONE_TIME: float = 3.0
const ASHENSTEP_ZONE_TICK: float = 0.5
const ASHENSTEP_TICK_MULT: float = 0.18     ## × weapon damage per burn beat — chip, not a nuke
## The Demon's bound elites. An ARRAY since 2026-09-14 (NINEFOLD PACT) — a single slot before.
var _angry_demons: Array[Node2D] = []
## The Scavenger's reflections. An ARRAY since 2026-09-21 (HALL OF MIRRORS) — one slot before.
var _mirror_archers: Array[Node2D] = []
## Control-scheme pass (2026-07-05): kit id + class dash + Wizard charge.
var _kit_id: String = ""
var _dash_style: String = ""             ## "" = standard dash; "teleport" = Spark blink
var _charge_start: float = -1.0          ## Wizard Fireball charge start (_game_time seconds)
## Seconds of GAME time since this player spawned: the sum of the scaled physics delta, so it stops
## for hitstop and pause and crawls in slow-mo, exactly like the choreography runner's phase
## windows. Gameplay timers read this, never Time.get_ticks_msec(). The Fireball charge, the blood
## pools and the Berserker's Cadence cooldown all ran on the wall clock until 2026-10-01, so a
## hitstop or a slow-mo charged the Fireball while the game stood still. In the headless balance
## sim, which runs ~10x real time, a full 1.6s charge read as ~0.15s (x1.1 instead of x2.0) and
## blood pools lasted ~10x their duration. Same bug as the one CombatInputBuffer's CLOCK note records.
var _game_time: float = 0.0
const WIZARD_CHARGE_SLOW: float = -0.4   ## move_speed penalty while charging (the greed tax)
const FIREBALL_MULT_MAX: float = 2.0     ## full overcharge doubles the Fireball
## The shortest charge's multiplier; the curve runs linearly from here to MULT_MAX over
## WIZARD_CHARGE_MAX. It was an implicit 1.0 until 2026-10-01 (Ben approved the change), and every
## cast also pays ~0.5s that charging doesn't buy back (the 0.2s tap/hold threshold plus the
## release). So at 1.0 a 0.4s hold spammed out ~2x the damage per second of a full charge, and a
## charge mechanic that rewards not charging is no charge mechanic. At 0.25 the full charge is the
## best damage per second, and a quick release is a small, weak fireball.
const FIREBALL_MULT_MIN: float = 0.25
## Reach cap: base hit zones (ChainFactory) are ~half the "loved" size; full Reach mods scale them
## up to ~2× = the end-of-the-road size. Capped so it tops out there instead of growing forever.
const MELEE_RANGE_MAX: float = 2.0
## ── Forest companions (Druid) ─────────────────────────────────
## The Verdant CALLS beasts rather than becoming them (Ben 2026-08-01: "i dont like the
## transformations at all... what if Q summoned a bear and E summoned 2 hounds"). He stays the
## ranged caster for the whole fight, so there is no body-swapping machinery here at all — the
## animals are ordinary autonomous pets like the Blood Elemental and the Skeletal Champions.
##
## Q raises ONE bear, and resummoning replaces it (the single-elite rule the Angry Demon follows);
## E raises a PAIR of hounds. Both are ForestCompanion nodes — per-species numbers live there.
const DRUID_HOUND_PAIR: int = 2
## The Verdant's bears. An ARRAY since 2026-09-21 (SECOND GROVE) — a single slot before.
var _forest_bears: Array[Node2D] = []
var _forest_hounds: Array[Node2D] = []

var skill_component: SkillComponent = null   ## Q/E skill slots (SkillFactory per kit)
var _rmb_pending: bool = false      ## a neutral RMB press is waiting to resolve as tap vs hold
const TAUNT_HOLD_THRESHOLD: float = 0.20   ## hold RMB this long (from neutral) → Taunt channel, else heavy


func _ready() -> void:
	motion_mode = CharacterBody2D.MOTION_MODE_FLOATING
	set_collision_mask_value(7, true)   ## walls: never switched off (see _set_dash_phasing)
	add_to_group("player")
	_setup_components()
	_load_character_stats()
	_apply_character_sprite()
	_load_equipped_weapon()
	_apply_passive_mods()
	_apply_passive_tree()
	_load_weapon_ability()
	_load_combo()
	_update_pickup_radius()
	_apply_hitbox_overrides()
	_reset_dash_state()
	health_changed.emit(health.current_hp, health.max_hp)
	pickup_area.area_entered.connect(_on_pickup_area_entered)
	sprite.animation_finished.connect(_on_sprite_animation_finished)
	sprite.frame_changed.connect(_on_sprite_frame_changed)

	# Necromancer Soul Harvest: kills feed souls (heal + empowered summons). Gated on the passive
	# inside the handler; connecting unconditionally is safe (the char is loaded before enemies die).
	EventBus.on_kill.connect(_on_kill_soul_harvest)

	# Blood Eruption pools: deaths inside an active pool feed the Cursed.
	EventBus.on_death.connect(_on_any_entity_death)
	EventBus.on_hit_dealt.connect(_on_hit_dealt_combo)

	if _has_instability_siphon:
		EventBus.on_kill.connect(_on_kill_siphon)

	# Void instability debuff: auto-apply void_touched at high instability
	GameManager.instability_changed.connect(_on_instability_changed)
	GameManager.phase_started.connect(_on_phase_started)
	GameManager.player_revived.connect(_on_revived)


func _setup_components() -> void:
	modifier_component = ModifierComponent.new()
	modifier_component.name = "ModifierComponent"
	add_child(modifier_component)

	health = HealthComponent.new()
	health.name = "HealthComponent"
	add_child(health)
	health.health_changed.connect(func(hp, max_hp): health_changed.emit(hp, max_hp))
	health.died.connect(_on_health_died)

	status_effect_component = StatusEffectComponent.new()
	status_effect_component.name = "StatusEffectComponent"
	add_child(status_effect_component)
	status_effect_component.setup(modifier_component)

	trigger_component = TriggerComponent.new()
	trigger_component.name = "TriggerComponent"
	add_child(trigger_component)

	ability_component = AbilityComponent.new()
	ability_component.name = "AbilityComponent"
	add_child(ability_component)

	behavior_component = BehaviorComponent.new()
	behavior_component.name = "BehaviorComponent"
	add_child(behavior_component)
	behavior_component.setup(modifier_component)

	choreography_runner = ChoreographyRunner.new()
	choreography_runner.name = "ChoreographyRunner"
	add_child(choreography_runner)
	choreography_runner.setup(self)

	_combat_input = CombatInputBuffer.new()
	## "skill_e" is tracked because the Ravager's Pile Driver is the first skill with a SECOND
	## press inside its own graph (hold → hurl). _tick_combo returns early while the runner is
	## running, so that press can only reach the branch through this buffer, which ticks
	## unconditionally every physics frame.
	_combat_input.setup(["light_attack", "heavy_attack", "skill_e"])

	skill_component = SkillComponent.new()
	skill_component.name = "SkillComponent"
	add_child(skill_component)
	skill_component.setup(self, choreography_runner)


# --- Character loading ---

func _load_character_stats() -> void:
	var char_id: String = ProgressionManager.selected_character
	var char_data: Dictionary = CharacterData.ALL.get(char_id, CharacterData.ALL["The Drifter"])
	_passive_id = char_data.get("passive_id", "none")

	## Balance layer, in resolution order (later wins):
	##   1. BASE_STATS            — the shipped baseline for every character
	##   2. BalanceOverrides      — per-character override, else global override
	##   3. CharacterData         — the character's own hp/speed, unless tuned above
	##
	## Order matters. CharacterData only speaks for max_hp/move_speed, and it has to lose to
	## an override of those two or the Unit Editor's CHARACTERS > Max HP field would write a
	## value that this line stomps a frame later — the classic "the tool does nothing" bug.
	for stat: String in BASE_STATS.keys():
		_base_stats[stat] = BalanceOverrides.player_stat(char_id, stat, float(BASE_STATS[stat]))
	_base_stats["max_hp"] = CharacterData.balance(char_id, "base_hp",
			float(char_data.get("base_hp", 100.0)))
	_base_stats["move_speed"] = CharacterData.balance(char_id, "base_move_speed",
			float(char_data.get("base_move_speed", 200.0)))

	for mod in CharacterFactory.build_base_modifiers(char_id, _base_stats):
		modifier_component.add_modifier(mod)
	health.setup(_base_stats["max_hp"])


## Stamp the Unit Editor's hitbox overrides onto the live collision shapes.
##
## These three shapes are SubResources inside `scenes/player.tscn`, and CLAUDE.md forbids
## hand-editing .tscn files — so the scene keeps the shipped geometry and this writes over
## it at runtime. Shapes are duplicated first: a SubResource is shared by every instance of
## the scene, and resizing the shared one would leak the tuned size into any other player
## the session builds.
##
## Called from _ready after components exist, and again by the editor's live-apply.
func _apply_hitbox_overrides() -> void:
	var hurt_shape: CollisionShape2D = get_node_or_null("Hurtbox/CollisionShape")
	if hurt_shape and hurt_shape.shape is RectangleShape2D:
		var r: RectangleShape2D = (hurt_shape.shape as RectangleShape2D).duplicate()
		r.size = BalanceOverrides.get_vector2(BalanceOverrides.hitbox_path("hurtbox_size"),
				BalanceRegistry.HITBOX_BASE["hurtbox_size"])
		hurt_shape.shape = r
	var body_shape: CollisionShape2D = get_node_or_null("CollisionShape")
	if body_shape and body_shape.shape is RectangleShape2D:
		var b: RectangleShape2D = (body_shape.shape as RectangleShape2D).duplicate()
		b.size = BalanceOverrides.get_vector2(BalanceOverrides.hitbox_path("body_size"),
				BalanceRegistry.HITBOX_BASE["body_size"])
		body_shape.shape = b
	## The collector circle gets no override: _update_pickup_radius() derives its radius
	## from the pickup_radius STAT, so anything written here would be overwritten before it
	## could be observed. The stat is the control (see BalanceRegistry._hitbox_fields).
	## It is still duplicated, for the same un-sharing reason as the two shapes above —
	## _update_pickup_radius writes the radius straight onto the shape, and the shipped
	## SubResource is shared by every instance of player.tscn.
	if pickup_shape and pickup_shape.shape is CircleShape2D:
		pickup_shape.shape = (pickup_shape.shape as CircleShape2D).duplicate()
	_update_pickup_radius()


# --- Character sprite ---

func _apply_character_sprite() -> void:
	## Swap the scene's placeholder SpriteFrames for the selected character's class
	## sprite, built data-driven from CharacterData.ALL[id]["sprite"] (see
	## docs/character_overhaul_design.md). Falls back to the scene's baked frames
	## if the character has no sprite metadata or its sheets fail to load.
	var char_id: String = ProgressionManager.selected_character
	var frames: SpriteFrames = CharacterSpriteFactory.build(char_id)
	if frames != null:
		sprite.sprite_frames = frames
	sprite.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	## Factory-built frames carry all four facing rows ("<anim>_<dir>"); baked scene frames don't.
	_has_dir_anims = sprite.sprite_frames != null \
			and sprite.sprite_frames.has_animation("idle_down_right")
	if sprite.sprite_frames and sprite.sprite_frames.has_animation("idle"):
		_play_anim("idle")
	_setup_combo_fx(frames)


func _setup_combo_fx(frames: SpriteFrames) -> void:
	## Overlay sprite that plays the "<node>_fx" swing-effect anim on top of the body. Shares the
	## character SpriteFrames (which now carries the *_fx animations). Hidden until a combo fires.
	if frames == null or not _has_any_fx_anim(frames):
		return  ## character has no swing-effect sheets — skip
	if _combo_fx == null:
		_combo_fx = AnimatedSprite2D.new()
		_combo_fx.name = "ComboFx"
		_combo_fx.centered = true
		_combo_fx.visible = false
		_combo_fx.z_index = 1   ## draw above the body
		_combo_fx.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		add_child(_combo_fx)
		_combo_fx.animation_finished.connect(_on_combo_fx_finished)
	_combo_fx.sprite_frames = frames

	## The mirror layer. No animation_finished hook: it is driven entirely off the main overlay
	## and hidden the moment the hold ends, so it has no lifecycle of its own to manage.
	if _whirl_fx == null:
		_whirl_fx = AnimatedSprite2D.new()
		_whirl_fx.name = "WhirlMirrorFx"
		_whirl_fx.centered = true
		_whirl_fx.visible = false
		_whirl_fx.z_index = 1
		_whirl_fx.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		add_child(_whirl_fx)
	_whirl_fx.sprite_frames = frames


func _input(event: InputEvent) -> void:
	## Mouse motion hands aiming back to the cursor; the right stick (polled in
	## _physics_process) hands it back to the controller. Whichever moved most recently wins.
	if event is InputEventMouseMotion:
		_using_controller_aim = false


## Poll the right stick once per physics frame (deadzone applied by the aim_* InputMap actions).
## Deflection updates and holds the aim direction; releasing the stick keeps the last direction
## instead of snapping back to the cursor, since a melee swing needs a stable facing.
func _update_controller_aim() -> void:
	## Radial deadzone, not per-axis: a per-axis gate zeroes the smaller component on any
	## shallow push, which snapped aim to the cardinals the same way movement was snapping.
	## Only the direction is used here, so magnitude past the deadzone doesn't matter.
	var stick: Vector2 = Input.get_vector("aim_left", "aim_right", "aim_up", "aim_down", 0.25)
	if stick.length_squared() > 0.0:
		_controller_aim_dir = stick.normalized()
		_using_controller_aim = true


## The world point every aim/facing calculation reads instead of the raw mouse position — the
## mouse cursor normally, or a fixed-distance point in the held controller-stick direction.
## Downstream call sites only use direction (normalized/limit_length) or clamp to their own
## range, so the fixed distance here is a stand-in reach, not a hard game-rule range.
func _get_aim_world_position() -> Vector2:
	if Settings.auto_aim:
		if is_instance_valid(_auto_target):
			## A chasing melee mob ends up standing ON the player constantly, which under manual
			## aim was a rare mis-click but here would be the normal case — and a zero-length aim
			## vector degenerates every direction downstream (facing holds, projectiles get no
			## heading). Push the aim point out to a minimum reach along the same bearing.
			var to_t: Vector2 = _auto_target.global_position - global_position
			if to_t.length_squared() >= AUTO_AIM_MIN_REACH * AUTO_AIM_MIN_REACH:
				return _auto_target.global_position
			var bearing: Vector2 = to_t.normalized() if to_t.length_squared() > 0.0 \
					else _aim_dir.normalized()
			if bearing.length_squared() <= 0.0:
				bearing = Vector2.DOWN
			return global_position + bearing * AUTO_AIM_MIN_REACH
		## Nothing acquired: face where you're running (holding the last facing when standing
		## still). Deliberately NOT the cursor/stick — in auto-aim the player has stopped
		## steering aim at all, and a stale cursor would spin the character at random.
		var hold: Vector2 = _last_move_dir if _last_move_dir.length_squared() > 0.0 \
				else _aim_dir.normalized()
		if hold.length_squared() <= 0.0:
			hold = Vector2.DOWN
		return global_position + hold * CONTROLLER_AIM_DISTANCE
	if _using_controller_aim and _controller_aim_dir != Vector2.ZERO:
		return global_position + _controller_aim_dir * CONTROLLER_AIM_DISTANCE
	return get_global_mouse_position()


## Pick (and hold) the auto-aim lock. Runs once per physics frame, before facing, so every
## consumer of _get_aim_world_position sees one stable target for the whole frame.
##
## Scoring is distance, discounted by how well the enemy lines up with the movement direction
## (AUTO_AIM_STEER_BIAS) — that's the player's only remaining steering input. The held target
## gets AUTO_AIM_SWAP_MARGIN of slack and the wider RETAIN range, so the lock stays put through
## a crowd instead of ping-ponging.
func _update_auto_target() -> void:
	if not Settings.auto_aim:
		_auto_target = null
		_sync_auto_aim_reticle()
		return
	if spatial_grid == null:
		_sync_auto_aim_reticle()
		return
	## Drop a dead/despawned/untargetable (stealth-phase boss, burrowed enemy) lock immediately.
	if _auto_target != null and (not is_instance_valid(_auto_target) or not _auto_target.is_alive \
			or (_auto_target.get("is_untargetable") and _auto_target.is_untargetable) \
			or global_position.distance_squared_to(_auto_target.global_position) \
				> AUTO_AIM_RETAIN_RANGE * AUTO_AIM_RETAIN_RANGE):
		_auto_target = null

	var steer: Vector2 = _last_move_dir.normalized() if _last_move_dir.length_squared() > 0.0 \
			else Vector2.ZERO
	var best: Node2D = _auto_target
	## The incumbent is scored at the wider retain range but must still beat newcomers on score;
	## the margin below is what makes it hard to unseat.
	var best_score: float = _auto_aim_score(_auto_target, steer) if is_instance_valid(_auto_target) \
			else INF
	if best_score < INF:
		best_score *= AUTO_AIM_SWAP_MARGIN

	for e in spatial_grid.get_nearby_in_range(global_position, 1, AUTO_AIM_ACQUIRE_RANGE * AUTO_AIM_ACQUIRE_RANGE):
		if e == _auto_target or not is_instance_valid(e) or not e.is_alive:
			continue
		var score: float = _auto_aim_score(e, steer)
		if score < best_score:
			best_score = score
			best = e
	_auto_target = best
	_sync_auto_aim_reticle()


## Point the lock indicator at the current target, building it on first use. A mouse player
## with auto-aim off never gets the node built at all; clearing the target hides it.
func _sync_auto_aim_reticle() -> void:
	if _auto_target == null:
		if _auto_aim_reticle != null and is_instance_valid(_auto_aim_reticle):
			_auto_aim_reticle.target = null
		return
	if _auto_aim_reticle == null or not is_instance_valid(_auto_aim_reticle):
		_auto_aim_reticle = AutoAimReticleScript.new()
		_auto_aim_reticle.name = "AutoAimReticle"
		add_child(_auto_aim_reticle)
	_auto_aim_reticle.target = _auto_target


## Lower is better. Distance in pixels, scaled down for enemies ahead of the movement vector.
func _auto_aim_score(enemy: Node2D, steer: Vector2) -> float:
	var to_e: Vector2 = enemy.global_position - global_position
	var dist: float = to_e.length()
	if dist <= 0.0:
		return 0.0
	if steer == Vector2.ZERO:
		return dist
	## dot in [-1, 1] -> multiplier in [1 + bias, 1 - bias]
	return dist * (1.0 - AUTO_AIM_STEER_BIAS * steer.dot(to_e / dist))


## The enemy auto-aim is currently locked onto, or null (auto-aim off / nothing in range).
## Read by the HUD reticle so the player can see what the next swing will point at.
func get_auto_aim_target() -> Node2D:
	return _auto_target if is_instance_valid(_auto_target) else null


## Facing follows the aim cursor, not movement — combat reads from where you're pointing.
## The rows are diagonal facings, and the seams form an X, not a "+": the back rows are used only
## inside the 90-degree wedge around straight up (CharacterSpriteFactory.diagonal_for_vector), so
## east/west aim keeps the face toward the camera. Never inverted.
func _update_facing() -> void:
	var to_mouse: Vector2 = _get_aim_world_position() - global_position
	if to_mouse.length_squared() < 4.0:
		return   ## cursor on top of the player — keep the last facing
	_aim_dir = to_mouse
	_facing = _facing_from_vector(to_mouse)


## 8-way facing: bucket a direction into one of 8 sectors (screen space: +x right, +y down),
## then clamp the back rows to the top wedge. The four CARDINAL facings are only rendered by anims
## that ship an orthogonal companion sheet; every other anim falls back to the nearest DIAGONAL at
## play time — see _facing_fallback_order, which applies the same X split.
func _facing_from_vector(v: Vector2) -> String:
	var a: float = rad_to_deg(atan2(v.y, v.x))   ## 0 = right, 90 = down
	if a < 0.0:
		a += 360.0
	var sector: int = int(round(a / 45.0)) % 8
	var f: String = FACING_SECTORS[sector]
	## Back rows live ONLY inside the top wedge (CharacterSpriteFactory.BACK_WEDGE_HALF_DEG).
	## The up-diagonal SECTORS overhang it — "up_right" runs down to 22.5 degrees above the
	## horizon — so demote those to their cardinal, or an 8-way sheet would turn its back at a
	## shallow angle where the 4-row sheets (correctly) do not.
	if f.begins_with("up_") and not CharacterSpriteFactory.is_back_aim(v):
		return "right" if v.x >= 0.0 else "left"
	return f
const FACING_SECTORS: Array[String] = ["right", "down_right", "down", "down_left",
		"left", "up_left", "up", "up_right"]
## Resolve "<base>_<facing>" to an animation that actually exists: exact facing row → nearest
## neighbouring facing row (chosen by the true aim direction, so a diagonal-only sheet renders
## IDENTICALLY to the old 4-quadrant split and a cardinal-only sheet snaps to the nearer
## cardinal) → the base slice → "". One place so body, combo, and fx overlays fall back alike.
func _facing_variant(frames: SpriteFrames, base: String) -> String:
	if frames == null:
		return ""
	var exact: String = base + "_" + _facing
	if frames.has_animation(exact):
		return exact
	for near in _facing_fallback_order():
		var v: String = base + "_" + near
		if frames.has_animation(v):
			return v
	if frames.has_animation(base):
		return base
	return ""


## Where the player is aiming, as a unit vector. Public because EffectDispatcher looks it up
## duck-typed to offset directional AoEs (AreaDamageEffect.aoe_forward_offset); enemies have no
## equivalent, so they simply keep centred circles.
func get_aim_direction() -> Vector2:
	return _aim_dir.normalized() if _aim_dir.length_squared() > 0.0 else Vector2.DOWN


## The canonical screen angle a facing name points at (0 = right, +90 = down), for measuring how far
## a chosen sprite row falls from the true aim. Mirrors FACING_SECTORS' 45-degree spacing.
func _facing_angle(facing: String) -> float:
	var i: int = FACING_SECTORS.find(facing)
	return deg_to_rad(float(i) * 45.0) if i >= 0 else 0.0


## Neighbouring facings to try for the current facing, ordered by the live aim so the side
## matches where the cursor actually is (no left/right flip near the axes). Cardinals resolve
## through the shared X split; diagonals fall back to their two cardinals (nearer axis first)
## for the cardinal-only sheets, e.g. Paladin Shield_Bash.
func _facing_fallback_order() -> Array:
	var ax: float = _aim_dir.x
	var ay: float = _aim_dir.y
	match _facing:
		## A cardinal on a diagonal-only sheet takes the X-split row, never the sign of y: aiming
		## east with the cursor a hair above the player is still a FRONT view.
		"down", "up", "left", "right":
			var diag: String = CharacterSpriteFactory.diagonal_for_vector(_aim_dir)
			var side: String = "_right" if ax >= 0.0 else "_left"
			return [diag, ("down" if diag.begins_with("up") else "up") + side]
		"down_right": return ["down", "right"] if absf(ay) >= absf(ax) else ["right", "down"]
		"down_left":  return ["down", "left"] if absf(ay) >= absf(ax) else ["left", "down"]
		"up_right":   return ["up", "right"] if absf(ay) >= absf(ax) else ["right", "up"]
		"up_left":    return ["up", "left"] if absf(ay) >= absf(ax) else ["left", "up"]
	return []


## Play `base` in the row matching the current facing when the frames carry it; fall back to the
## base slice (single-row sheets like death, or baked scene frames).
func _play_anim(base: String) -> void:
	if sprite == null or sprite.sprite_frames == null:
		return
	var variant: String = _facing_variant(sprite.sprite_frames, base)
	if variant != "" and variant != base:
		sprite.flip_h = false   ## real directional row — never mirror on top of it
		sprite.play(variant)
	else:
		sprite.play(base)


## Resolve a canonical anim name to its facing variant (ChoreographyRunner host hook — combo
## phases play the row matching the cursor; hit_frame indices are identical across rows).
func choreo_anim_name(base: String) -> String:
	var variant: String = _facing_variant(sprite.sprite_frames if sprite else null, base)
	return variant if variant != "" else base


## True if the character SpriteFrames carries any "<node>_fx" swing-effect animation. Not every
## kit has an fx sheet for its basic attack (e.g. Paladin only ships bash/dictum/dome effects),
## so the overlay must exist whenever ANY node can use it.
func _has_any_fx_anim(frames: SpriteFrames) -> bool:
	for anim_name in frames.get_animation_names():
		if String(anim_name).ends_with("_fx"):
			return true
	return false


# --- Weapon loading ---

func _load_equipped_weapon() -> void:
	var char_id: String = ProgressionManager.selected_character
	var char_data: Dictionary = CharacterData.ALL.get(char_id, CharacterData.ALL["The Drifter"])
	## Per-character loadout: every character runs its own chosen weapon (slot 1), which
	## defaults to its signature starting_weapon. See ProgressionManager.character_loadouts.
	var weapon_id: String = ProgressionManager.get_character_weapon(char_id, 1)
	if weapon_id.is_empty():
		weapon_id = char_data.get("starting_weapon", "Hurled Steel")

	_weapon_id   = weapon_id
	## Tuned entry, not the raw const table — the Unit Editor's weapon numbers live here.
	_weapon_data = WeaponData.tuned(weapon_id)
	if _weapon_data.is_empty():
		_weapon_data = WeaponData.tuned("Hurled Steel")

	# Weapon stats override base damage/attack_speed/projectile_count
	_set_base_stat("damage", _weapon_data.get("damage", 18.0))
	_set_base_stat("attack_speed", _weapon_data.get("attack_speed", 1.0))
	_set_base_stat("projectile_count", _weapon_data.get("projectile_count", 1))

	# Orbit weapons spawn persistent orbs (deferred so scene tree is ready)
	if _weapon_data.get("behavior") == "orbit":
		call_deferred("_setup_orbit_orbs")

	# Class-gear (task 34): intrinsic stat lines, the weapon's purple unique, and
	# the character's equipped trinkets. Applied here so the passive-tree max_hp
	# re-sync (below) picks up any +max_hp from gear.
	_apply_gear_bonuses()


# --- Class gear: intrinsic modifiers, uniques, trinkets (task 34) ---

## Applies the equipped weapon's intrinsic `modifiers` + purple `unique`, and every
## equipped trinket's modifiers + unique. Mirrors the weapon-mod wiring in
## _load_weapon_ability: stat lines → ModifierComponent, uniques → StatusEffectComponent.
## Idempotent — strips prior gear modifiers/statuses first so a re-apply doesn't stack.
func _apply_gear_bonuses() -> void:
	modifier_component.remove_by_source_prefix("gear_")
	modifier_component.remove_by_source_prefix("gearunique_")
	for sid in _gear_unique_status_ids:
		if status_effect_component.has_status(sid):
			status_effect_component.force_remove_status(sid, self)
	_gear_unique_status_ids.clear()

	# Weapon intrinsic stat lines
	for m: Dictionary in WeaponData.get_weapon_modifiers(_weapon_id):
		_add_modifier(m["tag"], m["op"], float(m["value"]), "gear_" + _weapon_id)
	# Weapon purple unique
	var wuid: String = WeaponData.get_weapon_unique(_weapon_id)
	if wuid != "":
		_apply_gear_unique(wuid)

	# Equipped trinkets (universal, 2 slots + workshop 3rd)
	var char_id: String = ProgressionManager.selected_character
	for tid: String in ProgressionManager.get_character_trinkets(char_id):
		if tid == "":
			continue
		for m: Dictionary in TrinketData.get_modifiers(tid):
			_add_modifier(m["tag"], m["op"], float(m["value"]), "gear_trinket_" + tid)
		var tuid: String = TrinketData.get_unique(tid)
		if tuid != "":
			_apply_gear_unique(tuid)

	## Re-sync max HP so any +max_hp gear is reflected on the health bar.
	health.setup(get_stat("max_hp"))


func _apply_gear_unique(unique_id: String) -> void:
	var u: Dictionary = GearUniqueFactory.build(unique_id)
	for m: ModifierDefinition in u.get("modifiers", []):
		modifier_component.add_modifier(m)   ## source already "gearunique_…"
	for s: StatusEffectDefinition in u.get("statuses", []):
		status_effect_component.apply_status(s, self, 1)
		_gear_unique_status_ids.append(s.status_id)


# --- Passive application ---

func _apply_passive_mods() -> void:
	for mod in CharacterFactory.build_passive_modifiers(_passive_id):
		modifier_component.add_modifier(mod)
	if _passive_id == "cursed_passive":
		health.setup(get_stat("max_hp"))


## Apply passive skill tree allocations: stat nodes → ModifierDefinitions,
## behavior nodes → hidden permanent statuses via PassiveTreeFactory.
## Keystones (slipstream, berserkers_cadence) set flags instead of applying a status.
func _apply_passive_tree() -> void:
	_has_slipstream_keystone = false
	_has_berserkers_cadence_keystone = false
	PassiveTreeFactory.build_all()

	for node_id: String in ProgressionManager.passive_allocations:
		var ranks: int = int(ProgressionManager.passive_allocations[node_id])
		if ranks <= 0:
			continue
		var node: Dictionary = PassiveTreeData.NODES.get(node_id, {})
		if node.is_empty():
			continue

		var behavior: String = node.get("behavior", "")
		if behavior != "":
			if behavior == "slipstream":
				_has_slipstream_keystone = true
			elif behavior == "berserkers_cadence":
				_has_berserkers_cadence_keystone = true
			else:
				var passive_def: StatusEffectDefinition = PassiveTreeFactory.build(behavior)
				if passive_def != null:
					status_effect_component.apply_status(passive_def, self, 1)
			continue

		for eff: Dictionary in node.get("effects", []):
			var mod := ModifierDefinition.new()
			mod.target_tag = eff["stat"]
			mod.operation  = eff["op"]
			mod.value      = float(eff["value"]) * float(ranks)
			mod.source_name = "passive_tree"
			modifier_component.add_modifier(mod)

	## Re-sync max_hp so tree additions are reflected before the run starts.
	health.setup(get_stat("max_hp"))


## Ravager Bloodrage: the +damage modifier exists only while below half HP.
func _update_bloodrage() -> void:
	var raging: bool = health.current_hp < health.max_hp * 0.5
	if raging == _bloodrage_on:
		return
	_bloodrage_on = raging
	## ("All", "bonus"): the pair every hit reads. ("damage", "bonus") only moved get_stat("damage"),
	## so this passive never reached a single swing until 2026-09-29 (balance sim).
	if raging:
		_add_modifier("All", "bonus", 0.30, "passive_bloodrage")
	else:
		modifier_component.remove_by_source_prefix("passive_bloodrage")
	print("[RAVAGER] bloodrage %s (hp %.1f/%.1f, damage bonus %+.0f%%)" % [
			"ON" if raging else "off", health.current_hp, health.max_hp,
			modifier_component.sum_modifiers("All", "bonus") * 100.0])


## Deadeye Calm Hands: the +damage modifier exists only while above 80% HP.
func _update_calm_hands() -> void:
	var calm: bool = health.current_hp > health.max_hp * 0.8
	if calm == _calm_hands_on:
		return
	_calm_hands_on = calm
	## Same pair fix as Bloodrage above.
	if calm:
		_add_modifier("All", "bonus", 0.25, "passive_calm_hands")
	else:
		modifier_component.remove_by_source_prefix("passive_calm_hands")
	print("[DEADEYE] calm hands %s (hp %.1f/%.1f, damage bonus %+.0f%%)" % [
			"ON" if calm else "off", health.current_hp, health.max_hp,
			modifier_component.sum_modifiers("All", "bonus") * 100.0])


## Warden Last Bastion: the armor he holds, a second time, only while below half HP. Measured
## every frame rather than on the crossing alone, so armor that comes or goes while he is wounded
## (a level-up pick, a timed buff) is doubled too. It has to be a modifier: hits never ask
## get_armor(), DamageCalculator sums ("Physical", "resist") itself.
func _update_last_bastion() -> void:
	var held: float = modifier_component.sum_modifiers("Physical", "resist") - _bastion_armor
	var extra: float = held if health.current_hp < health.max_hp * 0.5 else 0.0
	if is_equal_approx(extra, _bastion_armor):
		return
	modifier_component.remove_by_source_prefix("passive_last_bastion")
	if extra != 0.0:
		_add_modifier("Physical", "resist", extra, "passive_last_bastion")
	_bastion_armor = extra
	print("[WARDEN] last bastion %s (hp %.1f/%.1f, armor %.1f)" % [
			"ON" if extra != 0.0 else "off", health.current_hp, health.max_hp, get_armor()])


# --- Mod loading ---

## Builds the weapon's own ability. NO mods are baked in any more — the generic weapon-mod layer
## was retired 2026-08-08 because it could not reach a combo character: `set_combo_ability` drops
## the auto-attack hookup, and all twelve characters have a kit, so the ProjectileConfig this
## builds is only ever fired by orbit weapons and the F1 debug auto-fire toggle. Mods now live
## entirely on the class layer (ClassModData → ClassModFactory → _load_combo).
func _load_weapon_ability() -> void:
	_weapon_ability = WeaponFactory.build_weapon_ability(_weapon_id, _weapon_data)

	# Wire as auto-attack through engine components
	# Orbit weapons are passive — orbs handle their own hits, no auto-attack signal needed
	var attack_interval: float = _weapon_ability.cooldown_base
	behavior_component.setup(modifier_component, attack_interval)
	if _weapon_data.get("behavior", "") != "orbit":
		behavior_component.auto_attack_requested.connect(_on_auto_attack)
	ability_component.setup_abilities(_weapon_ability, [], 1)
	_cache_projectile_base_stats()


## Re-read the mod loadout and rebuild. Called by the armory/merchant/pickup flows after a mod
## changes. `_load_combo` is what actually applies class mods, so this is now thin.
func reload_mods() -> void:
	_load_weapon_ability()
	_load_combo()   ## re-assert the combo (and re-drop weapon auto-fire) after a mod rebuild
	if _has_instability_siphon:
		if not EventBus.on_kill.is_connected(_on_kill_siphon):
			EventBus.on_kill.connect(_on_kill_siphon)
	elif EventBus.on_kill.is_connected(_on_kill_siphon):
		EventBus.on_kill.disconnect(_on_kill_siphon)


func get_active_weapon_id() -> String:
	return _weapon_id

## Spawn the currently-equipped weapon as a pickup at the player's position.
## Called before switch_weapon so the old weapon can be re-looted.
func drop_current_weapon() -> void:
	if _weapon_id.is_empty():
		return
	var pickup: Area2D = WeaponPickupScript.new()
	pickup.weapon_id       = _weapon_id
	pickup.global_position = global_position
	get_parent().add_child(pickup)


## Swap to a different weapon mid-run (called when a weapon upgrade is chosen at level-up).
## Carries over any stat upgrades already applied; mods are cleared (new weapon has none).
func switch_weapon(weapon_id: String) -> void:
	if weapon_id == _weapon_id:
		return
	## Clean up current weapon
	_cleanup_orbit_orbs()
	if behavior_component.auto_attack_requested.is_connected(_on_auto_attack):
		behavior_component.auto_attack_requested.disconnect(_on_auto_attack)

	## Remove old weapon base-stat modifiers so new ones don't stack
	_set_base_stat("damage",         0.0)
	_set_base_stat("attack_speed",   0.0)
	_set_base_stat("projectile_count", 0.0)

	## Remove mod modifiers from old weapon. "combo_" was the ModComboFactory pair-bonus prefix;
	## that layer retired 2026-08-08 but the strip is kept so a save carrying old modifiers cleans
	## itself on the first weapon switch.
	modifier_component.remove_by_source_prefix("mod_")
	modifier_component.remove_by_source_prefix("combo_")

	## Load new weapon data
	_weapon_id   = weapon_id
	## Tuned entry, not the raw const table — the Unit Editor's weapon numbers live here.
	_weapon_data = WeaponData.tuned(weapon_id)
	if _weapon_data.is_empty():
		_weapon_data = WeaponData.tuned("Hurled Steel")
	_set_base_stat("damage",          _weapon_data.get("damage", 18.0))
	_set_base_stat("attack_speed",    _weapon_data.get("attack_speed", 1.0))
	_set_base_stat("projectile_count", _weapon_data.get("projectile_count", 1))

	## Build new weapon ability. Never takes mods — see _load_weapon_ability.
	_weapon_ability = WeaponFactory.build_weapon_ability(_weapon_id, _weapon_data)

	## Re-wire behavior and ability components
	var attack_interval: float = _weapon_ability.cooldown_base
	behavior_component.setup(modifier_component, attack_interval)
	if _weapon_data.get("behavior", "") != "orbit":
		behavior_component.auto_attack_requested.connect(_on_auto_attack)
	ability_component.setup_abilities(_weapon_ability, [], 1)
	_cache_projectile_base_stats()
	## Rebuild the combo for the new weapon's damage (Fighter keeps its class combo).
	_load_combo()

	## Re-apply class-gear bonuses for the new weapon (strips the old weapon's intrinsic
	## modifiers/unique; trinkets persist since they key off "gear_trinket_"). (task 34)
	_apply_gear_bonuses()

	if _weapon_data.get("behavior") == "orbit":
		call_deferred("_setup_orbit_orbs")


func _cache_projectile_base_stats() -> void:
	## Snapshot base pierce/scale/radius from the built ProjectileConfig so
	## _on_auto_attack can apply player stat upgrades on top without compounding.
	if _weapon_ability == null:
		return
	for effect in _weapon_ability.effects:
		if effect is SpawnProjectilesEffect:
			_base_proj_pierce     = effect.projectile.pierce_count
			_base_proj_scale      = effect.projectile.visual_scale
			_base_proj_hit_radius = effect.projectile.hit_radius
			return
	_base_proj_pierce     = 0
	_base_proj_scale      = Vector2.ONE
	_base_proj_hit_radius = 8.0


func _on_auto_attack(ability: AbilityDefinition, targets: Array) -> void:
	## Engine callback: BehaviorComponent resolved targets.
	## Stats are synced and locked in NOW (swing-start); projectile fires at swing-end.
	if not is_alive:
		return
	## Manual aim may whiff (no enemies in the cursor line/arc) — still play the swing so
	## beams/arcs render toward the cursor; damage just resolves to an empty set.
	var manual_aim: bool = _pending_aim_dir != Vector2.ZERO
	if targets.is_empty() and not manual_aim:
		return
	attack_target = targets[0] if not targets.is_empty() else null

	# Sync live stats into weapon effects — locked in at swing-start
	var proj_count: int = int(get_stat("projectile_count"))
	var pierce_bonus: int = int(get_stat("pierce"))
	var size_mult: float = get_stat("projectile_size")
	for effect in ability.effects:
		if effect is SpawnProjectilesEffect:
			effect.count = proj_count
			## -1 = pierce-all (e.g. The Deep's Pull); never downgrade it with a finite bonus.
			effect.projectile.pierce_count = -1 if _base_proj_pierce == -1 else _base_proj_pierce + pierce_bonus
			effect.projectile.visual_scale = _base_proj_scale * size_mult
			effect.projectile.hit_radius   = _base_proj_hit_radius * size_mult
	## Beam: sync live projectile_count → targeting so next resolve picks up multi-beam
	if ability.tags.has("Beam") and ability.targeting != null:
		ability.targeting.max_targets = proj_count

	# Store pending shot — will be executed at the end of the attack animation
	_pending_ability = ability
	_pending_targets = targets  # Node2D refs; validity checked before firing

	# Play attack animation and schedule firing at the last frame
	if not _is_dying:
		_attack_anim_active = true
		_play_anim("attack")
	var frame_count: int = sprite.sprite_frames.get_frame_count("attack")
	var fps: float = sprite.sprite_frames.get_animation_speed("attack")
	var fire_delay: float = float(frame_count) / fps
	get_tree().create_timer(fire_delay).timeout.connect(_fire_pending_shot, CONNECT_ONE_SHOT)


func _fire_pending_shot() -> void:
	## Execute the stored projectile/beam/melee at the end of the swing animation.
	if not is_alive or _pending_ability == null:
		_clear_pending_shot()
		return
	var manual_aim: bool = _pending_aim_dir != Vector2.ZERO
	# Filter targets that are no longer valid (died during swing)
	var valid_targets: Array = _pending_targets.filter(func(t: Node) -> bool: return is_instance_valid(t))
	# Auto-fire only: if the original target died mid-swing, re-aim at the nearest live
	# enemy so the throw always releases. Manual aim keeps its cursor line — a whiff stays
	# a whiff, and the swing/beam still renders toward the cursor (no damage).
	if not manual_aim:
		if valid_targets.is_empty() and spatial_grid != null:
			var nearest: Node2D = spatial_grid.find_nearest(global_position, 1)
			if is_instance_valid(nearest):
				valid_targets.append(nearest)
		if valid_targets.is_empty():
			_clear_pending_shot()
			return

	EffectDispatcher.execute_effects(_pending_ability.effects, self, valid_targets, _pending_ability, combat_manager)
	EventBus.on_ability_used.emit(self, _pending_ability)

	# Weapon-specific visual feedback
	var scene_root: Node = get_tree().current_scene
	var tint: Color = _weapon_data.get("tint", Color.WHITE)
	if _pending_ability.tags.has("Beam"):
		if manual_aim:
			## One beam straight down the cursor line (corridor enemies already took the
			## hit); endpoint at max range so the beam reads even when it whiffs.
			var beam_range: float = _pending_ability.targeting.max_range if _pending_ability.targeting else 285.0
			var endpoint: Vector2 = global_position + _pending_aim_dir * beam_range
			PlayerVfxHelper.spawn_beam_flash(self, scene_root, global_position, endpoint, tint, _pending_ability.ability_id, 0)
			PlayerVfxHelper.cleanup_stale_beam_containers(self, 1)
		else:
			var active_beams: int = 0
			for i in valid_targets.size():
				if is_instance_valid(valid_targets[i]):
					PlayerVfxHelper.spawn_beam_flash(self, scene_root, global_position, valid_targets[i].global_position, tint, _pending_ability.ability_id, i)
					active_beams += 1
			PlayerVfxHelper.cleanup_stale_beam_containers(self, active_beams)
	elif _pending_ability.tags.has("Melee"):
		var swing_dir: Vector2
		if manual_aim:
			swing_dir = _pending_aim_dir
		elif not valid_targets.is_empty() and is_instance_valid(valid_targets[0]):
			swing_dir = (valid_targets[0].global_position - global_position).normalized()
		else:
			swing_dir = Vector2.RIGHT
		var range_px: float = _pending_ability.targeting.max_range
		var arc_deg: float = _weapon_data.get("arc_degrees", 200.0)
		PlayerVfxHelper.spawn_melee_arc(self, scene_root, global_position, swing_dir.angle(), range_px, deg_to_rad(arc_deg * 0.5), tint, [])
	elif _pending_ability.tags.has("Artillery") and not valid_targets.is_empty() and is_instance_valid(valid_targets[0]):
		var scatter    := Vector2(randf_range(-22.0, 22.0), randf_range(-22.0, 22.0))
		var target_pos: Vector2 = valid_targets[0].global_position + scatter
		PlayerVfxHelper.spawn_artillery_marker(self, scene_root, target_pos, _weapon_data.get("aoe_radius", 64.0), _weapon_data.get("fuse_time", 1.0), tint)

	_clear_pending_shot()


func _clear_pending_shot() -> void:
	_pending_ability = null
	_pending_targets.clear()
	_pending_aim_dir = Vector2.ZERO


# --- Main loop ---

func _physics_process(delta: float) -> void:
	if not is_alive:
		return
	## Run-start walk-out: scripted, so nothing below (input, dash, combat, facing) runs.
	if _intro_active:
		_tick_entrance_intro(delta)
		return

	_tick_combo_counter(delta)

	# Ravager Bloodrage: +30% damage below half HP (warden-style conditional passive;
	# polled here because heals bypass player.take_damage — one compare per frame).
	if _passive_id == "ravager_passive":
		_update_bloodrage()
	# Deadeye Calm Hands: +25% damage above 80% HP — the mirror image of Bloodrage.
	elif _passive_id == "deadeye_passive":
		_update_calm_hands()
	# Warden Last Bastion: armor doubles below half HP.
	elif _passive_id == "warden_passive":
		_update_last_bastion()
	# Verdant Primal Vigor: regenerate once out of harm's way for a few seconds.
	elif _passive_id == "verdant_passive":
		_time_since_hit += delta
		if _time_since_hit >= VERDANT_REGEN_DELAY and health.current_hp < health.max_hp:
			health.apply_healing(health.max_hp * VERDANT_REGEN_FRAC * delta)

	# Iframe countdown
	if _iframes_timer > 0.0:
		_iframes_timer -= delta
		if _iframes_timer <= 0.0:
			if _hit_flash_tween and _hit_flash_tween.is_valid():
				_hit_flash_tween.kill()
				_hit_flash_tween = null
			sprite.modulate = Color.WHITE

	_update_controller_aim()

	# Movement (CC-aware)
	var move_blocked: bool = status_effect_component.is_disabled() or status_effect_component.is_movement_disabled()
	## Analog: length is the fraction of move_speed the stick is asking for, so this must
	## NOT be normalized — that is what pinned movement to 8 directions at full speed.
	var input_dir := Vector2.ZERO
	if not move_blocked:
		input_dir = MoveInput.get_move_vector()
	if input_dir.length_squared() > 0.0:
		_last_move_dir = input_dir.normalized()   ## direction only — dash/aim fallback

	# Dash: refill charges, then consume one on press (CC blocks both starting a dash
	# and is checked the same way the movement block is).
	_tick_dash_cooldown(delta)
	if not move_blocked and Input.is_action_just_pressed("dash"):
		_try_dash(input_dir)

	var move_speed_val: float = get_stat("move_speed")
	if _is_whirling():
		move_speed_val *= 1.0 + get_stat("whirl_speed")
	var target_velocity: Vector2 = input_dir * move_speed_val
	if _dash_timer > 0.0:
		_dash_timer -= delta
		if _dash_timer <= 0.0:
			# Dash ended — drop i-frames and snap to normal movement so there's no
			# floaty residual velocity to slide on.
			is_invulnerable = false
			_set_dash_phasing(false)  # restore enemy body collision
			velocity = target_velocity
		else:
			# Ease-out impulse: high speed at start, tapering toward the tail.
			var p: float = 1.0 - (_dash_timer / DASH_DURATION)  ## 0 -> 1 over the dash
			var ease_factor: float = 1.0 - DASH_EASE_OUT * p * p
			velocity = _dash_dir * (_dash_speed_current * ease_factor)
	else:
		velocity = velocity.move_toward(target_velocity, 1500.0 * delta)
	## Knockback is an impulse on THIS frame's motion, never part of the carried velocity. It used
	## to be `velocity += knockback_velocity` with `velocity` persisting frame to frame, so each
	## frame re-added the (slowly decaying) knockback on top of last frame's: a 590 shove compounded
	## to ~6,000 px/s and threw the player across the arena (balance sim, 2026-09-27). Most contact
	## knockback is blocked by the i-frames take_damage sets, but a Guard block, Reckoning's dome
	## and the Aegis shield all return BEFORE i-frames, so it reached real play there.
	if knockback_velocity == Vector2.ZERO:
		move_and_slide()
	else:
		var carried: Vector2 = velocity
		velocity += knockback_velocity
		move_and_slide()
		velocity = carried
	## No manual sprite snap here. The project renders with `snap_2d_transforms_to_pixel`, which
	## rounds every canvas item's transform (and the camera's) to whole pixels at draw time
	## WITHOUT touching the physics position, so sub-pixel accumulation is preserved for free.
	## The old `sprite.position = position.round() - position` compensation was redundant, and
	## worse: it made `sprite.position` a per-frame fractional value that `_pile_hands_anchor`
	## adds into the carried-pile anchor, and at an exact .5 fraction the engine's own rounding
	## of that offset pushed the sprite one extra pixel.
	knockback_velocity = knockback_velocity.move_toward(Vector2.ZERO, 1400.0 * delta)
	## Carried pile rides along — after move_and_slide, so it never trails a frame behind him.
	_tick_pile(delta)

	_dash_anim_timer = maxf(_dash_anim_timer - delta, 0.0)
	## Spark Frost Burst: the shard aura loops for ICE_AURA_TIME, then plays its deteriorate pass.
	if _ice_aura != null and _ice_aura.visible and _ice_aura_timer > 0.0:
		_ice_aura_timer -= delta
		if _ice_aura_timer <= 0.0 and _ice_aura.animation == &"loop":
			_ice_aura.play(&"end")
	## Spark level-up seams: both no-op instantly unless their stat is above zero.
	_tick_storm_linger(delta)
	_tick_ice_aura_bite(delta)
	_tick_blade_storm_crit()
	## Refresh the auto-aim lock BEFORE facing — every aim consumer this frame (facing, swings,
	## skills, VFX) then reads the same target.
	_update_auto_target()
	if sprite:
		_update_facing()
		## Stealth legibility: ghost the body while invisible (Conceal / Smoke Bomb / Vanish)
		## so the player can TELL they're hidden. Alpha only — flashes use self_modulate.
		var stealth_a: float = 0.45 if is_invisible() else 1.0
		sprite.modulate.a = stealth_a if absf(sprite.modulate.a - stealth_a) < 0.02 \
				else lerpf(sprite.modulate.a, stealth_a, minf(12.0 * delta, 1.0))
		## Legacy mirror-flip only for baked frames without directional rows.
		if not _has_dir_anims and input_dir.x != 0:
			sprite.flip_h = input_dir.x < 0
		if not _attack_anim_active and not _damage_anim_active and not _is_dying \
				and _dash_anim_timer <= 0.0:
			var loco: String = _locomotion_prefix + "_" if _locomotion_prefix != "" else ""
			if input_dir.length_squared() > 0:
				_play_anim(loco + "walk")
			else:
				_play_anim(loco + "idle")

	# Combo input bookkeeping + executor tick (cheap, runs every frame so held-tracking stays exact)
	_game_time += delta             ## scaled delta — the gameplay clock (see _game_time)
	if _combat_input:
		_combat_input.tick(delta)   ## scaled delta — the buffer shares the runner's clock
	if skill_component:
		skill_component.tick(delta)
	if choreography_runner and choreography_runner.is_running():
		# CC interrupts an active combo, same as it interrupts enemy choreography
		if status_effect_component.is_disabled():
			choreography_runner.interrupt()
		else:
			choreography_runner.tick(delta)
	_tick_channel_audio()
	_tick_cursor_state()

	# Attack: melee-combo characters run the combo graph; everyone else uses weapon fire.
	# BehaviorComponent.tick handles auto-attack timer and targeting.
	# Note: orchestrator also ticks behavior, but player needs per-frame firing
	# since orchestrator tick order is status→cooldown→behavior
	if not status_effect_component.is_disabled():
		if _combo_ability != null:
			_tick_combo()
		elif manual_fire_mode:
			_tick_manual_fire(delta)
		else:
			behavior_component.tick(delta, self)


# --- Run-start entrance walk ---
## The player steps out of the cave mouth at the top of the entry block, facing down, and only
## gets control once they are clear of it (MainArena._run_entrance_intro drives this).
##
## Moved kinematically — position is set, not move_and_slide()'d — because the start point is
## inside the top wall band's collision. The body fades up from near-black so it reads as coming
## out of the dark rather than appearing. Walk pace is the character's own move_speed, so the walk
## cycle's cadence is the one the player is about to control.

## Seconds standing unseen in the dark before the first step (covers the screen fade-in).
const INTRO_HOLD: float = 0.35
## Body tint at the back of the mouth. Not pure black, so the silhouette is just readable.
const INTRO_DARK := Color(0.08, 0.07, 0.10, 1.0)

var _intro_active: bool = false
var _intro_from: Vector2 = Vector2.ZERO
var _intro_to: Vector2 = Vector2.ZERO
var _intro_hold: float = 0.0
var _intro_t: float = 0.0          ## 0 → 1 along the walk
var _intro_duration: float = 1.0


func play_entrance_intro(from: Vector2, to: Vector2) -> void:
	_intro_active = true
	_intro_from = from
	_intro_to = to
	_intro_hold = INTRO_HOLD
	_intro_t = 0.0
	var speed: float = maxf(get_stat("move_speed"), 1.0)
	_intro_duration = maxf(from.distance_to(to) / speed, 0.1)
	global_position = from
	velocity = Vector2.ZERO
	_aim_dir = to - from if to != from else Vector2.DOWN
	_facing = _facing_from_vector(_aim_dir)
	if sprite:
		sprite.modulate = INTRO_DARK
	_play_intro_anim("idle")


func is_in_entrance_intro() -> bool:
	return _intro_active


func _tick_entrance_intro(delta: float) -> void:
	if _intro_hold > 0.0:
		_intro_hold -= delta
		return
	_intro_t = minf(_intro_t + delta / _intro_duration, 1.0)
	global_position = _intro_from.lerp(_intro_to, _intro_t)
	if sprite:
		## Ease-out: most of the light arrives in the first half, as the body crosses the lip.
		var light: float = 1.0 - pow(1.0 - _intro_t, 2.0)
		sprite.modulate = INTRO_DARK.lerp(Color.WHITE, light)
	_play_intro_anim("walk")
	if _intro_t >= 1.0:
		_intro_active = false
		if sprite:
			sprite.modulate = Color.WHITE
		_play_intro_anim("idle")
		entrance_intro_finished.emit()


func _play_intro_anim(base: String) -> void:
	var loco: String = _locomotion_prefix + "_" if _locomotion_prefix != "" else ""
	_play_anim(loco + base)


# --- Manual fire (testing) ---

func toggle_manual_fire() -> bool:
	## Flip manual fire mode (driven by the F1 debug panel "Auto Fire" toggle). Manual is the
	## default; turning it off restores legacy auto-fire. Returns the new manual_fire_mode.
	manual_fire_mode = not manual_fire_mode
	## Reset the shared attack timer so the first shot after a mode switch is prompt.
	if behavior_component:
		behavior_component.auto_attack_timer = 0.0
	return manual_fire_mode


func _tick_manual_fire(delta: float) -> void:
	## Hold "fire" to shoot toward the mouse cursor at the weapon's normal cadence.
	## Reuses BehaviorComponent's timer + interval so attack-speed mods apply identically.
	if not Input.is_action_pressed("fire"):
		return
	behavior_component.auto_attack_timer -= delta
	if behavior_component.auto_attack_timer > 0.0:
		return
	var aa: AbilityDefinition = ability_component.get_auto_attack()
	if aa == null:
		return
	## Orbit weapons are passive (orbs self-manage their hits) — nothing to fire manually.
	if aa.tags.has("Orbit"):
		return
	var aim_pos: Vector2 = _get_aim_world_position()
	var aim_dir: Vector2 = aim_pos - global_position
	aim_dir = aim_dir.normalized() if aim_dir.length_squared() > 0.0 else _last_move_dir
	## Lock in the aim direction so _on_auto_attack / _fire_pending_shot render toward the
	## cursor and skip the auto re-aim. Resolve damage targets per weapon class (below).
	_pending_aim_dir = aim_dir
	_on_auto_attack(aa, _resolve_manual_targets(aa, aim_dir, aim_pos))
	behavior_component.auto_attack_timer = behavior_component.get_effective_attack_interval()


func _resolve_manual_targets(ability: AbilityDefinition, aim_dir: Vector2, aim_pos: Vector2) -> Array:
	## Pick the shot's targets from the cursor aim, per weapon class:
	##  • Beam  — real enemies along the aim ray (DealDamage hits them directly).
	##  • Melee — real enemies inside the swing arc toward the cursor.
	##  • Projectile/Spread — the phantom marker (direction stand-in; damage via collision).
	##  • Artillery — the phantom marker at the cursor (GroundZone detonates there).
	if ability.tags.has("Beam"):
		return _resolve_beam_targets(ability, aim_dir)
	if ability.tags.has("Melee"):
		return _resolve_melee_targets(ability, aim_dir)
	## Projectile / Spread / Artillery — marker provides the aim point.
	return [_get_aim_target(aim_pos)]


func _resolve_beam_targets(ability: AbilityDefinition, aim_dir: Vector2) -> Array:
	## Enemies within a thin corridor along the aim ray (in front, near the line),
	## nearest first, capped at the live projectile_count (multi-beam stat).
	if spatial_grid == null or ability.targeting == null:
		return []
	var max_range: float = ability.targeting.max_range
	var max_targets: int = maxi(1, int(get_stat("projectile_count")))
	const BEAM_HALF_WIDTH: float = 20.0
	var candidates: Array = spatial_grid.get_nearby_in_range(global_position, 1, max_range * max_range)
	var hits: Array = []
	for e in candidates:
		if not is_instance_valid(e) or not e.is_alive:
			continue
		var to_e: Vector2 = e.global_position - global_position
		var along: float = to_e.dot(aim_dir)
		if along <= 0.0:
			continue  ## behind the aim direction
		var perp: float = (to_e - aim_dir * along).length()
		if perp <= BEAM_HALF_WIDTH:
			hits.append(e)
	hits.sort_custom(func(a: Node2D, b: Node2D) -> bool:
		return global_position.distance_squared_to(a.global_position) < global_position.distance_squared_to(b.global_position))
	if hits.size() > max_targets:
		hits = hits.slice(0, max_targets)
	return hits


func _resolve_melee_targets(ability: AbilityDefinition, aim_dir: Vector2) -> Array:
	## Enemies within max_range and inside the swing arc centred on the cursor direction.
	if spatial_grid == null or ability.targeting == null:
		return []
	var max_range: float = ability.targeting.max_range
	var arc_deg: float = _weapon_data.get("arc_degrees", 170.0)
	var half_arc: float = deg_to_rad(arc_deg * 0.5)
	var candidates: Array = spatial_grid.get_nearby_in_range(global_position, 1, max_range * max_range)
	var hits: Array = []
	for e in candidates:
		if not is_instance_valid(e) or not e.is_alive:
			continue
		var to_e: Vector2 = e.global_position - global_position
		if to_e.length_squared() <= 0.0:
			hits.append(e)
			continue
		if absf(aim_dir.angle_to(to_e)) <= half_arc:
			hits.append(e)
	return hits


func _get_aim_target(aim_pos: Vector2 = Vector2.INF) -> Node2D:
	## Persistent invisible world-space marker parked at the mouse cursor; reused each shot.
	## Uses AimMarkerScript so it carries `is_alive` — the projectile spawn guards and
	## EffectDispatcher read that off the target and would crash on a bare Node2D.
	if _aim_marker == null or not is_instance_valid(_aim_marker):
		_aim_marker = AimMarkerScript.new()
		_aim_marker.name = "ManualAimMarker"
		_aim_marker.top_level = true
		get_tree().current_scene.add_child(_aim_marker)
	_aim_marker.global_position = aim_pos if aim_pos != Vector2.INF else _get_aim_world_position()
	return _aim_marker


# --- Melee combo (ChoreographyRunner host) ---
## Active only when _combo_ability is set (melee-combo weapon/character). The runner drives the
## graph; branch conditions read _combat_input. See docs/combat_chain_architecture.md.

func set_combo_ability(ability: AbilityDefinition) -> void:
	## Install (or clear) the melee combo graph. Called by _load_combo on character/weapon load.
	if choreography_runner and choreography_runner.is_running():
		choreography_runner.interrupt()
	_combo_ability = ability
	## A combo character doesn't auto-fire its weapon — the combo IS the attack. Drop the auto-attack
	## hookup so neither the player loop nor the orchestrator fires the weapon underneath the combo.
	if ability != null and behavior_component \
			and behavior_component.auto_attack_requested.is_connected(_on_auto_attack):
		behavior_component.auto_attack_requested.disconnect(_on_auto_attack)


func _load_combo() -> void:
	## Melee-combo characters drive a ChoreographyRunner combo graph + neutral skills instead of
	## weapon auto-fire. Data-driven off CharacterData "melee_kit" — a new combo character is a new
	## ChainFactory/SkillFactory case + a "melee_kit" field, no edits here. The weapon feeds damage.
	var char_id: String = ProgressionManager.selected_character
	var char_data: Dictionary = CharacterData.ALL.get(char_id, {})
	var kit_id: String = char_data.get("melee_kit", "")
	_kit_id = kit_id
	_dash_style = char_data.get("dash_style", "")
	## Class mods (task 31): the ids equipped for THIS character that belong to THIS kit. Applied
	## to the freshly-built kit/skills at build time via the ClassModFactory seam. Rebuilt every
	## _load_combo, so kit mutations never accumulate; player modifiers carry "classmod_" so they
	## can be stripped on the next rebuild / weapon switch.
	var class_mods: Array = ProgressionManager.get_active_class_mods(char_id)
	modifier_component.remove_by_source_prefix("classmod_")
	## Run-scoped ability upgrades (task 33): kit-mutation entries are applied fresh each rebuild
	## (same "no accumulation" guarantee as class mods — build_kit returns a pristine kit).
	var ability_up_dicts: Array[Dictionary] = UpgradeManager.get_kit_mutation_upgrades_for_kit(kit_id)
	if kit_id != "":
		var kit: Dictionary = ChainFactory.build_kit(kit_id, _weapon_data)
		ClassModFactory.apply_to_kit(kit_id, kit, class_mods)
		ClassModFactory.apply_upgrade_dicts_to_kit(kit_id, kit, ability_up_dicts)
		## Unit Editor phase tuning. Applied AFTER mods/upgrades so a tuned base is what
		## those layers multiply — the editor sets what a phase IS, a mod still means
		## "+35% of whatever it is".
		BalanceChain.apply(kit_id, kit)
		_apply_hit_frame_overrides(char_id, kit.values())
		set_combo_ability(kit.get("light"))
		_combo_heavy = kit.get("heavy")
		_combo_heavy_elemental = kit.get("heavy_elemental")
		_combo_channel = kit.get("channel")
		for m in ClassModFactory.build_modifiers(kit_id, class_mods):
			modifier_component.add_modifier(m)
	else:
		set_combo_ability(null)
		_combo_heavy = null
		_combo_heavy_elemental = null
		_combo_channel = null
	## Quiver stance: a rebuild (weapon switch, class mod change, run start) unloads the head. The
	## stance is run state, not save state — it never persists across a rebuild, so a swap can't
	## leave a marker status stranded on a kit that no longer has a quiver.
	_quiver_all_chains = class_mods.has("ranger_split_quiver")
	## Soul Tithe (necromancer): the new home of the retired generic INSTABILITY SIPHON. Set here
	## rather than at weapon load because it is a class mod now — it follows the character, not the
	## weapon. The EventBus hookup itself is (re)asserted by reload_mods / _ready.
	_has_instability_siphon = class_mods.has("necro_soul_tithe")
	## Warden hammer mods — read here and handed to each HolyHammer at spawn (see the flags' note).
	_hammer_bound_spiral = class_mods.has("paladin_bound_spiral")
	_hammer_splinters = class_mods.has("paladin_shattering_hammers")
	## The codex tracker caches which mod evolutions this loadout satisfies; a mid-run pickup can
	## complete one, so the cache has to be dropped wherever the loadout is rebuilt.
	if combat_manager != null and combat_manager.combo_effect_resolver != null:
		combat_manager.combo_effect_resolver.invalidate_active()
	_set_quiver("")
	## RMB specials are combo abilities; Q/E skills load from SkillFactory per kit.
	if skill_component:
		skill_component.clear()
		if kit_id != "":
			var skills: Dictionary = SkillFactory.build_kit_skills(kit_id, _weapon_data)
			ClassModFactory.apply_to_skills(kit_id, skills, class_mods)
			ClassModFactory.apply_upgrade_dicts_to_skills(kit_id, skills, ability_up_dicts)
			BalanceChain.apply(kit_id, skills)
			_apply_hit_frame_overrides(char_id, skills.values())
			for slot in skills:
				skill_component.set_skill(slot, skills[slot])


## Animation Lab hit-frame overrides: apply Ben's authored hit_frame (anim_overrides.json) to
## every choreography phase playing that anim. Runs at kit build so it survives rebuilds.
func _apply_hit_frame_overrides(char_id: String, abilities: Array) -> void:
	for ab in abilities:
		if ab == null or ab.choreography == null:
			continue
		for phase in ab.choreography.phases:
			if phase.animation == "":
				continue
			var ov: Dictionary = CharacterSpriteFactory.get_anim_override(char_id, phase.animation)
			if ov.has("hit_frame"):
				phase.hit_frame = int(ov["hit_frame"])


func _tick_combo() -> void:
	## From neutral: LMB starts the light combo; RMB tap starts the heavy combo (Uppercut→Cataclysm),
	## RMB hold starts the Taunt channel. Mid-combo RMB is handled by the runner's branches, not here,
	## since this returns early while the runner is active.
	if choreography_runner == null or choreography_runner.is_running():
		## Opener grace (Ben, playtest 2026-07-19): RMB pressed in the light graph before the
		## heavy-finisher gate opens shouldn't dead-end — cancel into the heavy opener instead
		## (Uppercut/Bash/...). Phases that DO listen for heavy_attack keep their branch.
		##
		## Re-confirmed as intended (Ben 2026-07-30) after "it feels harder to hit light-light-heavy".
		## Worth knowing the investigation landed somewhere else: what he was feeling was the chain
		## WINDOW LAPSING, after which RMB arrives from neutral and starts _combo_heavy — whose opener
		## is the same Uppercut. So the knockback shows up via the neutral path below, not via this
		## grace. Both are working as designed; mashing the string consecutively lands the finisher
		## every time. Don't "fix" either one on a report of the wrong move coming out — check first
		## whether the runner was still running.
		##
		## Not on a node RMB itself ENTERED (2026-10-01). A terminal heavy finisher inside the light
		## graph, such as the Scavenger's Throwing Knife, has no branches, so it "doesn't handle"
		## RMB either. The grace took the next RMB press as one on a light opener and cancelled the
		## knife two frames in, before its hit frame, into the melee string. Mashing RMB through
		## light-light-RMB never threw it; in the balance sim the route did 18-57 DPS and IMPALING
		## KNIFE measured zero.
		if choreography_runner != null and choreography_runner.is_running() \
				and _combo_heavy != null \
				and choreography_runner.get_ability() == _combo_ability \
				and Input.is_action_just_pressed("heavy_attack") \
				and not choreography_runner.current_phase_handles("heavy_attack") \
				and not choreography_runner.current_phase_entered_by("heavy_attack"):
			if _combat_input:
				_combat_input.consume("heavy_attack")
			choreography_runner.interrupt()
			choreography_runner.start(_active_heavy(), [self])
		_rmb_pending = false   ## a combo started under us — drop any pending neutral RMB
		return

	## Q/E skills (control-scheme pass 2026-07-05): both are SkillComponent skills fired
	## through the shared runner.
	if InputMap.has_action("skill_q") and Input.is_action_just_pressed("skill_q"):
		_on_skill_q()
	if InputMap.has_action("skill_e") and Input.is_action_just_pressed("skill_e") \
			and skill_component and skill_component.has_skill("skill_e"):
		## Consume the opening tap, exactly as the light chain does above. Without this the
		## Pile Driver's hold phase would see the press that STARTED it still sitting in the
		## buffer and hurl the pile on the same frame it was grabbed.
		if _combat_input:
			_combat_input.consume("skill_e")
		skill_component.trigger("skill_e")

	if Input.is_action_just_pressed("light_attack"):
		## Consume the opening tap so the first cancel window doesn't read it as an advance.
		if _combat_input:
			_combat_input.consume("light_attack")
		choreography_runner.start(_combo_ability, [self])
		return

	## Neutral RMB: distinguish tap (heavy combo) from hold (Taunt channel) via held duration.
	if _combat_input == null:
		return
	if Input.is_action_just_pressed("heavy_attack"):
		_rmb_pending = true
	if _rmb_pending:
		if _combat_input.held_for("heavy_attack") >= TAUNT_HOLD_THRESHOLD:
			_start_taunt_channel()
			_rmb_pending = false
		elif Input.is_action_just_released("heavy_attack"):
			## Consume so Uppercut's follow-up window doesn't read this same tap as the Cataclysm advance.
			_combat_input.consume("heavy_attack")
			var heavy: AbilityDefinition = _active_heavy()
			if heavy != null:
				choreography_runner.start(heavy, [self])
			_rmb_pending = false


## HUD hook: the active melee kit id.
func get_kit_id() -> String:
	return _kit_id


# ── Ranger quiver stance (E) ─────────────────────────────────────────────────────────────────
## Which graph RMB tap runs right now. Unarmed → the melee knives; a head loaded → the elemental
## shot string. Every other kit has no _combo_heavy_elemental, so this is _combo_heavy for them.
func _active_heavy() -> AbilityDefinition:
	if _ranger_quiver != "" and _combo_heavy_elemental != null:
		return _combo_heavy_elemental
	return _combo_heavy


## HUD/debug hook: "" | "fire" | "frost".
func get_quiver() -> String:
	return _ranger_quiver


## Advance the stance one step around ChainFactory.QUIVER_CYCLE (Unarmed → Fire → Frost → Unarmed).
func _cycle_quiver() -> void:
	var cycle: Array[String] = ChainFactory.QUIVER_CYCLE
	var idx: int = cycle.find(_ranger_quiver)
	_set_quiver(cycle[(idx + 1) % cycle.size()] if idx >= 0 else ChainFactory.QUIVER_FIRE)


## Set the stance and re-sync its marker status. Both markers are stripped first so the buff bar
## can never show two heads at once, and so unloading actually clears the aura.
func _set_quiver(element: String) -> void:
	_ranger_quiver = element
	if status_effect_component == null:
		return
	for id in ["quiver_fire", "quiver_frost"]:
		if status_effect_component.has_status(id):
			status_effect_component.force_remove_status(id, self)
	if element == "":
		return
	StatusFactory.build_all()
	var marker: StatusEffectDefinition = StatusFactory.get_by_id(
			"quiver_fire" if element == ChainFactory.QUIVER_FIRE else "quiver_frost")
	if marker != null:
		status_effect_component.apply_status(marker, self, 1)


## True when `ability`'s arrows should carry the loaded head. The elemental shot string and the
## held Volley always do; the LIGHT chain only does with SPLIT QUIVER equipped, which is the whole
## point of that mod — neutral LMB is what keeps the stance a decision instead of a flat upgrade.
func _quiver_applies_to(ability: AbilityDefinition) -> bool:
	if _ranger_quiver == "" or ability == null:
		return false
	match ability.ability_id:
		"ranger_heavy_elemental", "ranger_volley":
			return true
		"ranger_light":
			return _quiver_all_chains
	return false


## Stamp the loaded head onto one already-duplicated SpawnProjectilesEffect: convert the damage
## type of everything it deals (direct hit AND impact splash), append the head's status to both
## pools, tint the shaft, and hang the pack's Burst_Fire/Burst_Ice sheet on the impact.
##
## Called ONLY on a per-fire duplicate (choreo_fire_effects) or on a freshly-rebuilt template
## (mirror_archer) — never on a factory resource, or the head would compound onto the base every
## shot and survive unloading the quiver. Public because the Mirror Archer fires outside the
## choreography path and has to stamp its own arrows.
func apply_quiver(e: SpawnProjectilesEffect) -> void:
	if e.projectile == null:
		return
	var cfg: ProjectileConfig = e.projectile
	var dtype: String = ChainFactory.quiver_damage_type(_ranger_quiver)
	## Rebuild both pools into FRESH arrays holding FRESH damage resources rather than editing
	## whatever `duplicate(true)` handed back. This does not trust the depth of that copy: if the
	## arrays or the DealDamageEffects inside them were ever shared with the factory template, the
	## appends below would compound a status onto the base every shot and the damage-type swap
	## would leak into an unarmed arrow. Two small allocations per shot buys that away entirely.
	cfg.on_hit_effects = _quiver_retype(cfg.on_hit_effects, dtype)
	cfg.impact_aoe_effects = _quiver_retype(cfg.impact_aoe_effects, dtype)
	## SPLIT QUIVER goes on FIRST so a Fire arrow lands Chilled before Burning and trips the
	## Frostfire listener chilled carries (StatusFactory._build_chilled) on its own hit. Reversed,
	## the burn would arrive before there was anything to consume and the combo would never fire.
	if _quiver_all_chains:
		var off: ApplyStatusEffectData = ChainFactory.quiver_offhand_status(_ranger_quiver)
		if off != null:
			cfg.on_hit_effects.append(off)
			if cfg.impact_aoe_radius > 0.0:
				cfg.impact_aoe_effects.append(off)
	var head: ApplyStatusEffectData = ChainFactory.quiver_status(_ranger_quiver)
	if head != null:
		cfg.on_hit_effects.append(head)
		if cfg.impact_aoe_radius > 0.0:
			cfg.impact_aoe_effects.append(head)
	cfg.tint = ChainFactory.quiver_tint(_ranger_quiver)
	var impact: SpriteFrames = ChainFactory.quiver_impact_frames(_ranger_quiver)
	if impact != null:
		cfg.impact_sprite_frames = impact
		cfg.impact_animation = "impact"


## Copy an effect pool into a new array, duplicating the damage entries so their type can be
## converted to the loaded head without touching whatever the originals belong to. Non-damage
## entries (statuses, displacements) pass through by reference — nothing here mutates them.
func _quiver_retype(pool: Array, dtype: String) -> Array:
	var out: Array = []
	for eff in pool:
		if eff is DealDamageEffect or eff is AreaDamageEffect:
			var d = eff.duplicate()
			d.damage_type = dtype
			out.append(d)
		else:
			out.append(eff)
	return out


## Sustained audio bed under a held channel, polled once per physics frame.
##
## A channel's per-beat sounds ride on_hit_dealt, so they only fire when a beat CONNECTS — hold
## Immolate facing an empty room and the ability is completely silent, with nothing to tell you
## it is even running. The bed is the "this is live" cue.
##
## Polled rather than driven from choreo_on_start/on_end because two kits enter a channel from
## INSIDE their light chain (the Fighter's Whirlwind, the Paladin's Dictum), so the bed has to
## follow the current PHASE, not the ability. Both AudioManager calls are idempotent, so
## re-asserting the same state every frame costs nothing.
func _tick_channel_audio() -> void:
	if choreography_runner and choreography_runner.current_phase_is_held_channel():
		AudioManager.play_channel_loop(SoundTable.CHANNEL_LOOP_BY_KIT.get(_kit_id, ""))
	else:
		AudioManager.stop_channel_loop()


## Redden the aim reticle while an enemy sits under it (GameCursor).
##
## Deliberately keyed to the REAL mouse position rather than _get_aim_world_position(): with
## auto-aim on, the aim point is the locked target, which may be nowhere near where the player
## is actually pointing. The reticle describes what is under the reticle, nothing else.
const CURSOR_HOSTILE_RADIUS: float = 12.0   ## the bracket reticle is 16px; this is "inside it"

func _tick_cursor_state() -> void:
	if spatial_grid == null or _using_controller_aim:
		return   ## on a controller the OS pointer is not the aiming device
	var at: Vector2 = get_global_mouse_position()
	var near: Array = spatial_grid.get_nearby_in_range(
		at, 1, CURSOR_HOSTILE_RADIUS * CURSOR_HOSTILE_RADIUS)
	var hostile: bool = false
	for e in near:
		if is_instance_valid(e) and e.is_alive:
			hostile = true
			break
	GameCursor.set_hostile(hostile)


func _on_skill_q() -> void:
	## Q is a normal skill slot fired through the shared runner, like E.
	if skill_component and skill_component.has_skill("skill_q"):
		skill_component.trigger("skill_q")


func _start_taunt_channel() -> void:
	if _combo_channel == null:
		return
	## Slow the player ~20% while channeling — trade-off for the ongoing shockwave.
	modifier_component.remove_by_source_prefix("combo_taunt")
	_add_modifier("move_speed", "bonus", -0.20, "combo_taunt")
	choreography_runner.start(_combo_channel, [self])


# --- ChoreographyRunner host interface ---

func choreo_sprite() -> AnimatedSprite2D:
	return sprite


func choreo_resolve_targets(_rule: TargetingRule) -> Array:
	## Combos self-center (AoE around the player); no external retargeting needed.
	return [self]


## Rolling Thunder (Ben, 2026-09-05). A chance, per Whirlwind tick, that the sky picks someone.
##
## Hooked on choreo_fire_effects rather than choreo_on_phase_hit, and that is not a stylistic
## choice: choreo_on_phase_hit EARLY-RETURNS on a repeated phase index, which is exactly the
## Whirlwind self-loop — it deliberately keeps the hold off the combo ladder and the pitch pulse.
## A proc hung there would never fire while spinning. choreo_fire_effects runs on every tick,
## because that is what re-applies the spin's damage.
##
## Chance-gated instead of every tick on purpose. Whirlwind ticks at 0.22s (4.5/sec); a bolt every
## tick would be a strobe, and each one spawns a sprite. At the shipped 20% that is roughly one
## bolt a second, which reads as weather rather than a machine gun.
func _roll_whirl_bolt(ability: AbilityDefinition) -> void:
	if not _is_whirling():
		return
	var chance: float = get_stat("whirl_bolt_chance")
	if chance <= 0.0 or randf() >= chance:
		return
	var near: Array = _nearby_enemies(WHIRL_BOLT_RANGE)
	if near.is_empty():
		return
	var victim: Node2D = near[randi() % near.size()]
	if not is_instance_valid(victim) or not victim.is_alive:
		return
	## Same two beats Storm Call uses per enemy — the Electric aura popped over the target, then a
	## Lightning chunk through the ordinary damage pipeline so resists and crits all apply.
	_spawn_oneshot_fx(AURA_ELECTRIC_SHEET, victim.global_position + Vector2(0.0, -8.0), 14.0)
	var bolt := DealDamageEffect.new()
	bolt.damage_type = "Lightning"
	bolt.base_damage = _weapon_data.get("damage", 42.0) * WHIRL_BOLT_DAMAGE_MULT
	EffectDispatcher.execute_effects([bolt], self, [victim], ability, combat_manager)


func choreo_fire_effects(effects: Array, _targets: Array, ability: AbilityDefinition) -> void:
	_roll_whirl_bolt(ability)
	## Route each combo/skill effect to the right target set:
	##  • AreaDamageEffect — self-centers: fire on [self] so EffectDispatcher resolves the AoE around
	##    the player and excludes us. Radius scales with the melee_range stat (the "Reach" hook),
	##    applied to a duplicate so the base resource isn't compounded across swings.
	##  • DisplacementEffect (Uppercut fling) — dispatched per-enemy (the system displaces one target
	##    per call), targeting nearby enemies, knockback away from the player.
	##  • anything else — fire on the nearby-enemy set.
	var reach: float = _melee_range()
	## Aggression breaks stealth: any damaging effect fired drops "concealed" (Smoke Bomb
	## lasts until the attack; the Ranger's channel is unaffected — its beats deal no damage).
	if status_effect_component.has_status("concealed"):
		for eff in effects:
			if eff is AreaDamageEffect or eff is SpawnProjectilesEffect or eff is DealDamageEffect:
				status_effect_component.force_remove_status("concealed", self)
				break
	## Holy Hammer (Paladin): the slam also launches the hammerdin spiral — blessed hammers
	## corkscrewing out from the Warden (HolyHammer nodes carry their own damage/visuals).
	if sprite != null and String(sprite.animation).begins_with("hammer"):
		_spawn_holy_hammers(reach)
	var cur_anim: String = String(sprite.animation) if sprite else ""
	## Barbarian Sunder: the broken ground stays broken — leave a fading crack decal.
	if cur_anim.begins_with("sunder"):
		_spawn_sunder_cracks()
	## Companion summons: the ignition burst also spawns/refreshes the kit's companion.
	## (Order matters — "summon_blood" must not fall into the generic "summon" case.)
	if cur_anim.begins_with("summon_blood"):
		_spawn_blood_elemental()
	elif cur_anim.begins_with("summon"):
		_spawn_fire_familiar()
	## Cleric Spirit Guardians: the prayer summons/refreshes the guardian companion.
	if cur_anim.begins_with("pray_guardian"):
		_spawn_spirit_guardian()
	## Necromancer summons: Rise Corpse raises the persistent champion; Bone Legion raises a swarm.
	## (Order matters — "bone_legion" must not fall into the generic "rise_corpse" case.)
	if cur_anim.begins_with("bone_legion"):
		_spawn_bone_legion()
	elif cur_anim.begins_with("rise_corpse"):
		_spawn_skeletal_champion()
	## Demonologist: the pact ritual binds the Angry Demon. (The finisher shares this cast body under
	## the name "brimstone", which must NOT reach this hook — hence the exact prefix.)
	if cur_anim.begins_with("pact_ritual"):
		_spawn_angry_demon()
	## Druid: the two calls of the wild. Distinct anim NAMES over a shared cast body, the same
	## trick the Shade's rise_corpse/bone_legion pair uses to reach two different spawns.
	if cur_anim.begins_with("summon_hounds"):
		_spawn_forest_hounds()
	elif cur_anim.begins_with("summon_bear"):
		_spawn_forest_bear()
	## Hell Breach (light chain node 1): crack the floor on the landing slam. The phase's own AoE +
	## Burning ride the normal effect routing below; this is just the fissure. No displacement.
	if cur_anim.begins_with("hell_breach"):
		_hellbreach_slam()
	## Second Wind: the salute lands — green mend ring + flash so the heal reads on cast.
	if cur_anim.begins_with("rally"):
		_spawn_shockwave_ring(26.0, Color(0.35, 1.0, 0.45, 0.9))
		if sprite:
			sprite.self_modulate = Color(0.7, 1.6, 0.8, 1.0)
			var heal_t := create_tween()
			heal_t.tween_property(sprite, "self_modulate", Color.WHITE, 0.35)
	## Shield Rush: the charge itself — dash motion, corridor drag, delayed slam.
	if cur_anim.begins_with("rush"):
		_start_shield_rush(reach)
	## Mirror Archer (Ranger Q): the duplicate steps out of the cloak. Keyed on the ABILITY ID and
	## not the "conceal" animation — the E skill rides that same body, and a prefix hook here would
	## have every vanish spawn an archer.
	if ability != null and ability.ability_id == "ranger_mirror_archer":
		_spawn_mirror_archer(ability)
	## Warden Aegis Shield (Q): the cast raises a standing absorb pool + persistent DomeCycle bubble.
	if ability != null and ability.ability_id == "paladin_aegis_vow":
		_grant_absorb_shield()
	## Spark Storm Call (E): call the sky down on the whole arena — a lightning strike + a
	## Lightning chunk over every enemy, plus an electric pulse around the caster.
	if ability != null and ability.ability_id == "wizard_storm_call":
		_cast_storm_call(ability)
	## Spark Frost Burst (Q): the point-blank ice nova's damage/chill are in the skill's own
	## effects; the host just adds the Burst_Ice pop + the lingering shard aura.
	if ability != null and ability.ability_id == "wizard_ice_burst":
		_cast_ice_burst()
	var is_hurl: bool = cur_anim.begins_with("hurl")
	var is_teleport: bool = cur_anim.begins_with("teleport_out")
	var is_extract: bool = cur_anim.begins_with("extract")
	var is_spikes: bool = cur_anim.begins_with("spikes")
	## Demonologist ground zones: the Brimstone Circle is slammed down UNDERFOOT (he's the epicentre);
	## Archdemon's Call tears open at the cursor. Both carry their own pack decal below.
	var is_brimstone: bool = cur_anim.begins_with("brimstone")
	var is_archdemon: bool = cur_anim.begins_with("archdemon_call")
	var is_vamp_rip: bool = cur_anim.begins_with("vampirize")
	var is_vamp_drink: bool = cur_anim.begins_with("consume")
	var self_effects: Array = []
	var enemy_effects: Array = []
	var proj_effects: Array = []
	var buff_effects: Array = []
	var zone_effects: Array = []
	var aoe_radius: float = 0.0
	for e in effects:
		if e is AreaDamageEffect:
			if is_equal_approx(reach, 1.0):
				self_effects.append(e)
			else:
				var scaled: AreaDamageEffect = e.duplicate()
				scaled.aoe_radius = e.aoe_radius * reach
				## Scale the forward push with Reach too, or a modded bash would grow its circle
				## while its centre stayed put — the zone would creep back over the player.
				scaled.aoe_forward_offset = e.aoe_forward_offset * reach
				self_effects.append(scaled)
			if aoe_radius <= 0.0:
				aoe_radius = e.aoe_radius * reach
		elif e is SpawnProjectilesEffect:
			proj_effects.append(e)
		elif e is ApplyStatusEffectData and e.apply_to_self:
			buff_effects.append(e)   ## self-buffs (Extract Power) — applied to the player
		elif e is HealEffect:
			buff_effects.append(e)   ## self-heal (Healing Words / Regrowth / Sanctuary) → [self]
		elif e is GroundZoneEffect:
			zone_effects.append(e)   ## Root / Word of Pain — placed at the clamped cursor below
		else:
			enemy_effects.append(e)

	## Vampirize extract beat: sample BEFORE the drain AoE dispatches — a drain that kills
	## its victims still counts as blood found (the kill must feed the drink).
	if is_vamp_rip:
		_vamp_hit = not _nearby_enemies(50.0 * reach).is_empty()

	if not self_effects.is_empty():
		## The hurled pile lands at the aim marker; every other combo AoE self-centers on the player.
		var center: Node2D = self
		if is_hurl:
			## Pile Driver release: the pile lands where you point, up to a hurl's reach. This
			## burst is the CROWD hit, and it carries a per-body bonus so a fat grab lands harder
			## on whatever it is dropped onto. _hurl_pile throws the bodies themselves — and it
			## takes the burst WITH them: the crowd is hit when the ball lands (_pile_touchdown),
			## not on the release frame a third of a second earlier, so the damage, the stun and
			## the finisher beat all arrive together with the bodies. Nothing is dispatched here.
			var land: Vector2 = _pile_landing_point()
			## CRUSHING WEIGHT: each carried body is worth more on the landing.
			var pile_bonus: float = get_stat("damage") \
					* (PILE_PER_BODY_BONUS + get_stat("pile_burst")) * float(_pile.size())
			if pile_bonus > 0.0:
				## On a DUPLICATE. At Reach 1.0 self_effects holds the phase's own resource (see
				## the branch above), and adding to that would compound the burst on every cast.
				var boosted: Array = []
				for eff in self_effects:
					if eff is AreaDamageEffect:
						var bumped: AreaDamageEffect = eff.duplicate()
						bumped.base_damage += pile_bonus
						boosted.append(bumped)
					else:
						boosted.append(eff)
				self_effects = boosted
			## aoe_radius is the burst's LIVE radius — Reach and any scale_aoe mod already in it —
			## so the crowd stun always covers exactly the circle that took the damage.
			_hurl_pile(land, aoe_radius, self_effects, ability)
			self_effects = []
		if not self_effects.is_empty():
			EffectDispatcher.execute_effects(self_effects, self, [center], ability, combat_manager)

	## Charged Fireball release: scale the phase's OWN projectile by how long the charge was held
	## (damage ×0.25 at the shortest release up to ×2 at full charge; blast radius and visual grow
	## with the square root). Scaling the phase's
	## effect, not a fresh one: until 2026-10-01 this rebuilt the shot from
	## ChainFactory._wizard_fireball, which threw away everything a class mod or level-up had done
	## to the release phase. FIREBALL EXPANSION's +35% blast and SCORCHED EARTH's Burning never
	## reached a single charged Fireball.
	if cur_anim.begins_with("fireball_2") and _charge_start >= 0.0:
		var charge_t: float = _game_time - _charge_start
		_charge_start = -1.0
		var mult: float = lerpf(FIREBALL_MULT_MIN, FIREBALL_MULT_MAX,
				clampf(charge_t / ChainFactory.WIZARD_CHARGE_MAX, 0.0, 1.0))
		var charged: Array = []
		for eff in proj_effects:
			if eff is SpawnProjectilesEffect and eff.projectile != null:
				var fb: SpawnProjectilesEffect = eff.duplicate()
				fb.projectile = eff.projectile.duplicate()
				fb.projectile.on_hit_effects = _scaled_hits(eff.projectile.on_hit_effects, mult)
				fb.projectile.impact_aoe_effects = _scaled_hits(eff.projectile.impact_aoe_effects, mult)
				fb.projectile.impact_aoe_radius *= sqrt(mult)
				fb.projectile.visual_scale *= sqrt(mult)
				charged.append(fb)
			else:
				charged.append(eff)
		proj_effects = charged

	if not proj_effects.is_empty():
		## Cursor-aimed casts (Wizard/Blood Mage projectiles): "aimed_single"/"spread" read
		## source.attack_target — park it on the aim cursor, then route through the normal
		## projectile pipeline.
		## Sync live projectile stats (projectile_count, pierce, projectile_size) into a
		## per-fire duplicate so passive tree and upgrade nodes apply to combo projectiles.
		var proj_count: int = int(get_stat("projectile_count"))
		var pierce_bonus: int = int(get_stat("pierce"))
		var size_mult: float = get_stat("projectile_size")
		var quiver_on: bool = _quiver_applies_to(ability)
		var live_proj: Array = []
		for eff in proj_effects:
			if eff is SpawnProjectilesEffect:
				var e: SpawnProjectilesEffect = eff.duplicate(true)
				## projectile_count is ADDITIVE above the base 1 — authored volley counts
				## (Triple Shot 3, Arrow Storm 6, Fan the Hammer 5...) must survive.
				e.count = e.count + maxi(0, proj_count - 1)
				if e.projectile.pierce_count != -1:
					e.projectile.pierce_count = e.projectile.pierce_count + pierce_bonus
				e.projectile.visual_scale = e.projectile.visual_scale * size_mult
				e.projectile.hit_radius   = e.projectile.hit_radius * size_mult
				## Ranger quiver: stamp the loaded head onto this duplicate. Deliberately here and
				## not in the factories — one seam means the elemental shot string, the held Volley
				## and (with SPLIT QUIVER) the light chain all inherit the stance from one place,
				## and unloading the quiver genuinely reverts them because the base resource was
				## never touched.
				if quiver_on:
					apply_quiver(e)
				live_proj.append(e)
			else:
				live_proj.append(eff)
		attack_target = _get_aim_target()
		EffectDispatcher.execute_effects(live_proj, self, [self], ability, combat_manager)

	if not buff_effects.is_empty():
		EffectDispatcher.execute_effects(buff_effects, self, [self], ability, combat_manager)

	## Ground zones (Druid Root, Cleric Word of Pain): drop at the clamped cursor and mark the
	## spot with the pack's ground decal (a one-shot burst; the zone itself ticks host-side).
	if not zone_effects.is_empty():
		## Blood Eruption's pool and the Brimstone Circle erupt UNDERFOOT (the caster is the
		## epicenter); Root / Word of Pain / Archdemon's Call drop at the clamped cursor.
		var underfoot: bool = is_spikes or is_brimstone
		var z_pos: Vector2 = global_position
		if not underfoot:
			var z_aim: Vector2 = _get_aim_world_position() - global_position
			if z_aim.length() > THROW_RANGE:
				z_aim = z_aim.normalized() * THROW_RANGE
			z_pos = global_position + z_aim
		EffectDispatcher.execute_effects(zone_effects, self, [_get_aim_target(z_pos)], ability, combat_manager)
		## The zone's live radius (incl. Reach and any mod scaling) sizes the pack decal over it.
		var z_radius: float = 0.0
		for z in zone_effects:
			if z is GroundZoneEffect:
				z_radius = z.radius * reach
				break
		## A blood pool is a zone whose ID says so — NOT "a zone dropped by the spikes anim".
		## Keyed on the anim until 2026-09-12, which meant a pool placed by any other phase (e.g.
		## EXSANGUINATE, which hangs one on the Blood Slam) would draw and bleed but never feed
		## the Cursed, because the heal rides _register_blood_pool. Every pool now feeds.
		var pooled: bool = false
		for z in zone_effects:
			if z is GroundZoneEffect and z.zone_id == "blood_pool":
				_register_blood_pool(z_pos, z.radius * reach, z.duration)
				pooled = true
				break
		## A pool draws its own tileable, so it takes no decal - which is what the old
		## `is_spikes` branch was really expressing.
		if is_brimstone:
			_spawn_brimstone_sigil(z_pos, z_radius)
		elif is_archdemon:
			_spawn_archdemon_spell(z_pos, z_radius)
		elif not pooled:
			_spawn_oneshot_fx(ROOT_DECAL_SHEET if cur_anim.begins_with("root_cast") else PAIN_DECAL_SHEET, z_pos, 12.0)

	## Teleport blinks AFTER its departure burst has resolved at the old position.
	if is_teleport:
		_do_teleport()
	## Extract Power: the pact's price — paid as the buff lands.
	if is_extract:
		_pay_blood_cost()
	## Blood Spikes: ground-burst sheet at the hit-zone radius.
	if is_spikes:
		_spawn_spikes_ground(aoe_radius)
	## Vampirize consume beat: drink the blood the extract beat found (heal + drain wisp).
	if is_vamp_drink and _vamp_hit:
		## GLUTTONY, which is finally about the DRAIN rather than the consume beat's small burst.
		health.apply_healing(health.max_hp * (VAMP_HEAL_FRAC + get_stat("vamp_heal")))
		var victims: Array = _nearby_enemies(50.0 * reach)
		if not victims.is_empty():
			_spawn_drain_wisp(victims[0].global_position)
	if not enemy_effects.is_empty():
		var enemies: Array = _nearby_enemies(90.0 * reach)
		if not enemies.is_empty():
			for e in enemy_effects:
				if e is DisplacementEffect:
					if combat_manager and combat_manager.get("displacement_system"):
						for en in enemies:
							combat_manager.displacement_system.execute(self, ability, e, [en])
				else:
					EffectDispatcher.execute_effects([e], self, enemies, ability, combat_manager)


func _nearby_enemies(radius: float) -> Array:
	## Live enemies within `radius` of the player (faction 1 = enemies in the spatial grid).
	if spatial_grid == null:
		return []
	var out: Array = []
	for en in spatial_grid.get_nearby_in_range(global_position, 1, radius * radius):
		if is_instance_valid(en) and en.is_alive:
			out.append(en)
	return out


func choreo_on_phase_anim(phase: ChoreographyPhase, stage: String = "") -> void:
	## A node's body anim just took the sprite — reclaim it from walk/idle. Matters after a
	## recovery release (choreo_on_phase_recovery), which hands the body back mid-chain: the next
	## node in the chain must take it again or _physics_process would clobber the swing.
	_attack_anim_active = true
	_locomotion_prefix = ""
	## Runner calls this when a combo node's body anim starts → play the matching swing effect, sized
	## to THIS node's hit-zone radius so the white edge marks exactly where the hitbox reaches.
	## `stage` is set for staged channel bodies ("intro"/"loop"/"outro") — a stage may declare
	## its OWN overlay, published by the factory as "<anim>_<stage>_fx".
	var anim: String = phase.animation
	if stage != "" and _combo_fx != null and _combo_fx.sprite_frames != null \
			and _combo_fx.sprite_frames.has_animation("%s_%s_fx" % [phase.animation, stage]):
		anim = "%s_%s" % [phase.animation, stage]
	## Ground layer: packs ship "Base" sheets meant to render BELOW the character (see the
	## Dictums _AnimationInfo.txt). Played on its own sprite under the body.
	_play_base_layer(anim)
	var reach: float = _melee_range()
	var radius: float = _node_hit_radius(phase) * reach   ## effective hit-zone radius (incl. capped Reach)

	## Wizard Fireball charge: the clock starts and the greed tax (slow) applies; the release
	## phase lifts the slow (the scaled shot itself resolves in choreo_fire_effects).
	if anim == "fireball":
		_charge_start = _game_time
		modifier_component.remove_by_source_prefix("combo_charge")
		_add_modifier("move_speed", "bonus", WIZARD_CHARGE_SLOW, "combo_charge")
	elif anim == "fireball_2":
		modifier_component.remove_by_source_prefix("combo_charge")

	## Bone Swirl (Necromancer heavy): bones erupt and orbit the caster, starting with the cast.
	if anim.begins_with("bone_swirl"):
		_spawn_bone_swirl_fx(phase)

	## Big-impact nodes with no _fx sheet (Taunt) ring out a procedural shockwave at the
	## hit-zone radius instead. (Flame Nova retired 2026-07-20 → the Spark's E is Storm Call
	## now; Hammer dropped earlier — the spiraling hammers ARE its visual.)
	if anim == "taunt":
		if _combo_fx:
			_combo_fx.visible = false
		_spawn_shockwave_ring(radius)
		return
	if anim == "hammer" and _combo_fx:
		_combo_fx.visible = false
	## Gunslinger Desert Storm: directional barrage strip ahead of the shooter.
	if anim == "storm":
		if _combo_fx:
			_combo_fx.visible = false
		_show_storm_fx()
		return
	if _storm_fx:
		_storm_fx.visible = false     ## any non-storm node ends the barrage
	## Blood Mage Vampirize: Floating_Blood hovers over the Cursed through both channel beats.
	if anim == "vampirize" or anim == "consume":
		if _combo_fx:
			_combo_fx.visible = false
		_show_vamp_fx()
		return
	if _vamp_fx:
		_vamp_fx.visible = false      ## any non-vampirize node ends the float
	if _combo_fx == null or _combo_fx.sprite_frames == null:
		return
	## Facing variant of the swing effect when the fx sheet has directional rows (falls back
	## cardinal → nearest diagonal → base, same as the body).
	var fx_base: String = anim + "_fx"
	var fx: String = _facing_variant(_combo_fx.sprite_frames, fx_base)
	if fx == "":
		_combo_fx.visible = false
		_sync_whirl_mirror("")
		return
	_combo_fx.flip_h = sprite.flip_h if fx == fx_base else false
	## Centered, scaled so the white's outer edge sits on the node's hit-zone radius. Nodes with
	## no AreaDamage radius (projectile casts — e.g. Wizard bolts) play frame-matched at native
	## size, only growing with Reach. Frame-matched FULL-BODY overlays (Apotheosis halo,
	## Mockery faces) stay native too — blowing them up to a big hit radius reads as pixel
	## mush (Ben 2026-07-19); the shockwave ring communicates the zone instead.
	## (No ring here — Ben 2026-07-20: rings on regular attacks read as stray Taunt circles.
	## Rings are reserved for the moves where the circle IS the move: Taunt, Nova, heals,
	## Reckoning's detonation, the Shield Rush slam.)
	var s: float = (radius / FX_NATIVE_RADIUS) if radius > 0.0 else reach
	if anim in NATIVE_FX_ANIMS:
		s = reach
	_combo_fx.position = Vector2.ZERO
	_combo_fx.scale = Vector2(s, s)
	## Exact-aim fx. The BODY can only face a row its sheet actually ships — Shield Bash draws four
	## CARDINAL rows, so a diagonal aim snapped the shove up to 45 degrees away from the cursor. Spin
	## the overlay by whatever angle the row didn't cover: the row supplies the art, the rotation
	## supplies the aim, and the wave lands exactly where the mouse is. The character itself is never
	## rotated — that would shear the pack's oblique perspective.
	_combo_fx.rotation = 0.0
	if anim in AIM_ROTATED_FX_ANIMS and fx != fx_base:
		var row_facing: String = fx.trim_prefix(fx_base + "_")
		_combo_fx.rotation = wrapf(_aim_dir.angle() - _facing_angle(row_facing), -PI, PI)
		## ...and lead with it, so the wave covers the ground the node actually hits. Player-local
		## offset — independent of the sprite's own rotation above, which spins it about its centre.
		if _aim_dir.length_squared() > 0.0:
			_combo_fx.position = _aim_dir.normalized() * AIM_FX_PUSH * reach
	_combo_fx.visible = true
	_combo_fx.play(fx)
	_sync_whirl_mirror(fx)


## Whirlwind's second blade (Ben, 2026-09-05).
##
## The hold branch and the ordinary Swirl share anim "swirl" in the same graph, so they drew the
## identical overlay and were indistinguishable while playing — the same collision that forced
## _is_whirling() to key on the runner's held-channel state instead of the animation name.
##
## The pack ships one spin sheet and no second one is coming, so the fix is the sheet against
## itself: a mirrored copy over the same area reads as two blades crossing in opposite
## directions rather than as one spin. Costs nothing but a node.
##
## Two details carry the illusion. The mirror inverts whatever flip the main layer settled on
## (`not _combo_fx.flip_h`) rather than hardcoding true, so it stays opposed at every facing. And
## it starts a half-cycle into the animation — two perfectly synchronised copies of one image read
## as a doubling artefact, an offset pair reads as two separate blades.
##
## Note this is NOT the flip_h that CLAUDE.md forbids: that rule is about the character BODY
## faking a facing the pack actually ships a row for. This is a deliberate mirrored VFX overlay,
## and the body is untouched.
func _sync_whirl_mirror(fx: String) -> void:
	if _whirl_fx == null:
		return
	if fx == "" or not _is_whirling():
		_whirl_fx.visible = false
		return
	_whirl_fx.sprite_frames = _combo_fx.sprite_frames
	if _whirl_fx.sprite_frames == null or not _whirl_fx.sprite_frames.has_animation(fx):
		_whirl_fx.visible = false
		return
	_whirl_fx.scale = _combo_fx.scale
	_whirl_fx.position = _combo_fx.position
	_whirl_fx.rotation = _combo_fx.rotation
	_whirl_fx.flip_h = not _combo_fx.flip_h
	_whirl_fx.visible = true
	_whirl_fx.play(fx)
	## In LOCKSTEP with the main layer, deliberately. The first version offset the mirror half a
	## cycle on the theory that two synchronised copies would read as a doubling artefact. Checked
	## in-engine and it is the opposite: swirl_fx is four frames and some of them are nearly empty,
	## so an offset pair ALTERNATES — one blade at a time, jumping side to side. Synchronised, the
	## two mirrored arcs are on screen together and close into a ring, which is the blender read.
	_whirl_fx.frame = _combo_fx.frame


func _node_hit_radius(phase: ChoreographyPhase) -> float:
	## The node's AreaDamage hit radius (0.0 if it has none, e.g. a pure-displacement node).
	for e in phase.effects:
		if e is AreaDamageEffect:
			return e.aoe_radius
	return 0.0


func _melee_range() -> float:
	## melee_range stat, capped at MELEE_RANGE_MAX so reach tops out at the end-of-the-road size.
	return minf(get_stat("melee_range"), MELEE_RANGE_MAX)


## Ground-layer overlay ("<anim>_base"): the packs' "Base" sheets belong UNDER the character.
## Shares the character SpriteFrames like ComboFx; hidden whenever the node has no base sheet.
func _play_base_layer(anim: String) -> void:
	if sprite == null or sprite.sprite_frames == null:
		return
	var want: String = anim + "_base"
	if not sprite.sprite_frames.has_animation(want):
		if _combo_base:
			_combo_base.visible = false
		return
	if _combo_base == null:
		_combo_base = AnimatedSprite2D.new()
		_combo_base.name = "ComboBase"
		_combo_base.centered = true
		_combo_base.z_index = -1          ## below the body, per the packs' instructions
		_combo_base.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		add_child(_combo_base)
	_combo_base.sprite_frames = sprite.sprite_frames
	_combo_base.visible = true
	if _combo_base.animation != StringName(want) or not _combo_base.is_playing():
		_combo_base.play(want)


func _on_combo_fx_finished() -> void:
	if _combo_fx:
		_combo_fx.visible = false
		_combo_fx.position = Vector2.ZERO   ## undo any AIM_FX_PUSH offset
		_combo_fx.rotation = 0.0            ## undo any exact-aim spin (AIM_ROTATED_FX_ANIMS)


## A new effects array with every DealDamageEffect replaced by a copy dealing `mult`× damage. The
## array and each damage effect are fresh, so the phase's own resources (shared by every cast) are
## never mutated; statuses and other effects pass through by reference, unchanged.
func _scaled_hits(effects: Array, mult: float) -> Array:
	var out: Array = []
	for e in effects:
		if e is DealDamageEffect:
			var hit: DealDamageEffect = e.duplicate()
			hit.base_damage *= mult
			out.append(hit)
		else:
			out.append(e)
	return out


func _spawn_fire_familiar() -> void:
	## One BROOD at a time — resummon replaces the whole set (the old ones disperse). EMBER BROOD
	## raises the count; EVERFLAME raises how long they stay. Both are stats rather than constants
	## because a familiar is an entity and no phase op can reach one — which is why the old
	## FAMILIAR FURY pick ("the summon's burst hits +35%") was really scaling the dmg*0.4 r24 puff
	## the cast makes, and never once touched the familiar.
	for old in _fire_familiars:
		if is_instance_valid(old):
			old.disperse()
	_fire_familiars.clear()
	var count: int = 1 + int(round(get_stat("familiar_count")))
	var life: float = FireFamiliar.LIFETIME + get_stat("familiar_life")
	var dtype: String = ChainFactory._damage_type(_weapon_data)
	var side: float = -1.0 if _facing.ends_with("left") else 1.0
	for i in range(count):
		var fam := FireFamiliar.new()
		fam.player_ref = self
		fam.damage_type = dtype
		fam.lifetime = life
		get_tree().current_scene.add_child(fam)
		## Fan them out so a brood of three does not spawn inside itself. They fly autonomously
		## (CLAUDE.md pet standard) and scatter on their own within a frame or two anyway; this is
		## only about the spawn instant reading as several creatures rather than one.
		var spread: float = float(i) * 14.0 - float(count - 1) * 7.0
		fam.global_position = global_position + Vector2(18.0 * side + spread, -14.0)
		_fire_familiars.append(fam)


func _do_teleport() -> void:
	## Blink to the cursor (clamped). The departure burst already fired at the old spot; the
	## teleport_in phase plays at the destination. CharacterBody2D depenetrates on the next
	## move_and_slide if the landing point clips a wall edge.
	var aim: Vector2 = _get_aim_world_position() - global_position
	if aim.length_squared() < 1.0:
		return
	var from: Vector2 = global_position
	global_position = _blink_landing(from, from + aim.limit_length(TELEPORT_RANGE))
	_blink_nova(from)


## Where a blink from `from` toward `to` actually lands: the farthest point along the line that
## the flow field calls open floor connected to the player. Both blinks used to add the offset
## blind — straight through the 8px side-border columns and off the map at any depth, or into a
## sealed pocket — trusting depenetration, which only nudges out of a wall edge. Hopping OVER an
## interior wall onto floor the player could walk to is kept; that is the point of a blink. With
## no terrain registered (flat arena) the flow field reports everything open and nothing changes.
const BLINK_LANDING_STEP: float = 4.0

func _blink_landing(from: Vector2, to: Vector2) -> Vector2:
	var ff: FlowField = combat_manager.flow_field if combat_manager else null
	if ff == null or not ff.is_active():
		return to
	var dist: float = from.distance_to(to)
	var d: float = dist
	while d > 0.0:
		var p: Vector2 = from.lerp(to, d / dist)
		if ff.is_walkable(p) and ff.is_reachable(p):
			return p
		d -= BLINK_LANDING_STEP
	return from


func _spawn_blood_elemental() -> void:
	## One SET at a time — resummon replaces the lot (the old ones banish). SECOND VESSEL raises
	## the count; THRALL and BLOOD GORGED raise what each one is worth. All stats rather than
	## constants because an elemental is an entity and no phase op reaches one.
	for old in _blood_elementals:
		if is_instance_valid(old):
			old.banish()
	_blood_elementals.clear()
	var count: int = 1 + int(round(get_stat("thrall_count")))
	var dtype: String = ChainFactory._damage_type(_weapon_data)
	var side: float = -1.0 if _facing.ends_with("left") else 1.0
	for i in range(count):
		var ele := BloodElemental.new()
		ele.player_ref = self
		ele.damage_type = dtype
		ele.damage_bonus = get_stat("thrall_damage")
		ele.feed_max = BloodElemental.FEED_MAX + int(round(get_stat("thrall_feed_cap")))
		ele.immortal = get_stat("thrall_immortal") > 0.0
		get_tree().current_scene.add_child(ele)
		## Offset so a pair does not stand up inside itself; they walk on their own legs within a
		## frame or two (CLAUDE.md pet standard), so this is only about the summon instant.
		var spread: float = float(i) * 18.0 - float(count - 1) * 9.0
		ele.global_position = global_position + Vector2(22.0 * side + spread, 4.0)
		_blood_elementals.append(ele)


func _spawn_spirit_guardian() -> void:
	## One guardian at a time — resummon replaces (the old one is unsummoned). Mirrors the
	## BloodElemental/FireFamiliar pet standard (autonomous locomotion + leash; CLAUDE.md).
	for old in _spirit_guardians:
		if is_instance_valid(old):
			old.banish()
	_spirit_guardians.clear()
	var count: int = 1 + int(round(get_stat("guardian_count")))
	var dtype: String = ChainFactory._damage_type(_weapon_data)
	var side: float = -1.0 if _facing.ends_with("left") else 1.0
	for i in range(count):
		var g := SpiritGuardian.new()
		g.player_ref = self
		g.damage_type = dtype
		g.damage_bonus = get_stat("guardian_damage")
		g.lifetime = SpiritGuardian.LIFETIME + get_stat("guardian_life")
		get_tree().current_scene.add_child(g)
		## Fan a pair apart so they do not answer the prayer standing inside each other.
		var off: float = float(i) * 20.0 - float(count - 1) * 10.0
		g.global_position = global_position + Vector2(22.0 * side + off, 4.0)
		_spirit_guardians.append(g)


func _spawn_skeletal_champion() -> void:
	## Rise Corpse (Q): raise a SQUAD of persistent champions (RISE_CORPSE_SQUAD), each clawing up
	## from its own spot with its own corpse-rise VFX — matched to the "several skeletons rise" read
	## the pack art gives. Resummon replaces the whole squad. Each is an autonomous pet
	## (SpiritGuardian/BloodElemental standard — own locomotion + leash; CLAUDE.md). Soul Harvest
	## adds one more skeleton to the raising.
	for old in _skeletal_champions:
		if is_instance_valid(old):
			old.banish()
	_skeletal_champions.clear()
	var dtype: String = ChainFactory._damage_type(_weapon_data)
	var count: int = RISE_CORPSE_SQUAD + int(round(get_stat("squad_size"))) \
			+ (1 if _consume_summon_empower() else 0)
	var champ_mult: float = SkeletalChampion.BASE_DAMAGE_MULT + get_stat("champion_damage")
	## Spread them in a shallow fan ahead of the Shade so the emerges read as a rank of risen dead,
	## not a stack. Centered on the aim direction, fanned across ~120°, ~34px out.
	var base_ang: float = _aim_dir.angle() if _aim_dir.length_squared() > 0.01 else 0.0
	for i in range(count):
		var champ := SkeletalChampion.new()
		champ.player_ref = self
		champ.damage_type = dtype
		champ.damage_mult = champ_mult
		get_tree().current_scene.add_child(champ)
		var t: float = (float(i) / float(maxi(count - 1, 1))) - 0.5   # -0.5 .. 0.5
		var ang: float = base_ang + t * (TAU / 3.0)                    # fan across ~120°
		var dist: float = 30.0 + 8.0 * absf(t) * 2.0                   # outer skeletons a touch further
		champ.global_position = global_position + Vector2(cos(ang), sin(ang)) * dist
		_spawn_corpse_ground(champ.global_position)
		_skeletal_champions.append(champ)


func _spawn_bone_legion() -> void:
	## Bone Legion (E): raise a pack of VOLATILE skeletons — they sprint at the nearest enemy and
	## detonate, or blow up where they stand when the 6s fuse runs out. Not tracked as the persistent
	## champions; each frees itself when it goes off. Soul Harvest adds one more to the pack.
	##
	## This is E's whole reason to exist. It used to raise 2 champions that were simply worse than
	## Q's 4 (Ben 2026-08-01), so the pack is now bigger AND spent in one go: Q is the bodyguard you
	## keep alive, E is the grenade you throw into a crowd. `damage_mult` is left at its floor
	## because a volatile skeleton never swings — the blast is the whole payload.
	var count: int = 5 + int(round(get_stat("legion_size"))) \
			+ (1 if _consume_summon_empower() else 0)
	var blast: float = SkeletalChampion.BASE_DETONATE_MULT + get_stat("legion_blast")
	var chain: int = int(round(get_stat("legion_chain")))
	var dtype: String = ChainFactory._damage_type(_weapon_data)
	for i in range(count):
		var sk := SkeletalChampion.new()
		sk.player_ref = self
		sk.damage_type = dtype
		sk.volatile = true
		sk.lifetime = 6.0
		sk.damage_mult = 0.0
		sk.detonate_mult = blast
		sk.chain_raises = chain
		get_tree().current_scene.add_child(sk)
		## Raised in a ring around the Shade so they scatter outward toward different targets
		## instead of stacking into one blast.
		var ang: float = TAU * float(i) / float(count)
		sk.global_position = global_position + Vector2(cos(ang), sin(ang)) * 26.0
		_spawn_corpse_ground(sk.global_position)


func _spawn_angry_demon() -> void:
	## Summon Angry Demon (Q): ONE bound elite, not a swarm — resummon banishes the old one. It rises
	## on its own Summon_Angry_Demon emerge (welded to the entity, so it can't be left behind as a
	## remnant) and then fights autonomously (AngryDemon owns its locomotion; CLAUDE.md pet standard).
	for old in _angry_demons:
		if is_instance_valid(old):
			old.banish()
	_angry_demons.clear()
	var count: int = 1 + int(round(get_stat("demon_count")))
	var dtype: String = ChainFactory._damage_type(_weapon_data)
	## Place them a short way along the aim direction so the pit opens where he's pointing.
	var ang: float = _aim_dir.angle() if _aim_dir.length_squared() > 0.01 else 0.0
	for i in range(count):
		var d := AngryDemon.new()
		d.player_ref = self
		d.damage_type = dtype
		d.damage_bonus = get_stat("demon_damage")
		d.lifetime = AngryDemon.BASE_LIFETIME + get_stat("demon_life")
		d.rage_enabled = get_stat("demon_rage") > 0.0
		d.burst_on_banish = get_stat("demon_burst")
		get_tree().current_scene.add_child(d)
		## Fan the pits apart so a pair does not climb out of the same hole. They walk on their
		## own legs within a frame or two (CLAUDE.md pet standard).
		var off: float = float(i) * 26.0 - float(count - 1) * 13.0
		d.global_position = global_position + Vector2(cos(ang), sin(ang)) * 30.0 \
				+ Vector2(-sin(ang), cos(ang)) * off
		_angry_demons.append(d)


func _spawn_mirror_archer(ability: AbilityDefinition) -> void:
	## Mirror Archer (Q): ONE reflection at a time — recasting disperses the old one rather than
	## stacking a firing squad, the same single-elite rule the Angry Demon follows.
	for old in _mirror_archers:
		if is_instance_valid(old):
			old.disperse()
	_mirror_archers.clear()
	var count: int = 1 + int(round(get_stat("archer_count")))
	## It steps out BESIDE her, square to the aim line, so it never blocks the shot she is taking.
	var ang: float = _aim_dir.angle() if _aim_dir.length_squared() > 0.01 else 0.0
	var perp: Vector2 = Vector2(cos(ang + PI * 0.5), sin(ang + PI * 0.5))
	for i in range(count):
		var m := MirrorArcher.new()
		m.player_ref = self
		m.ability_ref = ability
		m.damage_mult = MirrorArcher.BASE_DAMAGE_MULT + get_stat("archer_damage")
		m.lifetime = MirrorArcher.BASE_LIFETIME + get_stat("archer_life")
		get_tree().current_scene.add_child(m)
		## A second reflection steps out on the OTHER side, so the pair brackets her firing line.
		var side: float = 1.0 if i % 2 == 0 else -1.0
		m.global_position = global_position + perp * 30.0 * side
		_mirror_archers.append(m)


## Brimstone Circle (Demonologist finisher): the pack's Standalone_Summon sigil — the circle draws
## itself, ignites and gutters out — laid flat UNDER the bodies (z -1) at the ground zone's radius.
## Plays at the pack's own rate; the zone's GroundZoneVfx covers the rest of the burn.
func _spawn_brimstone_sigil(at: Vector2, radius: float) -> void:
	var fx: AnimatedSprite2D = _spawn_pack_fx(BRIMSTONE_SIGIL_SHEET, at, 32, 0,
			BRIMSTONE_SIGIL_FPS, false, -1)
	_scale_pack_fx(fx, radius)


## Archdemon's Call (Demonologist E): the pack's 27-frame Archdemon_Call_Spell over the ground zone
## at the cursor — pentagram, eruption, bite, and back into the floor. Above bodies (z 1): the thing
## coming through is bigger than anything standing on the field.
func _spawn_archdemon_spell(at: Vector2, radius: float) -> void:
	var fx: AnimatedSprite2D = _spawn_pack_fx(ARCHDEMON_SPELL_SHEET, at, 32, 0,
			ARCHDEMON_SPELL_FPS, false, 1)
	_scale_pack_fx(fx, radius)


## Hell Breach (Demonologist light chain, node 1): the slam, and the fissure that opens under it.
## The chain phase owns the damage (ChainFactory.build_demon_light) — this hook owns the art, so a
## Reach mod scales the phase's AoE and the fissure together without the two drifting apart.
##
## **He does not travel.** Ben 2026-07-26: the beat should read as swing → slam on the spot, like
## `Special_Animations/Hellfire/_GIFs/Hellfire.gif`. The pack art agrees — Hell_Breach's leap is a
## *vertical* hop (f2-4 airborne over a drop shadow) that lands on the tile it left, so the forward
## lunge this used to apply was fighting its own animation. Only the fissure is directional.
func _hellbreach_slam() -> void:
	var aim: Vector2 = _get_aim_world_position() - global_position
	var dir: Vector2 = aim.normalized() if aim.length_squared() >= 1.0 else _aim_dir
	if dir.length_squared() < 0.001:
		dir = Vector2.RIGHT
	_spawn_hellbreach_fissure(dir)


## The landing fissure. Hell_Breach_Spell is 64px and its four rows are CARDINAL — the crack grows
## east/west/south/north out of the cell centre.
##
## It used to pick the nearest of those four rows and drop the sheet on global_position, which gave
## two problems Ben called out on 2026-07-30: the crack snapped to 90 degree steps (so it rarely
## pointed at the cursor), and it opened under the Demon's feet rather than under the staff he just
## slammed down. Both are fixed the way the Warden's Shield Bash was — pick the nearest authored row,
## rotate the sprite by whatever angle is left over, and push the whole thing out along the aim.
func _spawn_hellbreach_fissure(dir: Vector2) -> void:
	if dir.length_squared() < 0.001:
		dir = Vector2.RIGHT
	dir = dir.normalized()
	var aim_ang: float = dir.angle()
	var best: int = 0
	var best_diff: float = TAU
	for i in HELLBREACH_FISSURE_ANGLES.size():
		var d: float = absf(wrapf(aim_ang - HELLBREACH_FISSURE_ANGLES[i], -PI, PI))
		if d < best_diff:
			best_diff = d
			best = i
	var at: Vector2 = global_position + dir * HELLBREACH_FISSURE_PUSH * _melee_range()
	var fx: AnimatedSprite2D = _spawn_pack_fx(HELLBREACH_FISSURE_SHEET, at, 64,
			HELLBREACH_FISSURE_ROWS[best], HELLBREACH_FISSURE_FPS, false, 1)
	if fx:
		fx.rotation = wrapf(aim_ang - HELLBREACH_FISSURE_ANGLES[best], -PI, PI)
	_fissure_bite(at)


## SUNDERED EARTH: the crack stops being decoration.
##
## The fissure sprite has drawn and dealt NOTHING since it was authored — Hell Breach's damage is
## the phase's own AoE, centred on the landing, and the crack races out past it purely as art.
## This bites along the crack, i.e. at the fissure sprite's own anchor rather than the body's.
##
## Grid-queried for the same reason AngryDemon._detonate is: the blast belongs to a PLACE, and the
## dispatcher's AoE branch anchors on a target entity.
func _fissure_bite(at: Vector2) -> void:
	var frac: float = get_stat("fissure_damage")
	if frac <= 0.0 or combat_manager == null or combat_manager.spatial_grid == null:
		return
	var r: float = HELLBREACH_FISSURE_BITE_RADIUS * _melee_range()
	var dmg: float = get_stat("damage") * frac
	var dtype: String = ChainFactory._damage_type(_weapon_data)
	for body in combat_manager.spatial_grid.get_nearby_in_range(
			at, 1 if int(faction) == 0 else 0, r * r):
		if not is_instance_valid(body) or not body.is_alive:
			continue
		var hit := DamageCalculator.calculate_raw_hit(self, body, dmg, dtype)
		if not hit.is_dodged:
			body.take_damage(hit)


## Ashen Step (Demonologist dash): he hops out on the pack's Jump frames and the ground he was
## standing on keeps burning. Replaces the old Hell Breach dash, which became the light chain's
## second beat — the dash slot needed its own identity rather than a copy of a combo node.
## Dropped at the DEPARTURE point: the point of the tool is to make the space you just left
## expensive to follow you into.
func _spawn_ashenstep_trail(at: Vector2) -> void:
	var z := GroundZoneEffect.new()
	z.zone_id = "ashen_step"
	z.radius = ASHENSTEP_ZONE_RADIUS * _melee_range()
	z.duration = ASHENSTEP_ZONE_TIME
	z.tick_interval = ASHENSTEP_ZONE_TICK
	z.target_faction = "enemy"
	z.vfx_element = "fire"
	var burn := DealDamageEffect.new()
	burn.damage_type = ChainFactory._damage_type(_weapon_data)
	## CINDER TRAIL adds to the multiplier, so the card states a number: x0.18 -> x0.68 -> x1.18
	## of weapon damage a beat.
	burn.base_damage = _weapon_data.get("damage", 42.0) * (ASHENSTEP_TICK_MULT + get_stat("ashen_power"))
	z.tick_effects = [burn]
	if combat_manager:
		combat_manager.spawn_ground_zone(z, self, at)


## Scale a world-anchored pack VFX so its native art radius lands on `radius`. No-op for a null
## sprite (missing sheet) or a zero radius (caller had no zone to size against).
func _scale_pack_fx(fx: AnimatedSprite2D, radius: float) -> void:
	if fx == null or radius <= 0.0:
		return
	var s: float = radius / FX_NATIVE_RADIUS
	fx.scale = Vector2(s, s)


## True (and clears the flag) when a banked Soul Harvest quota should empower this summon.
func _consume_summon_empower() -> bool:
	if not _next_summon_empowered:
		return false
	_next_summon_empowered = false
	return true


func _pay_blood_cost() -> void:
	## Extract Power's price: flat cut of max HP, never lethal, outside the damage pipeline
	## (no dodge/armor/i-frames — a pact, not an attack).
	## SANGUINE PACT lowers the price (a negative blood_cost). Clamped at zero so the pact can
	## never HEAL the Cursed, which would invert the whole point of the button.
	var frac: float = maxf(0.0, BLOOD_COST_FRAC + get_stat("blood_cost"))
	var cost: float = maxf(1.0, health.max_hp * frac) if frac > 0.0 else 0.0
	health.current_hp = maxf(1.0, health.current_hp - cost)
	health.health_changed.emit(health.current_hp, health.max_hp)


func _spawn_spikes_ground(radius: float) -> void:
	## One-shot Blood_Spikes_AOE ground burst under the player, scaled to the hit zone.
	if not ResourceLoader.exists(SPIKES_AOE_SHEET):
		return
	var tex: Texture2D = load(SPIKES_AOE_SHEET)
	var burst := AnimatedSprite2D.new()
	var sf := SpriteFrames.new()
	sf.clear_all()
	sf.add_animation(&"burst")
	sf.set_animation_loop(&"burst", false)
	sf.set_animation_speed(&"burst", 18.0)
	for i in range(int(tex.get_width() / 32.0)):
		var cell := AtlasTexture.new()
		cell.atlas = tex
		cell.region = Rect2(i * 32, 0, 32, 32)
		cell.filter_clip = true
		sf.add_frame(&"burst", cell)
	burst.sprite_frames = sf
	burst.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	burst.z_index = 1
	get_tree().current_scene.add_child(burst)
	burst.global_position = global_position
	var s: float = (radius / FX_NATIVE_RADIUS) if radius > 0.0 else 2.0
	burst.scale = Vector2(s, s)
	burst.play(&"burst")
	burst.animation_finished.connect(burst.queue_free)


func _spawn_drain_wisp(at: Vector2) -> void:
	## One-shot Drain_Effect wisp at the drained victim.
	if not ResourceLoader.exists(DRAIN_WISP_SHEET):
		return
	var tex: Texture2D = load(DRAIN_WISP_SHEET)
	var wisp := AnimatedSprite2D.new()
	var sf := SpriteFrames.new()
	sf.clear_all()
	sf.add_animation(&"drain")
	sf.set_animation_loop(&"drain", false)
	sf.set_animation_speed(&"drain", 14.0)
	for i in range(int(tex.get_width() / 32.0)):
		var cell := AtlasTexture.new()
		cell.atlas = tex
		cell.region = Rect2(i * 32, 0, 32, 32)
		cell.filter_clip = true
		sf.add_frame(&"drain", cell)
	wisp.sprite_frames = sf
	wisp.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	wisp.z_index = 1
	get_tree().current_scene.add_child(wisp)
	wisp.global_position = at
	wisp.play(&"drain")
	wisp.animation_finished.connect(wisp.queue_free)


## Generic one-shot for loose single-row 32px effect sheets (ground decals, wisps, sparks).
## Sunder aftermath: the crack sheet's LAST frame lingers as a world-anchored ground decal
## (hold, then fade) so the slam reads as impact, not a blink (Ben feedback 2026-07-05).
## Drawn below bodies; matches the live ComboFx overlay scale so cracks == hit zone.
func _spawn_sunder_cracks() -> void:
	if sprite == null or sprite.sprite_frames == null:
		return
	var fx_anim: String = _facing_variant(sprite.sprite_frames, "sunder_fx")
	if fx_anim == "":
		return
	var last: int = sprite.sprite_frames.get_frame_count(fx_anim) - 1
	var decal := Sprite2D.new()
	decal.texture = sprite.sprite_frames.get_frame_texture(fx_anim, last)
	decal.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	decal.z_index = -1   ## ground layer — bodies walk over the cracks
	var s: float = _combo_fx.scale.x if (_combo_fx and _combo_fx.visible) else 1.0
	decal.scale = Vector2(s, s)
	get_tree().current_scene.add_child(decal)
	decal.global_position = global_position
	var tw := decal.create_tween()
	tw.tween_interval(0.6)
	tw.tween_property(decal, "modulate:a", 0.0, 0.9)
	tw.tween_callback(decal.queue_free)


## ── Barbarian Pile Driver (E) ────────────────────────────────────────────────────────────────
## The whole carried-enemy system. There is no fake "ball" sprite here: the pile IS the enemies,
## suspended out of the simulation and drawn as a disc resting on the Ravager's hands, then thrown
## back into it. See SkillFactory.build_barbarian_pile_driver for the two-phase graph that drives it.
##
## A carried enemy is suspended in three ways, all reversed by _release_body():
##   • is_untargetable      — SpatialGrid.rebuild skips it, so nothing targets or AoEs it while
##                            it is over the player's head, including the player's own swings;
##   • physics process off  — no chasing, no contact damage, and nothing fighting us for its
##                            position (its own move_and_slide would otherwise run every frame);
##   • "stunned"            — it is still stunned when it lands, which is the point of the throw
##                            and also what makes a DROPPED pile a real (if lesser) payoff.
##
## Life of a pile: _grab_pile (bodies scoop up from where they stood into the ball as his hands
## rise) → _tick_pile (the ball rides his hands through carry_idle/carry_walk, shadow underneath)
## → _hurl_pile (one flight, the ball rolling, shadow tracking) → _pile_touchdown (finisher beat,
## crowd burst, body damage, then every body bounces outward and settles) — or _drop_pile (the
## hold lapsed / was interrupted: the ball slumps to the floor at his feet, stunned, unhurt).

var _pile: Array = []                 ## carried enemies, in grab order
var _pile_from: Array = []            ## world position each was grabbed AT (scoop start), parallel to _pile
var _pile_gather_t: float = 1.0       ## 0→1 over PILE_GATHER_TIME: bodies lerp from _pile_from into the ball
var _pile_shadow: Sprite2D = null     ## drop shadow under the ball (carry + flight), built on first use
var _pile_body_r: float = PILE_BODY_R_FALLBACK   ## largest measured body radius in the current pile
## Hands anchor per (anim variant, frame), in sprite-local px. Static: the art is per character
## sheet, not per player instance, and reading a texture back is not a per-frame job.
static var _hands_cache: Dictionary = {}
## Body visual radius per enemy frame texture (sheet path + region), same reasoning.
static var _body_r_cache: Dictionary = {}


## Live cap, through the modifier system: base 6 (_base_stats.pile_capacity) plus AVALANCHE
## (class mod) and GREATER PILE (level-up), both ordinary "add" modifiers on the same stat.
func _pile_capacity() -> int:
	return maxi(1, int(round(get_stat("pile_capacity"))))


## Where the pile is going: the cursor, clamped to THROW_RANGE.
func _pile_landing_point() -> Vector2:
	var aim: Vector2 = _get_aim_world_position() - global_position
	if aim.length() > THROW_RANGE:
		aim = aim.normalized() * THROW_RANGE
	return global_position + aim


## ── Ball geometry ────────────────────────────────────────────────────────────────────────────

## Ball radius for n bodies of visual radius body_r. Square root: the projected disc's AREA
## tracks the count, which is what keeps the silhouette saturated as the pile grows (6 fodder →
## R≈9, 15 → R≈14, 20 → R≈16 — a boulder, but never one that eclipses him).
func _pile_radius(n: int, body_r: float) -> float:
	return PILE_PACK * body_r * sqrt(float(maxi(n, 1)))


## One enemy's visual radius: half its current frame's opaque extent (the larger of width and
## height), read from the art and cached per frame texture. Bodies are drawn centred on their
## origin, so this is also how far the sprite reaches from the point _pile_place moves.
func _pile_measure_body_r(body: Node2D) -> float:
	var sp: AnimatedSprite2D = body.get("sprite")
	if sp == null or sp.sprite_frames == null:
		return PILE_BODY_R_FALLBACK
	var tex: Texture2D = sp.sprite_frames.get_frame_texture(sp.animation, sp.frame)
	if tex == null:
		return PILE_BODY_R_FALLBACK
	var sscale: float = maxf(absf(sp.scale.x), absf(sp.scale.y))
	var img: Image = null
	var region: Rect2i = Rect2i()
	var key: String = ""
	if tex is AtlasTexture:
		var atlas: AtlasTexture = tex
		if atlas.atlas == null:
			return PILE_BODY_R_FALLBACK
		key = "%s|%s" % [atlas.atlas.resource_path, str(atlas.region)]
		if _body_r_cache.has(key):
			return float(_body_r_cache[key]) * sscale
		img = atlas.atlas.get_image()
		region = Rect2i(atlas.region)
	else:
		key = tex.resource_path
		if key != "" and _body_r_cache.has(key):
			return float(_body_r_cache[key]) * sscale
		img = tex.get_image()
		if img != null:
			region = Rect2i(0, 0, img.get_width(), img.get_height())
	if img == null or img.is_empty():
		return PILE_BODY_R_FALLBACK
	if img.is_compressed():
		img.decompress()
	var x0: int = region.position.x
	var y0: int = region.position.y
	var x1: int = mini(x0 + region.size.x, img.get_width())
	var y1: int = mini(y0 + region.size.y, img.get_height())
	var minx: int = x1
	var maxx: int = -1
	var miny: int = y1
	var maxy: int = -1
	for y in range(y0, y1):
		for x in range(x0, x1):
			if img.get_pixel(x, y).a > 0.0:
				minx = mini(minx, x)
				maxx = maxi(maxx, x)
				miny = mini(miny, y)
				maxy = maxi(maxy, y)
	var r: float = PILE_BODY_R_FALLBACK
	if maxx >= minx and maxy >= miny:
		r = maxf(float(maxx - minx + 1), float(maxy - miny + 1)) * 0.5
	if key != "":
		_body_r_cache[key] = r
	return r * sscale


## Unit-disc slot for body idx of n: the sunflower layout (radius by square root of rank, golden
## angle between neighbours) — uniform density from centre to rim, so the disc is saturated with
## no holes and no ring structure. One body sits dead centre.
func _pile_slot(idx: int, n: int) -> Vector2:
	if n <= 1:
		return Vector2.ZERO
	var r: float = sqrt((float(idx) + 0.5) / float(n))
	var a: float = float(idx) * 2.3999632   ## golden angle
	return Vector2(cos(a), sin(a)) * r


## Snap an angle to the nearest quarter turn — the only rotations that keep 7px pixel art crisp.
func _pile_snap_quarter(angle: float) -> float:
	return round(angle / (PI * 0.5)) * PI * 0.5


## Draw the disc: place every body at its slot around `centre`, the whole layout turned by `spin`
## (radians, about the centre). Bodies stay upright while carried (spin 0) and flip in quarter
## turns with the disc in flight (PILE_TUMBLE_QUARTER). Draw order is fixed — outer bodies first,
## centre body last — so the overlap never flickers as the disc turns. `gather` < 1 is the scoop:
## each body is still on its way from where it was grabbed (_pile_from) into its slot. Shared by
## carry and flight, which differ only in where the centre is and whether it spins.
func _pile_place(bodies: Array, centre: Vector2, radius: float, spin: float, gather: float = 1.0) -> void:
	var n: int = bodies.size()
	var tumble: float = _pile_snap_quarter(spin) if PILE_TUMBLE_QUARTER else 0.0
	for idx in range(n):
		var body: Node2D = bodies[idx]
		if not is_instance_valid(body):
			continue
		var pos: Vector2 = centre + (_pile_slot(idx, n) * radius).rotated(spin)
		if gather < 1.0 and idx < _pile_from.size():
			var from: Vector2 = _pile_from[idx]
			pos = from.lerp(pos, gather)
		body.global_position = pos
		_pile_body_spin(body, tumble)
		body.z_index = PILE_Z_BASE + (n - 1 - idx)   ## rim (high idx) under, centre (idx 0) on top


## Where his hands are RIGHT NOW, in local px: the topmost opaque pixels of the sprite's current
## frame, which for every carry/hoist/hurl frame is the pair of raised hands. Read once per
## (variant, frame) and cached, so the ball follows the carry idle's 1-2px hand bob, every facing
## row, and any redraw Ben does of the sheets, without a table of offsets going stale.
## The hoist body itself is the exception: for its crouch frames (f0-7) the top of the sprite is
## his helmet, not his hands, so the anchor is pinned to its LAST frame (arms overhead) — the
## scoop lerp in _tick_pile carries the bodies up from the ground to that point over the lift.
func _pile_hands_anchor() -> Vector2:
	if sprite == null or sprite.sprite_frames == null:
		return PILE_HANDS_FALLBACK
	var anim: String = String(sprite.animation)
	if not (anim.begins_with("carry_") or anim.begins_with("hoist") or anim.begins_with("hurl")):
		return PILE_HANDS_FALLBACK
	var frame: int = sprite.frame
	if anim.begins_with("hoist"):
		frame = sprite.sprite_frames.get_frame_count(anim) - 1
	var key: String = "%s:%d" % [anim, frame]
	if not _hands_cache.has(key):
		_hands_cache[key] = _pile_read_hands(anim, frame)
	var a: Vector2 = _hands_cache[key]
	if sprite.flip_h:
		a.x = -a.x
	return a * sprite.scale + sprite.offset + sprite.position


## The pixel read behind _pile_hands_anchor. Returns sprite-local px of the hands' centre (mean x
## of the top two opaque rows, y of the top row) relative to the cell centre — the frame is drawn
## centred on the sprite. Falls back to the Throw_Things f8 measurement if the texture can't be
## read back (a streamed/VRAM-compressed import), which never happens for these lossless sheets.
func _pile_read_hands(anim: String, frame: int) -> Vector2:
	var tex: Texture2D = sprite.sprite_frames.get_frame_texture(anim, frame)
	if tex == null:
		return PILE_HANDS_FALLBACK
	var img: Image = null
	var region: Rect2i = Rect2i()
	if tex is AtlasTexture:
		var atlas: AtlasTexture = tex
		if atlas.atlas != null:
			img = atlas.atlas.get_image()
		region = Rect2i(atlas.region)
	else:
		img = tex.get_image()
		if img != null:
			region = Rect2i(0, 0, img.get_width(), img.get_height())
	if img == null or img.is_empty():
		return PILE_HANDS_FALLBACK
	if img.is_compressed():
		img.decompress()
	var x0: int = region.position.x
	var y0: int = region.position.y
	var x1: int = mini(x0 + region.size.x, img.get_width())
	var y1: int = mini(y0 + region.size.y, img.get_height())
	var top: int = -1
	var xs: Array = []
	for y in range(y0, y1):
		for x in range(x0, x1):
			if img.get_pixel(x, y).a > 0.0:
				if top < 0:
					top = y
				if y <= top + 1:
					xs.append(x)
		if top >= 0 and y > top + 1:
			break
	if top < 0 or xs.is_empty():
		return PILE_HANDS_FALLBACK
	var sum_x: float = 0.0
	for x in xs:
		sum_x += float(x)
	var cx: float = sum_x / float(xs.size()) + 0.5 - float(x0)
	return Vector2(cx - float(region.size.x) * 0.5, float(top - y0) - float(region.size.y) * 0.5)


## ── Shadow ───────────────────────────────────────────────────────────────────────────────────

## The ball's ground shadow: a hard-edged ellipse (pixel-art style, no soft falloff) drawn under
## every body (z -1, same layer as the floor decals). World-space child of the player, so it is
## freed with him and never orphaned. Nothing else in the game casts one, so this is the first —
## it exists because a ball of goblins in the air needs a floor reference to read as airborne.
func _pile_shadow_node() -> Sprite2D:
	if _pile_shadow != null and is_instance_valid(_pile_shadow):
		return _pile_shadow
	var grad := Gradient.new()
	grad.offsets = PackedFloat32Array([0.0, 0.84, 0.86])
	grad.colors = PackedColorArray([Color.BLACK, Color.BLACK, Color(0.0, 0.0, 0.0, 0.0)])
	var tex := GradientTexture2D.new()
	tex.gradient = grad
	tex.fill = GradientTexture2D.FILL_RADIAL
	tex.fill_from = Vector2(0.5, 0.5)
	tex.fill_to = Vector2(1.0, 0.5)
	tex.width = 64
	tex.height = 64
	_pile_shadow = Sprite2D.new()
	_pile_shadow.name = "PileShadow"
	_pile_shadow.texture = tex
	_pile_shadow.top_level = true
	_pile_shadow.z_as_relative = false
	_pile_shadow.z_index = -1
	_pile_shadow.visible = false
	add_child(_pile_shadow)
	return _pile_shadow


## Park the shadow at `ground` for a ball of `radius` floating `height` px above it. Wider than the
## ball and squashed to the oblique view; fainter and slightly smaller the higher the ball is.
func _pile_shadow_update(ground: Vector2, radius: float, height: float) -> void:
	var sh: Sprite2D = _pile_shadow_node()
	var lift: float = clampf(height / 80.0, 0.0, 1.0)
	var w: float = radius * 2.4 * (1.0 - 0.25 * lift)
	sh.global_position = ground.round()
	sh.scale = Vector2(w / 64.0, w * 0.45 / 64.0)
	sh.modulate = Color(1.0, 1.0, 1.0, 0.42 * (1.0 - 0.45 * lift))
	sh.visible = true


func _pile_shadow_hide() -> void:
	if _pile_shadow != null and is_instance_valid(_pile_shadow):
		_pile_shadow.visible = false


## ── Grab ─────────────────────────────────────────────────────────────────────────────────────

## The grab, fired off the hoist phase's hit frame. Breadth-first from the nearest body: each
## enemy already in the pile pulls in anything within PILE_LINK_RADIUS of ITSELF, so a dense
## crowd comes up like a blanket and an isolated straggler comes up alone. That chaining is the
## whole idea (Ben + Clerveu) — a flat "grab everything in radius R" would pick up enemies with
## clear air between them and read as a vacuum instead of a scoop.
func _grab_pile() -> void:
	_drop_pile()                       ## defensive: never carry two piles at once
	if spatial_grid == null:
		call_deferred("_abort_empty_pile")
		return
	var cap: int = _pile_capacity()
	## Everything in reach of the initial grab, nearest first — the seed, and the pool the
	## chain grows through. One query, then pure math: no per-hop grid lookups.
	var pool: Array = []
	var seed_sq: float = (PILE_SEED_RADIUS + PILE_LINK_RADIUS * float(cap)) \
			* (PILE_SEED_RADIUS + PILE_LINK_RADIUS * float(cap))
	for en in spatial_grid.get_nearby_in_range(global_position, 1, seed_sq):
		if not is_instance_valid(en) or not en.is_alive:
			continue
		## Bosses are not furniture. Hoisting one would trivialise the fight it exists to be.
		## The flag lives on the definition, not the node — enemy.gd only reads def.is_boss.
		var en_def: EnemyDefinition = en.get("_enemy_def")
		if en_def != null and en_def.is_boss:
			continue
		if en.modifier_component != null and en.modifier_component.has_negation("Displacement"):
			continue   ## Anchored — the same immunity that refuses knockback refuses being picked up
		pool.append(en)
	if pool.is_empty():
		call_deferred("_abort_empty_pile")
		return
	pool.sort_custom(func(a, b) -> bool:
		return global_position.distance_squared_to(a.global_position) \
				< global_position.distance_squared_to(b.global_position))
	## Seed must be within actual arm's reach, even though the pool was gathered wider.
	if global_position.distance_squared_to(pool[0].global_position) > PILE_SEED_RADIUS * PILE_SEED_RADIUS:
		call_deferred("_abort_empty_pile")
		return

	var link_sq: float = PILE_LINK_RADIUS * PILE_LINK_RADIUS
	_pile = [pool[0]]
	var frontier: int = 0
	while frontier < _pile.size() and _pile.size() < cap:
		var from_body: Node2D = _pile[frontier]
		frontier += 1
		for candidate in pool:
			if _pile.size() >= cap:
				break
			if _pile.has(candidate):
				continue
			if from_body.global_position.distance_squared_to(candidate.global_position) <= link_sq:
				_pile.append(candidate)

	## The scoop starts where they stand: _tick_pile lerps each body from here into its slot in
	## the ball while the ball itself rises from his feet to his hands (the hoist's f4→f8 lift).
	_pile_from = []
	_pile_body_r = PILE_BODY_R_FALLBACK * 0.5
	for body in _pile:
		_pile_from.append(body.global_position)
		_pile_body_r = maxf(_pile_body_r, _pile_measure_body_r(body))
		_suspend_body(body)
	_pile_gather_t = 0.0
	## He is carrying people. Removed on every exit path (throw, drop, interrupt).
	modifier_component.remove_by_source_prefix("pile_carry")
	_add_modifier("move_speed", "bonus", PILE_CARRY_SLOW, "pile_carry")


## Grabbed at thin air: end the ability instead of locking the overhead pose for the full six
## seconds with nothing in his hands. Deferred because the caller is inside the runner's own
## _fire() — reaching back in to interrupt from there would re-enter it mid-callback.
## The cooldown is already spent (SkillComponent.trigger charges it on start), so a mistimed
## grab still costs the skill. That is the point: this is a positioning ability.
func _abort_empty_pile() -> void:
	if choreography_runner == null or not choreography_runner.is_running():
		return
	if not _pile.is_empty():
		return
	var ab: AbilityDefinition = choreography_runner.get_ability()
	if ab != null and ab.ability_id == "barbarian_pile_driver":
		choreography_runner.interrupt()


## Put "stunned" on one entity for `seconds`. The definition's own base_duration is a default;
## every Pile Driver caller overrides it, and "overwrite" refresh means a shorter landing stun
## correctly replaces the long carry stun rather than being ignored.
func _apply_stun(entity: Node2D, seconds: float) -> void:
	if not is_instance_valid(entity) or entity.status_effect_component == null:
		return
	var stun: StatusEffectDefinition = StatusFactory.get_by_id("stunned")
	if stun != null:
		entity.status_effect_component.apply_status(stun, self, 1, seconds)


## Lift one enemy out of the simulation. Mirrored exactly by _release_body.
func _suspend_body(body: Node2D) -> void:
	if not is_instance_valid(body):
		return
	body.is_untargetable = true
	body.set_physics_process(false)
	if body.get("knockback_velocity") != null:
		body.knockback_velocity = Vector2.ZERO
	if body.get("velocity") != null:
		body.velocity = Vector2.ZERO
	if body.get("z_index") != null:
		body.z_index = PILE_Z_BASE     ## drawn over the Ravager while overhead (_pile_place ranks it)
	## Take it off its collision layer. Disabling physics stops the body MOVING, but it stays
	## SOLID — and the pile is parked directly above the player's head, so his own
	## move_and_slide() depenetrated against six overlapping bodies and shoved him steadily
	## downward the moment he grabbed (Ben, 2026-08-17). Same seam _set_dash_phasing uses to
	## slip the dash through a crowd; the layer is saved rather than assumed so an enemy on a
	## non-standard layer comes back exactly as it was.
	body.set_meta("pile_collision_layer", body.collision_layer)
	body.collision_layer = 0
	## An elite mid-choreography keeps running its sequence from _process, which physics-process
	## being off does NOT stop — enemy.gd's stun-interrupt lives in _physics_process. Cut it here
	## or a grabbed caster finishes its cast from inside the pile.
	var runner = body.get("_choreo_runner")
	if runner != null and runner.is_running():
		runner.interrupt()
	## Frozen mid-frame while it is part of the boulder (Clerveu): a disc of goblins all still
	## walking on the spot reads as a crowd, a frozen one reads as a lump. Its own anim selection
	## lives in _physics_process, which is off, so nothing fights this. Thawed on touchdown (so
	## the impact's damage anim plays through the bounce) and on every release path.
	_pile_body_freeze(body, true)
	## Long enough to cover carry + flight; refreshed to the real landing stun on impact.
	_apply_stun(body, SkillFactory.PILE_HOLD_TIME + PILE_THROW_TIME)


## Put one enemy back into the simulation, wherever it currently is. Idempotent: a body already
## released (a DoT killed it mid-flight and the flight step let it go) is left alone.
func _release_body(body: Node2D, stun_seconds: float) -> void:
	if not is_instance_valid(body):
		return
	body.is_untargetable = false
	body.z_index = 0
	if body.has_meta("pile_collision_layer"):
		body.collision_layer = int(body.get_meta("pile_collision_layer"))
		body.remove_meta("pile_collision_layer")
	## Upright and animating again — the tumble is on the sprite child, never the body (its
	## collider stays axis-aligned), so nothing but this needs undoing.
	var body_sprite: Node2D = body.get("sprite")
	if body_sprite != null:
		body_sprite.rotation = 0.0
	_pile_body_freeze(body, false)
	body.set_physics_process(true)
	if body.is_alive:
		_apply_stun(body, stun_seconds)


## True while `body` is still lifted out of the sim by _suspend_body (i.e. not yet released).
func _pile_body_suspended(body: Node2D) -> bool:
	return is_instance_valid(body) and body.has_meta("pile_collision_layer")


## Set a carried body's tumble (sprite-only rotation; see _release_body).
func _pile_body_spin(body: Node2D, angle: float) -> void:
	var body_sprite: Node2D = body.get("sprite")
	if body_sprite != null:
		body_sprite.rotation = angle


## Freeze / thaw a carried body's sprite animation on its current frame. Speed scale rather than
## pause(): any play() the enemy issues meanwhile (a damage anim on impact) still takes, it just
## does not advance until thawed. The pre-freeze scale is kept so a body that ships a non-1.0
## speed comes back exactly as it was. Idempotent in both directions.
func _pile_body_freeze(body: Node2D, frozen: bool) -> void:
	var sp: AnimatedSprite2D = body.get("sprite")
	if sp == null:
		return
	if frozen:
		if not body.has_meta("pile_anim_speed"):
			body.set_meta("pile_anim_speed", sp.speed_scale)
		sp.speed_scale = 0.0
	elif body.has_meta("pile_anim_speed"):
		sp.speed_scale = float(body.get_meta("pile_anim_speed"))
		body.remove_meta("pile_anim_speed")


## ── Carry ────────────────────────────────────────────────────────────────────────────────────

## Keep the ball on his hands. Called from _physics_process AFTER move_and_slide so the pile never
## lags a frame behind the man carrying it. During the scoop (first PILE_GATHER_TIME after the
## grab) the ball's centre rises from his feet to his hands and each body lerps in from where it
## stood, so the crowd visibly comes up off the floor with the lift instead of appearing overhead.
func _tick_pile(delta: float) -> void:
	if _pile.is_empty():
		return
	var i: int = _pile.size() - 1
	while i >= 0:
		var body = _pile[i]
		if not is_instance_valid(body) or not body.is_alive:
			## Died in his hands (a DoT ticking through the carry). Drop it from the pile so the
			## throw doesn't try to fling a corpse; the body itself is already handling its death.
			if is_instance_valid(body):
				_release_body(body, 0.0)
			_pile.remove_at(i)
			if i < _pile_from.size():
				_pile_from.remove_at(i)
		i -= 1
	if _pile.is_empty():
		modifier_component.remove_by_source_prefix("pile_carry")
		_pile_shadow_hide()
		return
	_pile_gather_t = minf(_pile_gather_t + delta / PILE_GATHER_TIME, 1.0)
	var g: float = 1.0 - pow(1.0 - _pile_gather_t, 3.0)     ## ease-out: fast off the floor, settles onto the hands
	var radius: float = _pile_radius(_pile.size(), _pile_body_r)
	var overhead: Vector2 = global_position + _pile_hands_anchor() \
			+ Vector2(0.0, -(radius + _pile_body_r + PILE_HANDS_LIFT))
	var floor_c: Vector2 = global_position + Vector2(0.0, PILE_FEET_Y - radius * PILE_LAND_SQUASH)
	var centre: Vector2 = floor_c.lerp(overhead, g)
	_pile_place(_pile, centre, radius, 0.0, g)
	var ground: Vector2 = global_position + Vector2(0.0, PILE_FEET_Y)
	_pile_shadow_update(ground, radius, ground.y - centre.y)


## ── Throw ────────────────────────────────────────────────────────────────────────────────────

## The release, fired off the hurl phase's hit frame. One flight for the whole disc: its centre
## arcs to the landing point while the disc turns about it (PILE_ROLL_TURNS, in the rolling
## direction) with the bodies flipping in quarter turns; the shadow slides along the ground
## beneath it. Everything that hits — the finisher beat, the crowd burst
## (`burst_effects`, held back from the release frame by choreo_fire_effects), the crowd stun, the
## thrown bodies' own damage — happens in _pile_touchdown when the ball actually lands, followed by
## the bounce. `burst_radius` is the burst's live radius, Reach and mods included, so the crowd
## stun always covers exactly the circle that takes the damage.
##
## The stun on the landed-on crowd cannot ride the phase as an ApplyStatusEffectData: non-AoE
## effects are routed to the enemies around the PLAYER (see the routing at the top of
## choreo_fire_effects), which is the wrong end of a 120px throw entirely.
func _hurl_pile(land: Vector2, burst_radius: float, burst_effects: Array, ability: AbilityDefinition) -> void:
	modifier_component.remove_by_source_prefix("pile_carry")
	var bodies: Array = []
	for body in _pile:
		if is_instance_valid(body):
			bodies.append(body)
	_pile.clear()
	_pile_from.clear()
	_pile_gather_t = 1.0
	var n: int = bodies.size()
	var body_r: float = _pile_body_r
	var radius: float = _pile_radius(n, body_r)
	## Where the ball is NOW (hands) and where it lands (flattened onto the floor at the point).
	var start: Vector2 = global_position + _pile_hands_anchor() \
			+ Vector2(0.0, -(radius + body_r + PILE_HANDS_LIFT))
	var land_c: Vector2 = land + Vector2(0.0, -radius * PILE_LAND_SQUASH)
	var start_ground: Vector2 = global_position + Vector2(0.0, PILE_FEET_Y)
	var travel: Vector2 = land - global_position
	## Rolling direction: a wheel moving right turns clockwise on screen (positive angle in
	## Godot's y-down 2D), moving left the other way. A straight-up/down throw has no natural
	## sense — it rolls "right".
	var roll_sign: float = -1.0 if travel.x < -0.5 else 1.0
	var roll: float = roll_sign * TAU * PILE_ROLL_TURNS
	var spins: Array = []
	for idx in range(n):
		var rate: float = randf_range(PILE_TUMBLE_RATE.x, PILE_TUMBLE_RATE.y)
		spins.append(rate if randf() < 0.5 else -rate)
	var fl: Dictionary = {
		"bodies": bodies, "start": start, "land": land, "land_c": land_c,
		"start_ground": start_ground, "radius": radius, "roll": roll,
		"spins": spins, "burst_radius": burst_radius, "effects": burst_effects, "ability": ability,
	}
	if n == 0:
		## Nothing in hand (cannot normally happen — an empty grab aborts the ability). Land the
		## burst immediately so a mod that somehow got here still resolves.
		_pile_touchdown(fl)
		return
	var tw := create_tween()
	tw.tween_method(func(t: float) -> void: _pile_flight_step(fl, t), 0.0, 1.0, PILE_THROW_TIME)
	tw.tween_callback(func() -> void: _pile_touchdown(fl))


## One frame of the flight, t in 0..1.
func _pile_flight_step(fl: Dictionary, t: float) -> void:
	var bodies: Array = fl["bodies"]
	var radius: float = fl["radius"]
	var start: Vector2 = fl["start"]
	var land_c: Vector2 = fl["land_c"]
	var centre: Vector2 = start.lerp(land_c, t)
	centre.y -= 4.0 * PILE_THROW_ARC * t * (1.0 - t)
	var spin: float = float(fl["roll"]) * t
	## A body that died mid-air (a DoT) goes back to the sim where it is and stops flying.
	for idx in range(bodies.size()):
		var body: Node2D = bodies[idx]
		if is_instance_valid(body) and not body.is_alive and _pile_body_suspended(body):
			_release_body(body, 0.0)
	_pile_place(bodies, centre, radius, spin)
	var start_ground: Vector2 = fl["start_ground"]
	var land: Vector2 = fl["land"]
	var ground: Vector2 = start_ground.lerp(land, t)
	_pile_shadow_update(ground, radius, ground.y - centre.y)


## The ball lands. In order: the finisher beat (hit-stop + shake — the strongest in the game, and
## it belongs on the impact, not the release), the crowd burst and crowd stun at the landing
## point, each thrown body's own impact damage, then the bounce.
func _pile_touchdown(fl: Dictionary) -> void:
	_pile_shadow_hide()
	var land: Vector2 = fl["land"]
	var burst_radius: float = fl["burst_radius"]
	var effects: Array = fl["effects"]
	choreo_on_finisher_hit()
	if not effects.is_empty():
		EffectDispatcher.execute_effects(effects, self, [_get_aim_target(land)], fl["ability"], combat_manager)
	## Everything standing at the landing point. The thrown bodies are still suspended and still
	## untargetable, so they are not in the grid and cannot be double-stunned by this.
	if spatial_grid != null and burst_radius > 0.0:
		for en in spatial_grid.get_nearby_in_range(land, 1, burst_radius * burst_radius):
			if is_instance_valid(en) and en.is_alive:
				_apply_stun(en, SkillFactory.PILE_STUN_TIME)
	var bodies: Array = fl["bodies"]
	if bodies.is_empty():
		return
	var dtype: String = ChainFactory._damage_type(_weapon_data)
	## STRONGMAN adds to the multiplier, so the card states a number.
	var body_damage: float = get_stat("damage") * (PILE_BODY_DAMAGE + get_stat("pile_body_damage"))
	var body_blast: float = get_stat("pile_blast")
	var spins: Array = fl["spins"]
	for idx in range(bodies.size()):
		var body: Node2D = bodies[idx]
		if not is_instance_valid(body):
			continue
		_pile_body_freeze(body, false)   ## thaw first: the impact's damage anim plays through the bounce
		if body.is_alive and body.has_method("take_damage"):
			var hit: HitData = DamageCalculator.calculate_raw_hit(
					self, body, body_damage, dtype, null,
					combat_manager.rng if combat_manager else null)
			if not hit.is_dodged:
				body.take_damage(hit)
		## BODIES AS ORDNANCE (capstone): the body itself is the munition. Fired at the point it
		## came down rather than at the pile's centre, so a wide throw reads as several separate
		## impacts instead of one — which is the whole reason to carry six.
		if body_blast > 0.0:
			_pile_body_detonate(body.global_position, body_blast, dtype)
		if not _pile_body_suspended(body):
			continue   ## already back in the sim (died before touchdown)
		if not body.is_alive:
			_release_body(body, 0.0)   ## the impact killed it — its death anim owns it now
			continue
		_pile_bounce(body, land, float(spins[idx]))


## BODIES AS ORDNANCE: one thrown body going off where it landed.
##
## Grid-queried rather than dispatched as an AreaDamageEffect, for the reason HolyHammer._detonate
## records: the dispatcher anchors an AoE on a target ENTITY and centres it there, and this blast
## belongs to a PLACE. Damage still runs through DamageCalculator with the Ravager as attacker.
const PILE_BLAST_RADIUS: float = 40.0
func _pile_body_detonate(at: Vector2, frac: float, dtype: String) -> void:
	if combat_manager == null or combat_manager.spatial_grid == null:
		return
	spawn_shockwave_at(at, PILE_BLAST_RADIUS, Color(0.85, 0.45, 0.20, 0.9))
	var dmg: float = get_stat("damage") * frac
	for b in combat_manager.spatial_grid.get_nearby_in_range(
			at, 1 if int(faction) == 0 else 0, PILE_BLAST_RADIUS * PILE_BLAST_RADIUS):
		if not is_instance_valid(b) or not b.is_alive:
			continue
		var hit := DamageCalculator.calculate_raw_hit(self, b, dmg, dtype)
		if not hit.is_dodged:
			b.take_damage(hit)


## One body's bounce off the floor: out from the impact point on a small parabola (direction from
## the centre, jittered; distance/height/airtime rolled per body), tumbling, coming to rest
## upright — the tumble ends on a whole turn. Released and stunned where it stops.
func _pile_bounce(body: Node2D, land: Vector2, spin_rate: float) -> void:
	var from: Vector2 = body.global_position
	var radial: Vector2 = from - land
	var ang: float = radial.angle() if radial.length_squared() > 0.25 else randf() * TAU
	ang += randf_range(-PILE_BOUNCE_JITTER, PILE_BOUNCE_JITTER)
	var dist: float = randf_range(PILE_BOUNCE_DIST.x, PILE_BOUNCE_DIST.y)
	## Squash the scatter ring to the oblique view so it lies on the floor, not on a wall.
	var target: Vector2 = land + Vector2(cos(ang), sin(ang) * 0.7) * dist
	var height: float = randf_range(PILE_BOUNCE_HEIGHT.x, PILE_BOUNCE_HEIGHT.y)
	var airtime: float = randf_range(PILE_BOUNCE_TIME.x, PILE_BOUNCE_TIME.y)
	var body_sprite: Node2D = body.get("sprite")
	var rot0: float = body_sprite.rotation if body_sprite != null else 0.0
	## Keep tumbling at ~half rate and land on the nearest whole turn, so it settles upright.
	## The tumble is quarter-snapped in flight (see _pile_place) — the same snap here, so a body
	## flips over in clean 90-degree steps and never draws at an angle that smears its pixels.
	var rot1: float = round((rot0 + spin_rate * 0.5 * airtime) / TAU) * TAU
	var tw := create_tween()
	tw.tween_method(func(t: float) -> void:
		if not is_instance_valid(body) or not _pile_body_suspended(body):
			return
		if not body.is_alive:
			_release_body(body, 0.0)
			return
		var pos: Vector2 = from.lerp(target, t)
		pos.y -= 4.0 * height * t * (1.0 - t)
		body.global_position = pos
		var rot: float = lerpf(rot0, rot1, t)
		_pile_body_spin(body, _pile_snap_quarter(rot) if PILE_TUMBLE_QUARTER else 0.0)
	, 0.0, 1.0, airtime)
	tw.tween_callback(func() -> void:
		if is_instance_valid(body):
			_release_body(body, SkillFactory.PILE_STUN_TIME)
	)


## The grip goes: the hold window lapsed without a second press (or a hit / dash / stun cut the
## carry). They come down where he stands, stunned but unhurt — holding is not a payoff, throwing
## is (Ben, 2026-08-16). Not a teleport: the ball slumps to the floor at his feet over
## PILE_DROP_TIME, spreading a little as it lands.
func _drop_pile() -> void:
	modifier_component.remove_by_source_prefix("pile_carry")
	_pile_shadow_hide()
	if _pile.is_empty():
		return
	var dropped: Array = []
	for body in _pile:
		if is_instance_valid(body):
			dropped.append(body)
	_pile.clear()
	_pile_from.clear()
	_pile_gather_t = 1.0
	var n: int = dropped.size()
	var radius: float = _pile_radius(n, _pile_body_r)
	var floor_c: Vector2 = global_position + Vector2(0.0, PILE_FEET_Y)
	var starts: Array = []
	var targets: Array = []
	var rots: Array = []
	for idx in range(n):
		var body: Node2D = dropped[idx]
		starts.append(body.global_position)
		var body_sprite: Node2D = body.get("sprite")
		rots.append(body_sprite.rotation if body_sprite != null else 0.0)
		var a: float = float(idx) * 2.3999632
		var spread: float = radius * 1.4 * sqrt((float(idx) + 0.5) / float(n))
		targets.append(floor_c + Vector2(cos(a), sin(a) * 0.6) * spread)
	var tw := create_tween()
	tw.tween_method(func(t: float) -> void:
		for idx in range(n):
			var body: Node2D = dropped[idx]
			if not is_instance_valid(body) or not _pile_body_suspended(body):
				continue
			var s: Vector2 = starts[idx]
			var e: Vector2 = targets[idx]
			body.global_position = s.lerp(e, t * t)   ## ease-in: it falls
			_pile_body_spin(body, _pile_snap_quarter(lerp_angle(float(rots[idx]), 0.0, t)))   ## and rights itself
	, 0.0, 1.0, PILE_DROP_TIME)
	tw.tween_callback(func() -> void:
		for body in dropped:
			if is_instance_valid(body) and _pile_body_suspended(body):
				_release_body(body, SkillFactory.PILE_STUN_TIME)
	)


## Desert Storm overlay: 8-direction barrage strips, restarted every volley beat, aimed at
## the cursor's octant, parked a strip's reach ahead of the Deadeye.
func _show_storm_fx() -> void:
	if _storm_fx == null:
		var sf := SpriteFrames.new()
		sf.clear_all()
		for dir_name in STORM_FX_FILES:
			var anim := StringName(dir_name)
			sf.add_animation(anim)
			sf.set_animation_loop(anim, false)
			sf.set_animation_speed(anim, 24.0)
			var tex: Texture2D = load(STORM_FX_DIR + String(STORM_FX_FILES[dir_name]))
			if tex:
				for i in range(int(tex.get_width() / 96.0)):
					var cell := AtlasTexture.new()
					cell.atlas = tex
					cell.region = Rect2(i * 96, 0, 96, 96)
					cell.filter_clip = true
					sf.add_frame(anim, cell)
		_storm_fx = AnimatedSprite2D.new()
		_storm_fx.name = "StormFx"
		_storm_fx.z_index = 1
		_storm_fx.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		_storm_fx.sprite_frames = sf
		add_child(_storm_fx)
	var aim: Vector2 = _get_aim_world_position() - global_position
	if aim.length_squared() < 1.0:
		aim = Vector2.RIGHT
	var names: Array = ["e", "se", "s", "sw", "w", "nw", "n", "ne"]
	var octant: int = wrapi(int(roundf(aim.angle() / (PI / 4.0))), 0, 8)
	_storm_fx.position = aim.normalized() * STORM_FORWARD
	_storm_fx.visible = true
	_storm_fx.stop()
	_storm_fx.play(StringName(names[octant]))


## Flexible world-VFX spawner for pack sheets: slices one ROW of `sheet_path` at `cell` px into a
## play-once or looping AnimatedSprite2D. `follow` parents it to the player (VFX that tracks the
## caster — e.g. the orbiting swirl); otherwise it's world-anchored at `at`. Looping fx with `life`>0
## fade out and free after `life` seconds; one-shots free on animation_finished. `z` places it above
## (1) or below (-1) bodies. `first`/`last` take a sub-range of the row's columns (`last` < 0 = to the
## end) for sheets that bake several beats into one strip. Returns the sprite so callers can nudge it.
##
## `cell_h` < 0 means square cells (`cell` × `cell`), which is every True Heroes / True Villains
## sheet. The Spell Effects packs ship plenty of NON-square strips — Fire_Wave_E is 80×40,
## Ice_Lance_N 24×64, the Electric shockwaves 8×80, Emperor_Effect 8×16 — and those were simply
## unloadable before this parameter existed.
func _spawn_pack_fx(sheet_path: String, at: Vector2, cell: int, row: int, fps: float, loops: bool,
		z: int = 1, follow: bool = false, life: float = 0.0,
		first: int = 0, last: int = -1, fade: float = 0.25,
		cell_h: int = -1) -> AnimatedSprite2D:
	if not ResourceLoader.exists(sheet_path):
		return null
	var tex: Texture2D = load(sheet_path)
	if tex == null:
		return null
	var cw: int = cell
	var ch: int = cell if cell_h < 0 else cell_h
	var fx := AnimatedSprite2D.new()
	var sf := SpriteFrames.new()
	sf.clear_all()
	sf.add_animation(&"play")
	sf.set_animation_loop(&"play", loops)
	sf.set_animation_speed(&"play", fps)
	var cols: int = int(tex.get_width() / float(cw))
	var from_col: int = clampi(first, 0, cols - 1)
	var to_col: int = cols - 1 if last < 0 else clampi(last, from_col, cols - 1)
	for i in range(from_col, to_col + 1):
		var atl := AtlasTexture.new()
		atl.atlas = tex
		atl.region = Rect2(i * cw, row * ch, cw, ch)
		atl.filter_clip = true
		sf.add_frame(&"play", atl)
	fx.sprite_frames = sf
	fx.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	fx.z_index = z
	if follow:
		add_child(fx)
		fx.position = Vector2.ZERO
	else:
		get_tree().current_scene.add_child(fx)
		fx.global_position = at
	fx.play(&"play")
	if loops:
		if life > 0.0:
			var out: float = clampf(fade, 0.0, life)
			var tw := fx.create_tween()
			tw.tween_interval(maxf(0.0, life - out))
			tw.tween_property(fx, "modulate:a", 0.0, out)
			tw.tween_callback(fx.queue_free)
	else:
		fx.animation_finished.connect(fx.queue_free)
	return fx


## Bone Swirl (Necromancer heavy): a TWO-BEAT effect, not two simultaneous layers — the bones claw
## up (eruption), then settle into their orbit. Playing the rise and the loop together from t=0 drew
## a half-risen set over a full-density set and read as overlapping mush (Ben, 2026-07-25); running
## the rise at the cast body's fps then span its inlined loop into helicopter blades. Both beats now
## run at NECRO_SWIRL_FPS so the spin rate is constant and the handoff lands on identical art (see
## the const block). Both 64px and follow the Shade. Row 0 of the orbit = full bone density (rows
## 1-2 are the depleting-bones frames the pack ships for impact attrition — a future per-hit polish).
func _spawn_bone_swirl_fx(phase: ChoreographyPhase) -> void:
	## Re-cast inside a live swirl: drop the old set so orbits never stack on the player.
	_clear_bone_swirl_fx()
	_swirl_rings = _bone_swirl_rings(_bone_swirl_count(phase))
	## The eruption is the pack's 3-bone rise — extra bones from mods join once the ring has formed
	## (Bone_Swirl_Rise ships only the 3-bone version, so there's no 5-bone eruption to play).
	_swirl_rise_fx = _spawn_pack_fx(NECRO_SWIRL_RISE_SHEET, global_position, 64, 0,
			NECRO_SWIRL_FPS, false, 1, true, 0.0, 0, NECRO_SWIRL_RISE_LAST)
	if _swirl_rise_fx == null:
		return
	## Hand off the instant the last bone is up — the loop's frame 0 IS the eruption's next frame.
	var rise_time: float = float(NECRO_SWIRL_RISE_LAST + 1) / NECRO_SWIRL_FPS
	_swirl_chain_tween = create_tween()
	_swirl_chain_tween.tween_interval(rise_time)
	_swirl_chain_tween.tween_callback(_begin_bone_swirl_orbit)


## The swirl's live bone count = the burst's projectile count, so "add_projectiles" mods and
## level-ups grow the ring and the outgoing volley together. Falls back to the pack's 3.
func _bone_swirl_count(phase: ChoreographyPhase) -> int:
	if phase == null:
		return NECRO_SWIRL_BASE_BONES
	for e in phase.effects:
		if e is ApplyStatusEffectData and e.status != null:
			for x in e.status.on_expire_effects:
				if x is SpawnProjectilesEffect:
					return maxi(x.count, 1)
	return NECRO_SWIRL_BASE_BONES


## Split a bone count into sheet rows (row 0 = 3 bones, row 1 = 2, row 2 = 1). Greedy on the densest
## row, so every count lands exactly: 4 → [3,1], 5 → [3,2], 6 → [3,3].
func _bone_swirl_rings(count: int) -> Array[int]:
	var rows: Array[int] = []
	var left: int = maxi(count, 1)
	while left > 0 and rows.size() < NECRO_SWIRL_MAX_RINGS:
		var take: int = mini(left, 3)
		rows.append(3 - take)
		left -= take
	return rows


## Second beat: the risen bones settle into their orbit around the Shade. One sprite per ring, each
## started on a different frame so the rings sit at different angles instead of stacking — an orbit
## frame is a 45° step, so two rings land 180° apart and read as one evenly-spaced set of 6.
func _begin_bone_swirl_orbit() -> void:
	_swirl_rise_fx = null   ## the rise freed itself on animation_finished
	var ring_count: int = maxi(_swirl_rings.size(), 1)
	for i in _swirl_rings.size():
		var fx: AnimatedSprite2D = _spawn_pack_fx(NECRO_SWIRL_SHEET, global_position, 64,
				_swirl_rings[i], NECRO_SWIRL_FPS, true, 1, true, NECRO_SWIRL_ORBIT_LIFE,
				0, -1, NECRO_SWIRL_ORBIT_FADE)
		if fx == null:
			continue
		fx.frame = (i * 8) / ring_count
		_swirl_orbit_fx.append(fx)


## Tear down whatever beat of the swirl is currently on the Shade, plus any pending hand-off.
func _clear_bone_swirl_fx() -> void:
	if _swirl_chain_tween and _swirl_chain_tween.is_valid():
		_swirl_chain_tween.kill()
	_swirl_chain_tween = null
	if is_instance_valid(_swirl_rise_fx):
		_swirl_rise_fx.queue_free()
	_swirl_rise_fx = null
	for fx in _swirl_orbit_fx:
		if is_instance_valid(fx):
			fx.queue_free()
	_swirl_orbit_fx.clear()


## Corpse-rise (Necromancer summons): the ground cracks and the dead claw up at each spawn point.
## `champion` picks the Skeletal-Champion emerge (Rise Corpse Q) vs the generic corpse (Bone Legion E).
## Both 64px; the ground layer renders below bodies. Nudged up so the effect's feet sit near `at`.
func _spawn_corpse_ground(at: Vector2) -> void:
	## The floor scar under a rising skeleton — a decoupled ground decal (z=-1). It's MEANT to stay
	## put after the skeleton walks off. The rising skeleton itself is now the SkeletalChampion's own
	## "spawn" state (welded to the entity), so there's no body VFX to leave behind. 32px, row 0.
	## 18fps matches the "rise_corpse" cast body (characters.gd) — the scar and the summon that opens
	## it are the same 18-frame count from the same pack folder, so they must run at the same rate.
	_spawn_pack_fx(NECRO_RISE_GROUND_SHEET, at + Vector2(0, 2), 32, 0, 18.0, false, -1)


## Plane Shift (Necromancer dash): the directional dematerialize/rematerialize burst. 4 facing rows
## (32px) — plays the row matching the Shade's current facing at each end of the blink.
func _spawn_planeshift_burst(sheet: String, at: Vector2) -> void:
	var rows := {"down_right": 0, "down_left": 1, "up_right": 2, "up_left": 3}
	## Diagonal-only sheet — resolve through the shared X split so a cardinal facing (aiming
	## straight up/left) picks its real row instead of silently falling to row 0.
	var row: int = int(rows.get(CharacterSpriteFactory.diagonal_for_vector(_aim_dir), 0))
	_spawn_pack_fx(sheet, at, 32, row, 24.0, false, 1)


func _spawn_oneshot_fx(sheet_path: String, at: Vector2, fps: float) -> void:
	if not ResourceLoader.exists(sheet_path):
		return
	var tex: Texture2D = load(sheet_path)
	var fx := AnimatedSprite2D.new()
	var sf := SpriteFrames.new()
	sf.clear_all()
	sf.add_animation(&"play")
	sf.set_animation_loop(&"play", false)
	sf.set_animation_speed(&"play", fps)
	for i in range(int(tex.get_width() / 32.0)):
		var cell := AtlasTexture.new()
		cell.atlas = tex
		cell.region = Rect2(i * 32, 0, 32, 32)
		cell.filter_clip = true
		sf.add_frame(&"play", cell)
	fx.sprite_frames = sf
	fx.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	fx.z_index = 1
	get_tree().current_scene.add_child(fx)
	fx.global_position = at
	fx.play(&"play")
	fx.animation_finished.connect(fx.queue_free)


## Storm Call (Spark E): every live enemy on the field takes a two-bolt lightning strike
## (Aura_Electric row 0 dropped over them) + a Lightning chunk; the caster crackles with an
## electric pulse. Screen-wide — the long cooldown is the balance.
func _cast_storm_call(ability) -> void:
	_storm_strike(ability)
	## ROLLING FRONT: the storm comes back over the field. Scheduled rather than looped so the
	## waves are spread in TIME - see STORM_WAVE_GAP.
	var extra: int = int(round(get_stat("storm_waves")))
	for w in range(1, extra + 1):
		get_tree().create_timer(STORM_WAVE_GAP * float(w)).timeout.connect(
				_storm_strike.bind(ability))
	## EYE OF THE STORM: after the waves, the sky keeps picking targets on its own.
	var linger: float = get_stat("storm_linger")
	if linger > 0.0:
		_storm_linger_left = STORM_WAVE_GAP * float(extra) + linger
		_storm_linger_gap = 0.0
		_storm_linger_ability = ability


## One field-wide strike. Split out of _cast_storm_call so ROLLING FRONT's extra waves and EYE OF
## THE STORM's afterglow are literally the same strike, not a reimplementation of it.
func _storm_strike(ability) -> void:
	if not is_alive:
		return
	var chunk: float = _storm_chunk()
	for en in _nearby_enemies(STORM_CALL_RANGE):
		_storm_bolt(en, chunk, ability)
	_spawn_oneshot_fx(BURST_ELECTRIC_SHEET, global_position, 15.0)
	_spawn_shockwave_ring(64.0, Color(0.55, 0.8, 1.0, 0.95))


## RISING STORM adds to the multiplier rather than scaling it, so the card states a number.
func _storm_chunk() -> float:
	return _weapon_data.get("damage", 42.0) * (STORM_CALL_DAMAGE_MULT + get_stat("storm_damage"))


func _storm_bolt(en: Node2D, chunk: float, ability) -> void:
	if not is_instance_valid(en) or not en.is_alive:
		return
	_spawn_oneshot_fx(AURA_ELECTRIC_SHEET, en.global_position + Vector2(0.0, -8.0), 14.0)
	var hit := DealDamageEffect.new()
	hit.damage_type = "Lightning"
	hit.base_damage = chunk
	EffectDispatcher.execute_effects([hit], self, [en], ability, combat_manager)


## EYE OF THE STORM: one bolt, one random enemy, every STORM_LINGER_GAP, until the afterglow runs
## out. Single-target rather than field-wide on purpose - a field-wide strike three times a second
## is the whole ability again, and the read we want is "the storm has not finished with you yet".
func _tick_storm_linger(delta: float) -> void:
	if _storm_linger_left <= 0.0:
		return
	_storm_linger_left -= delta
	_storm_linger_gap -= delta
	if _storm_linger_gap > 0.0:
		return
	_storm_linger_gap = STORM_LINGER_GAP
	var near: Array = _nearby_enemies(STORM_CALL_RANGE)
	if near.is_empty():
		return
	_storm_bolt(near[randi() % near.size()], _storm_chunk(), _storm_linger_ability)


## BLADE STORM FOCUS (Whisper): crit that exists only while the storm is held.
##
## Maintained as a tagged ModifierDefinition added and removed on the channel's edges rather than
## folded into crit_chance permanently, because "while you hold it" is the whole pick - her class
## mods (HONED EDGE, DEEP CUT, SHADOWKILL) already sell crit you carry everywhere.
##
## Keyed on the runner's held-channel state, not the animation name: blades plays in the light and
## heavy graphs too, and only the channel is a hold (the same discriminator _is_whirling uses).
const STORM_CRIT_SOURCE: String = "blade_storm_focus"
var _storm_crit_on: bool = false
func _tick_blade_storm_crit() -> void:
	var want: float = get_stat("storm_crit")
	var holding: bool = false
	if want > 0.0 and choreography_runner != null and choreography_runner.is_running() \
			and choreography_runner.get_ability() == _combo_channel:
		holding = choreography_runner.current_phase_is_held_channel()
	if holding == _storm_crit_on:
		return
	_storm_crit_on = holding
	if holding:
		var m := ModifierDefinition.new()
		m.target_tag = "crit_chance"
		m.operation = "add"
		m.value = want
		m.source_name = STORM_CRIT_SOURCE
		modifier_component.add_modifier(m)
	else:
		modifier_component.remove_modifiers_by_source(STORM_CRIT_SOURCE)


## SHARDSTORM: the Frost Burst shard ring stops being decoration.
##
## Centred on the player via the ordinary AoE path (the aura is a CHILD of the body, so "target =
## self" is the true anchor here - unlike the blink nova below, which is anchored on a place the
## player has already left). The dispatcher skips `target` itself when collecting victims, so the
## Spark is never caught by his own shards.
func _tick_ice_aura_bite(delta: float) -> void:
	var frac: float = get_stat("ice_aura_damage")
	if frac <= 0.0 or _ice_aura == null or not _ice_aura.visible or _ice_aura_timer <= 0.0:
		return
	_ice_bite_gap -= delta
	if _ice_bite_gap > 0.0:
		return
	_ice_bite_gap = ICE_AURA_BITE_GAP
	var bite := AreaDamageEffect.new()
	bite.damage_type = "Ice"
	bite.base_damage = get_stat("damage") * frac
	bite.aoe_radius = ICE_AURA_RADIUS * _melee_range()
	EffectDispatcher.execute_effects([bite], self, [self], null, combat_manager)


## FLASHPOINT: the blink leaves a detonation behind at the point of departure.
##
## Queried here rather than dispatched as an AreaDamageEffect for the reason HolyHammer._detonate
## records: the dispatcher anchors an AoE on a target ENTITY and centres it on that entity's
## position, and this blast is anchored on a PLACE the Spark is no longer standing in. Damage
## still runs through DamageCalculator with the Spark as attacker, so crit and resists apply.
func _blink_nova(at: Vector2) -> void:
	var frac: float = get_stat("blink_nova")
	if frac <= 0.0 or combat_manager == null or combat_manager.spatial_grid == null:
		return
	_spawn_oneshot_fx(BURST_FIRE_SHEET, at, 15.0)
	spawn_shockwave_at(at, BLINK_NOVA_RADIUS, Color(1.0, 0.60, 0.20, 0.95))
	var dmg: float = get_stat("damage") * frac
	var dtype: String = ChainFactory._damage_type(_weapon_data)
	for body in combat_manager.spatial_grid.get_nearby_in_range(
			at, 1 if int(faction) == 0 else 0, BLINK_NOVA_RADIUS * BLINK_NOVA_RADIUS):
		if not is_instance_valid(body) or not body.is_alive:
			continue
		var hit := DamageCalculator.calculate_raw_hit(self, body, dmg, dtype)
		if not hit.is_dodged:
			body.take_damage(hit)


## Frost Burst (Spark Q): the Burst_Ice pop, then the lingering ice-shard aura. The nova's
## damage + chill ride the skill's own effects (choreo_fire_effects), not this hook.
func _cast_ice_burst() -> void:
	_spawn_oneshot_fx(BURST_ICE_SHEET, global_position, 15.0)
	_show_ice_aura()


## The ice-shard aura (Ben's frame plan): the Aura_Ice sheet counted as ONE flat row-major
## sequence over its 8×3 grid — the shards pop in and shimmer over frames 7-16 (looped for
## ICE_AURA_TIME), then frames 17-24 play once as the shards deteriorate. A child of the player,
## so it tracks the Spark.
func _show_ice_aura() -> void:
	if _ice_aura == null:
		if not ResourceLoader.exists(AURA_ICE_SHEET):
			return
		var tex: Texture2D = load(AURA_ICE_SHEET)
		if tex == null:
			return
		var cols: int = int(tex.get_width() / 32.0)   ## 8 across; the sheet wraps to the next row
		var frames := SpriteFrames.new()
		frames.clear_all()
		## Flat cell indices (0-based) = Ben's 1-based frames minus one:
		##   loop = frames 7-16  → cells 6..15   ·   deteriorate = frames 17-24 → cells 16..23
		_add_ice_aura_anim(frames, tex, &"loop", 6, 15, cols, true)
		_add_ice_aura_anim(frames, tex, &"end", 16, 23, cols, false)
		_ice_aura = AnimatedSprite2D.new()
		_ice_aura.name = "IceAura"
		_ice_aura.centered = true
		_ice_aura.z_index = 2
		_ice_aura.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		add_child(_ice_aura)
		_ice_aura.animation_finished.connect(_on_ice_aura_finished)
	_ice_aura.visible = true
	_ice_aura.play(&"loop")
	_ice_aura_timer = ICE_AURA_TIME


## Slice a FLAT (row-major) cell range [flat_first..flat_last] out of the Aura grid into one
## animation — so a range can span across the sheet's rows, matching how Ben counts the frames.
func _add_ice_aura_anim(frames: SpriteFrames, tex: Texture2D, anim: StringName,
		flat_first: int, flat_last: int, cols: int, loops: bool) -> void:
	frames.add_animation(anim)
	frames.set_animation_loop(anim, loops)
	frames.set_animation_speed(anim, 12.0)
	for flat in range(flat_first, flat_last + 1):
		var col: int = flat % cols
		var row: int = int(flat / float(cols))
		var cell := AtlasTexture.new()
		cell.atlas = tex
		cell.region = Rect2(col * 32, row * 32, 32, 32)
		cell.filter_clip = true
		frames.add_frame(anim, cell)


func _on_ice_aura_finished() -> void:
	## The deteriorate ("end") pass finished → drop the aura.
	if _ice_aura and _ice_aura.animation == &"end":
		_ice_aura.visible = false


func _show_vamp_fx() -> void:
	## Floating_Blood loops above the Cursed while Vampirize channels.
	if _vamp_fx == null:
		_vamp_fx = AnimatedSprite2D.new()
		_vamp_fx.name = "VampFx"
		_vamp_fx.z_index = 1
		_vamp_fx.position = Vector2(0.0, -18.0)
		_vamp_fx.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		var sf := SpriteFrames.new()
		sf.clear_all()
		var tex: Texture2D = load(FLOATING_BLOOD_SHEET)
		if tex:
			sf.add_animation(&"float")
			sf.set_animation_loop(&"float", true)
			sf.set_animation_speed(&"float", 10.0)
			for i in range(int(tex.get_width() / 32.0)):
				var cell := AtlasTexture.new()
				cell.atlas = tex
				cell.region = Rect2(i * 32, 0, 32, 32)
				cell.filter_clip = true
				sf.add_frame(&"float", cell)
		_vamp_fx.sprite_frames = sf
		add_child(_vamp_fx)
	_vamp_fx.visible = true
	if not _vamp_fx.is_playing():
		_vamp_fx.play(&"float")


var _hammer_angle_cycle: float = 0.0     ## fan angle for successive per-press hammers

func _spawn_holy_hammers(reach: float) -> void:
	## One blessed hammer per throw (Ben's redesign 2026-07-19): each RMB press in the Hammer
	## phase launches a single HolyHammer on its own outward spiral. The start angle cycles a
	## golden-angle step per press so mashed hammers fan around the Warden instead of stacking.
	## Max spiral radius scales with melee_range; damage reads the live damage stat per hammer.
	var dtype: String = ChainFactory._damage_type(_weapon_data)
	## HAMMERDIN and its capstones (2026-09-06) add hammers to the throw. The angle cycle already
	## advances by a golden-angle step per hammer, so a throw of five fans out on its own with no
	## extra spacing logic — the same mechanism that stopped mashed single hammers from stacking.
	var count: int = 1 + int(round(get_stat("hammer_count")))
	var dmg_mult: float = HolyHammer.BASE_DAMAGE_MULT * (1.0 + get_stat("hammer_damage"))
	var burst: float = get_stat("hammer_burst")
	for _i in range(count):
		var hammer := HolyHammer.new()
		hammer.player_ref = self
		hammer.damage_type = dtype
		hammer.damage_mult = dmg_mult
		## WRATH OF HEAVEN. Passed as the detonation's damage fraction rather than a bool so the
		## number lives with the pick; holy_hammer.gd treats <= 0 as "off".
		hammer.burst_on_expire = burst
		hammer.start_angle = _hammer_angle_cycle
		## Reach still widens the spiral, but only up to 1.5x. Because the spiral IS the hammer's
		## clock (see holy_hammer.gd), letting a fully Reach-modded Warden multiply this by the 2.0
		## cap gave an 8.5s hammer orbiting 300px out — most of a 640x360 screen away from the fight
		## he is in. 1.5x tops out at 225px / ~6.3s, still a reward for stacking Reach.
		hammer.max_radius = 150.0 * minf(reach, 1.5)
		## Class mods (both kit_flag — see _hammer_bound_spiral's declaration for why they can't be
		## phase ops). BOUND SPIRAL re-anchors the spiral on the Warden every frame; SHATTERING
		## HAMMERS arms the first-connect splinter shed.
		hammer.follow_player = _hammer_bound_spiral
		if _hammer_splinters:
			hammer.splits = HolyHammer.SPLIT_COUNT
		get_tree().current_scene.add_child(hammer)
		_hammer_angle_cycle = fmod(_hammer_angle_cycle + TAU * 0.382, TAU)


# --- Blood Eruption pools (Blood Mage E) ---
## Active pools tracked host-side: any enemy dying inside one feeds the Cursed. Entries:
## { "pos": Vector2, "r_sq": float, "until": float (_game_time seconds) }.
const BLOOD_POOL_HEAL_FRAC: float = 0.03
var _blood_pools: Array[Dictionary] = []


func _register_blood_pool(pos: Vector2, radius: float, duration: float) -> void:
	_blood_pools.append({
		"pos": pos, "r_sq": radius * radius,
		"until": _game_time + duration,
	})


func _on_any_entity_death(entity) -> void:
	## Blood-pool feed: 3% max HP per enemy that dies inside an active pool.
	if _blood_pools.is_empty() or not is_alive:
		return
	if not (entity is Node2D) or entity == self or entity.get("faction") != 1:
		return
	var now: float = _game_time
	var fed: bool = false
	var live_pools: Array[Dictionary] = []
	for pool in _blood_pools:
		if now > pool.until:
			continue   ## expired — prune
		live_pools.append(pool)
		if not fed and entity.global_position.distance_squared_to(pool.pos) <= pool.r_sq:
			fed = true
			## BLOODLETTING adds to the fraction, so the card states a number: 3% -> 6% -> 9%.
			var frac: float = BLOOD_POOL_HEAL_FRAC + get_stat("pool_heal")
			health.apply_healing(health.max_hp * frac)
			EventBus.on_heal.emit(self, self, health.max_hp * frac)
			_spawn_drain_wisp(entity.global_position)
	_blood_pools = live_pools


## Reckoning burst: everything the dome soaked goes back out as an AoE around the Warden.
func _detonate_reckoning() -> void:
	var stored: float = _dome_absorbed
	_dome_absorbed = 0.0
	var reach: float = _melee_range()
	var burst := AreaDamageEffect.new()
	burst.damage_type = ChainFactory._damage_type(_weapon_data)
	## JUDGEMENT adds to the multiplier rather than scaling it, so the pick is the sentence on the
	## card: x1.5 -> x2.25 -> x3.0.
	burst.base_damage = stored * (DOME_REFLECT_MULT + get_stat("reckoning_reflect"))
	burst.aoe_radius = DOME_BURST_RADIUS * reach
	EffectDispatcher.execute_effects([burst], self, [self], _combo_channel, combat_manager)
	_spawn_shockwave_ring(DOME_BURST_RADIUS * reach, Color(1.0, 0.85, 0.25, 0.95))
	## Judgement pop on the Warden himself.
	if sprite:
		sprite.self_modulate = Color(1.6, 1.5, 1.0, 1.0)
		var t := create_tween()
		t.tween_property(sprite, "self_modulate", Color.WHITE, 0.25)


## Absorb feedback: quick gold blink each time the dome drinks a hit.
func _dome_flash() -> void:
	if sprite == null:
		return
	sprite.self_modulate = Color(1.5, 1.35, 0.8, 1.0)
	var t := create_tween()
	t.tween_property(sprite, "self_modulate", Color.WHITE, 0.12)


## Warden Aegis Shield (Q): raise a standing absorb pool = ABSORB_SHIELD_FRAC of max HP and
## turn on the persistent DomeCycle bubble. It stays until the pool is spent (no timer);
## re-casting re-tops the pool.
func _grant_absorb_shield() -> void:
	## UNBREAKABLE OATH widens the pool. Added to the fraction for the same reason JUDGEMENT is
	## added to the reflect multiplier — 25% -> 40% -> 55% of max HP is a number you can state.
	_absorb_shield = health.max_hp * (ABSORB_SHIELD_FRAC + get_stat("aegis_bonus"))
	_ensure_shield_bubble()
	if _shield_bubble:
		_shield_bubble.visible = true
		_shield_bubble.play(&"bubble")
	_spawn_shockwave_ring(30.0, Color(0.45, 0.75, 1.0, 0.9))


func _end_absorb_shield() -> void:
	_absorb_shield = 0.0
	if _shield_bubble:
		_shield_bubble.visible = false
	if status_effect_component and status_effect_component.has_status("aegis_shield"):
		status_effect_component.force_remove_status("aegis_shield", self)


## Lazily build the looping DomeCycle bubble sprite (a child, so it tracks the Warden). Kept at
## z_index 2 so it reads as a dome OVER the body.
func _ensure_shield_bubble() -> void:
	if _shield_bubble != null:
		return
	if not ResourceLoader.exists(DOME_CYCLE_SHEET):
		return
	var tex: Texture2D = load(DOME_CYCLE_SHEET)
	if tex == null:
		return
	var frames := SpriteFrames.new()
	frames.clear_all()
	frames.add_animation(&"bubble")
	frames.set_animation_loop(&"bubble", true)
	frames.set_animation_speed(&"bubble", 12.0)
	var cols: int = int(tex.get_width() / 32.0)
	for i in range(cols):
		var cell := AtlasTexture.new()
		cell.atlas = tex
		cell.region = Rect2(i * 32, 0, 32, 32)
		cell.filter_clip = true
		frames.add_frame(&"bubble", cell)
	_shield_bubble = AnimatedSprite2D.new()
	_shield_bubble.name = "ShieldBubble"
	_shield_bubble.sprite_frames = frames   ## <- was dropped: the sheet was sliced, then thrown away,
											## so play("bubble") hit null frames and NOTHING drew
											## ("There is no animation with name 'bubble'").
	_shield_bubble.centered = true
	_shield_bubble.z_index = 2
	_shield_bubble.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_shield_bubble.visible = false
	add_child(_shield_bubble)


## Source art for the shockwave pop. Electric_Expansive_Shock is 56×56 over 26 frames — a ring
## that genuinely expands, unlike a scaled circle — and it tints cleanly to gold/green/blue for
## the non-electric callers (Reckoning, Second Wind, Aegis, Taunt).
const SHOCKWAVE_SHEET: String = SPELLFX_DIR + "Electric/Tileable_Effect/Premade_Spell_Effects/Electric_Expansive_Shock.png"
const SHOCKWAVE_CELL: int = 56
const SHOCKWAVE_FRAMES: int = 26
## The rate is the INPUT and the duration falls out of it — not the other way round.
##
## This used to be `SHOCKWAVE_TIME = 0.45` with the fps computed as FRAMES / TIME, i.e. 57.8fps
## against a sheet authored at 100ms/frame. That 0.45s was inherited from the Line2D tween below,
## which predates the art: when the pack's expanding-shock sheet was dropped in, it was squeezed
## into the number the tween already had. 26 frames of a genuine expansion in 0.45s is ~1 sheet
## frame per rendered frame at 60Hz — it never read as an expansion, and any dropped frame skipped
## sheet frames outright. Same failure as the Brimstone sigil (see BRIMSTONE_SIGIL_FPS).
##
## 26fps is 2.6× the authored rate, the top of the house band the rest of the game sits in
## (1.5-2.6×), so the ring now genuinely expands. It is a swell rather than a pop — Ben's call,
## 2026-07-31. Shared by Reckoning, Second Wind, Aegis and Taunt.
const SHOCKWAVE_FPS: float = 26.0
const SHOCKWAVE_TIME: float = float(SHOCKWAVE_FRAMES) / SHOCKWAVE_FPS   ## 1.00s


func _spawn_shockwave_ring(radius: float, color: Color = Color(1.0, 0.55, 0.10, 0.9)) -> void:
	## Centred on the player. Thin wrapper over spawn_shockwave_at so the dozen existing call
	## sites keep their exact behaviour.
	spawn_shockwave_at(global_position, radius, color)


## Same ring at an ARBITRARY position, public so EffectDispatcher can draw an AreaDamageEffect
## that opts into vfx_shockwave. Public and position-taking for one reason: an AoE is not always
## centred on its source — Volatile Remains detonates the CORPSE while the player is the source —
## so the caller has to say where.
func spawn_shockwave_at(at: Vector2, radius: float,
		color: Color = Color(1.0, 0.55, 0.10, 0.9)) -> void:
	## Expanding ring that rings out to the hit-zone edge, then fades.
	## Orange by default (Taunt/impact zones); green = heals, gold = Reckoning.
	## Prefers the pack's real expanding-shock sheet; the Line2D below is the fallback when the
	## sheet is missing, and still runs UNDER the sprite as a bright leading edge.
	var burst: AnimatedSprite2D = _spawn_pack_fx(SHOCKWAVE_SHEET, at,
			SHOCKWAVE_CELL, 0, SHOCKWAVE_FPS, false, 1)
	if burst:
		## The sheet's shock fills its 56px cell, so its native radius is half that.
		var s: float = radius / (float(SHOCKWAVE_CELL) * 0.5)
		burst.scale = Vector2(s, s)
		burst.modulate = Color(color.r, color.g, color.b, 1.0)

	var ring := Line2D.new()
	ring.width = 3.0
	ring.default_color = color
	ring.closed = true
	var pts := PackedVector2Array()
	for i in 28:
		var a: float = TAU * float(i) / 28.0
		pts.append(Vector2(cos(a), sin(a)) * radius)
	ring.points = pts
	ring.top_level = true
	ring.z_index = 1
	get_tree().current_scene.add_child(ring)
	ring.global_position = at
	ring.scale = Vector2(0.15, 0.15)
	## Bound to SHOCKWAVE_TIME, not a literal: this edge is drawn UNDER the sprite ring and has to
	## expand with it. Left at its old 0.45s it would finish half a second early and the sheet's
	## ring would carry on expanding past a "leading" edge that had already gone.
	var t := ring.create_tween()
	t.set_parallel(true)
	t.tween_property(ring, "scale", Vector2.ONE, SHOCKWAVE_TIME)
	t.tween_property(ring, "modulate:a", 0.0, SHOCKWAVE_TIME)
	t.chain().tween_callback(ring.queue_free)


## Spam cap (Ben, playtest 2026-07-19: bolts fired at raw click speed, ~13/s). Chain tap-advances
## can't come faster than this base cadence; attack_speed picks/mods tighten it, so machine-gun
## casting is EARNED, not free. Held/release branches (channels, Whirlwind exit) are unaffected.
const MIN_TAP_CADENCE: float = 0.22


func choreo_min_advance_time(phase: ChoreographyPhase) -> float:
	## Two brakes, whichever is slower:
	##  • the flat spam cadence above (attack_speed tightens it), and
	##  • the node's own `cancel_open` frame, if its anim declares one.
	## The cadence alone was tuned against True Heroes bodies (4-7 frames, ~0.2s), which finish
	## BEFORE the 0.22s gate opens. The True Villains packs draw 10-15 frame bodies, so mashing cut
	## them at ~a third — the Demonologist's Hellfire reached frame 5 of 15 and its fire never drew
	## at all (Ben, 2026-07-26: "looks like the demonologist is twitching"). `cancel_open` is the
	## per-anim commitment point: presses still buffer, so a queued tap fires the instant it opens.
	##
	## NOT divided by attack_speed — the sprite plays at its authored fps regardless of the stat
	## (only telegraph_speed_scale touches speed_scale), so the anim is a real floor: you cannot
	## cancel out of frames that haven't been drawn yet.
	var base: float = MIN_TAP_CADENCE / maxf(get_stat("attack_speed"), 0.25)
	if phase == null or phase.animation == "":
		return base
	var open_frame: int = int(CharacterSpriteFactory.get_anim_meta(
			ProgressionManager.selected_character, phase.animation).get("cancel_open", -1))
	if open_frame < 0:
		return base
	var fps: float = _anim_fps(phase.animation)
	if fps <= 0.0:
		return base
	return maxf(base, float(open_frame) / fps)


## Playback fps of an anim as actually sliced (the facing variant carries the same speed as the
## base, and the Animation Lab's fps override is already baked into the SpriteFrames).
func _anim_fps(anim: String) -> float:
	if sprite == null or sprite.sprite_frames == null:
		return 0.0
	var variant := StringName("%s_%s" % [anim, _facing])
	if sprite.sprite_frames.has_animation(variant):
		return sprite.sprite_frames.get_animation_speed(variant)
	var base_sn := StringName(anim)
	if sprite.sprite_frames.has_animation(base_sn):
		return sprite.sprite_frames.get_animation_speed(base_sn)
	return 0.0


## Runner hook: the hit frame for the row that's about to play. Ben can pin a different impact
## frame per FACING in the Animation Lab (a swing's contact moment genuinely lands on a
## different frame in some packs' rows); -1 from the lookup means "keep what the kit authored".
func choreo_hit_frame(phase: ChoreographyPhase) -> int:
	if phase.animation == "":
		return phase.hit_frame
	var pinned: int = CharacterSpriteFactory.get_hit_frame(
			ProgressionManager.selected_character, phase.animation, _facing)
	return pinned if pinned >= 0 else phase.hit_frame


func choreo_execute_displacement(disp, targets: Array) -> void:
	if combat_manager and combat_manager.get("displacement_system"):
		combat_manager.displacement_system.execute(self, _combo_ability, disp, targets)


func choreo_evaluate_condition(condition: Resource, phase: ChoreographyPhase) -> bool:
	## Input-driven branch conditions (the combo's vocabulary). HP/count conditions could be added
	## here too, but the player's combos don't use them yet.
	if _combat_input == null:
		return false
	if condition is ConditionInputHeld:
		var held: bool = _combat_input.held_for(condition.action) >= condition.min_duration
		return held != condition.negate   ## negate → pass on release (channel exit)
	if condition is ConditionInputBuffered:
		var window: float = condition.within_window
		if window <= 0.0:
			window = phase.wait_duration   ## default to the phase's cancel window
		if _combat_input.was_buffered(condition.action, window):
			## Consume so a single tap can't satisfy a later node's window too.
			_combat_input.consume(condition.action)
			return true
		return false
	return false


func choreo_set_flags(untargetable: bool, invulnerable: bool) -> void:
	is_untargetable = untargetable
	if invulnerable:
		## Tell the player they are protected. set_invulnerable had no visual at all until
		## 2026-08-26 — the flag was authored on boss phases where the ENEMY being immune needs no
		## player-facing readout, but the Fighter's UNBROKEN puts it on the player, where "am I
		## actually safe right now" is the whole question the pick answers.
		##
		## Fires only on the rising edge: choreo_set_flags runs on every phase entry, and a
		## multi-phase invulnerable stretch should read as one continuous state, not a flash per
		## phase. is_invulnerable is cleared in choreo_on_end.
		if not is_invulnerable and sprite:
			sprite.self_modulate = Color(1.5, 1.6, 2.0, 1.0)
			var inv_t := create_tween()
			inv_t.tween_property(sprite, "self_modulate", Color.WHITE, 0.30)
			spawn_shockwave_at(global_position, 34.0, Color(0.62, 0.80, 1.0, 0.85))
		is_invulnerable = true


func choreo_on_start(ability: AbilityDefinition) -> void:
	## Keep walk/idle from clobbering combo anims; mark attacking for the engine.
	_attack_anim_active = true
	_damage_anim_active = false
	is_attacking = true
	_combo_step_depth = 0
	_combo_last_hit_phase = -1
	_active_choreo_id = ability.ability_id if ability else ""
	if _active_choreo_id == "paladin_dome":
		_dome_absorbed = 0.0   ## fresh Reckoning pool each channel
	## Quiver Swap (Ranger E): the stance flips the instant the ability starts, NOT on a hit frame.
	## A stance that could be eaten by an interrupted body would desync the HUD from what the
	## arrows actually do — the cloak flourish is cosmetic and the swap must not depend on it.
	if _active_choreo_id == "ranger_quiver_swap":
		_cycle_quiver()


func choreo_on_finisher_hit() -> void:
	EventBus.on_finisher_hit.emit(self)
	if _has_berserkers_cadence_keystone:
		var now: float = _game_time
		if now - _berserkers_cadence_last_trigger >= 3.0:
			_berserkers_cadence_last_trigger = now
			status_effect_component.apply_status(PassiveTreeFactory.frenzy_status, self, 1)


func choreo_on_phase_hit(phase: ChoreographyPhase, phase_index: int, ability: AbilityDefinition) -> void:
	## Combo cadence feedback (docs/combo_feedback_spec.md). Fires at the hit frame — the exact
	## moment the cancel window opens (tick() gates branch-advance on _hit_fired). A repeated
	## phase index is a channel self-loop tick (Whirlwind re-entering itself): a hold, not a tap,
	## so it stays off the ladder and pulse.
	if phase_index == _combo_last_hit_phase:
		return
	_combo_last_hit_phase = phase_index
	## Pile Driver: this phase carries no effects at all — the grab IS its hit. Fires on the
	## frame the Ravager closes his hands (SkillFactory pins it to the pack's crouch frame).
	if phase.animation == "hoist":
		_grab_pile()
	## Pitch ladder (mechanism A) — light chain only per Ben's redline; the finisher node is the
	## ladder's natural top note, no extra accent (its hitstop + shake are the accent).
	if ability == _combo_ability:
		_combo_step_depth += 1
		EventBus.on_combo_step.emit(self, _combo_step_depth, phase.is_finisher)
	## Heavy swing SFX rides the SWING, not the damage — same reasoning as the light chain's
	## ladder above. AudioManager used to play it from on_hit_dealt, which is correct only for a
	## melee heavy (swing and damage coincide); for a PROJECTILE heavy the damage lands at the
	## bolt's impact, so a melee whoosh fired there arrived a beat late and on top of the impact
	## sound — audible as a double hit (Ben, The Devout's RMB tap, 2026-07-26). Firing it here
	## also makes a whiffed heavy audible, which the on-hit path never did.
	elif ability == _combo_heavy:
		AudioManager.play("sfx_swing_heavy", global_position)
	## Cancel-window pulse (mechanism C) — only when a next press can actually chain.
	if not phase.branches.is_empty():
		_combo_window_pulse()


func choreo_on_phase_recovery(phase: ChoreographyPhase) -> void:
	## The swing is fully drawn and its hit has landed, but the cancel window is still open. Release
	## ONLY the animation: walk/idle resumes so the player moves out of the swing like a person
	## instead of sliding around frozen in the end-of-swing pose for the rest of the window.
	## Everything mechanical stays exactly as it was — is_attacking, the untargetable/invulnerable
	## flags, the phase timer and every branch are untouched, so the chain still chains. The next
	## node takes the body back in choreo_on_phase_anim().
	##
	## A phase may name a locomotion SET to recover into (recovery_locomotion): the Pile Driver's
	## hoist recovers into "carry", so he walks the six-second hold with the pile still overhead
	## (carry_walk/carry_idle) rather than dropping his arms through a stack of goblins. If the
	## character's frames don't carry that set, keep the body frozen on its last frame instead —
	## the pre-carry-sheet behaviour, and better than a bare-armed walk under a floating pile.
	var prefix: String = phase.recovery_locomotion
	if prefix != "" and (sprite == null or sprite.sprite_frames == null \
			or not sprite.sprite_frames.has_animation(prefix + "_idle")):
		return
	_locomotion_prefix = prefix
	_attack_anim_active = false


func choreo_on_chain_timeout(_phase: ChoreographyPhase) -> void:
	## Chain ended by letting the window lapse — not dash/hurt/stun (interrupt) and not a
	## finisher completing. The "exhale" (mechanism E); depth < 2 never established a cadence.
	if _combo_step_depth >= 2:
		EventBus.on_combo_dropped.emit(self, _combo_step_depth)
	## Pile Driver: six seconds up and no second press. His grip goes; choreo_on_end drops them.


## Depth ramp for the cancel-window pulse. Flat 1.35 white until 2026-08-19, which meant the
## body looked IDENTICAL on step 1 and step 5 — chain depth's only output channel in the entire
## game was AudioManager's pitch ladder, so with SFX down the mechanic the game is built around
## was invisible. Brightness climbs and the tint warms toward gold as the chain deepens.
## Ceiling is deliberate: past ~2.0 the sprite blows out to a featureless white blob and depth
## stops reading at all, which is the failure this ramp exists to fix.
const COMBO_PULSE_BASE: float = 1.25
const COMBO_PULSE_STEP: float = 0.14
const COMBO_PULSE_MAX: float = 1.95
const COMBO_PULSE_WARMTH_MAX: float = 0.30

func _combo_window_pulse() -> void:
	## One brightening tick on the body sprite: "press now and it chains." Rides self_modulate
	## so it composes with (never fights) the damage hit-flash on modulate.
	if _combo_pulse_tween and _combo_pulse_tween.is_valid():
		_combo_pulse_tween.kill()
	var steps: float = float(maxi(_combo_step_depth - 1, 0))
	var gain: float = minf(COMBO_PULSE_BASE + COMBO_PULSE_STEP * steps, COMBO_PULSE_MAX)
	## Warmth drains blue fastest and green half as fast, so the ramp runs white -> amber -> gold
	## rather than white -> yellow -> green.
	var warmth: float = minf(steps * 0.06, COMBO_PULSE_WARMTH_MAX)
	sprite.self_modulate = Color(gain, gain * (1.0 - warmth * 0.45), gain * (1.0 - warmth), 1.0)
	_combo_pulse_tween = create_tween()
	_combo_pulse_tween.tween_property(sprite, "self_modulate", Color.WHITE, 0.10)


## ── Chain state, for the HUD combo meter ─────────────────────────────────────────────────────
## Both are read live from the graph rather than accumulated by the listener, because a chain can
## end WITHOUT emitting anything a listener could hear: a dash, a hurt reaction or a stun calls
## ChoreographyRunner.interrupt(), which routes to choreo_on_end() and zeroes the depth below.
## Only the timeout case emits on_combo_dropped. Anything counting steps from signals alone would
## therefore stick at the last depth after every interrupted chain.
func get_combo_depth() -> int:
	return _combo_step_depth


## 0.0-1.0 of the current chain node's cancel window still open. Scoped to the LIGHT chain — the
## heavy and the Q/E skills run their own choreographies through the same runner, and their wait
## phases are not chain windows.
## Every enemy an attack damages adds one; a lull of combo_timeout clears it. Taking damage does
## NOT break it (Ben, 2026-08-19) — the meter rewards aggression rather than punishing a mistake
## twice in a game that already takes your haul for it.
##
## The two filters are load-bearing and were carried over verbatim from the HUD version:
##   • source must be self — enemies damaging each other, and anything damaging us, are not our
##     combo;
##   • hit_data.ability must be non-null. Status DoT ticks and ground zones dispatch damage with
##     ability = null, while every real attack carries its AbilityDefinition down through
##     DamageCalculator. Without this a burning pack pumps the counter with no input at all and
##     the timeout can never fire — worst for the Demon, the kit that burns most.
func _on_hit_dealt_combo(source: Node2D, _target: Node2D, hit_data) -> void:
	if source != self or not is_alive:
		return
	if not (hit_data is HitData) or hit_data.ability == null:
		return
	combo_count += 1
	_combo_decay = get_stat("combo_timeout")


func _tick_combo_counter(delta: float) -> void:
	if combo_count <= 0:
		return
	## combo_lock: the counter simply stops decaying. Deliberately NOT implemented as an enormous
	## timeout — a lock has to survive an arbitrarily long lull, and a big number is still a
	## number that runs out at the worst possible moment.
	if get_stat("combo_lock") >= 1.0:
		return
	_combo_decay -= delta
	if _combo_decay <= 0.0:
		combo_count = 0


func get_combo_count() -> int:
	return combo_count


## 0..1 of the combo timeout still remaining; 1.0 while locked so nothing renders it draining.
func get_combo_timeout_ratio() -> float:
	if combo_count <= 0:
		return 0.0
	if get_stat("combo_lock") >= 1.0:
		return 1.0
	var full: float = maxf(get_stat("combo_timeout"), 0.01)
	return clampf(_combo_decay / full, 0.0, 1.0)


func is_combo_locked() -> bool:
	return get_stat("combo_lock") >= 1.0


## Read by ChoreographyRunner on every "wait" phase entry — the one seam that widens the bar.
## True while a HELD light-chain channel is running — Whirlwind, and nothing else in this kit.
##
## current_phase_is_held_channel() is the discriminator rather than the animation name, and that
## is load-bearing: Whirlwind and the ordinary Swirl share anim "swirl" in the same graph, so a
## name test cannot tell them apart. The runner already knows the difference structurally — a
## held channel is a phase that parks on itself behind a held-input branch.
func _is_whirling() -> bool:
	if choreography_runner == null or not choreography_runner.is_running():
		return false
	if choreography_runner.get_ability() != _combo_ability:
		return false
	return choreography_runner.current_phase_is_held_channel()


func combo_window_scale() -> float:
	return maxf(get_stat("combo_window"), 0.05)


func get_combo_window_ratio() -> float:
	if choreography_runner == null or not choreography_runner.is_running():
		return 0.0
	if choreography_runner.get_ability() != _combo_ability:
		return 0.0
	return choreography_runner.get_cancel_window_ratio()


func choreo_on_end() -> void:
	## Reckoning: the dome comes down — everything it soaked goes back out.
	if _active_choreo_id == "paladin_dome" and _dome_absorbed > 0.0:
		_detonate_reckoning()
	## Belt-and-braces with _tick_channel_audio: the poll would clear the bed on the next frame
	## anyway, but ending the graph is the moment the channel is over and it should not outlive
	## it by even one frame. Stopping a bed that isn't playing is a no-op.
	AudioManager.stop_channel_loop()
	_active_choreo_id = ""
	_attack_anim_active = false
	_locomotion_prefix = ""
	is_attacking = false
	is_untargetable = false
	_combo_step_depth = 0
	_combo_last_hit_phase = -1
	if _combo_fx:
		_combo_fx.visible = false
	## Belt-and-braces: the mirror is re-hidden on every phase entry that is not the hold, but a
	## graph that ends straight out of Whirlwind never reaches another entry.
	if _whirl_fx:
		_whirl_fx.visible = false
	if _combo_base:
		_combo_base.visible = false
	if _vamp_fx:
		_vamp_fx.visible = false
	_vamp_hit = false
	## Pile Driver: the single place a carried pile comes down. Covers the hold window lapsing,
	## the graph being interrupted (a hit, a dash, a stun, death) and the throw itself — after a
	## throw _pile is already empty, so this is a no-op rather than a second release.
	if not _pile.is_empty():
		_drop_pile()
	## Drop the channel slow / charge tax if active (no-ops otherwise).
	modifier_component.remove_by_source_prefix("combo_taunt")
	modifier_component.remove_by_source_prefix("combo_charge")
	_charge_start = -1.0
	## Only drop invulnerability if a dash isn't currently granting it.
	if _dash_timer <= 0.0:
		is_invulnerable = false
	if sprite and is_alive and not _is_dying and sprite.sprite_frames \
			and sprite.sprite_frames.has_animation("idle"):
		_play_anim("idle")


# --- Dash ---

func _max_dash_charges() -> int:
	## dash_charges resolves through the modifier system; clamp to int >= 1.
	return maxi(1, int(round(get_stat("dash_charges"))))


func _dash_cooldown_seconds() -> float:
	## Per-charge refill time, resolved through the modifier system. Floored so stacked
	## "Quick Recovery" (-% dash_cooldown) picks can't drive it to <=0, which would
	## leave the refill clock permanently expired and stop charges regenerating.
	return maxf(0.1, get_stat("dash_cooldown"))


func _set_dash_phasing(phasing: bool) -> void:
	## Physically pass through enemy bodies during the dash. The dash i-frames only block
	## damage; without this the player's body still collides INTO enemies (mask bit 2) and
	## enemies collide INTO the player (player layer bit 1), so a dash bumps to a halt on
	## the first body. Toggling both bits lets the dash slip through the crowd.
	## Walls still stop the dash: they have a bit of their own (LdtkLoader.WALL_COLLISION_LAYER).
	set_collision_mask_value(2, not phasing)   ## stop colliding into enemies (layer 2)
	set_collision_layer_value(1, not phasing)  ## stop enemies colliding into us (player layer 1)


func _reset_dash_state() -> void:
	## Full charges, no active dash, timers cleared. Called on spawn and run restart.
	_dash_timer = 0.0
	_dash_cooldown_timer = 0.0
	_dash_dir = Vector2.ZERO
	_dash_speed_current = 0.0
	_dash_charges = _max_dash_charges()
	is_invulnerable = false
	_set_dash_phasing(false)  # ensure enemy body collision is restored after any reset


func _tick_dash_cooldown(delta: float) -> void:
	## Refill one charge at a time on a per-charge cooldown (read live so upgrades apply).
	var max_charges: int = _max_dash_charges()
	if _dash_charges >= max_charges:
		_dash_cooldown_timer = 0.0
		return
	if _dash_cooldown_timer <= 0.0:
		## Safety: a charge is missing but no refill is queued — start one.
		_dash_cooldown_timer = _dash_cooldown_seconds()
		return
	_dash_cooldown_timer -= delta
	if _dash_cooldown_timer <= 0.0:
		_dash_charges += 1
		## Queue the next refill if still below max; otherwise stop.
		_dash_cooldown_timer = _dash_cooldown_seconds() if _dash_charges < max_charges else 0.0


func _try_dash(input_dir: Vector2) -> void:
	## Consume a charge and start a dash impulse. No-op while already dashing or at 0 charges.
	if _dash_timer > 0.0 or _dash_charges <= 0:
		return
	var dir: Vector2 = input_dir
	if dir.length_squared() <= 0.0:
		dir = _last_move_dir
	if dir.length_squared() <= 0.0:
		dir = Vector2.RIGHT
	## Dash-cancels an in-progress combo.
	if choreography_runner and choreography_runner.is_running():
		choreography_runner.interrupt()
	## Class-flavored dash: the Spark blinks instead of sprinting (Teleport package on the
	## mobility input — instant, no tap/hold latency).
	if _dash_style == "teleport":
		_teleport_dash(dir.normalized())
		_on_dash_started()
		return
	_dash_dir = dir.normalized()
	_dash_speed_current = get_stat("dash_speed")
	_dash_timer = DASH_DURATION
	is_invulnerable = true
	_set_dash_phasing(true)  # slip through enemy bodies for the dash window
	_dash_charges -= 1
	## Class-flavored dash anim (e.g. the Shade's real Dodge roll) when the pack ships one.
	if sprite and sprite.sprite_frames and sprite.sprite_frames.has_animation("dodge"):
		_dash_anim_timer = 0.27
		_play_anim("dodge")
	## Deadly Dash (the Whisper): the launch crouch ghosts at the departure point and every
	## enemy along the dash corridor takes a knife on the way through.
	if _dash_style == "deadly":
		_spawn_teleport_ghost("dash_out")
		_deadly_dash_strike(_dash_dir)
	## Plane Shift (the Shade): dematerialize to the invulnerable Soul form for the dash window (the
	## "dodge" anim above is mapped to Soul_Fly, so the soul body plays automatically). The pack's
	## Plane_Shift_Out burst sells the phase-out at departure; Plane_Shift_In fires at the arrival
	## point when the dash window closes. The dash's own i-frames + phasing ARE the pass-through.
	if _dash_style == "planeshift":
		_spawn_planeshift_burst(NECRO_PLANESHIFT_OUT_SHEET, global_position)
		get_tree().create_timer(DASH_DURATION).timeout.connect(
			func() -> void:
				if is_instance_valid(self) and is_alive:
					_spawn_planeshift_burst(NECRO_PLANESHIFT_IN_SHEET, global_position))
	## Ashen Step (the Demon): the "dodge" anim above is the pack's Jump, so the hop plays
	## automatically. The ground he pushed off from catches fire behind him.
	if _dash_style == "ashenstep":
		_spawn_ashenstep_trail(global_position)
	## Start the refill clock if it isn't already running (don't reset a charge mid-refill).
	if _dash_cooldown_timer <= 0.0:
		_dash_cooldown_timer = _dash_cooldown_seconds()
	if sprite and not _has_dir_anims and absf(_dash_dir.x) > 0.01:
		sprite.flip_h = _dash_dir.x < 0
	_spawn_dash_vfx()
	_on_dash_started()


func _on_dash_started() -> void:
	## Called whenever any dash variant completes its launch (standard or teleport).
	## Applies the Slipstream keystone buff when allocated.
	if _has_slipstream_keystone:
		status_effect_component.apply_status(PassiveTreeFactory.slipstream_status, self, 1)
	AudioManager.play(_dash_sound_id())


func _dash_sound_id() -> String:
	## Class-flavored dash SFX: blink, blade trail, dodge roll, or the generic whoosh.
	if _dash_style == "teleport":
		return "sfx_dash_teleport"
	if _dash_style == "planeshift":
		return "sfx_dash_teleport"   ## soul phase-out reuses the blink stinger
	if _dash_style == "deadly":
		return "sfx_dash_deadly"
	if _dash_style == "ashenstep":
		return "sfx_dash_dodge_roll"   ## a physical hop, not a blink — reuses the roll stinger
	if sprite and sprite.sprite_frames and sprite.sprite_frames.has_animation("dodge"):
		return "sfx_dash_dodge_roll"
	return "sfx_dash_generic"


func _teleport_dash(dir: Vector2) -> void:
	## Instant blink: Start cast ghosts at the departure point, End cast plays on arrival.
	## Same charge/cooldown economy as a normal dash; brief i-frames cover the reappearance.
	## Blink anims face the TRAVEL direction, not the cursor — otherwise every teleport plays
	## the mouse-facing row (Ben 2026-07-19). Now 8-way: with the orthogonal teleport sheets
	## wired, a straight up/down/left/right blink plays its true cardinal row instead of the
	## nearest diagonal. _update_facing re-follows the cursor next frame.
	_aim_dir = dir
	_facing = _facing_from_vector(dir)
	_spawn_teleport_ghost()
	global_position = _blink_landing(global_position, global_position + dir * TELEPORT_RANGE * 0.9)
	is_invulnerable = true
	get_tree().create_timer(0.25).timeout.connect(func() -> void:
		if is_alive and _dash_timer <= 0.0:
			is_invulnerable = false)
	_dash_charges -= 1
	if _dash_cooldown_timer <= 0.0:
		_dash_cooldown_timer = _dash_cooldown_seconds()
	_dash_anim_timer = 0.45
	_play_anim("teleport_in")
	_spawn_dash_vfx()


func _spawn_teleport_ghost(anim: String = "teleport_out") -> void:
	## One-shot copy of the player's frames playing a departure cast at the old spot
	## (Spark's Teleport Start, the Whisper's Deadly Dash launch crouch).
	if sprite == null or sprite.sprite_frames == null \
			or not sprite.sprite_frames.has_animation(anim):
		return
	var ghost := AnimatedSprite2D.new()
	ghost.sprite_frames = sprite.sprite_frames
	ghost.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	ghost.z_index = sprite.z_index
	get_tree().current_scene.add_child(ghost)
	ghost.global_position = global_position
	ghost.play(choreo_anim_name(anim))
	ghost.animation_finished.connect(ghost.queue_free)


## Deadly Dash: knife everything in the dash corridor (segment from launch to the expected
## dash end). One pass at dash start — cheap, no per-frame sweep.
func _deadly_dash_strike(dir: Vector2) -> void:
	## Knifing through the crowd is very much an attack — it breaks Smoke Bomb stealth too.
	if status_effect_component.has_status("concealed"):
		status_effect_component.force_remove_status("concealed", self)
	var corridor: float = _dash_speed_current * DASH_DURATION * 0.8   ## ease-out shortens the run
	var to: Vector2 = global_position + dir * corridor
	var dmg: float = get_stat("damage") * 0.8
	var dtype: String = ChainFactory._damage_type(_weapon_data)
	for en in _nearby_enemies(corridor + 30.0):
		var closest: Vector2 = Geometry2D.get_closest_point_to_segment(en.global_position, global_position, to)
		if en.global_position.distance_squared_to(closest) <= 18.0 * 18.0:
			var hit: HitData = DamageCalculator.calculate_raw_hit(self, en, dmg, dtype)
			en.take_damage(hit)


## Shield Rush (Fighter E): shield-first charge toward the cursor. Rides the dash machinery
## (no charge cost): phase through the pack, clip corridor victims, then — once the Sellsword
## has arrived — yank them to him and slam. The yank is a "toward_source" displacement fired
## AFTER the rush, so the pull converges on the ARRIVAL point (the drag-and-slam feel).
const SHIELD_RUSH_SPEED: float = 560.0
const SHIELD_RUSH_SLAM_RADIUS: float = 40.0
var _rush_victims: Array = []


func _start_shield_rush(reach: float) -> void:
	var aim: Vector2 = _get_aim_world_position() - global_position
	var dir: Vector2 = aim.normalized() if aim.length_squared() >= 1.0 else _last_move_dir
	## Dash-style impulse: same feel constants, no dash charge consumed.
	_dash_dir = dir
	_dash_speed_current = SHIELD_RUSH_SPEED
	_dash_timer = DASH_DURATION
	is_invulnerable = true
	_set_dash_phasing(true)
	_dash_anim_timer = 0.3
	_spawn_dash_vfx()
	## Clip everything in the charge corridor now; remember them for the yank.
	_rush_victims.clear()
	var corridor: float = SHIELD_RUSH_SPEED * DASH_DURATION * 0.9
	var to: Vector2 = global_position + dir * corridor
	var dmg: float = get_stat("damage") * 0.9
	var dtype: String = ChainFactory._damage_type(_weapon_data)
	for en in _nearby_enemies(corridor + 30.0):
		var closest: Vector2 = Geometry2D.get_closest_point_to_segment(en.global_position, global_position, to)
		if en.global_position.distance_squared_to(closest) <= 20.0 * 20.0:
			var hit: HitData = DamageCalculator.calculate_raw_hit(self, en, dmg, dtype)
			en.take_damage(hit)
			_rush_victims.append(en)
	get_tree().create_timer(DASH_DURATION + 0.02).timeout.connect(
			_shield_rush_slam.bind(reach), CONNECT_ONE_SHOT)


func _shield_rush_slam(reach: float) -> void:
	if not is_alive:
		return
	## Yank the corridor victims to the arrival point...
	var drag := DisplacementEffect.new()
	drag.displaced = "target"
	drag.destination = "toward_source"
	drag.motion = "linear"
	drag.duration = 0.14
	drag.distance = 120.0
	for en in _rush_victims:
		if is_instance_valid(en) and en.get("is_alive"):
			choreo_execute_displacement(drag, [en])
	_rush_victims.clear()
	## ...then the slam lands where he stops (a beat later so the yank reads).
	get_tree().create_timer(0.16).timeout.connect(_shield_rush_impact.bind(reach), CONNECT_ONE_SHOT)


func _shield_rush_impact(reach: float) -> void:
	if not is_alive:
		return
	var slam := AreaDamageEffect.new()
	slam.damage_type = ChainFactory._damage_type(_weapon_data)
	slam.base_damage = get_stat("damage") * 1.1
	slam.aoe_radius = SHIELD_RUSH_SLAM_RADIUS * reach
	var ab: AbilityDefinition = skill_component.get_skill("skill_e") if skill_component else null
	EffectDispatcher.execute_effects([slam], self, [self], ab, combat_manager)
	_spawn_shockwave_ring(SHIELD_RUSH_SLAM_RADIUS * reach)


func _spawn_dash_vfx() -> void:
	var scene_root: Node = get_tree().current_scene
	if scene_root:
		PlayerVfxHelper.spawn_dash_cue(self, scene_root, sprite, global_position, _dash_dir)
	## Small camera nudge in the dash direction for a punchy departure.
	var cam := get_viewport().get_camera_2d()
	if cam and is_instance_valid(cam):
		var ct := cam.create_tween()
		ct.tween_property(cam, "offset", _dash_dir * 4.0, 0.05)
		ct.tween_property(cam, "offset", Vector2.ZERO, 0.12)


# --- Stat helpers ---

func get_stat(stat_name: String) -> float:
	## Query a stat through the modifier system.
	## Base value lives as an "add" modifier with source "base".
	## Upgrades add more "add" or "bonus" modifiers.
	var base: float = modifier_component.sum_modifiers(stat_name, "add")
	var bonus: float = modifier_component.sum_modifiers(stat_name, "bonus")
	return base * (1.0 + bonus)


func get_armor() -> float:
	return modifier_component.sum_modifiers("Physical", "resist")


func is_dead() -> bool:
	return not is_alive


func is_invisible() -> bool:
	## The Ninja's Smoke Bomb "concealed" stealth. Sole owner since 2026-07-31 — the Ranger's
	## Conceal was cut (it was renting this exact status) and her E is Quiver Swap now.
	if status_effect_component == null:
		return false
	return status_effect_component.has_status("concealed")


func apply_knockback(force: Vector2) -> void:
	if _iframes_timer > 0.0 or is_invulnerable:
		return
	var armor_val: float = get_armor()
	var reduction: float = armor_val / (armor_val + 15.0)
	knockback_velocity += force * (1.0 - reduction)


# --- Damage ---

func take_damage(hit_data) -> void:
	if not is_alive or god_mode:
		return
	if _iframes_timer > 0.0:
		return
	if is_invulnerable:
		return
	## Ravager Guard: while the sword is up (RMB-hold channel), frontal hits are stopped cold.
	if _is_guard_blocking(hit_data):
		_on_guard_block(hit_data.source if hit_data is HitData else null)
		return
	## Warden Reckoning: while the Dome channel is up, hits from ANY direction are drunk into
	## the pool instead of landing. At the cap the dome bursts on its own (interrupt() ends the
	## channel, and choreo_on_end detonates); otherwise release detonates whatever was stored.
	if choreography_runner != null and choreography_runner.is_running() \
			and _active_choreo_id == "paladin_dome":
		var soaked: float = hit_data.amount if hit_data is HitData else 0.0
		_dome_absorbed += soaked
		_dome_flash()
		if _dome_absorbed >= health.max_hp * DOME_ABSORB_CAP:
			choreography_runner.interrupt()
		return
	## Warden Aegis Shield: a standing absorb pool eats hits whole until it's spent (no i-frames,
	## so it soaks a rapid flurry like Reckoning does), then the remainder falls through next hit.
	if _absorb_shield > 0.0:
		_absorb_shield -= (hit_data.amount if hit_data is HitData else 0.0)
		_dome_flash()
		if _absorb_shield <= 0.0:
			_end_absorb_shield()
		return
	# NOTE: Dodge is handled by DamageCalculator Step 4 — all incoming hits
	# already went through the pipeline. If the hit wasn't dodged, it reaches here.
	# Shade invisibility on dodge is triggered by EventBus.on_dodge (see _ready).

	CombatUtils.process_incoming_damage(self, hit_data)

	# Player-specific reactions
	_iframes_timer = IFRAME_DURATION
	_time_since_hit = 0.0   ## Primal Vigor: reset the out-of-combat regen clock
	_start_hit_flash()
	var amount: float = hit_data.amount if hit_data is HitData else 0.0
	# Damage animation — interrupts attack, does not block movement.
	# Forgiving combo rule: small chip hits during a combo flash only (keep comboing); a real
	# hit (>10) interrupts the combo and plays the damage reaction.
	if not _is_dying:
		var combo_active: bool = choreography_runner != null and choreography_runner.is_running()
		## Q/E skill casts have flinch armor: their payoff often sits deep in the animation
		## (Throw frame 13, Sharpen 22, Reload 30) and a damage-interrupt silently eats the
		## whole cooldown. Hard CC (stun/root) still interrupts via the is_disabled check in
		## _physics_process.
		var skill_armor: bool = combo_active \
				and choreography_runner.get_ability() != null \
				and choreography_runner.get_ability().tags.has("Skill")
		if combo_active and (skill_armor or amount <= 10.0):
			pass  # flash already played; let the combo/cast continue
		else:
			if combo_active:
				choreography_runner.interrupt()
			_attack_anim_active = false
			_damage_anim_active = true
			_play_anim("damage")
	if ExtractionManager.is_channeling and amount > 10.0:
		ExtractionManager.interrupt_channel()


## True while the Guard channel is up AND the hit comes from the frontal arc (facing = the
## cursor, same as every aimed action). Sourceless hits (auras, DoTs) are not blockable.
func _is_guard_blocking(hit_data) -> bool:
	if sprite == null or not String(sprite.animation).begins_with("guard"):
		return false
	if choreography_runner == null or not choreography_runner.is_running():
		return false
	var src: Node2D = hit_data.source if hit_data is HitData else null
	if src == null or not is_instance_valid(src):
		return false
	var to_attacker: Vector2 = src.global_position - global_position
	var facing: Vector2 = _get_aim_world_position() - global_position
	if to_attacker.length_squared() < 1.0 or facing.length_squared() < 1.0:
		return true   ## point-blank overlap — the sword is up, call it blocked
	## IMMOVABLE widens the cover. Clamped at a full circle — an arc past TAU would make the
	## half-angle test always true, which is "blocks everything" by accident rather than design.
	var arc: float = minf(GUARD_BLOCK_ARC + get_stat("guard_arc"), TAU)
	return absf(facing.angle_to(to_attacker)) <= arc * 0.5


## Blocked-hit feedback: the pack's BlockImpact sheet flashes on the ComboFx overlay.
func _on_guard_block(attacker: Node2D = null) -> void:
	## WALL OF IRON: the sword does not just stop the blow, it answers it. Aimed at whoever
	## actually swung rather than at an area — a block is a one-on-one event.
	var riposte: float = get_stat("guard_riposte")
	if riposte > 0.0 and is_instance_valid(attacker) and attacker.get("is_alive"):
		var hit := DamageCalculator.calculate_raw_hit(self, attacker,
				get_stat("damage") * riposte, ChainFactory._damage_type(_weapon_data))
		if not hit.is_dodged:
			attacker.take_damage(hit)
	if _combo_fx == null or _combo_fx.sprite_frames == null:
		return
	var anim: String = _facing_variant(_combo_fx.sprite_frames, "guard_impact")
	if anim == "":
		return
	_combo_fx.position = Vector2.ZERO
	_combo_fx.scale = Vector2.ONE
	_combo_fx.rotation = 0.0
	_combo_fx.flip_h = false
	_combo_fx.visible = true
	_combo_fx.play(anim)


func _on_sprite_animation_finished() -> void:
	## During a combo the runner owns animation flow — forward and keep combat flags set.
	if choreography_runner and choreography_runner.is_running():
		choreography_runner.notify_animation_finished()
		return
	## Clear one-shot animation flags so walk/idle logic resumes.
	## Death is handled by its own await — don't clear _is_dying here.
	## _play_anim() resolves a directional variant on 4-row sheets (e.g. "damage_down_right"),
	## so this must match on the base name, not the exact string — an exact "== attack"/"==
	## damage" check never matches a variant and left the flag stuck true forever on any
	## character with a directional row for that anim, freezing the sprite on its last frame
	## while movement kept sliding underneath it (bug found 2026-08-17, Ben: player "freezes
	## and glides" after taking damage until another anim/ability starts and stomps the flag).
	var anim: String = sprite.animation
	if anim == "attack" or anim.begins_with("attack_"):
		_attack_anim_active = false
	elif anim == "damage" or anim.begins_with("damage_"):
		_damage_anim_active = false


func _on_sprite_frame_changed() -> void:
	## Forward to the combo runner so it can fire effects on the active phase's hit_frame.
	if choreography_runner and choreography_runner.is_running():
		choreography_runner.notify_frame_changed()


func _start_hit_flash() -> void:
	if _hit_flash_tween and _hit_flash_tween.is_valid():
		_hit_flash_tween.kill()
	var overbright: float = 1.0 + 4.0 * Settings.screen_flash_intensity
	sprite.modulate = Color(overbright, overbright, overbright, 1.0)
	_hit_flash_tween = create_tween()
	_hit_flash_tween.tween_property(sprite, "modulate", Color.WHITE, 0.07)
	var blinks: int = int((IFRAME_DURATION - 0.07) / 0.14)
	for _i in range(blinks):
		_hit_flash_tween.tween_property(sprite, "modulate:a", 0.12, 0.07)
		_hit_flash_tween.tween_property(sprite, "modulate:a", 1.0,  0.07)
	var cam := get_viewport().get_camera_2d()
	if cam and is_instance_valid(cam):
		var st := cam.create_tween()
		st.tween_property(cam, "offset",
			Vector2(randf_range(-5.0, 5.0), randf_range(-5.0, 5.0)), 0.05)
		st.tween_property(cam, "offset", Vector2.ZERO, 0.14)


func _on_kill_soul_harvest(killer: Node, victim: Node) -> void:
	## Necromancer Soul Harvest: each enemy the Shade fells yields a soul — a trickle of life now,
	## and every SOUL_HARVEST_THRESHOLD souls empowers the next Rise Corpse / Bone Legion. (Auto-
	## collected on the kill; the world-mote pickup form is a noted follow-up.)
	if _passive_id != "necro_soul_harvest":
		return
	if killer != self or not victim.is_in_group("enemies"):
		return
	if is_alive and health.current_hp < health.max_hp:
		## REAPER'S DUE adds to the per-soul trickle.
		health.apply_healing(SOUL_HARVEST_HEAL + get_stat("soul_heal"))
	_soul_charges += 1
	## GRAVE HUNGER lowers the bar. Clamped at 1 - a threshold of zero would empower every
	## summon AND leave _soul_charges permanently over the line.
	var need: int = maxi(1, SOUL_HARVEST_THRESHOLD + int(round(get_stat("soul_threshold"))))
	if _soul_charges >= need:
		_soul_charges = 0
		_next_summon_empowered = true


func heal(amount: float) -> void:
	if not is_alive:
		return
	health.apply_healing(amount)
	EventBus.on_heal.emit(self, self, amount)


# --- XP / leveling ---

func add_xp(amount: float) -> void:
	if not is_alive:
		return
	var xp_mult: float = 1.0 + modifier_component.sum_modifiers("xp_gain", "bonus")
	xp += amount * xp_mult
	var xp_needed := _xp_to_next_level()
	while xp >= xp_needed:
		xp -= xp_needed
		level += 1
		leveled_up.emit(level)
		xp_needed = _xp_to_next_level()
	xp_changed.emit(xp, _xp_to_next_level())


func _xp_to_next_level() -> float:
	return xp_base * (1.0 + (level - 1) * xp_growth)


# --- Upgrade application ---

## Where a stat-upgrade dict's number lives in the modifier system: [target_tag, operation].
##
## ONE mapping for apply_stat_upgrade, remove_stat_upgrade and apply_ability_upgrade. Each of them
## used to derive the pair on its own, and they disagreed in two places (found by the balance sim,
## 2026-09-26):
##   • armor — CharacterFactory files base armor as ("Physical", "resist"), which is the pair
##     DamageCalculator step 6 and get_armor() read. Upgrades filed "+N Armor" as ("armor", "add"),
##     which nothing reads, so Vitality's +3 and Juggernaut's +12 armor did nothing at all.
##   • percent damage — applied under "All" (the generic-damage convention) but REMOVED by looking
##     for "damage", so an evolution that consumes Might (Glass Cannon, Velocity) never took
##     Might's +15% damage back and quietly paid it twice.
static func _upgrade_modifier_key(stat_name: String, type: String) -> Array[String]:
	if stat_name == "damage" and type == "percent":
		return ["All", "bonus"]
	if stat_name == "armor" and type == "flat":
		return ["Physical", "resist"]
	return [stat_name, "add" if type == "flat" else "bonus"]


func apply_stat_upgrade(upgrade: Dictionary) -> void:
	## Status-type upgrades apply a permanent passive status with trigger listeners
	if upgrade.get("type") == "status":
		var status_def := StatusFactory.get_by_id(upgrade["status_id"])
		if status_def and status_effect_component:
			status_effect_component.apply_status(status_def, self)
		return

	## Multi-stat upgrades (2026-08-08): the generic pool's seven rankable lines each move two or
	## three stats, so they carry an `effects` array instead of one stat/type/value triple. Applied
	## by re-entering per effect, which keeps every per-stat side effect below (max_hp resync,
	## pickup radius, dash charges) working without duplicating any of it.
	if upgrade.has("effects"):
		for eff: Dictionary in upgrade["effects"]:
			var one: Dictionary = eff.duplicate()
			one["id"] = upgrade.get("id", "")
			apply_stat_upgrade(one)
		return

	var stat_name: String = upgrade.stat
	var value: float      = upgrade.value
	var key: Array[String] = _upgrade_modifier_key(stat_name, upgrade.type)
	var mod := ModifierDefinition.new()
	mod.target_tag = key[0]
	mod.operation = key[1]
	mod.value = value
	mod.source_name = "upgrade"
	modifier_component.add_modifier(mod)

	if stat_name == "max_hp" and upgrade.type == "flat":
		health.max_hp = get_stat("max_hp")
		heal(value)
	if stat_name == "pickup_radius":
		_update_pickup_radius()
	if stat_name == "dash_charges":
		## Make the new charge(s) available immediately (clamped to the new cap) instead
		## of waiting a full cooldown for the raised cap to fill in.
		_dash_charges = mini(_max_dash_charges(), _dash_charges + int(round(value)))


func remove_stat_upgrade(upgrade: Dictionary) -> void:
	## For evolution recipes that remove prerequisite upgrades.
	if upgrade.get("type") == "status":
		if status_effect_component:
			status_effect_component.remove_status(upgrade["status_id"])
		return
	if upgrade.has("effects"):
		for eff: Dictionary in upgrade["effects"]:
			remove_stat_upgrade(eff)
		return
	## Finds and removes the first matching modifier.
	var stat_name: String = upgrade.stat
	var value: float      = upgrade.value
	var key: Array[String] = _upgrade_modifier_key(stat_name, upgrade.type)
	for mod in modifier_component.get_all_modifiers():
		if mod.target_tag == key[0] and mod.operation == key[1] \
				and mod.source_name == "upgrade" and absf(mod.value - value) < 0.001:
			modifier_component.remove_modifier(mod)
			break
	if stat_name == "max_hp":
		health.max_hp = get_stat("max_hp")
		health.current_hp = minf(health.current_hp, health.max_hp)
	if stat_name == "pickup_radius":
		_update_pickup_radius()


func apply_ability_upgrade(upgrade: Dictionary) -> void:
	## Called by UpgradeManager when a run-scoped class ability upgrade is picked.
	## "modifier" ops add a ModifierDefinition with source "ability_upgrade" (distinct from
	## "upgrade" so evolution's remove_stat_upgrade cannot accidentally strip them).
	## All other ops (scale_aoe, add_status, add_projectiles, …) need a _load_combo rebuild
	## because ClassModFactory.apply_upgrade_dicts_to_kit applies them fresh to a pristine kit.
	var op: String = upgrade.get("op", "")
	## "self_status" hangs a PERMANENT status on the player — the same mechanism the generic
	## pool's procs use (apply_stat_upgrade's type=="status" branch), scoped to one kit.
	##
	## It deliberately does NOT rebuild the kit. A combo-reactive passive lives on the player's
	## StatusEffectComponent and registers its trigger listeners there; routing it through
	## _load_combo would re-run a full kit build for a change that never touches a phase, and
	## worse, the rebuild path re-applies stored dicts to a pristine kit — which would have no
	## effect here and leave the pick silently doing nothing.
	if op == "self_status":
		var sid: String = upgrade.get("status_id", "")
		var sdef: StatusEffectDefinition = StatusFactory.get_by_id(sid)
		if sdef == null:
			push_warning("apply_ability_upgrade: unknown status '%s' on '%s'"
					% [sid, upgrade.get("id", "?")])
			return
		if status_effect_component:
			status_effect_component.apply_status(sdef, self)
		return
	if op == "modifier":
		var stat_name: String = upgrade.get("stat", "")
		var value: float = upgrade.get("value", 0.0)
		var key: Array[String] = _upgrade_modifier_key(stat_name, upgrade.get("type", ""))
		var mod := ModifierDefinition.new()
		mod.target_tag = key[0]
		mod.operation  = key[1]
		mod.value      = value
		mod.source_name = "ability_upgrade"
		modifier_component.add_modifier(mod)
		if stat_name == "max_hp" and upgrade.get("type", "") == "flat":
			health.max_hp = get_stat("max_hp")
			heal(value)
		if stat_name == "pickup_radius":
			_update_pickup_radius()
		if stat_name == "dash_charges":
			_dash_charges = mini(_max_dash_charges(), _dash_charges + int(round(value)))
	else:
		## Kit-mutation: upgrade dict is already in UpgradeManager.ability_upgrades; rebuild so it
		## takes effect. _load_combo re-applies class mods + all accumulated ability upgrades.
		_load_combo()


# --- Pickup collection ---

func _update_pickup_radius() -> void:
	if pickup_shape and pickup_shape.shape:
		pickup_shape.shape.radius = get_stat("pickup_radius")


func _on_pickup_area_entered(area: Area2D) -> void:
	if area.has_method("start_magnet"):
		area.start_magnet(self)


# --- Void instability debuff ---
## Apply void_touched when instability enters Volatile tier (≥70); remove with a
## hysteresis band at <60 to prevent flickering. Phase 1 is exempt (tutorial phase).

const VOID_APPLY_THRESHOLD: float = 70.0
const VOID_REMOVE_THRESHOLD: float = 60.0

func _on_instability_changed(new_value: float) -> void:
	_check_void_touched(new_value)


func _on_phase_started(phase_num: int) -> void:
	## Re-evaluate in case instability was already above threshold when phase begins.
	if phase_num >= 2:
		_check_void_touched(GameManager.instability)


func _check_void_touched(instability_value: float) -> void:
	if not is_alive or not status_effect_component:
		return
	if GameManager.phase_number < 2:
		## Phase 1 exempt — remove debuff if it somehow exists
		if status_effect_component.has_status("void_touched"):
			status_effect_component.remove_status("void_touched")
		return
	if instability_value >= VOID_APPLY_THRESHOLD \
			and not status_effect_component.has_status("void_touched"):
		StatusFactory.build_all()
		status_effect_component.apply_status(StatusFactory.void_touched, self)
	elif instability_value < VOID_REMOVE_THRESHOLD \
			and status_effect_component.has_status("void_touched"):
		status_effect_component.remove_status("void_touched")


# --- Instability Siphon ---

func _on_kill_siphon(killer: Node, victim: Node) -> void:
	if killer == self and victim.is_in_group("enemies"):
		GameManager.modify_instability(-1)
		## Devout Last Rites: each kill returns a little life (faith rewards the reaper).
		if _passive_id == "devout_passive" and is_alive and health.current_hp < health.max_hp:
			health.apply_healing(DEVOUT_KILL_HEAL)


# --- Orbit orbs ---

func _setup_orbit_orbs() -> void:
	_cleanup_orbit_orbs()
	var count: int = _weapon_data.get("orbit_count", 3)
	var radius: float = _weapon_data.get("orbit_radius", 64.0)
	var spd: float = _weapon_data.get("orbit_speed", 1.8)
	var tint: Color = _weapon_data.get("tint", Color.WHITE)

	## Orb size followed the generic SIZE mod, which retired 2026-08-08. Kept as a named local so
	## the orb-scaling seam stays obvious if a class mod ever wants it back.
	var size_mult: float = 1.0

	var orb_effects: Array = _weapon_ability.effects.duplicate() if _weapon_ability else []

	for i in range(count):
		var orb: Area2D = OrbitOrbScript.new()
		orb.player_ref = self
		orb.orbit_radius = radius
		orb.orbit_speed = spd
		orb.orbit_offset = TAU * float(i) / float(count)
		orb.tint = tint
		orb.hit_radius = 7.0
		orb.size_mult = size_mult
		orb.on_hit_effects = orb_effects
		orb.combat_manager_ref = combat_manager
		get_tree().current_scene.add_child(orb)
		_orbit_orbs.append(orb)


func _cleanup_orbit_orbs() -> void:
	for orb in _orbit_orbs:
		if is_instance_valid(orb):
			orb.queue_free()
	_orbit_orbs.clear()


# --- Death ---

func _on_health_died(_entity: Node2D) -> void:
	if not is_alive:
		return
	is_alive = false
	## _physics_process early-returns from here on, so the auto-aim lock would freeze on-screen
	## pointing at whatever killed you — clear it explicitly.
	_auto_target = null
	_sync_auto_aim_reticle()
	_is_dying = true
	if choreography_runner and choreography_runner.is_running():
		choreography_runner.interrupt()
	if _hit_flash_tween and _hit_flash_tween.is_valid():
		_hit_flash_tween.kill()
		_hit_flash_tween = null
	sprite.modulate = Color.WHITE
	knockback_velocity = Vector2.ZERO
	_cleanup_orbit_orbs()
	# Play death animation then trigger game-over flow
	_attack_anim_active = false
	_damage_anim_active = false
	_play_anim("death")   ## death sheets are single-row → falls back to the base slice
	await sprite.animation_finished
	EventBus.on_death.emit(self)
	died.emit()
	GameManager.on_player_died()


## Revive in the Training Room: puts back what the death took. Level, picks and buffs outlast it, and
## the buffs' triggers do too (TriggerComponent ignores the dead). Debuffs go.
func _on_revived() -> void:
	is_alive = true
	_is_dying = false
	status_effect_component.cleanse(0, "negative")
	if _weapon_data.get("behavior") == "orbit":
		_setup_orbit_orbs()
	health.is_dead = false
	health.setup(health.max_hp)
	_iframes_timer = IFRAME_DURATION


func reset_stats() -> void:
	## Called on run restart — clear all temporary modifiers.
	if choreography_runner and choreography_runner.is_running():
		choreography_runner.interrupt()
	modifier_component.remove_modifiers_by_source("upgrade")
	modifier_component.remove_by_source_prefix("mod_")
	xp = 0.0
	level = 1
	is_alive = true
	_is_dying = false
	_attack_anim_active = false
	_damage_anim_active = false
	_pending_ability = null
	_pending_targets.clear()
	_pending_aim_dir = Vector2.ZERO
	_iframes_timer = 0.0
	knockback_velocity = Vector2.ZERO
	if _hit_flash_tween and _hit_flash_tween.is_valid():
		_hit_flash_tween.kill()
		_hit_flash_tween = null
	sprite.modulate = Color.WHITE
	_cleanup_orbit_orbs()
	if is_instance_valid(_aim_marker):
		_aim_marker.queue_free()
	_aim_marker = null
	_reset_dash_state()
	health.setup(_base_stats["max_hp"])
	_update_pickup_radius()


# --- Internal helpers ---

## ── Forest companions (Druid) ────────────────────────────────────────────────
## Summon Bear (Q): ONE bear, and resummoning replaces it — the single-elite rule the Angry Demon
## and the Mirror Archer follow, so Q is a "keep it alive" button rather than a stacking one.
## It rises out of the pack's own root eruption, which is why the decal lands before the animal.
func _spawn_forest_bear() -> void:
	for old_b in _forest_bears:
		if is_instance_valid(old_b):
			old_b.banish()
	_forest_bears.clear()
	var ang: float = _aim_dir.angle() if _aim_dir.length_squared() > 0.01 else 0.0
	var bears: int = 1 + int(round(get_stat("bear_count")))
	for i in range(bears):
		## Side by side rather than nose to tail, so a pair reads as two animals.
		var off: float = float(i) * 30.0 - float(bears - 1) * 15.0
		var at: Vector2 = global_position + Vector2(cos(ang), sin(ang)) * 30.0 \
				+ Vector2(-sin(ang), cos(ang)) * off
		var b: Node2D = _spawn_forest_companion("bear", at)
		if b != null:
			_forest_bears.append(b)


## Summon Hounds (E): a PAIR (DRUID_HOUND_PAIR), raised to either side of the aim so they fan out
## toward different targets rather than stacking into one animal. Resummoning replaces the pack.
func _spawn_forest_hounds() -> void:
	for old in _forest_hounds:
		if is_instance_valid(old):
			old.banish()
	_forest_hounds.clear()
	var base_ang: float = _aim_dir.angle() if _aim_dir.length_squared() > 0.01 else 0.0
	for i in range(DRUID_HOUND_PAIR + int(round(get_stat("hound_count")))):
		## Spread across ~70 degrees centred on the aim; with two hounds that is one either side.
		var spread: float = deg_to_rad(70.0)
		var pack: int = DRUID_HOUND_PAIR + int(round(get_stat("hound_count")))
		var t: float = 0.5 if pack <= 1 else float(i) / float(pack - 1)
		var ang: float = base_ang - spread * 0.5 + spread * t
		var at: Vector2 = global_position + Vector2(cos(ang), sin(ang)) * 28.0
		var h: Node2D = _spawn_forest_companion("hound", at)
		if h != null:
			## Give each hound its OWN idle spot, left and right of the Verdant. Without this both
			## derive the same home from their spawn side and settle on top of each other, which
			## reads as one hound rather than a pair.
			var side: float = -1.0 if i % 2 == 0 else 1.0
			h.home_offset = Vector2(26.0 * side, 6.0 + 4.0 * float(i / 2))
			_forest_hounds.append(h)


## Shared spawn: the root eruption opens first, the animal grows into place over it.
func _spawn_forest_companion(species: String, at: Vector2) -> Node2D:
	var c := ForestCompanion.new()
	c.species = species
	c.player_ref = self
	c.damage_type = ChainFactory._damage_type(_weapon_data)
	## URSINE MIGHT and PACK FANGS are per-SPECIES, so the bonus is picked by which animal this is
	## rather than applied to both — the bear is the heavy hitter (x0.75) and a hound is a
	## deliberately slight x0.28, and one shared dial would flatten that difference.
	c.damage_bonus = get_stat("bear_damage" if species == "bear" else "hound_damage")
	c.lifetime_bonus = get_stat("companion_life")
	get_tree().current_scene.add_child(c)
	c.global_position = at
	_spawn_oneshot_fx(ROOT_DECAL_SHEET, at + Vector2(0, 2), 16.0)
	return c


func _add_modifier(tag: String, op: String, value: float, source: String) -> void:
	var mod := ModifierDefinition.new()
	mod.target_tag = tag
	mod.operation = op
	mod.value = value
	mod.source_name = source
	modifier_component.add_modifier(mod)


## Debug: swap in a new class-mod loadout and rebuild in place. Used by the F1 debug panel.
## Writes to the RUN's equipped set only via _load_combo — does NOT touch the save.
## Does NOT touch stat upgrades, health, or the behavior signal connection.
func debug_reload_mods(_mod_ids: Array = []) -> void:
	_load_combo()
	if _weapon_ability != null:
		behavior_component.setup(modifier_component, _weapon_ability.cooldown_base)


## Rebuild everything the balance layer feeds, in place — the Unit Editor's live-apply.
##
## In-place rather than a scene reload because tuning is an iterative loop: you want the
## number to change while you are standing in front of the dummy you were just hitting, not
## to be teleported back to spawn every nudge. The training room's class swap reloads the
## scene for a reason — re-running the load steps would STACK every source-tagged modifier
## — so this strips the two source groups those steps re-add before re-running them:
##
##   "base"    — covers "base" and "base_armor", added fresh by CharacterFactory
##   "passive" — covers passive_* from both the character passive and the passive tree
##
## Every other group already strips itself on re-entry (`_set_base_stat` swaps its own
## "base" entry, `_apply_gear_bonuses` clears "gear_"/"gearunique_", `_load_combo` clears
## "classmod_"), which is why those are safe to simply call again.
##
## Current HP is preserved as a FRACTION: tuning Max HP from 100 to 150 mid-session should
## leave you at the same relative health, not suddenly wounded or suddenly topped up.
func debug_reload_balance() -> void:
	var hp_frac: float = 1.0
	if health != null and health.max_hp > 0.0:
		hp_frac = clampf(health.current_hp / health.max_hp, 0.0, 1.0)

	modifier_component.remove_by_source_prefix("base")
	modifier_component.remove_by_source_prefix("passive")
	## All are threshold-toggled and re-add themselves only on a CHANGE, so a stale value
	## would leave the character permanently without its passive after a rebuild.
	_bloodrage_on = false
	_calm_hands_on = false
	_bastion_armor = 0.0

	_load_character_stats()
	_load_equipped_weapon()
	_apply_passive_mods()
	_apply_passive_tree()
	_load_weapon_ability()
	_load_combo()
	_update_pickup_radius()
	_apply_hitbox_overrides()

	if _weapon_ability != null:
		behavior_component.setup(modifier_component, _weapon_ability.cooldown_base)
	if health != null:
		health.current_hp = clampf(health.max_hp * hp_frac, 1.0, health.max_hp)
		health_changed.emit(health.current_hp, health.max_hp)


func _spawn_burn_patch(pos: Vector2, dmg_per_sec: float, radius: float, duration: float, scene_root: Node) -> void:
	var area := Area2D.new()
	area.top_level        = true
	area.global_position  = pos
	area.collision_layer  = 0
	area.collision_mask   = 2  # enemies
	area.monitoring       = true
	area.monitorable      = false
	scene_root.add_child(area)

	var shape  := CollisionShape2D.new()
	var circle := CircleShape2D.new()
	circle.radius = radius
	shape.shape   = circle
	area.add_child(shape)

	# Ground glow: approximated circle via Polygon2D
	var poly   := Polygon2D.new()
	var pts    := PackedVector2Array()
	for i in 20:
		var a: float = (float(i) / 20.0) * TAU
		pts.append(Vector2(cos(a), sin(a)) * radius)
	poly.polygon = pts
	poly.color   = Color(1.0, 0.30, 0.0, 0.22)
	area.add_child(poly)

	# Fire particles
	var particles := CPUParticles2D.new()
	particles.amount               = 14
	particles.lifetime             = 1.0
	particles.one_shot             = false
	particles.explosiveness        = 0.0
	particles.direction            = Vector2(0.0, -1.0)
	particles.spread               = 40.0
	particles.initial_velocity_min = 15.0
	particles.initial_velocity_max = 50.0
	particles.gravity              = Vector2.ZERO
	particles.scale_amount_min     = 2.0
	particles.scale_amount_max     = 5.0
	particles.color                = Color(1.0, 0.45, 0.05)
	area.add_child(particles)
	particles.emitting = true

	# Track bodies entering / exiting the patch
	var bodies_in_area: Array = []
	area.body_entered.connect(func(b: Node2D): bodies_in_area.append(b))
	area.body_exited.connect(func(b: Node2D): bodies_in_area.erase(b))

	# Damage timer — auto-stops when area is freed
	var player_ref: Node2D = self
	var timer := Timer.new()
	timer.wait_time = 1.0
	timer.one_shot  = false
	area.add_child(timer)
	timer.timeout.connect(func() -> void:
		for body in bodies_in_area.duplicate():
			if is_instance_valid(body) and body.has_method("take_damage") and is_instance_valid(player_ref):
				body.take_damage(HitData.create(dmg_per_sec, "fire", player_ref, body, null))
	)
	timer.start()

	# Fade out then free
	area.get_tree().create_timer(duration - 0.5).timeout.connect(func() -> void:
		if is_instance_valid(area):
			particles.emitting = false
			var t := area.create_tween()
			t.tween_property(area, "modulate:a", 0.0, 0.5)
			t.tween_callback(area.queue_free)
	)


func _set_base_stat(stat_name: String, value: float) -> void:
	## Update a base stat by removing the old "base" modifier and adding a new one.
	for mod in modifier_component.get_all_modifiers():
		if mod.target_tag == stat_name and mod.source_name == "base" and mod.operation == "add":
			modifier_component.remove_modifier(mod)
			break
	_add_modifier(stat_name, "add", value, "base")
