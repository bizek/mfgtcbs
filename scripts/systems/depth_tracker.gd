class_name DepthTracker
extends Node

## DepthTracker — follows the player's descent progress (0.0–1.0) and current section, as
## BlockManager.depth_at / section_at report them. Watermarked: progress only ever increases.
## Scene-owned child of MainArena; not an autoload.

signal block_entered(block_index: int)
signal depth_milestone_reached(percent: float)

var depth_progress: float = 0.0

const MILESTONES: Array = [0.25, 0.50, 0.75, 1.00]

var _block_manager: BlockManager = null
var _player: Node2D = null
var _last_block_index: int = -1
var _milestones_hit: Array[bool] = [false, false, false, false]


func setup(block_manager: BlockManager, player: Node2D) -> void:
	_block_manager = block_manager
	_player = player
	depth_progress = 0.0
	_last_block_index = -1
	for i: int in range(_milestones_hit.size()):
		_milestones_hit[i] = false


func _process(_delta: float) -> void:
	if _block_manager == null or _player == null:
		return
	if _block_manager.block_bounds.is_empty():
		return

	var pos: Vector2 = _player.global_position
	depth_progress = maxf(depth_progress, _block_manager.depth_at(pos))

	var block_idx: int = _block_manager.section_at(pos)
	if block_idx >= 0 and block_idx != _last_block_index:
		_last_block_index = block_idx
		block_entered.emit(block_idx)

	for i: int in range(MILESTONES.size()):
		if not _milestones_hit[i] and depth_progress >= float(MILESTONES[i]):
			_milestones_hit[i] = true
			depth_milestone_reached.emit(float(MILESTONES[i]))
