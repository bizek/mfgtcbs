# Dev Tools — Unit Editor, Animation Lab & Training Room

All three are debug-mode only (`GameManager.debug_mode`). None ships enabled, but two of them
produce *output* that does: `data/anim_overrides.json` (Animation Lab) and
`data/balance_overrides.json` (Unit Editor) are both read by exported builds.

---

## Unit Editor (F12)

**The balance-tuning application.** Opens in its **own OS window** at 1440x900, alongside the
running game — tune a number on one monitor, watch it land on the other. Debug mode only.

### Why it is a separate window

The game renders at 640x360 and integer-upscales to 1920x1080. Every other dev tool lives
inside that buffer, which is why they size text at 9-14px and scroll heavily (the training
panel is 170px wide because that is what fits). A comprehensive editor does not fit in
640x360 at any readable font size. A `Window` is not subject to the main viewport's stretch,
so it gets ordinary anti-aliased vector text at native resolution — and the pixel-grid rules
in CLAUDE.md (m5x7 at 16/32, integer scale) do not apply inside it, because they are about
the 640x360 buffer and this is not in it.

### What it edits

Six categories, **~1,890 tunables**, all *enumerated from live data* rather than hand-listed —
add a 13th character or a 25th enemy and it appears with no edit to the tool:

| Category | Covers |
|---|---|
| **CHARACTERS** | Per character: HP / armor / move speed, plus that character's whole stat sheet (crit, reach, dash, combo window, and its kit's own stats — the Warden's five hammer stats, the Spark's storm/familiar stats, etc.) |
| **PLAYER** | The global baseline every character starts from, and the hurtbox / body collision shapes |
| **COMBOS** | Every phase of every kit's light / heavy / channel graph and Q/E skills: cancel window, hit frame, telegraph speed, AoE damage / radius / forward offset, projectile count / speed / pierce / range, ground-zone radius / duration / tick, heals, shields |
| **WEAPONS** | All 42: damage, attack speed, projectile speed / lifetime / count / spread, AoE, blueprint price |
| **ENEMIES** | All 71: HP, contact damage, move speed, armor, XP, drop chance, knockback taken. Preferred range only for those that shoot, attack interval only for those with an attack, reveal distance only for those that hide |
| **DIFFICULTY** | Phase durations, the difficulty ramp, per-phase HP, touch-damage and spawn multipliers, the enemy cap (each level plays with its `crowd_scale` share of it), the kills that open the gates of a room map |

### How a change reaches the game

Edits go to `data/balance_overrides.json`, which is read at load and applied over the static
`const` tables at the few seams that consume them. Same shape as `anim_overrides.json`: it
ships with the build, and the game plays the tuned numbers.

Each row is tagged with what it takes to see the change:

- *(blank)* — live immediately.
- **rebuild** — needs the player rebuilt. With **live apply** on (default) that happens
  automatically on every edit, in place: you keep your position and your dummies.
- **restart** — affects entities spawned *after* the change. Existing enemies keep their old
  numbers; press CLEAR then PACK in the training panel to see it.

### Reading a row

The **base** column always shows the shipped value, so you can see how far you have moved.
An overridden row turns amber and reads `100 → 140`. `↺` restores shipped. Typing the shipped
value back in also clears the override, so nudging a spinbox up and down does not leave a
permanent entry in the change list.

Ranges are **guidance, not walls** — spinboxes allow going past them, because finding out what
an absurd value feels like is a legitimate thing to want.

### Dimmed rows are DERIVED, not broken

A greyed row with an amber pointer (`set by the equipped WEAPON · Damage`) is a value that
something downstream overwrites on every rebuild, so an override on it could never be
observed. It is shown rather than hidden so the stat is still findable — the pointer names
where the real control is. Five stats are like this: `max_hp` and `move_speed` (owned by
CHARACTERS) and `damage`, `attack_speed`, `projectile_count` (owned by the equipped weapon).

The pickup-collector *radius* is a related case handled the other way: it is derived from the
`pickup_radius` stat every rebuild, so there is no hitbox field for it at all — the stat is
the control.

### Profiles

The file holds several named sets of values plus one active selection, so a tuning pass can be
A/B'd against the shipped numbers without losing either. `default` always exists and is what an
exported build reads. `+` creates a copy of the current one.

### BAKE TO SOURCE

Writes the tuned values back into the `.gd` files they came from and clears those overrides, so
a tuning pass becomes a normal reviewable `git diff` instead of an opaque JSON blob — and
`data/characters.gd` keeps telling the truth about what the game actually plays.

Bakeable: `character/*` → `characters.gd` · `weapon/*` → `weapons.gd` ·
`player_stat/_global/*` → `player.gd BASE_STATS` · `enemy/*` → the owning enemy factory ·
`difficulty/*` → `game_manager.gd` + `enemy_spawn_manager.gd`.

**Not** bakeable, and reported in the status line rather than dropped:

- `chain/*` — combo phase numbers are built by code in `chain_factory.gd`, not written as a
  table; there is no literal to rewrite.
- `player_stat/<character>/*` — source has no per-character stat sheet (CharacterData carries
  only hp/armor/speed).
- `hitbox/*` — lives in `scenes/player.tscn`, and CLAUDE.md forbids hand-editing `.tscn`.

Anything not baked **stays in the override file and keeps working**, so baking never silently
loses tuning. Every rewrite requires exactly one unambiguous match or it is skipped and
reported — `git diff` after a bake is the real review step. Godot may offer *"Files have been
modified outside Godot"* afterwards; choose **Reload from disk**.

### PRUNE

Drops overrides that cannot do anything: paths matching no field (a renamed combo phase, a
deleted weapon) and paths whose value equals shipped or sits on a derived field. This is how an
override file avoids slowly filling with lies about what is tuned.

### Two things worth knowing before a damage pass

- **Combo phase damage is absolute, not a multiplier.** `hit.base_damage = dmg * MULT` is
  computed at kit-build time from the equipped weapon. Overriding a phase's damage therefore
  *pins* that hit to a fixed number and it stops tracking the weapon. To move a kit's damage
  while keeping the weapon relationship, tune the **weapon**, or the player's `damage` stat.
- **Touch damage and health are tuned apart.** A touch costs the enemy's Contact Damage times the
  phase's `Touch x` (DIFFICULTY → ENEMY SCALING); `HP x` moves health and, by a small share, speed.
  Shots and boss slams never scale. Details: `core_framework_decisions.md` → "Wave-Phase Scaling
  Multipliers".

### Hotkeys

`F12` toggles · `Ctrl+S` saves · `Esc` closes. Closing hides the window and keeps your state
(selection, search, unsaved edits).

---

## Training Room

**Main menu → TRAINING ROOM** (Esc in the hub opens the main menu). A flat arena with no clock, no waves, no extraction. Built so
ability work doesn't need a full run — and because Reckoning literally could not be tested in
a real run (its own tick damage killed everything before the dome could soak a hit).

Panel controls (F11 hides the panel):

| Control | What it does |
|---|---|
| **CLASS ◀ ▶** | Swap character live. Reloads the room — sprite, kit, weapon, passives, dash style all rebuild clean. |
| **MAP** | Flat arena, or a biome's room map (`LevelData` `room_map`, all four built biomes) with nothing in it, no enemies, gates or chests: for walking the layout, and for trying a kit against walls, holes and doorways. Reloads the room, and stays put through a class swap. DUMMIES and PACK skip spots inside a wall, so a small room gets fewer. |
| **LAYOUT ◀ ▶** | Only on a room map: which of the biome's 60 layouts to stand in. The numbers are those of the run reports (`room_layout`) and of `tools/room_layouts.py`. Looking at one here does not count as having played it. |
| **DUMMIES** | Respawn the stationary row. They never die (HP is pinned every frame) and deal no damage. |
| **HIT BACK** | Dummies deal contact damage. **Required** for testing Guard, Reckoning, or anything that reacts to being hit. |
| **PACK** | Spawn 8 live fodder that actually chase — pathing, knockback, AoE, charm tests. |
| **CLEAR** | Remove every enemy. |
| **SLOW-MO** | 0.25× time. Pair with the Animation Lab to read hit frames as they land. |
| **HEAL** | Top the player back up. |
| **AUDIT TIMING** | Run `ComboTimingAudit` on the live class: checks every phase of its light/heavy/channel/Q/E graphs against the sheets they actually play, across all 8 facings. Catches `hit_frame` past the end of a row (silent zero damage), anims that resolve to nothing, `anim_finished` on a looping row (hard lock), channel beats shorter than their own cast, dead branch links, and how much of each cancel window is post-swing grace. Headline shows in the panel; the full report prints to the output log. **Run this after any Lab trim or retime** — that's the gap it exists to close. |
| **set ◀ ▶** / **`\`** | Swap in every sound one source has takes for, at once — whether a style fits is a question about the whole set, not one sound. A set is a top folder under `_incoming` (`jsfxr`, `sa3`, …), newest first, with `off` (the game's own file for every sound) at position 0. Each sound gets the take KEEP recorded if that take is one of the set's, otherwise the set's first take. `\` flips between `off` and the set last used, so both can be judged mid-fight. Takes cycled by hand while a set is on stay with it — including "back to shipped" — so flipping it off and on loses nothing; that memory is cleared when you leave the room, and KEEP is what carries a choice to the next session. RESCAN with a set on re-applies it, so a new batch's sounds join. |
| **SOUND ◀ ▶** | Pick which sound to audition. Lists only sounds that have takes waiting in `assets/audio/_incoming/`, newest batch first. The first visit starts on the current kit's channel bed. |
| **take ◀ ▶** / **[ ]** | Cycle that sound's takes, with "shipped" (the game's own file) at position 0. The take stands in for real, so it fires on the real event at the entry's real volume and pitch. `[` and `]` work mid-channel and swap a held bed without stopping it. The choice survives a class swap and is cleared when you leave the room. |
| **PLAY** | Hear the current take without triggering it: one-shots play once at the player, and loops toggle on and off. |
| **KEEP** | Write the take standing in now (or `shipped`) to `assets/audio/_incoming/audition_picks.json`, keyed by sound id. That file is what the install step reads. |
| **RESCAN** | Re-read `_incoming` after dropping in new takes, without reloading the room. |
| Readout | Damage total, DPS over the trailing 5s, and best single hit. RESET (beside the total) zeroes it. |

**How a take is matched to a sound:** the take sits in a folder named after the sound's shipped
file (`sa3/batch1/channel_loop_fire/sa3_s12.wav` → `sfx_channel_loop_fire`), or is itself named
after it (`suno/combo_drop.wav`). These are skipped: `raw/` folders, files starting with `_`
(reference copies) and `*_x4` loop previews. The older REAPER renders in `reaper_sfx*/` match by
name, so they show up as takes too.

**What a set is:** a take's set is its top folder under `_incoming`. `jsfxr/batch1/crit/1_ting.wav`
and a later `jsfxr/batch2/crit/1_ping.wav` are both set `jsfxr` — and because a sound's takes list
the newest folder first, the later batch's take becomes that set's first choice for the sound. So
refine a set by rendering another batch under the same top folder; start a rival style (to compare
whole sets against each other) under a different one.

F10 (Animation Lab) and F1 (debug panel) work in here too.

**Dying:** the report of what killed you comes up and the panel gets out of its way (F11 shows it).
**Revive** gets you up where you fell, with full health and without debuffs. Level and picks stay.

**Leaving:** Esc → Leave Training Room, back to the main menu. A visit is no run: nothing goes into
the records, not even dying in there.

---

## Animation Lab (F10)

Edits how the current character's animations are **sliced and timed**, without touching code.
Everything is authored per character + per animation and saved to `data/anim_overrides.json`.

### Which animation belongs to which button?

This is the thing to understand first. Every combo step, skill and channel is a **phase** that
plays one **named animation** — `attack`, `attack_2`, `bash`, `dome`, `rally`, and so on. The
Lab edits those names, so you need to know which press plays which name.

The panel answers that both directions:

- **pick by input** — a dropdown of every press/hold in the current character's kit, reading
  like `LMB chain step 2 (tap LMB) [finisher] ▸ bash`. Choose the press you care about and it
  jumps to the animation that press plays.
- **the blue line under the animation dropdown** — for whatever animation is selected, it
  lists every input that plays it, e.g.
  `plays on: LMB chain step 2 (tap LMB) [finisher] · RMB tap start (tap RMB)`.

The list is built from the character's **live** kit, so class mods and upgrades are reflected.
Note that one animation is often shared by several inputs (Shield Bash is both the light
chain's finisher and the heavy chain's opener) — editing it changes **all** of them. If you
want them to differ, they need separate sheet entries, which is a code change; ask and I'll
split it.

`[HOLD BODY: stages apply]` in that line is the signal that intro/loop/outro staging is
meaningful for that animation. For everything else, stages are ignored.

### So: choosing which part plays per press

- **For a tap** (a combo step, Q, E) — the animation plays start to finish, so use
  **From / To** to choose which slice of the sheet that press plays, and **Hit** for when it
  connects.
- **For a hold** (RMB channel) — that's what stages are for: **INTRO** plays on the press,
  **LOOP** repeats for as long as you hold, **OUTRO** plays on release.

### The basic pass (trim / retime / re-pin)

1. Pick an animation — via **pick by input**, or directly from the animation dropdown.
2. **From / To** — which columns of the sheet actually play (inclusive, 0-based).
   Use it to cut flabby wind-ups or dead tail frames.
3. **FPS** — playback speed.
4. **Hit** — which frame of the trimmed animation fires the damage/effect.
   `-1` keeps whatever the kit code authored.
5. **REPLAY** previews without saving. **APPLY+SAVE** writes the file and rebuilds the live
   player immediately — the next swing uses it. **CLEAR** removes the override.

### Lining up the hit frame

The strip under the preview is one cell per frame: **gold** = the hit frame, **white outline**
= the frame playing right now. The preview backdrop flashes amber on the impact frame, so the
timing reads in motion rather than only when paused.

- **Click any cell** to pin the hit frame there.
- **`||`** pauses; **◀ ▶** step one frame at a time (stepping auto-pauses).
- **SET HIT = FRAME** pins the hit to whatever frame is currently displayed — scrub to the
  moment the weapon actually connects, click it, done.

Nothing is written until APPLY+SAVE.

### Per-direction editing

The direction dropdown switches between **ALL DIRS** (edits the animation as a whole) and one
specific facing. With a facing selected, tick **edit** and that row gets its own:

| Field | Use |
|---|---|
| From / To | different trim for this facing |
| FPS | different speed for this facing |
| **Row** | which sheet row this facing reads — fixes packs whose rows aren't in the standard order |
| **Hit** | different impact frame for this facing |

The preview shows the selected facing's actual row, so a mismatched row is visible immediately.
Only fields that differ from the animation-level values get written, so a per-direction entry
stays minimal. Per-direction hit frames are resolved at swing time against the facing that's
actually playing.

Stages are edited at the ALL DIRS level (the stage controls disable when a specific facing is
selected).

### Staging (the important part — for held abilities)

A channel used to replay its *whole* sheet every tick, which is why Fire Torrent read as
"struggling to start a fire" and Guard looked like raising and lowering the sword on repeat.
Staging fixes that structurally:

- **INTRO** — plays once when the channel starts (the wind-up).
- **LOOP** — the only part that repeats while the button is held.
- **OUTRO** — plays once on release.

To author it: pick a stage from the stage dropdown, tick **on**, set From/To for that segment,
repeat for the others, then APPLY+SAVE. **SEQUENCE** in the same dropdown previews intro → loop
→ outro back to back so cut points can be judged in one pass.

Any held ability picks this up automatically — no code change per ability. A body with no
authored stages keeps the old behavior (plays once, freezes on the last frame).

Damage timing note: staged channels tick on their ability's own cadence (e.g. Torrent every
0.67s), *not* on `hit_frame`, because a looping segment's frame numbers don't line up with the
kit's authored hit index.

### Importing PNGs the game isn't using yet

The Minifantasy packs ship far more than the anim tables in `characters.gd` reference. The
Warden's Dictums folder, for example, contains a complete `Dome_Of_Rightfulness/` set —
`DomeStart / DomeCycle / DomeEnd` plus matching `DomeBase*` layers — while the game was only
using the single flat `DomeDictumEffect.png`.

At the bottom of the Lab:

1. **SCAN PACK** — walks the current character's asset folder (skipping `GIFs/` and
   `Shadows/`) and lists every PNG.
2. Pick one. The line underneath shows the name it will get and the sheet's dimensions in
   frames, e.g. `-> 'dome_cycle'  8 cols x 1 rows`.
3. **IMPORT AS ANIM** registers it. From then on it behaves exactly like a table animation —
   selectable, trimmable, stageable, and usable as a stage's source.

Imported entries live under `_custom_anims` in the overrides file, so no code edit is needed.

### Layered stages (body + fx + base)

Each stage can drive three layers at once:

| Layer | Where it draws | Set by |
|---|---|---|
| **body** | the character itself | `From/To`, or the **plays** dropdown for a whole other animation |
| **fx** | above the character | the **+ fx** dropdown |
| **base** | *below* the character | `"base"` in the JSON |

The `base` layer exists because the packs say so — `_AnimationInfo.txt` in the Dictums folder
reads: *"'Base' layers Should be placed below the character."* The player now renders those on
their own sprite at `z_index -1`.

This is what makes your dome example work: the body holds the Warden's cast pose while the
effect layers swap from `DomeStart` to a looping `DomeCycle` and finally `DomeEnd`.

### Cross-sheet stages

Some packs split a held ability across two sheets — the Ravager's Guard raises on
`BlockGuardUp` and lowers on `BlockGuardDown`. Hand-edit those in the JSON:

```json
"guard": {
  "stages": {
    "intro": [0, 2],
    "loop":  [3, 3],
    "outro": { "sheet": "res://…/BlockGuardDown.png", "from": 0, "to": 3 }
  }
}
```

The Lab shows those bounds and **preserves them verbatim** on save as long as you don't edit
that stage's spinboxes, so saving from the panel won't clobber a hand-authored entry.

### Full override shape

```json
"bash": {
  "from": 0, "to": 7, "fps": 18.0, "hit_frame": 3,
  "stages": { "intro": [0, 2], "loop": [3, 5], "outro": [6, 7] },
  "dirs": {
    "down_left": { "row": 1, "hit_frame": 4 },
    "up_right":  { "from": 1, "to": 7 }
  }
}
```

Every field is optional. Facings are `down_right`, `down_left`, `up_right`, `up_left`.

### Pack audit (2026-07-20)

Every character's pack was cross-referenced against all sheet paths used anywhere in code
(matching on filename, since runtime paths are built as `DIR_CONST + "file.png"`). Shadows,
Jump and Idle_Special sheets were excluded — shadows are a separate render pass, the others
have no gameplay hook.

**Seeded and wired:**

| Character | Sheets | Wired as |
|---|---|---|
| Warden | Dome + Blades `Start/Cycle/End`, `DomeBase*` | dome/dictum stage fx + base layers |
| Herald | `BalladSongBase`, `EnhancementSongBase`, `Enhamcement` | song base layers (+ spare shimmer) |
| Ravager | `BattleCryEffectBackLayer` | `cry` base layer |
| Devout | `HealingwodsFrontLayer` / `BackLayer` | `pray_heal` fx + base |
| Spark | `Explossion_Full_Effect`, `Deflagration_Only_Effect` | registered (64px cells) — unassigned |
| Verdant | Beast/Hound/Owl `Idle`, `Walk`, `Dmg`, morph + revert | registered — unassigned |

**Deliberately not seeded** — `*_Orthogonal.png` sheets (Ranger, Warden, Spark, Herald, Cursed,
Deadeye, Devout). These are the N/E/S/W cardinal versions of sheets already in use in their
Diagonal form. The facing system uses four *diagonal* quadrant rows, so these are duplicates
until someone does a true 8-way facing pass; registering them now would only clutter the
dropdown. Same for `ThunderBladeProjectiles.png` (a combined sheet whose per-frame files are
already wired) and `DomeBaseDictumEffect.png` (base layer for the flat dome effect the staged
version replaces).

### Seeded examples

`data/anim_overrides.json` ships with starting points to retune:

- **The Spark / torrent** — intro 0-3, loop 4-15, outro 16-19 (single sheet)
- **The Ravager / guard** — intro 0-2, loop 3-3, cross-sheet outro from `BlockGuardDown`
- **The Warden / dome** — the full worked example: body columns 0-7 / 8-11 / 12-14 with
  `DomeStart → DomeCycle → DomeEnd` on the fx layer and `DomeBaseStart → DomeBaseCycle →
  DomeBaseEnd` underneath
- **The Warden / dictum** — same shape using `BladesStart → BladesCycle → BladesEnd`

Verified in-engine: the Warden build produces `dome_intro/loop/outro` (8/4/3 frames) plus
`_fx` and `_base` variants (8/8/8), with looping set only on the cycle segments.

---

## Gotcha: `validate_script` via Godot MCP

It reports a false `Parse error — hides a global script class` for **any** file declaring
`class_name` (it compiles the file standalone, so the name collides with its own registered
global). Verified against untouched files. Trust it only for scripts without `class_name`;
otherwise check `get_editor_errors`.
