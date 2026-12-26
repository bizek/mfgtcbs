extends CanvasLayer


## InsurancePanel — in-run UI to designate one item as insured.
## Toggle with the "insurance" action ([I] / D-pad Up) during a run.
## Requires the insurance_license Workshop upgrade.
## Lists all at-risk items (collected weapons, collected mods, mid-run equipped mods, trinkets).
## Pressing "Insure" on an item replaces any previous insured item.

## Tallest the item list gets before it scrolls: the panel around it needs 91 of the 360 px.
const LIST_MAX_H: float = 240.0

var _panel: ColorRect
var _scroll: ScrollContainer
var _item_vbox: VBoxContainer
var _items: Array = []  ## what the rows show, see _rebuild_rows
var _rows: Array = []  ## [{item: {id, type, display}, label: Label, btn: Button}]
## Which copy is insured when the bag holds the same trinket twice. GameManager only stores the
## id and keeps one copy, so without this both rows would claim to be insured.
var _insured_copy: int = 0


func _ready() -> void:
	layer = 120  ## Below pause menu (126), above game layer
	process_mode = Node.PROCESS_MODE_ALWAYS
	_build_ui()
	visible = false
	GameManager.insured_item_changed.connect(func(_id: String): _refresh_rows())
	GameManager.loot_changed.connect(func(_v: float): if visible: _rebuild_rows())
	## The run can end while it is open, and the end screens lie on a lower layer.
	GameManager.run_failed.connect(hide.unbind(1))
	GameManager.extraction_successful.connect(hide)


func _unhandled_input(event: InputEvent) -> void:
	## Close on Esc/Ⓑ if panel is open (before pause menu grabs it) — checked
	## via the ui_cancel action so a joypad's back button works too, not just
	## the keyboard Escape key the "I" toggle itself is bound to.
	if visible and event.is_action_pressed("ui_cancel"):
		visible = false
		get_viewport().set_input_as_handled()
		return

	## Action-based toggle so a controller can open the panel too (D-pad Up by
	## default — see the "insurance" action in project.godot).
	if not event.is_action_pressed("insurance"):
		return

	var state := GameManager.current_state
	var in_run: bool = state == GameManager.GameState.RUN_ACTIVE \
			or state == GameManager.GameState.EXTRACTING
	if not in_run:
		return
	if not ProgressionManager.has_upgrade("insurance_license"):
		return

	if visible:
		visible = false
	else:
		_rebuild_rows()
		visible = true
		UINav.focus_first(_panel)
	get_viewport().set_input_as_handled()


func _build_ui() -> void:
	## Full-screen semi-transparent backdrop
	var backdrop := ColorRect.new()
	backdrop.color = Color(0.0, 0.0, 0.0, 0.55)
	backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)

	## Centered panel
	var pc := PanelContainer.new()
	pc.set_anchors_preset(Control.PRESET_CENTER)
	pc.grow_horizontal = Control.GROW_DIRECTION_BOTH
	pc.grow_vertical = Control.GROW_DIRECTION_BOTH
	backdrop.add_child(pc)

	var bg := StyleBoxFlat.new()
	bg.bg_color = Color(0.06, 0.06, 0.12, 0.95)
	bg.set_corner_radius_all(4)
	bg.anti_aliasing = false   ## rounded StyleBoxFlats default to AA, which feathers a sub-pixel fringe on every edge — off-grid in a 640x360 pixel UI
	bg.set_content_margin_all(12.0)
	pc.add_theme_stylebox_override("panel", bg)

	var outer := VBoxContainer.new()
	outer.custom_minimum_size = Vector2(240.0, 0.0)
	outer.add_theme_constant_override("separation", 6)
	pc.add_child(outer)

	var title := Label.new()
	title.text = "INSURANCE"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	outer.add_child(title)

	var sep := HSeparator.new()
	outer.add_child(sep)

	var sub_lbl := Label.new()
	sub_lbl.text = "Insure one item - it survives on death."
	sub_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sub_lbl.modulate = Color(0.65, 0.65, 0.72)
	outer.add_child(sub_lbl)

	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	outer.add_child(_scroll)

	## The selection frame is drawn 2 px outside its button, and the scroll box cuts off what
	## sticks out, so the rows keep this far from its edge.
	var room := MarginContainer.new()
	room.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for side: String in ["left", "top", "right", "bottom"]:
		room.add_theme_constant_override("margin_" + side, 3)
	_scroll.add_child(room)

	_item_vbox = VBoxContainer.new()
	_item_vbox.add_theme_constant_override("separation", 4)
	room.add_child(_item_vbox)

	var glyph_bar := GlyphBar.build([["confirm", "Insure"], ["back", "Close"]])
	outer.add_child(glyph_bar)

	_panel = backdrop


func _rebuild_rows() -> void:
	var items: Array = []

	for w in GameManager.collected_weapons:
		var display: String = WeaponData.ALL.get(w, {}).get("display_name", w)
		items.append({"id": w, "type": "weapon", "display": "[Weapon] " + display})

	for m in GameManager.collected_mods:
		## Unified lookup so class mods (task 31) show their name, not the raw id.
		var m_name: String = ModApplicability.get_mod(m).get("name", m)
		items.append({"id": m, "type": "mod", "display": "[Mod] " + m_name})

	## run_equipped_mods is keyed by CHARACTER since 2026-08-08 (mod slots moved off weapons).
	for char_id in GameManager.run_equipped_mods:
		for slot in GameManager.run_equipped_mods[char_id]:
			var mod_id: String = GameManager.run_equipped_mods[char_id][slot]
			var m_display: String = ModApplicability.get_mod(mod_id).get("name", mod_id)
			items.append({
				"id": mod_id,
				"type": "equipped_mod",
				"display": "[Mod] %s (slot %d)" % [m_display, int(slot) + 1]
			})

	var trinkets: Array = GameManager.collected_trinkets
	for i: int in trinkets.size():
		var t: String = trinkets[i]
		items.append({
			"id": t,
			"type": "trinket",
			"copy": trinkets.slice(0, i).count(t),
			"display": "[Trinket] " + str(TrinketData.ALL.get(t, {}).get("display_name", t)),
			"effect": TrinketData.describe(t),
			"color": LootTables.RARITY_COLORS.get(TrinketData.get_rarity(t), Color.WHITE),
		})

	## Every coin picked up while the panel is open ends up here. Rebuilding for those would drop
	## the controller's focus each time, so the rows stay until the list itself changes.
	if items == _items and _item_vbox.get_child_count() > 0:
		return
	_items = items

	for child in _item_vbox.get_children():
		_item_vbox.remove_child(child)   ## now, not at frame end, or it still counts in _fit_list
		child.queue_free()
	_rows.clear()

	if items.is_empty():
		var empty := Label.new()
		empty.text = "No items at risk this run."
		empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		empty.modulate = Color(0.55, 0.55, 0.62)
		_item_vbox.add_child(empty)
		_fit_list()
		return

	for item in items:
		var hbox := HBoxContainer.new()
		hbox.add_theme_constant_override("separation", 6)
		_item_vbox.add_child(hbox)

		var text := VBoxContainer.new()
		text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		text.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		text.add_theme_constant_override("separation", 0)
		hbox.add_child(text)

		var lbl := Label.new()
		text.add_child(lbl)
		if item.has("effect"):
			## White under the tint from _refresh_rows, or the theme's bone text dulls the rarity colour.
			lbl.add_theme_color_override("font_color", Color.WHITE)
			var effect := Label.new()
			effect.text = "  " + str(item["effect"])
			text.add_child(effect)

		var btn := Button.new()
		btn.custom_minimum_size = Vector2(64.0, 0.0)
		btn.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		hbox.add_child(btn)

		btn.pressed.connect(func():
			_insured_copy = item.get("copy", 0)
			GameManager.set_insured_item(item["id"]))

		_rows.append({"item": item, "label": lbl, "btn": btn})

	_refresh_rows()
	_fit_list()
	UINav.wire_scroll_follow(_scroll)
	UINav.refocus_if_lost(_panel)


## As tall as its rows, up to LIST_MAX_H; a ScrollContainer asks for no height of its own.
func _fit_list() -> void:
	var list: Control = _scroll.get_child(0)
	_scroll.custom_minimum_size.y = minf(list.get_combined_minimum_size().y, LIST_MAX_H)


func _refresh_rows() -> void:
	var insured: String = GameManager.insured_item
	for row in _rows:
		var item: Dictionary = row["item"]
		var lbl: Label = row["label"]
		var btn: Button = row["btn"]
		var is_insured: bool = item["id"] == insured and item.get("copy", 0) == _insured_copy

		if is_insured:
			lbl.text = "[*] " + item["display"]
			lbl.modulate = Color(1.0, 0.88, 0.22)
			btn.text = "INSURED"
			btn.disabled = true
		else:
			lbl.text = item["display"]
			lbl.modulate = item.get("color", Color(0.82, 0.82, 0.87))
			btn.text = "Insure"
			btn.disabled = false
