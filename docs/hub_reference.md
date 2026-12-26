# Hub Reference

The hub is a single room with seven interactive stations. The player walks between them between runs. Getting from "run just ended" to "next run starting" is intentionally fast — under 60 seconds if the player wants to go straight in.

Esc (Start on a controller) with no panel open leads to the main menu: settings, credits, quit and, in debug mode, the Training Room. CONTINUE leads back to the hub.

---

## Stations

### Armory
Select starting weapons, weapon mods, and trinkets for the next run. Trinkets live in one stash that all characters share (`data/trinkets.gd`): each character wears two, a worn one leaves the stash, and swapping or removing it puts it back. Each character also has three slots for mods of their own class (`data/class_mods.gd`), which work the same way: a worn mod leaves the collection, a swap puts the old one back. This is the primary loadout screen — the combination of weapon + mods defines run identity. Script: `hub_armory_panel.gd`.

### Research Terminal
Spend resources to activate Blueprints, permanently adding new weapons or mods to the run drop pool. Once activated, the item will appear in future drops. Blueprint cost is medium; worthwhile when a weapon or mod suits a planned build direction. Script: `hub_research_panel.gd`.

### Roster
View and unlock characters. The Drifter is the starting character; others are purchased with resources. Each character has a unique starting weapon, a passive ability, and adjusted base stats. No forced unlock order — the player saves toward whichever character interests them. Script: `hub_roster_panel.gd`.

### Workshop
Purchase permanent hub upgrades:

| Upgrade | Effect |
|---------|--------|
| Insurance License | Unlocks the ability to insure one item per run (saved on death). |
| Armory Expansion I | +1 starting weapon slot (start with 2 weapons). |
| Armory Expansion II | +1 starting weapon slot (start with 3 weapons). |
| Artifact Chamber I | Unlock 2nd artifact equipment slot. |
| Artifact Chamber II | Unlock 3rd artifact equipment slot. |
| Reroll Capacity I | +1 level-up reroll per run (2→3). |
| Reroll Capacity II | +1 level-up reroll per run (3→4). |
| Extraction Intel I | Extraction points visible on minimap from further away. |
| Extraction Intel II | Preview which extraction types appear in the next run. |

Script: `hub_workshop_panel.gd`.

### Passives
Spend banked **passive points** into the passive skill tree (Core + Might / Finesse / Arcana branches + 3 bridges). Points are earned per character level gained during a run (banked on both extraction and death). Nodes show name, effect, cost, rank/max, and state — available / locked (tier gate: "REQ N BRANCH") / maxed. Notables (◆) and keystones (★) are visually distinct. Respec is free (`refund_all`). The selected character's affinity branch is subtly highlighted. Reads the `PassiveTreeData` node table and the ProgressionManager passive API; all gate logic lives in ProgressionManager (`node_gate_met` / `node_gate_text`), zero progression logic in the panel. Script: `hub_passives_panel.gd` (code-built panel, reuses `hub_panel_base.tscn`). See `docs/passive_tree_spec.md` and `docs/passive_tree.md`.

### Records
Run statistics and personal bests: runs completed, extractions, deaths, kills, deepest phase reached, loot records. Read-only. Script: `hub_records_panel.gd`.

### Launch Pad
Start the next run. Shows what the selected character takes along (weapons, passive, class mods, worn trinkets with their effects), the destination, and a warning about unspent passive points. Script: `hub_launch_panel.gd`.

---

## Shipped, but not as their own station

- **Codex** — the mod-combo discovery viewer ships as `CodexGridPanel` (`scripts/ui/codex_grid_panel.gd`), embedded inside the **Armory** panel rather than as an eighth station. In-run discoveries pop through `combo_discovery_popup.gd`.
- **Insurance UI** — `insurance_panel.gd` is an in-run `CanvasLayer` added by `main_arena.gd`, not a hub station. The player designates the insured item during the run, not before it: any weapon, mod or trinket found so far. On death or abandoning the run it is kept, everything else found is lost.

## Not Yet Implemented

- **Lore Archive** — planned viewer for lore fragments collected during runs. No script exists.
