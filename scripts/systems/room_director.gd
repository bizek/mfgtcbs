extends Node

## RoomDirector — the order of a run on a map of rooms (RoomMap).
##
## The passages out of a room are shut until the room is beaten: a fighting room by a number of kills
## the player is never told (EnemySpawnManager.ROOM_KILLS), the miniboss's by its death. A beaten room
## opens its gates and its chest, and nobody else comes until the next room is entered.
##
## The phase follows the fights won, not the distance walked, so the next room is harder than the
## last one whichever way the player goes. The bosses' rooms keep a phase of their own: skipping an
## optional room makes neither boss easier, and beating one makes neither harder.
##
## MainArena owns it, spawns the two bosses and stages the moment (room_beaten). Loaded by path like
## RoomMap.

signal room_beaten(gates_opened: int)
signal chest_opened

const RoomMapScript := preload("res://scripts/systems/room_map.gd")
const GateScript := preload("res://scripts/entities/room_gate.gd")
const ChestScript := preload("res://scripts/entities/room_chest.gd")

const MAX_FIGHT_PHASE: int = 4
const MINIBOSS_PHASE: int = 3
const BOSS_PHASE: int = 5
## Fewest enemies a fight goes on with, by its phase: nobody waits around for the next wave.
const LEAST: Array = [6, 9, 12, 15]
## This many more are there at once when the room is entered.
const OPENING: int = 3
## The bosses bring less company: share of the enemy cap their rooms play with.
const BOSS_CROWD: float = 0.45

var _map: RoomMapScript = null
var _fights_won: int = 0
var _fighting: int = -1            ## index of the room being fought over, -1 between two fights
var _kills_left: Dictionary = {}   ## room index → kills still to go; a room left early keeps its count
var _beaten: Dictionary = {}       ## room index → true
var _gates: Array[GateScript] = []
var _chests: Dictionary = {}       ## room index → ChestScript


## Shut the map up. The path grid must be ready: a gate takes its floor out of it.
func setup(map: RoomMapScript, look: Dictionary, flow_field: FlowField, player: Node2D,
		miniboss_name: String) -> void:
	_map = map
	var miniboss_room: String = map.room_ids[map.miniboss_section] if map.miniboss_section >= 0 else ""
	for passage: Dictionary in map.gates:
		var gate := GateScript.new()
		add_child(gate)
		var hint: String = "SEALED BY %s" % miniboss_name.to_upper() if passage.opener == miniboss_room \
				else "SEALED UNTIL THE ROOM IS CLEAR"
		gate.shut(passage.area, look.gate, passage.opener, hint, flow_field, player)
		_gates.append(gate)
	for room: int in map.chest_spots:
		var chest := ChestScript.new()
		add_child(chest)
		chest.setup(map.chest_spots[room], int(look.chest), room == map.miniboss_section, player)
		chest.opened.connect(chest_opened.emit)
		_chests[room] = chest

	EnemySpawnManager.by_rooms = true
	EventBus.on_death.connect(_on_death)
	GameManager.final_boss_defeated.connect(_on_final_boss_defeated)


## The player walked into this room.
func enter(room: int) -> void:
	if room == _fighting or _beaten.has(room) or _map.room_kinds[room] == "Safe":
		return
	_fighting = room
	match _map.room_kinds[room]:
		"PreBoss":
			GameManager.room_phase = MINIBOSS_PHASE
			EnemySpawnManager.wake_room(_map.block_bounds[room], 0, BOSS_CROWD, 0)
		"Boss":
			GameManager.room_phase = BOSS_PHASE
			EnemySpawnManager.wake_room(_map.block_bounds[room], 0, BOSS_CROWD, 0)
		_:
			if not _kills_left.has(room):
				_kills_left[room] = EnemySpawnManager.room_kills(_fights_won)
			GameManager.room_phase = mini(_fights_won + 1, MAX_FIGHT_PHASE)
			var least: int = LEAST[GameManager.room_phase - 1]
			EnemySpawnManager.wake_room(_map.block_bounds[room], least + OPENING, 1.0, least)


func beat(room: int) -> void:
	_calm(room)
	var opened: int = 0
	for gate: GateScript in _gates:
		if is_instance_valid(gate) and gate.opener == _map.room_ids[room]:
			gate.open()
			opened += 1
	if _chests.has(room):
		_chests[room].unseal()
	room_beaten.emit(opened)


## Nobody comes for this room any more.
func _calm(room: int) -> void:
	_beaten[room] = true
	if room == _fighting:
		_fighting = -1
		EnemySpawnManager.rest()


func _on_final_boss_defeated() -> void:
	_calm(_map.block_count - 1)


func _on_death(entity: Node) -> void:
	if not _kills_left.has(_fighting) or not entity.is_in_group("enemies"):
		return
	_kills_left[_fighting] -= 1
	if _kills_left[_fighting] <= 0:
		_fights_won += 1
		beat(_fighting)
