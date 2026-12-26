class_name TelegraphManager
extends Node
## Manages boss/enemy attack wind-up telegraphs. Ad-hoc Node2D instances
## (no pool — at most a handful live at a time). In headless replay/test runs they are never
## shown, but they are still there: the slam that follows lands on the ground they mark.
##
## API:
##   spawn(effect, source, target) -> Telegraph2D
##   find(source, telegraph_id) -> Telegraph2D  — the ground a slam lands on
##   cancel(source, telegraph_id)  — cancels matching live telegraphs
##   cleanup_entity(entity)         — cancels any telegraph whose source == entity

var _active: Array[Telegraph2D] = []


func _is_headless() -> bool:
	var cm: Node2D = get_parent()
	return cm and cm.get("is_headless") and cm.is_headless


func spawn(effect: SpawnTelegraphEffect, source: Node2D, target: Node2D) -> Telegraph2D:
	## Creates a Telegraph2D, parents it to the current scene (not the caster),
	## configures it, and returns it. One with an id replaces the source's last one with that id.
	if effect == null:
		return null
	if effect.telegraph_id != "":
		cancel(source, effect.telegraph_id)
	var tel := Telegraph2D.new()
	tel.configure(effect, source, target)
	tel.visible = not _is_headless()
	var parent: Node = get_tree().current_scene if get_tree() else null
	if parent == null:
		parent = get_parent()
	parent.add_child(tel)
	_active.append(tel)
	tel.tree_exited.connect(_on_telegraph_freed.bind(tel))
	return tel


func find(source: Node2D, telegraph_id: String) -> Telegraph2D:
	## The warning this source gave under this id, also after its drawing has run out: it is there
	## until the attack ends. Null if there was none.
	for tel in _active:
		if is_instance_valid(tel) and not tel.is_queued_for_deletion() \
				and tel.source == source and tel.telegraph_id == telegraph_id:
			return tel
	return null


func cancel(source: Node2D, telegraph_id: String) -> void:
	## Free any active telegraphs matching both source and id.
	for tel in _active.duplicate():
		if not is_instance_valid(tel):
			continue
		if tel.source == source and tel.telegraph_id == telegraph_id:
			tel.queue_free()


func cleanup_entity(entity: Node2D) -> void:
	## Free any active telegraphs whose source is the given entity.
	## Called when an enemy dies and when its choreography ends or is interrupted.
	for tel in _active.duplicate():
		if not is_instance_valid(tel):
			continue
		if tel.source == entity:
			tel.queue_free()


func _on_telegraph_freed(tel: Telegraph2D) -> void:
	_active.erase(tel)
