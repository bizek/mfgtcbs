# Block Sketch Workflow — Text-First Level Authoring

**Date:** 2026-07-02
**Replaces:** hand-painting descent blocks in LDtk (LDtk remains the polish tool for hero blocks).

The fast path for making new descent blocks: describe the block, Claude writes a text
sketch, the compiler produces a finished `.ldtkl` (walls, floor, props, shadows,
collision, entities) plus a PNG preview. You approve from the preview; nothing needs to
open LDtk or Godot until playtesting.

```
blocks/caves/<Name>.block      ← sketches (SOURCE OF TRUTH for generated blocks)
blocks/previews/<Name>.png     ← compiled previews (2x scale)
tools/block_compiler.py        ← the compiler
tools/block_style_caves.json   ← prop stamp library (extracted from hand-painted blocks)
tools/extract_prop_stamps.py   ← regenerates the stamp library
```

---

## Commands

```bash
# compile + write .ldtkl + register in the parent .ldtk + render preview
python tools/block_compiler.py blocks/caves/Block_Caves_10_ChokeA.block [more ...]

# render preview only (no files written to assets/)
python tools/block_compiler.py --preview-only blocks/caves/Block_Caves_10_ChokeA.block

# re-extract the prop stamp library after new hand-painted reference blocks
python tools/extract_prop_stamps.py

# REQUIRED after compiling: headless loader smoke test (catches registration /
# path / parse errors the PNG preview cannot). Exit code 0 = all blocks load.
# Builds the stored room layouts too; `-- rooms` builds only those.
E:\Godot\Godot_v4.6.1-stable_win64.exe --headless --path . --script res://tools/test_block_load.gd
```

Recompiling an existing name replaces its `.ldtkl` and keeps its uid/world position
(idempotent). **Any LDtk hand-edits to a generated block are lost on recompile** — either
treat the sketch as the only source, or rename the block in LDtk to fork it into a
hand-owned block.

---

## Sketch Format

Line-based `key = value`; repeatable keys for lists; `#` starts a comment (outside the grid).

```
name = Block_Caves_10_ChokeA
biome = Caves
floor = 160,128                    # optional tileset src; default 160,200
density = normal                   # none | sparse | normal | dense
seed = 20260702                    # decoration RNG seed; same seed = same props
spawn_zone = rect=full phase=Any density=Medium
marker = id=event_anchor_01 tag=EventTrigger payload=any at=40,15
extraction = kind=Locked at=69,30 radius=48 channel=2
grid:
<exactly 60 rows of exactly 81 chars>
```

### Grid legend

| Char | Meaning |
|---|---|
| `.` | floor (walkable) |
| `,` | floor + SpawnBlock (walkable, no enemy spawns — use near seams/events) |
| `-` | light dirt path / corridor floor (walkable; reads as a carved route) |
| `#` | solid rock — border columns, bands, ridges, pillars. Auto-tiled. |

### Structure rules (validated; compile fails with line/col messages)

- Grid is exactly 81×60. Columns 0 and 80 are `#` (map border).
- Seam rows 0–2 and 57–59 walkable across cols 2–78 (block stitching contract).
- A walkable path must connect top seam to bottom seam; no orphaned pockets.
- No passage narrower than 3 tiles (player clearance).
- Interior solid blobs: ≥3 wide and ≥4 tall (renders cap + void + rock face), **or**
  exactly 1 row tall — a thin scalloped rim line (the choke's north lip).
- At least one `spawn_zone`.

### How `#` renders (the extracted Caves grammar)

- Blob touching the map top edge → wall band: dark/lit/bottom face rows.
- Interior blob ≥4 tall → pillar/ridge: scalloped cap, black void interior, 3-row rock
  face at the bottom, SW floor shadows, side trims.
- 1-row blob → thin scallop rim (with `-` above/below it reads as a cliff lip).
- Blob top row with walkable cells above → rim overlay (ridge seen from behind).
- Collision = the same cells (`Wall=2` in the Collision IntGrid) — geometry and visuals
  can never disagree, which is the class of bug that plagued hand-painted blocks
  (02_Pillars walkable tips, 04_Split missing side walls).

### Decoration

The decorator scatters prop stamps — real assemblies extracted from the hand-painted
blocks (66 stamps: debris specks, bones, stalagmite columns with shadow pairing, rock
piles, stumps) — seeded and weighted by observed frequency. Density presets are
calibrated from the reference blocks (`sparse` ≈ 01_Open, `normal` ≈ 03_Choke). Props
avoid seams, paths, structures, and each other. Change `seed` to reroll placement.

---

## Typical Session

1. Ben: "two new choke variants, gaps mirrored" (or hands over an ASCII doodle).
2. Claude writes `blocks/caves/*.block`, runs `--preview-only`, checks the PNGs itself.
3. Ben reviews `blocks/previews/*.png`, requests tweaks (line numbers make edits surgical).
4. Compile for real. Block appears in the LDtk project, ready for the game.
5. To put it in the descent rotation: add its name to the level's `blocks` → `pool` in
   `data/factories/level_data.gd`.

## Crypt Style (`style = crypt`)

Second grammar, for crypt/catacomb blocks (sketches in `blocks/crypt/`). Same grid
legend, architectural rendering:

- Walls are brick: top row `(72,104)` + repeating two-row courses `(72,112)/(72,120)`
  (from `Block_Crypt_00_Entry`). Interior blobs can be as small as 2×2 (tomb slabs).
  No rim lines, no ramp dressing — gaps through walls are clean doorways.
- The brick **floor is baked from the CryptLayer IntGrid's active auto-rules** (read
  from the project defs at compile time — an LDtk re-save re-bakes identically).
  Floor-meets-wall edge trims come from those rules automatically.
- Prop stamps: `tools/block_style_crypt.json` (only 5 stamps from the single reference
  block — paint more reference props in LDtk and rerun the extractor to enrich it).
- New crypt blocks register on the crypt row of the world view (worldY = 506).
- Not wired to any descent rotation yet — the Catacombs descent flow doesn't exist.

## Nightmare Realm Style (`style = nmrealm`)

Third grammar (sketches in `blocks/nmrealm/`), mined from **Ben's reference
blocks** — `Block_NMRealm_00_Entry` + the hand-touched `Block_NMRealm_01_Isles`
(`tools/extract_nmrealm_style.py` → `tools/block_style_nmrealm.json`; rerun
after Ben refines either block). Theme: a place destroyed long ago by something
massive — claw scarring on the ground, broken walls, strange pillars, bones.

Inverted world — the island floats in a black void:

- `#` is **void** (black emptiness), not rock. Walkable cells are the island.
  Interior void holes: min 3×3. Void gets Wall=2 collision (invisible edge).
- The island surface + scalloped edges bake from the **EtherealAutoLayer**
  IntGrid's 33 auto-rules (Ben-authored, Solid_Tileset). The layer's
  `outOfBoundsValue=1` makes islands continue seamlessly across block seams.
- **Ground scarring is Ben's** (`scratches = off`, the default): the claw
  decals' direction and flow are hand-composed, so Ben paints them in LDtk as
  a touch-up pass on `Ethereal_Floor`. **Recompiles preserve that layer** from
  the existing .ldtkl — touch-ups survive structure regeneration. Compile
  first, touch up second. (`scratches = auto` still exists: a machine pass
  following the measured distance-to-hole profile — rough draft quality, the
  decals collide.)
- `P` = **raised platform**: rectangular only; rendered with Ben's grammar
  (cap row / edged fill / 3-row windowed face). Min 3×4, on island floor,
  clear of seams.
- `W` = **ruined wall line** (straight 1-cell runs): horizontal (len ≥ 8) =
  3-column end caps + crumble courses extending 3 rows below the line;
  vertical (len ≥ 5) = brick column, sometimes spire-capped. Walkable decor —
  Ben's convention gives ruins no collision.
- Props: pillar clusters, bones, rubble from Ben's blocks (43 stamps, no
  shadow pairing — Ben doesn't use prop shadows here). Flora is hard-
  blacklisted. `normal` density = Ben's look.
- Registers on the NMRealm world row (worldY = 1006). Not wired to any descent
  rotation yet. Entry-style mega-walls stay hero content.

## Warp Lands Style (`style = warp`) — The Threshold

Fourth grammar (sketches in `blocks/warp/`), for biome 4. Inverted world like
nmrealm — `#` is void, walkable cells are land — but the land is painted by
**three** IntGrid auto-layers instead of one, because `Tileset.png` ships purple,
cyan and red variants of every terrain piece stacked at a 336px stride.

- `AutoWarpPurp` is the base plane: every walkable cell. `AutoWarpBlue` and
  `AutoWarpRed` are patches on top of it, authored with the `B` and `R` grid
  chars. All three are walkable — the zones are visual, not mechanical, and the
  biome's premise is that the ground disagrees with itself about what it is.
- All 75 rules (25 per layer) are **Ben's**, authored in LDtk on the original
  `Block_Warp_00_Entry` and read from the project defs at compile time, same
  contract as `CryptLayer` / `EtherealAutoLayer`.
- The base plane bakes with `oob=True` so land continues across block seams; the
  two colour layers bake with `oob=False` so a zone closes itself at the block
  edge instead of showing a hard colour seam against a neighbour that knows
  nothing about it.
- **`ground = 0.22`** scatters the pack's GROUND speckle tiles over land, tinted
  per zone. This is not decoration — the auto-rules paint only a zone's glowing
  contour and leave the interior transparent, so without the speckle pass land
  and void are both pure black and unreadable.
- **Rifts are the signature.** Void blobs get filled with the matching rift
  sprite (`big_cross` 15×15, `window` 11×11, `small_cross` 7×7), so **sketch
  cross-shaped and square holes** and the tear fits exactly. Rifts are void, not
  walkable — a 15×15 glowing cross is the most obstacle-shaped thing on screen
  and making it walkable teaches the player to distrust the biome's clearest
  signal. `rifts = N` controls only the small decorative pieces on land.
- Props: `tools/block_style_warp.json`, 39 stamps mined from the pack's premade
  scene by `tools/extract_warp_style.py`. This is the v1 premade path the
  nmrealm extractor abandoned, and it is a starting point, not the answer —
  paint props on `Warp_Props` in LDtk and rerun with `--from-blocks` to replace
  it with Ben's own placement.
- **No preserved layer** (unlike nmrealm's `Ethereal_Floor`). `Warp_floor`
  carries the generated speckle and rifts, and the preserve step *replaces*
  `gridTiles` rather than merging, so preserving it would erase them all on the
  first recompile.
- Registers on the Warp world row (worldY = 1542). The 12-block set is authored
  by `tools/gen_warp_blocks.py` rather than by hand — grids this sparse are
  easier to get right from shape primitives than from counting 81×60 characters.

## Room Maps (`layout = rooms`)

One whole level as a folded map of rooms and corridors, two to four screens wide, instead of a
stack of 81×60 blocks. Every built biome has 60 of them next to its stack, and every run gets another
one. Ben likes the rooms better (2026-12-26).

### The 60 layouts

They are laid out ahead of time and stored in `assets/Maps/RoomLayouts/<style>.json`, so each can be
checked before anybody plays it, and none has to be drawn while the player waits:

```bash
python tools/room_layouts.py all                     # lay out, check, draw and store every biome's (under a minute)
python tools/room_layouts.py crypt                   # one biome's
python tools/room_layouts.py crypt --look 1 17 23    # one picture of these maps, nothing is stored
```

Run it after every change to a room, a plan, a map laid out by hand or a painter: **nothing else
brings the change into the game.** Then look at a few with `--look`, and run the smoke test (Commands,
above): it builds every stored map the way the game does and must end with `ALL_OK=true`.

Number 1 is the map laid out by hand (below). The other 59 come out of the script: a *plan* (which
rooms there are and what leads where), a *room* for every part of it, places for them, passages
between them. What does not come out, or fails a check, is thrown away and tried again. The same number
gives the same map until one of the files changes.

| To change | Edit |
|---|---|
| What a room looks like, or add a new one | Its maker in `tools/room_pieces.py`, listed there in `BIOMES` |
| What leads where (two ways, a room that can be left out, ...) and how often | `PLANS`, and `plans` of the biome, in `tools/room_layouts.py` |
| Width of the passages, space between rooms, size of the map | `BIOMES` and `MAX_CELLS` in `tools/room_layouts.py` |
| How walls, ground and props are drawn | The painters in `tools/block_compiler.py`; blocks and rooms share them |

They are not in the LDtk project and LDtk cannot open them: a level of this size is 4.5 MB there, a
packed one 20 to 40 KB. Which one a run gets, and where to look one up: `engine_reference.md` →
"Room maps". To walk one: Training Room → MAP, then LAYOUT.

### The maps laid out by hand

| Map | Laid out by | Rooms in order |
|---|---|---|
| `Map_Caves_01` | `tools/gen_caves_map.py` | One way: Mouth, Hollow, Shaft (Hoard beside it), Forest, Camp, Den, Throne |
| `Map_Crypt_01` | `tools/gen_crypt_map.py` | Entry, Nave, then Gallery (Vault) and Ossuary, or Chapel and Merchant; Portal Hall |
| `Map_NMRealm_01` | `tools/gen_nmrealm_map.py` | Landing, Causeway, then West (Reliquary) or East; Rest, Colossus, Throne |
| `Map_Warp_01` | `tools/gen_warp_map.py` | Rift, Gate, then Tide and Rest, or Ember (Trove); Warden; Heart, in the middle of the ring |

The grid is generated, not typed. The generators place rooms, doors, walls, gates and chests by
coordinate through `tools/room_sketch.py` (`RoomSketch`) and write the `.block`; **edit the layout
there**, then:

```bash
python tools/gen_crypt_map.py
python tools/block_compiler.py blocks/crypt/Map_Crypt_01.block   # checks it and draws the PNG: look at it
python tools/room_layouts.py crypt                               # stores it as number 1
```

### Sketch format

Header keys a block does not have (cells are 8px):

```
layout = rooms
player_spawn = 31,19                         # cell
exit = 114,192                               # cell, inside the Boss room
room = id=Nave kind=Maze rect=62,12,84,46    # cells: x,y,w,h
marker = tag=Cinematic id=entrance at=31,12  # wall cell right above the floor: draws the doorway
marker = id=Nave payload=gate at=76,60       # middle of a passage: shut until the Nave is beaten
marker = id=Nave payload=chest at=103,11     # the Nave's reward
marker = id=altar payload=altar at=60,86     # also payload=merchant and payload=miniboss
marker = tag=LootSpawn id=vault at=200,58    # a weapon or mod is waiting here
decal = layer=Ethereal_Props src=128,8,4,7 at=60,20    # one prop placed by hand (RoomSketch.decal)
spawn_zone = rect=496,96,672,368 phase=Any density=Medium    # PIXELS; one per room that is not Safe
```

| Room `kind` | In the game |
|---|---|
| `Maze` | A fight. A number of kills the player is never told beats it, by the order in which the rooms are fought, not by room. |
| `Safe` | Entry, treasure, merchant. Nobody rises from this floor, nor from a corridor's, but the enemies of a fight still follow the player in. |
| `PreBoss` | The miniboss appears at its marker when the player walks in. Its death beats the room and opens the gateway out. At most one. |
| `Boss` | Exactly one. Holds the exit; the final boss appears when the player walks in. No chest: the run ends here. |

**Gates and chests** carry the id of the room that opens them. A gate fills its passage from wall to
wall by itself, so any cell in the middle of the corridor will do. Put one into every way out of a
fighting room, and give each of those rooms a chest. How a run plays them: `engine_reference.md` →
"Room maps".

What is checked instead of the seam rows: any size, but closed on all four sides (4 rows of wall
above the floor, 1 column beside, 2 rows below); every passage at least 3 tiles wide; all floor
reachable from `player_spawn`; no overlapping rooms; and that every gate can be opened, whichever
order the player takes. Doors and corridors are 6 to 10 cells wide on all maps. In the game, packs of
30 got through every gated passage tried, both ways, in 5 to 13 seconds: all 24 of the maps laid out by
hand, and all 129 of 24 others.

| Style | Between two floors at least | Its own |
|---|---|---|
| caves | 4 rows, 2 columns of rock | Edges straight or at 45 degrees. One floor color on the whole map: no `-` (light dirt), a change of color from room to room looks wrong (Ben, 2026-12-26). |
| crypt | 3 rows, 1 column | Straight edges only |
| nmrealm | 3 rows, 1 column | `#` is void, `H` a brick wall, `P` a platform. Clouds drift in the void. |
| warp | 3 rows, 3 columns | `#` is void. A hole the exact shape of a rift gets that rift: a cross of 15×15, a window of 11×11, a small cross of 7×7. No loose rift bars on the ground: a bar across the way is a gate. |

The void of these two is a hole, not a wall (IntGrid `Pit`, which their blocks do not use): nobody can
walk or dash there, but everybody sees and shoots across it. `H` and `P` stop shots too.

`density` works as in a block. Props land inside rooms only, clear of everything the player walks up
to; corridors stay bare.

**Playing it.** `LevelData.LEVELS[id]["room_map"]` names the file of layouts (`layouts`), their share
of the usual enemy cap (`crowd_scale`), what the gates look like (`gate`, one of `RoomGate.LOOKS`) and
the colour of the chests (`chest`); `scripts/systems/room_map.gd` builds one, `room_director.gd` runs
it. Debug builds offer it on the launch pad as its own destination right after the stack ("THE
CATACOMBS  (ROOMS)").

## Current Limitations (v1)

- Caves + Crypt + Nightmare Realm + Warp Lands only. New biome = grammar + stamp
  extraction, from hand-painted reference blocks or from the pack's premade scene
  (see the nmrealm and warp sections — premade mining works when the pack ships
  Separate_Layers).
- No ponds/pits/water (`~`/`o` reserved, not implemented) — pin them by hand in LDtk on
  a forked copy, or wait for v2.
- Hero features (cave-mouth door, merchant gate, the Entry stump) are not generated —
  those stay hand-crafted.
- Gap-through-ridge side trims are approximate; judge from the preview.

## Cross-References

- [`ldtk_schema.md`](ldtk_schema.md) — entity/IntGrid contract the compiler targets
- [`ldtk_workflow.md`](ldtk_workflow.md) — manual LDtk authoring (hero blocks, biome setup)
- [`block_architecture.md`](block_architecture.md) — block dimensions, seams, descent stitching
