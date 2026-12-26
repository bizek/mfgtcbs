extends Node

## AudioManager — pooled, EventBus-driven audio playback. Autoload (audio must
## work in both hub and arena; combat subsystems under CombatOrchestrator die
## with the arena scene, so a scene-owned node can't own music or hub SFX).
##
## Owns four fixed pools, created once in _ready(), never destroyed:
##   • 10 AudioStreamPlayer   — global/UI SFX (player-centric feedback, pickups, UI)
##   • 16 AudioStreamPlayer2D — positional combat SFX (hits, deaths, statuses)
##   •  2 AudioStreamPlayer   — music (current track + crossfade target)
##   •  1 AudioStreamPlayer   — dedicated loop voice (extraction channel hum)
##   •  1 AudioStreamPlayer   — channel-loop voice (held-ability beds)
## Worst-case simultaneous voices = 30, bounded by the pools regardless of how
## many combat events fire. Per-sound limiting (max_per_frame K, min_interval_ms,
## -2 dB stacking falloff) keeps the loudest frame from clipping; see
## docs/audio_pipeline.md for the math.
##
## Gameplay code never calls this directly for combat sounds — everything routes
## through EventBus / manager signals. Direct calls are only for non-EventBus
## moments: play_ui() for UI clicks, play_music() at hub/menu load.
##
## New sound = new entry in SoundTable (data/factories/sound_table.gd).
## Missing file → one warning at first play, then silent no-op.

const GLOBAL_POOL_SIZE := 10
const POSITIONAL_POOL_SIZE := 16
const CROSSFADE_DURATION := 1.5
const POSITIONAL_MAX_DISTANCE := 480.0  ## ~1.5 view-widths at 640x360 — off-screen combat fades out

const DEFAULT_PITCH_VARIANCE := 0.08
const DEFAULT_MAX_PER_FRAME := 2
const DEFAULT_MIN_INTERVAL_MS := 30
const STACK_FALLOFF_DB := -2.0  ## each extra same-frame instance of a sound plays quieter

# --- Pools ---
var _global_pool: Array[AudioStreamPlayer] = []
var _global_next: int = 0
var _pos_pool: Array[AudioStreamPlayer2D] = []
var _pos_next: int = 0
var _music_players: Array[AudioStreamPlayer] = []
var _music_active: int = 0  ## index into _music_players of the audible track
var _loop_player: AudioStreamPlayer = null
## SECOND, independent loop slot for held combat channels. It is deliberately not the same
## player as _loop_player: the extraction hum is a gameplay cue with real stakes, and a player
## who channels an ability while standing in the extraction zone must not silence it. Two slots,
## two owners, no interference.
var _channel_loop_player: AudioStreamPlayer = null

# --- Preloaded streams ---
var _sfx_streams: Dictionary = {}    ## sound_id -> Array[AudioStream] (only files that exist)
var _music_streams: Dictionary = {}  ## music_id -> AudioStream

# --- Limiter state ---
var _frame_counts: Dictionary = {}   ## sound_id -> instances played this frame (cleared each frame)
var _last_play_ms: Dictionary = {}   ## sound_id -> Time.get_ticks_msec() of last play
var _missing_warned: Dictionary = {} ## sound_id -> true once we've warned about a missing file

# --- Music state ---
var _current_music_id: String = ""
var _music_before_boss: String = ""  ## biome track to restore after final_boss_defeated
var _music_tween: Tween = null
var _active_loop_id: String = ""
var _active_channel_loop_id: String = ""


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS  ## UI sounds must play while paused
	_build_pools()
	_preload_streams()
	_connect_signals()


func _process(_delta: float) -> void:
	_frame_counts.clear()


# ── Pool construction ─────────────────────────────────────────────────────────

func _build_pools() -> void:
	for i in GLOBAL_POOL_SIZE:
		var p := AudioStreamPlayer.new()
		p.bus = Settings.BUS_SFX
		add_child(p)
		_global_pool.append(p)

	for i in POSITIONAL_POOL_SIZE:
		var p2 := AudioStreamPlayer2D.new()
		p2.bus = Settings.BUS_SFX
		p2.max_distance = POSITIONAL_MAX_DISTANCE
		add_child(p2)
		_pos_pool.append(p2)

	for i in 2:
		var m := AudioStreamPlayer.new()
		m.bus = Settings.BUS_MUSIC
		m.finished.connect(_on_music_finished.bind(i))
		add_child(m)
		_music_players.append(m)

	## Both loop voices loop NATIVELY (the streams are flagged in _loop_natively at preload), so
	## neither listens for `finished`. Restarting on `finished` used to leave a gap of a mix buffer
	## plus a frame at every wrap: a click every 2 s on the channel beds, however clean the seam.
	_loop_player = AudioStreamPlayer.new()
	_loop_player.bus = Settings.BUS_SFX
	add_child(_loop_player)

	_channel_loop_player = AudioStreamPlayer.new()
	_channel_loop_player.bus = Settings.BUS_SFX
	add_child(_channel_loop_player)


func _preload_streams() -> void:
	## All loading happens here at boot — no load() calls during combat.
	for sound_id in SoundTable.ALL:
		var entry: Dictionary = SoundTable.ALL[sound_id]
		var streams: Array = []
		for path in entry.get("streams", []):
			if ResourceLoader.exists(path):
				var stream: AudioStream = load(path)
				if stream:
					if entry.get("loop", false):
						_loop_natively(stream)
					streams.append(stream)
		if not streams.is_empty():
			_sfx_streams[sound_id] = streams

	for music_id in SoundTable.MUSIC:
		var path: String = SoundTable.MUSIC[music_id].get("stream", "")
		if ResourceLoader.exists(path):
			var stream: AudioStream = load(path)
			if stream:
				_music_streams[music_id] = stream


func _connect_signals() -> void:
	# Combat (EventBus)
	EventBus.on_hit_dealt.connect(_on_hit_dealt)
	EventBus.on_ability_used.connect(_on_ability_used)
	EventBus.on_crit.connect(_on_crit)
	EventBus.on_kill.connect(_on_kill)
	EventBus.on_death.connect(_on_death)
	EventBus.on_block.connect(_on_block)
	EventBus.on_dodge.connect(_on_dodge)
	EventBus.on_status_applied.connect(_on_status_applied)
	EventBus.on_pickup.connect(_on_pickup)
	EventBus.on_combo_step.connect(_on_combo_step)
	EventBus.on_combo_dropped.connect(_on_combo_dropped)

	# Run lifecycle (GameManager)
	GameManager.run_started.connect(_on_run_started)
	GameManager.player_revived.connect(_on_run_started)   ## the death faded the music out
	GameManager.final_boss_spawned.connect(_on_final_boss_spawned)
	GameManager.final_boss_defeated.connect(_on_final_boss_defeated)
	## Both endings stop the music — abandoning shouldn't leave combat music running into the hub.
	GameManager.run_failed.connect(func(_abandoned: bool): _on_player_died())
	GameManager.extraction_successful.connect(_on_extraction_successful)
	GameManager.extraction_window_opened.connect(_on_extraction_window_opened)

	# Extraction channel (ExtractionManager)
	ExtractionManager.extraction_channel_started.connect(_on_extraction_channel_started)
	ExtractionManager.extraction_interrupted.connect(_on_extraction_interrupted)
	ExtractionManager.extraction_complete.connect(_on_extraction_channel_complete)

	# Progression
	UpgradeManager.level_up_ready.connect(_on_level_up_ready)


# ── Public API ────────────────────────────────────────────────────────────────

## Play a sound by table ID. Pass a world position for positional sounds;
## positional entries with no position fall back to the global pool.
## pitch_semitones shifts the whole sound up/down on top of the table's random
## variance (combo cadence ladder — docs/combo_feedback_spec.md).
func play(sound_id: String, world_pos: Variant = null, pitch_semitones: float = 0.0) -> void:
	var entry: Dictionary = SoundTable.ALL.get(sound_id, {})
	if entry.is_empty():
		if not _missing_warned.has(sound_id):
			_missing_warned[sound_id] = true
			push_warning("[AudioManager] Unknown sound_id '%s' — no SoundTable entry" % sound_id)
		return

	var streams: Array = _sfx_streams.get(sound_id, [])
	if streams.is_empty():
		if not _missing_warned.has(sound_id):
			_missing_warned[sound_id] = true
			push_warning("[AudioManager] No audio file on disk for '%s' — muting it" % sound_id)
		return

	# Limiting: allow up to K instances within one frame (composite hits layer),
	# but across frames throttle to min_interval_ms (zero-cooldown spam defense).
	var count: int = _frame_counts.get(sound_id, 0)
	var max_per_frame: int = entry.get("max_per_frame", DEFAULT_MAX_PER_FRAME)
	if count >= max_per_frame:
		return
	if count == 0:
		var now: int = Time.get_ticks_msec()
		var min_interval: int = entry.get("min_interval_ms", DEFAULT_MIN_INTERVAL_MS)
		if now - int(_last_play_ms.get(sound_id, -100000)) < min_interval:
			return
		_last_play_ms[sound_id] = now
	_frame_counts[sound_id] = count + 1

	var stream: AudioStream = streams[randi() % streams.size()]
	var volume_db: float = entry.get("volume_db", 0.0) + STACK_FALLOFF_DB * count
	var variance: float = entry.get("pitch_variance", DEFAULT_PITCH_VARIANCE)
	## "pitch_semitones" on the ENTRY is a fixed re-voicing of the source file, on top of the
	## per-play argument and the random variance. The library is small and mostly CC0, so several
	## sounds are the same file wearing a different pitch — this is the knob that lets one asset
	## serve as two without duplicating an .ogg on disk.
	var base_semitones: float = entry.get("pitch_semitones", 0.0)
	var pitch: float = (1.0 + randf_range(-variance, variance)) \
		* pow(2.0, (pitch_semitones + base_semitones) / 12.0)
	var bus: String = entry.get("bus", Settings.BUS_SFX)

	if entry.get("loop", false):
		_start_loop(sound_id, stream, volume_db, bus)
		return

	if entry.get("positional", false) and world_pos is Vector2:
		var p2 := _acquire_positional()
		p2.global_position = world_pos
		p2.stream = stream
		p2.volume_db = volume_db
		p2.pitch_scale = pitch
		p2.bus = bus
		p2.play()
	else:
		var p := _acquire_global()
		p.stream = stream
		p.volume_db = volume_db
		p.pitch_scale = pitch
		p.bus = bus
		p.play()


## UI sounds — call sites are hub panels / menus (non-EventBus moments).
func play_ui(sound_id: String) -> void:
	play(sound_id)


## Crossfade to a music track by table ID. No-op if it's already playing.
func play_music(music_id: String) -> void:
	if music_id == _current_music_id:
		return
	_current_music_id = music_id

	var stream: AudioStream = _music_streams.get(music_id)
	if stream == null:
		if not _missing_warned.has(music_id):
			_missing_warned[music_id] = true
			push_warning("[AudioManager] No music file on disk for '%s' — fading out instead" % music_id)
		stop_music()
		return

	var volume_db: float = SoundTable.MUSIC[music_id].get("volume_db", 0.0)
	var outgoing: AudioStreamPlayer = _music_players[_music_active]
	_music_active = 1 - _music_active
	var incoming: AudioStreamPlayer = _music_players[_music_active]

	incoming.stream = stream
	incoming.volume_db = -40.0
	incoming.play()

	if _music_tween and _music_tween.is_valid():
		_music_tween.kill()
	_music_tween = create_tween().set_parallel(true)
	_music_tween.tween_property(incoming, "volume_db", volume_db, CROSSFADE_DURATION)
	if outgoing.playing:
		_music_tween.tween_property(outgoing, "volume_db", -40.0, CROSSFADE_DURATION)
		_music_tween.chain().tween_callback(outgoing.stop)


## Fade out whatever music is playing.
func stop_music(fade_duration: float = 1.0) -> void:
	_current_music_id = ""
	if _music_tween and _music_tween.is_valid():
		_music_tween.kill()
	var player: AudioStreamPlayer = _music_players[_music_active]
	if not player.playing:
		return
	_music_tween = create_tween()
	_music_tween.tween_property(player, "volume_db", -40.0, fade_duration)
	_music_tween.tween_callback(player.stop)


func stop_loop() -> void:
	_active_loop_id = ""
	_loop_player.stop()


## Start the sustained bed for a HELD combat channel (Immolate, Bramble Barrage, Bone Barrage,
## Taunt, Dictum, Reckoning's dome…). Call from the channel's start hook; always pair it with
## stop_channel_loop().
##
## Why a channel needs this at all: a channel's per-beat sounds only fire when the beat CONNECTS
## (they ride on_hit_dealt). Hold one while missing and the ability is completely silent, so
## there is no audio difference between "channelling into empty air" and "not channelling".
## The bed is what says the ability is live.
##
## Re-calling with the id already playing is a no-op, so a per-beat call site is safe.
func play_channel_loop(sound_id: String) -> void:
	if sound_id == "":
		return
	if _active_channel_loop_id == sound_id and _channel_loop_player.playing:
		return
	var entry: Dictionary = SoundTable.ALL.get(sound_id, {})
	if entry.is_empty():
		if not _missing_warned.has(sound_id):
			_missing_warned[sound_id] = true
			push_warning("[AudioManager] Unknown channel loop id '%s'" % sound_id)
		return
	var streams: Array = _sfx_streams.get(sound_id, [])
	if streams.is_empty():
		## No file on disk yet — stay silent rather than substituting something wrong.
		if not _missing_warned.has(sound_id):
			_missing_warned[sound_id] = true
			push_warning("[AudioManager] No audio file for channel loop '%s' — silent" % sound_id)
		return
	_active_channel_loop_id = sound_id
	_channel_loop_player.stream = streams[0]
	_channel_loop_player.volume_db = entry.get("volume_db", -14.0)
	_channel_loop_player.pitch_scale = pow(2.0, float(entry.get("pitch_semitones", 0.0)) / 12.0)
	_channel_loop_player.bus = entry.get("bus", Settings.BUS_SFX)
	_channel_loop_player.play()


func stop_channel_loop() -> void:
	_active_channel_loop_id = ""
	_channel_loop_player.stop()


## Make a stream wrap sample-accurately inside the mixer. Set here rather than in each file's
## .import so a newly installed loop (whose fresh .import defaults to loop=false) loops anyway.
## The imported resource is shared, but only AudioManager plays these streams.
func _loop_natively(stream: AudioStream) -> void:
	if stream is AudioStreamOggVorbis:
		(stream as AudioStreamOggVorbis).loop = true
		(stream as AudioStreamOggVorbis).loop_offset = 0.0
	elif stream is AudioStreamWAV:
		var wav := stream as AudioStreamWAV
		wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
		wav.loop_begin = 0
		wav.loop_end = int(round(wav.get_length() * float(wav.mix_rate)))
	elif stream is AudioStreamMP3:
		(stream as AudioStreamMP3).loop = true
	else:
		push_warning("[AudioManager] %s can't loop natively — it will play once" % stream.get_class())


# ── Audition (Training Room sound picker) ─────────────────────────────────────
## Debug-only stand-ins: a candidate take loaded straight from disk replaces a sound's shipped
## streams in memory, so it can be judged where it actually plays — on the real event, at the
## entry's real volume and pitch, under the real mix. Nothing on disk or in SoundTable changes;
## the shipped streams come back on audition_clear(). Lives here, not on the panel, because a
## class swap reloads the training room and the stand-in must survive that.

var _audition: Dictionary = {}          ## sound_id -> absolute path of the take standing in
var _audition_shipped: Dictionary = {}  ## sound_id -> the shipped stream Array, for restore


## Stand the take at `path` (absolute, .wav/.ogg/.mp3) in for `sound_id`. Returns false if the
## file can't be read; the sound is left as it was.
func audition_take(sound_id: String, path: String) -> bool:
	var entry: Dictionary = SoundTable.ALL.get(sound_id, {})
	if entry.is_empty():
		return false
	var stream: AudioStream = null
	match path.get_extension().to_lower():
		"ogg": stream = AudioStreamOggVorbis.load_from_file(path)
		"wav": stream = AudioStreamWAV.load_from_file(path)
		"mp3": stream = AudioStreamMP3.load_from_file(path)
	if stream == null:
		push_warning("[AudioManager] Audition: could not load '%s'" % path)
		return false
	if entry.get("loop", false):
		_loop_natively(stream)
	if not _audition_shipped.has(sound_id):
		_audition_shipped[sound_id] = _sfx_streams.get(sound_id, [])
	_audition[sound_id] = path
	_sfx_streams[sound_id] = [stream]
	_restart_if_looping(sound_id)
	return true


func audition_clear(sound_id: String) -> void:
	if not _audition_shipped.has(sound_id):
		return
	var shipped: Array = _audition_shipped[sound_id]
	if shipped.is_empty():
		_sfx_streams.erase(sound_id)
	else:
		_sfx_streams[sound_id] = shipped
	_audition_shipped.erase(sound_id)
	_audition.erase(sound_id)
	_restart_if_looping(sound_id)


## Every stand-in back to its shipped sound: the bench swapping whole sets, or the player leaving
## the room. Asked of this dictionary, not of the bench's own list of sounds, because that list is
## rebuilt by a rescan and can lose a sound that still has a take standing in.
func audition_clear_all() -> void:
	for sound_id: String in _audition_shipped.keys():
		audition_clear(sound_id)


## "" when the shipped sound is playing.
func audition_path(sound_id: String) -> String:
	return _audition.get(sound_id, "")


## What `sound_id` plays right now (a stand-in take while one is set). For the bench's preview
## voice, which can't borrow the channel voice: the player re-asserts that one every frame.
func streams_for(sound_id: String) -> Array:
	return _sfx_streams.get(sound_id, [])


## A held channel keeps droning while takes are cycled, so swap the stream under it.
func _restart_if_looping(sound_id: String) -> void:
	var streams: Array = _sfx_streams.get(sound_id, [])
	if streams.is_empty():
		return
	if _active_channel_loop_id == sound_id and _channel_loop_player.playing:
		_channel_loop_player.stream = streams[0]
		_channel_loop_player.play()
	if _active_loop_id == sound_id and _loop_player.playing:
		_loop_player.stream = streams[0]
		_loop_player.play()


# ── Pool acquisition (round-robin with steal, house style) ────────────────────

func _acquire_global() -> AudioStreamPlayer:
	## Prefer an idle player; if all are busy, steal the next slot round-robin —
	## the oldest sounds are the most expendable during heavy combat.
	for i in GLOBAL_POOL_SIZE:
		var idx := (_global_next + i) % GLOBAL_POOL_SIZE
		if not _global_pool[idx].playing:
			_global_next = (idx + 1) % GLOBAL_POOL_SIZE
			return _global_pool[idx]
	var stolen := _global_pool[_global_next]
	_global_next = (_global_next + 1) % GLOBAL_POOL_SIZE
	return stolen


func _acquire_positional() -> AudioStreamPlayer2D:
	for i in POSITIONAL_POOL_SIZE:
		var idx := (_pos_next + i) % POSITIONAL_POOL_SIZE
		if not _pos_pool[idx].playing:
			_pos_next = (idx + 1) % POSITIONAL_POOL_SIZE
			return _pos_pool[idx]
	var stolen := _pos_pool[_pos_next]
	_pos_next = (_pos_next + 1) % POSITIONAL_POOL_SIZE
	return stolen


func _start_loop(sound_id: String, stream: AudioStream, volume_db: float, bus: String) -> void:
	if _active_loop_id == sound_id and _loop_player.playing:
		return
	_active_loop_id = sound_id
	_loop_player.stream = stream
	_loop_player.volume_db = volume_db
	_loop_player.bus = bus
	_loop_player.play()


func _on_music_finished(index: int) -> void:
	if index == _music_active and _current_music_id != "":
		_music_players[index].play()


# ── Helpers ───────────────────────────────────────────────────────────────────

func _entity_pos(entity: Variant) -> Variant:
	if entity is Node2D and is_instance_valid(entity):
		return (entity as Node2D).global_position
	return null


# ── EventBus handlers ─────────────────────────────────────────────────────────

func _on_hit_dealt(source: Variant, target: Variant, hit_data: Variant) -> void:
	var damage_type: String = "Physical"
	if hit_data is HitData:
		damage_type = hit_data.damage_type
	elif hit_data is Dictionary:
		damage_type = hit_data.get("damage_type", "Physical")
	var sound_id: String = SoundTable.HIT_SOUND_BY_DAMAGE_TYPE.get(damage_type, "sfx_hit_physical")
	play(sound_id, _entity_pos(target))


## A hit plays exactly ONE sound here — the damage-type impact. Combo swing SFX are emitted by
## the player at the hit FRAME instead (player.choreo_on_phase_hit): the light chain via
## on_combo_step's pitch ladder, the heavy directly. This used to also play "sfx_swing_heavy"
## off the hit, which doubled up on projectile heavies — a melee whoosh landing wherever the
## bolt hit, a beat after the actual swing (Ben, The Devout's RMB tap, 2026-07-26).


## Weapon/ability fire (task 15 "weapon fire" P2). Fires on every ability release:
## player weapons emit from _fire_pending_shot, enemies from animated-ability and
## choreography starts (a whoosh on the wind-up doubles as an audio telegraph).
## Combo abilities are excluded — their swing SFX rides the on-hit path above.
const SKILL_SOUND_BY_CATEGORY: Dictionary = {
	"Buff": "sfx_skill_buff",
	"Offensive": "sfx_skill_offensive",
	"Movement": "sfx_skill_movement",
	"Summon": "sfx_summon_arrive",
}

func _on_ability_used(source: Variant, ability: Variant) -> void:
	if not (ability is AbilityDefinition):
		return
	## Q/E skills (SkillComponent.trigger, task 15 close-out): category is tags[1], set per-skill
	## in SkillFactory._ability() — "Buff"/"Offensive"/"Movement"/"Summon". A summon's spawn also
	## gets its own arrival stinger from the host spawn hook, so this branch covers the CAST only.
	if ability.tags.has("Skill"):
		var category: String = ability.tags[1] if ability.tags.size() > 1 else "Offensive"
		play(SKILL_SOUND_BY_CATEGORY.get(category, "sfx_skill_offensive"), _entity_pos(source))
		return
	if ability.tags.has("Combo"):
		return
	if ability.tags.has("Melee"):
		play("sfx_melee_swing_arc", _entity_pos(source))
	else:
		play("sfx_projectile_fire", _entity_pos(source))


## Combo cadence ladder (docs/combo_feedback_spec.md, mechanism A): each light-chain step plays
## the swing one step higher — +1.5 semitones per node, capped at +6 (5 steps of climb). The
## player's own taps are the metronome; depth resets on chain end, so the next chain starts low
## again — that reset IS the audible "ladder dropped" cue.
const COMBO_LADDER_SEMITONES := 1.5
const COMBO_LADDER_CAP_SEMITONES := 6.0

func _on_combo_step(entity: Variant, depth: int, _is_finisher: bool) -> void:
	var offset: float = minf(COMBO_LADDER_SEMITONES * float(depth - 1), COMBO_LADDER_CAP_SEMITONES)
	play("sfx_combo_step", _entity_pos(entity), offset)


## Chain-drop "exhale" (mechanism E): soft downward breath when a chain at depth >= 2 times out.
## Interrupts (dash/hurt/stun) and finishers stay silent — the player already knows why those ended.
func _on_combo_dropped(entity: Variant, _depth: int) -> void:
	play("sfx_combo_drop", _entity_pos(entity))


func _on_crit(_source: Variant, _target: Variant, _hit_data: Variant) -> void:
	play("sfx_crit")


func _on_kill(_killer: Variant, victim: Variant) -> void:
	play("sfx_kill", _entity_pos(victim))


func _on_death(entity: Variant) -> void:
	if not is_instance_valid(entity):
		return
	if entity.is_in_group("player"):
		play("sfx_death_player")
		return
	if entity.get("is_elite"):
		play("sfx_death_enemy_elite", _entity_pos(entity))
	else:
		play("sfx_death_enemy_normal", _entity_pos(entity))


func _on_block(_source: Variant, target: Variant, _hit_data: Variant, _mitigated: float) -> void:
	play("sfx_block", _entity_pos(target))


func _on_dodge(_source: Variant, target: Variant, _hit_data: Variant) -> void:
	play("sfx_dodge", _entity_pos(target))


func _on_status_applied(_source: Variant, target: Variant, status_id: String, _stacks: int) -> void:
	## Unmapped statuses are silent by design — no warning.
	var sound_id: String = SoundTable.STATUS_SOUND.get(status_id, "")
	if sound_id != "":
		play(sound_id, _entity_pos(target))


func _on_pickup(_entity: Variant, pickup_type: String) -> void:
	var sound_id: String = SoundTable.PICKUP_SOUND.get(pickup_type, "")
	if sound_id != "":
		play(sound_id)


# ── Lifecycle handlers ────────────────────────────────────────────────────────

func _on_run_started() -> void:
	## Safety net: a loop that leaked from the previous run (e.g. an extraction
	## channel that never resolved) must not follow the player into a new one.
	stop_loop()
	stop_channel_loop()
	play_music(LevelData.get_music_id(GameManager.current_level))


func _on_final_boss_spawned(_display_name: String) -> void:
	_music_before_boss = _current_music_id
	play("sfx_boss_intro")
	play_music("mus_boss")


func _on_final_boss_defeated() -> void:
	play("sfx_death_enemy_boss")
	if _music_before_boss != "":
		play_music(_music_before_boss)
		_music_before_boss = ""


func _on_player_died() -> void:
	stop_loop()
	## Death interrupts the runner, but the loop is stopped here too so a death that races
	## the interrupt can't leave a channel droning over the death screen.
	stop_channel_loop()
	stop_music(2.0)


func _on_extraction_successful() -> void:
	play("sfx_extraction_channel_complete")
	stop_music(2.0)


func _on_extraction_window_opened() -> void:
	play("sfx_extraction_warning")


func _on_extraction_channel_started() -> void:
	play("sfx_extraction_channel_start")
	play("sfx_extraction_channel_loop")


func _on_extraction_interrupted() -> void:
	stop_loop()
	play("sfx_extraction_interrupted")


func _on_extraction_channel_complete() -> void:
	stop_loop()


func _on_level_up_ready(_choices: Array) -> void:
	play("sfx_level_up")
