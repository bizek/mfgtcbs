"""Block compiler — compiles .block text sketches into LDtk block levels.

Pipeline:  sketch (.block) -> validate -> render walls/floor -> decorate props
           -> emit .ldtkl + register in parent .ldtk -> render PNG preview

The visual grammar (which tiles form pillars, ridges, borders, faces) was
reverse-engineered from Ben's hand-painted blocks; the prop decorator stamps
assemblies extracted from those same blocks (tools/block_style_caves.json,
regenerate with tools/extract_prop_stamps.py).

Sketch format (line-based, `key = value`, repeatable keys):

    name = Block_Caves_10_ChokeA
    biome = Caves
    floor = 160,128                          # optional; default 160,200
    density = sparse                         # none|sparse|normal|dense
    seed = 331
    spawn_zone = rect=full phase=Any density=Medium
    marker = id=event_anchor_01 payload=any at=40,20
    extraction = kind=Locked at=69,30 radius=48 channel=2
    grid:
    <60 rows x 81 chars>

`layout = rooms` is one whole map of rooms and corridors instead of a stackable strip block. It is
checked and previewed here but is no part of the LDtk project: tools/room_layouts.py stores it for the
game. The grid may be any size, is closed on all four sides, and the header gains:

    layout = rooms
    player_spawn = 31,19                     # cell
    exit = 114,192                           # cell, must be inside the Boss room
    room = id=Nave kind=Maze rect=62,12,84,46    # cells; kind = Maze|PreBoss|Boss|Safe
    marker = tag=Cinematic id=entrance at=31,12  # wall cell above the floor: draws the doorway
    decal = layer=Ethereal_Props src=128,8,4,7 at=60,20   # one piece of a prop sheet, by hand:
                                             # src = px, px, cells, cells; at = top left cell

Grid legend:
    .  floor (walkable)
    ,  floor + SpawnBlock (walkable, enemies won't spawn on it)
    -  light dirt path/corridor floor (walkable)
    #  solid rock (border columns, ridges, pillars, bands — auto-tiled); in nmrealm and warp the
       void round the land
    P  raised platform, W  ruined wall (nmrealm)        H  brick wall, solid (nmrealm rooms)
    B  blue ground, R  red ground (warp)

Usage:
    python tools/block_compiler.py blocks/caves/03_choke_a.block [more.block ...]
    python tools/block_compiler.py --preview-only blocks/caves/*.block
"""
import json
import os
import random
import sys
import uuid
from collections import defaultdict, deque

import ldtk_text

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PROJECT_PATH = os.path.join(ROOT, "assets", "Maps", "Levels", "Level 1 - Caves.ldtk")
LEVELS_DIR = os.path.join(ROOT, "assets", "Maps", "Levels", "Level 1 - Caves")
STYLE_PACK = os.path.join(ROOT, "tools", "block_style_caves.json")
PREVIEW_DIR = os.path.join(ROOT, "blocks", "previews")

BLOCK_W, BLOCK_H = 81, 60
GRID = 8

ZONE_BLUE = "B"       # warp only: walkable ground, blue reality bleeding through
ZONE_RED = "R"        # warp only: walkable ground, red reality bleeding through
WALKABLE = {".", ",", "-", ZONE_BLUE, ZONE_RED}
SOLID = {"#"}
PLATFORM = "P"        # nmrealm only: raised platform (solid, on top of island floor)
RUINWALL = "W"        # nmrealm only: ruined wall line (walkable decor, like Ben's)
LEGEND = WALKABLE | SOLID | {PLATFORM, RUINWALL}
BRICKWALL = "H"       # nmrealm room maps only: a standing wall (solid)
ROOM_LEGEND = {       # `layout = rooms`: what each style can draw
    "caves": {".", ",", "#"},
    "crypt": {".", ",", "#"},
    "nmrealm": {".", ",", "#", PLATFORM, BRICKWALL},
    "warp": {".", ",", "#", ZONE_BLUE, ZONE_RED},
}

# IntGrid values (docs/ldtk_schema.md §2)
IG_FLOOR, IG_WALL, IG_PIT, IG_SPAWNBLOCK = 1, 2, 3, 5

# ---------------------------------------------------------------------------
# Caves visual grammar (reverse-engineered from hand-painted blocks)
# ---------------------------------------------------------------------------
FLOOR_DEFAULT = (160, 200)
FLOOR_PATH = (256, 96)        # light dirt corridor
FACE_TOP = [(24, 8), (32, 8), (40, 8)]       # dark upper face
FACE_MID = [(24, 16), (32, 16), (40, 16)]    # lit face
FACE_BOT = [(24, 24), (32, 24), (40, 24)]    # face bottom / trim
VOID = (56, 48)                              # pure black interior
CAP_ROW = (168, 8)                           # scalloped cap base row
CAP_INNER = [(24, 48), (32, 48)]             # dark cap overlay pieces
CAP_CORNER_L, CAP_CORNER_R = (56, 80), (8, 80)
EDGE_L = {"void": (56, 32), "face_top": (56, 56), "face_mid": (56, 64), "trim": (56, 72)}
EDGE_R = {"void": (8, 32), "face_top": (8, 56), "face_mid": (8, 64), "trim": (8, 72)}
BORDER_L, BORDER_R = (8, 32), (56, 32)       # map border columns (x=0 / x=80)
RIM_PIECES = [(224, 0), (232, 0), (240, 0)]  # scallop overlay (thin rims, cap edges)
RIM_CAP_L, RIM_CAP_R = (136, 88), (280, 88)
RIM_BASE = (256, 128)                        # darker dirt under rim overlay rows
GAP_EDGE_L, GAP_EDGE_R = (232, 136), (272, 136)
# gap-through-ridge dressing (from hand-painted 03_Choke gap):
GAP_FILL = (256, 128)                        # darker dirt through the cut
GAP_SIDE_L, GAP_SIDE_R = (232, 120), (280, 120)
APRON_YS = (128, 136, 144)                   # 3 apron rows below the band
APRON_SCALLOP = (168, 96)


def apron_xs(n, lo=232, hi=280):
    """The apron is a designed strip (lo..hi step 8): left edge, gradient middle,
    right edge. Sample it proportionally IN ORDER — never shuffle, the tiles only
    read as a ramp in sequence."""
    if n <= 1:
        return [lo] * max(n, 0)
    return [lo + 8 * round(i * (hi - lo) / 8 / (n - 1)) for i in range(n)]
# pillar SW shadow (CavesShadows, 8px layer): column left of pillar + inner col
SHADOW_LEFT = [(120, 8), (120, 24), (120, 32), (120, 40)]
SHADOW_INNER = [(128, 24), (128, 32), (128, 40)]

# `layout = rooms` draws the pack's own cave walls, read off its premade scene: a three-row rock
# face where a wall looks south, a lit line round every room, black beyond it, and slopes wherever
# the outline steps by one cell per column. Faces and slopes are (x, y) of their top tile.
CAVE_FACES = [(24, 8), (32, 8), (40, 8)]
CAVE_FACES_RARE = [(16, 96)] * 4 + [(24, 96)] * 4 + [(32, 96), (40, 96), (48, 96)]  # moss, holes, crystals
CAVE_FACE_LIT, CAVE_FACE_DARK = (16, 8), (48, 8)     # its left and right end against a side wall
CAVE_FACE_OPEN_L, CAVE_FACE_OPEN_R = (56, 56), (8, 56)   # its end beside open floor
CAVE_SLOPES = {      # by the column's parity: two columns make one drawing
    "falls": [[(96, 8), (104, 16)], [(96, 56), (104, 64)], [(96, 104), (104, 112)]],
    "rises": [[(80, 16), (88, 8)], [(80, 64), (88, 56)], [(80, 112), (88, 104)]],
}
CAVE_LINE_L, CAVE_LINE_R = 8, 56          # side walls: rows 8 (top), 16-32 (run), 40 (last)
CAVE_SILLS = [(24, 48), (32, 48), (40, 48)]              # a room's lower edge...
CAVE_SILL_L, CAVE_SILL_R = [(16, 40), (16, 48)], [(48, 40), (48, 48)]    # ...its corners...
CAVE_SILL_FALLS, CAVE_SILL_RISES = [(80, 200), (80, 208)], [(104, 200), (104, 208)]  # ...its slopes
CAVE_SHADE_FACE, CAVE_SHADE_TOP, CAVE_SHADE = [(48, 16), (48, 24)], (120, 8), (120, 24)
CAVE_SHADE_FOOT, CAVE_SHADE_LAST = [(120, 40), (128, 40)], (48, 40)
CAVE_ARCH = (24, 128)                     # 3x4; its lower three rows have shadows of their own

DENSITY_PRESETS = {
    # stamp instances per 1000 floor tiles, by size class
    "none":   {"debris": 0.0, "small": 0.0, "medium": 0.0, "large": 0.0},
    "sparse": {"debris": 1.9, "small": 0.6, "medium": 1.0, "large": 0.4},
    "normal": {"debris": 4.5, "small": 1.5, "medium": 1.6, "large": 0.4},
    "dense":  {"debris": 7.0, "small": 2.0, "medium": 2.0, "large": 0.8},
}

# ---------------------------------------------------------------------------
# Crypt visual grammar (from Block_Crypt_00_Entry + the CryptLayer auto-rules)
# ---------------------------------------------------------------------------
# Architectural brick walls: a top row, then repeating two-row brick courses.
# The brick floor itself is NOT hand-painted: the CryptLayer IntGrid's active
# auto-rules bake it (incl. edge trims where floor meets wall) — the compiler
# evaluates those rules from the project defs, so an LDtk re-save re-bakes
# identically.
CRYPT_TOP = [(72, 104), (64, 104)]        # wall top row (weighted: variant rare)
CRYPT_COURSE_A = [(72, 112), (64, 112)]   # brick course, upper row
CRYPT_COURSE_B = [(72, 120), (64, 120)]   # brick course, lower row
CRYPT_BORDER_L, CRYPT_BORDER_R = (32, 64), (80, 64)
CRYPT_FLOOR_LAYER = "CryptLayer"          # IntGrid whose rules bake the floor
CRYPT_WALL_LAYER = "CryptTiles"

# `layout = rooms` draws the pack's real wall assembly, read off its premade scene: a two-row
# brick face where a wall looks south, a pale one-cell cap running round every room, and black
# beyond it. The strip grammar above has no caps, so its walls read as bands of brick.
CRYPT_CAP_LAYER = "CryptTiles_WALLS"      # above the shadows, which sit above the faces
CRYPT_SHADOW_LAYER = "CryptShadows"
CRYPT_FACE_UPPER = [(40, 48), (48, 48)]   # the two columns alternate, like the pack's brick
CRYPT_FACE_LOWER = [(40, 56), (48, 56)]
CRYPT_CAP_RUN = [(40, 40), (48, 40)]
CRYPT_CAPS = {                            # by which neighbours are caps: (n, s, e, w)
    (0, 1, 1, 0): (32, 40), (0, 1, 0, 1): (80, 40),
    (1, 0, 1, 0): (32, 104), (1, 0, 0, 1): (80, 104),
    (1, 1, 1, 0): (32, 72), (1, 1, 0, 1): (80, 72),
    (0, 1, 1, 1): (56, 40), (1, 0, 1, 1): (56, 104), (1, 1, 1, 1): (56, 72),
    (1, 1, 0, 0): (56, 64), (1, 0, 0, 0): (56, 64), (0, 1, 0, 0): (56, 64),
}
CRYPT_DROP = [(40, 112), (48, 112)]       # outer face under a south wall...
CRYPT_DROP_SHADE = (16, 104)              # ...fading into the dark (Shadows sheet)
CRYPT_SIDE_SHADE = (24, 64)               # shade a wall throws on the floor to its left
CRYPT_SLAB_XS, CRYPT_SLAB_YS = (48, 56, 64), (8, 16, 24)   # free-standing 3-row wall
CRYPT_ARCH, CRYPT_STAIRS = (192, 24), (376, 40)            # 4x4 and 2x2 cells

# ---------------------------------------------------------------------------
# Nightmare Realm visual grammar (mined from the asset pack's premade scene by
# tools/extract_nmrealm_style.py — see block_style_nmrealm.json)
# ---------------------------------------------------------------------------
# Inverted world: `#` is VOID (black emptiness the island floats in), walkable
# cells are the island. The island surface + scalloped edges are baked from
# Ben's 33 EtherealAutoLayer auto-rules (Solid_Tileset).
NM_FLOOR_LAYER = "EtherealAutoLayer"      # IntGrid whose rules bake the island
NM_WALL_LAYER = "Ethereal_Walls"
NM_DETAIL_LAYER = "Ethereal_Floor"        # scratch decals over the baked floor
NM_PROP_LAYER = "Ethereal_Props"
NM_CLOUDS = ([(x, y, 4, h) for y, h in ((32, 5), (80, 5), (128, 4), (168, 4)) for x in (8, 40, 72)]
             + [(8, 216, 3, 4), (48, 216, 2, 5), (72, 208, 4, 6), (16, 264, 3, 5), (48, 264, 2, 4), (72, 264, 4, 5)]
             + [(x, y, 2, 3) for y in (312, 344) for x in (16, 48, 80)])   # the sheet's CLOUDS group

# `P` raised platform — Ben's rectangle grammar (decoded from his touched-up
# Isles): cap row on top, edged fill interior, 3-row face at the bottom.
NM_PLAT_TOP_TL, NM_PLAT_TOP_TR = (208, 376), (224, 440)
NM_PLAT_TOP_MID = [(128, 448)] * 6 + [(40, 448)] * 2 + [(216, 440)] * 2
NM_PLAT_EDGE_L, NM_PLAT_EDGE_R = (104, 472), (224, 448)
NM_PLAT_FILL = (216, 312)
NM_PLAT_FACE_L = [(16, 480), (16, 488), (16, 496)]
NM_PLAT_FACE_R = [(240, 480), (240, 488), (240, 496)]
NM_PLAT_FACE_COLS = [    # (3-row column family, weight)
    ([(40, 512), (40, 520), (40, 528)], 5),
    ([(216, 344), (216, 80), (200, 496)], 3),
    ([(128, 512), (128, 520), (128, 528)], 2),
]

# `W` ruined wall lines (from Ben's Isles wall assemblies): horizontal walls
# are 3-column end caps + repeating crumble courses (caps carry a 4th top row,
# courses don't -> ragged silhouette); vertical walls are single brick columns,
# optionally spire-capped. Walkable decor — Ben gives them no collision.
NM_HWALL_CAP_L = [(512, 320), (520, 320), (528, 320)]   # top row of the caps
NM_HWALL_CAP_COLS_L = [512, 520, 528]
NM_HWALL_CAP_COLS_R = [544, 552, 560]
NM_HWALL_CAP_ROWS = [328, 336, 344]
NM_HWALL_COURSE = [(536, 328), (536, 336), (536, 344)]
NM_HWALL_COURSE_VAR = [(536, 360), (536, 368), (536, 376)]
NM_VWALL_TOP = (560, 432)
NM_VWALL_BODY = [(560, 440), (560, 448)]
NM_VWALL_BOT = [(560, 456), (560, 464), (560, 472)]
NM_SPIRE = [(464, 400), (472, 400), (480, 400),         # 3x4 broken-spire cap
            (464, 408), (472, 408), (480, 408),
            (464, 416), (472, 416), (480, 416),
            (464, 424), (472, 424), (480, 424)]

# `H` brick walls (room maps): the pack's building walls. Seen from the south a wall is its top rim
# and two courses of brick below it, so one that runs across the screen is 3 rows of H.
NM_RIMS = {                               # by which neighbours are rims: (n, s, e, w)
    (0, 1, 1, 0): (512, 392), (0, 1, 0, 1): (560, 392),
    (1, 0, 1, 0): (512, 456), (1, 0, 0, 1): (560, 456),
    (1, 1, 1, 0): (512, 424), (1, 1, 0, 1): (560, 424),
    (0, 1, 1, 1): (536, 392), (1, 0, 1, 1): (536, 456), (1, 1, 1, 1): (536, 424),
    (0, 0, 1, 0): (528, 360), (0, 0, 0, 1): (544, 360), (0, 0, 0, 0): (496, 360),
    (0, 1, 0, 0): (496, 416), (1, 1, 0, 0): (496, 424), (1, 0, 0, 0): (496, 432),
}
NM_COURSES = [520, 528, 544, 552]         # columns that repeat along a wall: a rim, two courses...
NM_COURSE_ROWS = [456, 456, 456, 392, 424]    # ...whole or damaged
NM_COURSE_END = {(1, 0): 528, (0, 1): 544, (0, 0): 496}   # by neighbours (e, w), rows 368 and 376
NM_DOOR = (616, 392)                      # 4x3: Ben's red stairs...
NM_CARPET = [[(584, 464), (592, 464)], [(584, 472), (576, 464)], [(576, 464), (576, 472)],
             [(576, 472), (576, 464)], [(336, 528), (576, 472)], [(352, 528), (344, 528)],
             [(352, 528), (352, 528)], [None, (352, 528)]]       # ...and his carpet below them

# ---------------------------------------------------------------------------
# Warp Lands visual grammar (The Threshold) — three realities over one void
# ---------------------------------------------------------------------------
# Inverted world like nmrealm: `#` is VOID, walkable cells are land. What makes
# the biome read as itself is that the land is painted by THREE independent
# IntGrid auto-layers off the same Warp_floor tileset, which ships purple, cyan
# and red variants of every terrain piece (GROUND/HILLS/CLIFFS/WALLS/RIFTS —
# see the pack's Tileset_Use_Guidelines.png). Purple is the base plane; blue and
# red are patches bleeding through it, stacked in that order.
#
# All 75 rules (25 per layer) are Ben's, authored in LDtk on Block_Warp_00_Entry
# and evaluated here from the project defs — same contract as CryptLayer and
# EtherealAutoLayer, so an LDtk re-save re-bakes identically.
WARP_BASE_LAYER = "AutoWarpPurp"          # base reality: every land cell
WARP_BLUE_LAYER = "AutoWarpBlue"          # 'B' cells
WARP_RED_LAYER = "AutoWarpRed"            # 'R' cells
WARP_DETAIL_LAYER = "Warp_floor"          # ground speckle + rifts (compiler-owned)
WARP_ENTRANCE = ("window", "purple")      # room maps: the rift the player steps out of

STYLES = {
    "caves": {
        "pack": STYLE_PACK,
        "min_blob_w": 3, "min_blob_h": 4, "rims": True,
        "world_y": 0,
        # room maps: rows and columns needed between two floors, cells the doorway is wide
        "room_wall": (4, 2), "door_w": 3,
    },
    "crypt": {
        "pack": os.path.join(ROOT, "tools", "block_style_crypt.json"),
        "min_blob_w": 2, "min_blob_h": 2, "rims": False,
        "world_y": 506,   # Block_Crypt_00_Entry's row in the LDtk world view
        "room_wall": (3, 1), "door_w": 4,
    },
    "nmrealm": {
        "pack": os.path.join(ROOT, "tools", "block_style_nmrealm.json"),
        "min_blob_w": 3, "min_blob_h": 3, "rims": False,
        "world_y": 1006,  # Block_NMRealm_00_Entry2's row in the LDtk world view
        "room_wall": (3, 1), "door_w": 4,
        # prop densities measured from Ben's Entry + Isles ("normal" = his look)
        "density_presets": {
            "none":   {"debris": 0.0, "small": 0.0, "medium": 0.0, "large": 0.0},
            "sparse": {"debris": 1.7, "small": 0.5, "medium": 1.8, "large": 0.9},
            "normal": {"debris": 2.8, "small": 0.8, "medium": 3.0, "large": 1.6},
            "dense":  {"debris": 4.2, "small": 1.2, "medium": 4.5, "large": 2.3},
        },
    },
    "warp": {
        "pack": os.path.join(ROOT, "tools", "block_style_warp.json"),
        "min_blob_w": 3, "min_blob_h": 3, "rims": False,
        "world_y": 1542,  # Block_Warp_00_Entry's row in the LDtk world view
        "room_wall": (3, 3), "door_w": 11,
        # measured from the pack's premade scene (tools/extract_warp_style.py)
        "density_presets": {
            "none":   {"debris": 0.0, "small": 0.0, "medium": 0.0, "large": 0.0},
            "sparse": {"debris": 1.4, "small": 0.6, "medium": 1.2, "large": 0.5},
            "normal": {"debris": 2.4, "small": 1.0, "medium": 2.0, "large": 0.9},
            "dense":  {"debris": 3.6, "small": 1.5, "medium": 3.0, "large": 1.4},
        },
    },
}


ROOM_KINDS = ("Maze", "PreBoss", "Boss", "Safe")   # LocalEnum.RegionKind


def make_iid():
    return str(uuid.uuid4())


# ---------------------------------------------------------------------------
# Sketch parsing
# ---------------------------------------------------------------------------
class Sketch:
    def __init__(self):
        self.name = None
        self.biome = "Caves"
        self.style = "caves"     # visual grammar: caves | crypt
        self.layout = "strip"    # strip = 81x60 stackable block | rooms = one whole map
        self.floor = FLOOR_DEFAULT
        self.density = "sparse"
        self.scratches = "off"   # nmrealm ground scarring: off = Ben hand-paints
        self.rifts = 2           # warp: signature rift landmarks per block
        self.ground = 0.22       # warp: speckle coverage of walkable land
        self.seed = 0
        self.spawn_zones = []
        self.markers = []
        self.extractions = []
        self.rooms = []          # rooms layout: {"id", "kind", "rect": (x, y, w, h) in cells}
        self.decals = []         # rooms layout: {"layer", "src", "at"}, props placed by hand
        self.player_spawn = None # rooms layout: cell
        self.exit = None         # rooms layout: cell
        self.grid = []           # list of rows (strings)

    @property
    def w(self):
        return len(self.grid[0]) if self.grid else 0

    @property
    def h(self):
        return len(self.grid)


def parse_kv(text):
    """'k=v k2=v2' -> dict"""
    out = {}
    for tok in text.split():
        if "=" in tok:
            k, v = tok.split("=", 1)
            out[k] = v
    return out


def parse_sketch(path):
    with open(path, encoding="utf-8") as f:
        return parse_text(f.read(), path)


def parse_text(text, path):
    sk = Sketch()
    lines = text.splitlines()
    it = iter(range(len(lines)))
    in_grid = False
    for i in it:
        line = lines[i]
        if in_grid:
            row = line.rstrip()
            if row.strip() == "":
                continue
            sk.grid.append(row)
            continue
        stripped = line.split("#", 1)[0].strip() if not line.strip().startswith("#") else ""
        if not stripped:
            continue
        if stripped == "grid:":
            in_grid = True
            continue
        if "=" not in stripped:
            raise ValueError(f"{path}:{i + 1}: cannot parse line: {line!r}")
        key, val = (s.strip() for s in stripped.split("=", 1))
        if key == "name":
            sk.name = val
        elif key == "biome":
            sk.biome = val
        elif key == "style":
            if val not in STYLES:
                raise ValueError(f"{path}: unknown style {val!r}")
            sk.style = val
        elif key == "floor":
            a, b = val.split(",")
            sk.floor = (int(a), int(b))
        elif key == "density":
            if val not in DENSITY_PRESETS:
                raise ValueError(f"{path}: unknown density {val!r}")
            sk.density = val
        elif key == "scratches":
            if val not in ("off", "auto"):
                raise ValueError(f"{path}: scratches must be off|auto, got {val!r}")
            sk.scratches = val
        elif key == "rifts":
            sk.rifts = int(val)
        elif key == "ground":
            sk.ground = float(val)
            if not 0.0 <= sk.ground <= 1.0:
                raise ValueError(f"{path}: ground must be 0.0-1.0, got {val!r}")
        elif key == "seed":
            sk.seed = int(val)
        elif key == "spawn_zone":
            sk.spawn_zones.append(parse_kv(val))
        elif key == "marker":
            sk.markers.append(parse_kv(val))
        elif key == "extraction":
            sk.extractions.append(parse_kv(val))
        elif key == "layout":
            if val not in ("strip", "rooms"):
                raise ValueError(f"{path}: layout must be strip|rooms, got {val!r}")
            sk.layout = val
        elif key == "room":
            r = parse_kv(val)
            sk.rooms.append({"id": r.get("id", ""), "kind": r.get("kind", "Maze"),
                             "rect": tuple(int(v) for v in r["rect"].split(","))})
        elif key == "decal":
            sk.decals.append(parse_kv(val))
        elif key in ("player_spawn", "exit"):
            setattr(sk, key, tuple(int(v) for v in val.split(",")))
        else:
            raise ValueError(f"{path}:{i + 1}: unknown key {key!r}")
    if not sk.name:
        raise ValueError(f"{path}: missing 'name ='")
    return sk


# ---------------------------------------------------------------------------
# Validation helpers (pure functions on sketch)
# ---------------------------------------------------------------------------
def check_obstacle_islands(sk, min_size=2):
    """Flood fill over '#' cells; flag interior islands too small to see at game scale.

    A tiny isolated collision blob (1×1, 2×1, etc.) is invisible at 640×360 during
    combat but fully blocks movement — the classic snag.  Border-attached cells are
    exempt (they are part of the map boundary, always rendered as walls).  For caves
    style, 1-row rim *lines* (h==1, w>=min_size) are also exempt — the scalloped rim
    grammar makes them visually present.
    """
    errors = []
    g = sk.grid
    style = STYLES[sk.style]
    seen = set()
    for y in range(sk.h):
        for x in range(sk.w):
            if g[y][x] != "#" or (x, y) in seen:
                continue
            comp = []
            stack = [(x, y)]
            seen.add((x, y))
            while stack:
                cx, cy = stack.pop()
                comp.append((cx, cy))
                for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                    nx, ny = cx + dx, cy + dy
                    if (0 <= nx < sk.w and 0 <= ny < sk.h
                            and (nx, ny) not in seen and g[ny][nx] == "#"):
                        seen.add((nx, ny))
                        stack.append((nx, ny))
            if any(cx in (0, sk.w - 1) or cy in (0, sk.h - 1)
                   for cx, cy in comp):
                continue  # attached to outer border — exempt
            xs = [c[0] for c in comp]
            ys = [c[1] for c in comp]
            w = max(xs) - min(xs) + 1
            h = max(ys) - min(ys) + 1
            area = len(comp)
            # caves 1-row rim lines (e.g. choke lip) are visually scalloped — exempt
            # them as long as the line is wide enough to register during gameplay
            if h == 1 and style.get("rims", False) and w >= min_size:
                continue
            if w < min_size or h < min_size or area < 3:
                errors.append(
                    f"obstacle island at ({min(xs)},{min(ys)}) "
                    f"bbox={w}x{h} area={area}: too small to see at game scale "
                    f"(need bbox>={min_size}x{min_size} and area>=3)"
                )
    return errors


def check_narrow_corridors(sk):
    """Warn on walkable runs exactly 1 cell wide for more than 4 connected cells.

    A 1-cell (8px) corridor causes the same snag as a small obstacle island but
    from the walkable side — enemies and the player both clip on the invisible
    micro-walls at each edge.  Runs of 1-4 cells are tolerable (doorway slivers);
    anything longer is a design error to fix.
    """
    warnings_out = []
    g = sk.grid

    def walk(x, y):
        if not (0 <= x < sk.w and 0 <= y < sk.h):
            return False
        return g[y][x] in WALKABLE or g[y][x] == RUINWALL

    def is_1wide(x, y):
        return ((not walk(x, y - 1) and not walk(x, y + 1)) or
                (not walk(x - 1, y) and not walk(x + 1, y)))

    seen = set()
    for y in range(sk.h):
        for x in range(sk.w):
            if not walk(x, y) or not is_1wide(x, y) or (x, y) in seen:
                continue
            comp = []
            stack = [(x, y)]
            seen.add((x, y))
            while stack:
                cx, cy = stack.pop()
                comp.append((cx, cy))
                for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                    nx, ny = cx + dx, cy + dy
                    if (0 <= nx < sk.w and 0 <= ny < sk.h
                            and (nx, ny) not in seen
                            and walk(nx, ny) and is_1wide(nx, ny)):
                        seen.add((nx, ny))
                        stack.append((nx, ny))
            if len(comp) > 4:
                xs = [c[0] for c in comp]
                ys = [c[1] for c in comp]
                warnings_out.append(
                    f"narrow corridor at ({min(xs)},{min(ys)}) "
                    f"is 1 cell wide for {len(comp)} cells "
                    f"(snag risk; max tolerable is 4)"
                )
    return warnings_out


# ---------------------------------------------------------------------------
# Validation
# ---------------------------------------------------------------------------
def validate(sk, min_obstacle_size=2):
    if sk.layout == "rooms":
        return validate_rooms(sk, min_obstacle_size)
    errors = []
    warnings = []
    g = sk.grid
    if len(g) != BLOCK_H:
        errors.append(f"grid has {len(g)} rows, expected {BLOCK_H}")
    for y, row in enumerate(g):
        if len(row) != BLOCK_W:
            errors.append(f"row {y} has {len(row)} chars, expected {BLOCK_W}")
        for x, ch in enumerate(row):
            if ch not in LEGEND:
                errors.append(f"row {y} col {x}: unknown char {ch!r}")
            elif ch in (PLATFORM, RUINWALL) and sk.style != "nmrealm":
                errors.append(f"row {y} col {x}: {ch!r} is nmrealm-only")
            elif ch in (ZONE_BLUE, ZONE_RED) and sk.style != "warp":
                errors.append(f"row {y} col {x}: {ch!r} is warp-only")
    if errors:
        return errors, []

    def walk(x, y):
        # RUINWALL is walkable decor (Ben's convention: no collision on ruins)
        return g[y][x] in WALKABLE or g[y][x] == RUINWALL

    # border columns must be solid
    for y in range(BLOCK_H):
        if g[y][0] != "#" or g[y][BLOCK_W - 1] != "#":
            errors.append(f"row {y}: border columns (0 and {BLOCK_W - 1}) must be '#'")
            break
    # seam rows: rows 0-2 and 57-59 walkable across cols 2..78 (block_architecture.md §2)
    for y in list(range(3)) + list(range(BLOCK_H - 3, BLOCK_H)):
        bad = [x for x in range(2, BLOCK_W - 2) if not walk(x, y)]
        if bad:
            errors.append(f"seam row {y} has solid cells at cols {bad[:8]}{'...' if len(bad) > 8 else ''}")

    # connectivity: flood fill from top seam must reach bottom seam
    seen = set()
    stack = [(x, 0) for x in range(2, BLOCK_W - 2) if walk(x, 0)]
    seen.update(stack)
    while stack:
        x, y = stack.pop()
        for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
            nx, ny = x + dx, y + dy
            if 0 <= nx < BLOCK_W and 0 <= ny < BLOCK_H and (nx, ny) not in seen and walk(nx, ny):
                seen.add((nx, ny))
                stack.append((nx, ny))
    if not any((x, BLOCK_H - 1) in seen for x in range(2, BLOCK_W - 2)):
        errors.append("no walkable path from top seam to bottom seam")
    orphans = sum(1 for y in range(BLOCK_H) for x in range(BLOCK_W)
                  if walk(x, y) and (x, y) not in seen)
    if orphans:
        errors.append(f"{orphans} walkable cells unreachable from top seam (orphaned pockets)")

    # corridor width: every walkable cell must be inside some fully-walkable 3x3 window
    def in_3x3(x, y):
        for cx in range(max(1, x - 1), min(BLOCK_W - 1, x + 2)):
            for cy in range(max(1, y - 1), min(BLOCK_H - 1, y + 2)):
                if all(walk(cx + dx, cy + dy) for dx in (-1, 0, 1) for dy in (-1, 0, 1)):
                    return True
        return False

    narrow = [(x, y) for y in range(BLOCK_H) for x in range(1, BLOCK_W - 1)
              if walk(x, y) and not in_3x3(x, y)]
    if narrow:
        errors.append(f"{len(narrow)} walkable cells in passages narrower than 3 tiles, "
                      f"first at {narrow[0]} (player needs 24px clearance)")

    # interior solid blobs must be at least 3 wide and 4 tall to render properly
    seen_s = set()
    for y in range(BLOCK_H):
        for x in range(1, BLOCK_W - 1):
            if g[y][x] == "#" and (x, y) not in seen_s:
                comp = [(x, y)]
                seen_s.add((x, y))
                stack = [(x, y)]
                while stack:
                    cx, cy = stack.pop()
                    for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                        nx, ny = cx + dx, cy + dy
                        if (0 <= nx < BLOCK_W and 0 <= ny < BLOCK_H
                                and (nx, ny) not in seen_s and g[ny][nx] == "#"):
                            seen_s.add((nx, ny))
                            stack.append((nx, ny))
                            comp.append((nx, ny))
                if any(cx in (0, BLOCK_W - 1) for cx, cy in comp):
                    continue  # attached to border — any shape ok
                xs = [c[0] for c in comp]
                ys = [c[1] for c in comp]
                w, h = max(xs) - min(xs) + 1, max(ys) - min(ys) + 1
                style = STYLES[sk.style]
                if h == 1:
                    if not style["rims"]:
                        errors.append(f"solid blob at ({min(xs)},{min(ys)}) is 1 row tall; "
                                      f"style '{sk.style}' has no rim grammar")
                    continue  # 1-row rim line — supported by caves
                if w < style["min_blob_w"] or h < style["min_blob_h"]:
                    errors.append(f"solid blob at ({min(xs)},{min(ys)}) is {w}x{h}; "
                                  f"style '{sk.style}' needs >={style['min_blob_w']} wide "
                                  f"and >={style['min_blob_h']} tall")
    # nmrealm platforms: blobs of P, min 3x4 (top row + 3-row south face), fully
    # surrounded by island floor (the learned grammar was mined island-interior),
    # and clear of seams
    if sk.style == "nmrealm":
        seen_p = set()
        for y in range(BLOCK_H):
            for x in range(BLOCK_W):
                if g[y][x] != PLATFORM or (x, y) in seen_p:
                    continue
                comp = [(x, y)]
                seen_p.add((x, y))
                stack = [(x, y)]
                while stack:
                    cx, cy = stack.pop()
                    for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                        nx, ny = cx + dx, cy + dy
                        if (0 <= nx < BLOCK_W and 0 <= ny < BLOCK_H
                                and (nx, ny) not in seen_p and g[ny][nx] == PLATFORM):
                            seen_p.add((nx, ny))
                            stack.append((nx, ny))
                            comp.append((nx, ny))
                xs = [c[0] for c in comp]
                ys = [c[1] for c in comp]
                w, h = max(xs) - min(xs) + 1, max(ys) - min(ys) + 1
                if w < 3 or h < 4:
                    errors.append(f"platform at ({min(xs)},{min(ys)}) is {w}x{h}; "
                                  f"needs >=3 wide and >=4 tall (top + 3-row face)")
                if len(comp) != w * h:
                    errors.append(f"platform at ({min(xs)},{min(ys)}) is not rectangular "
                                  f"(Ben's platform grammar is cap/fill/face rows)")
                if min(ys) < 4 or max(ys) > BLOCK_H - 6 or min(xs) < 3 or max(xs) > BLOCK_W - 4:
                    errors.append(f"platform at ({min(xs)},{min(ys)}) too close to seams/border")
                bad = next(((cx + dx, cy + dy) for cx, cy in comp
                            for dx in (-1, 0, 1) for dy in (-1, 0, 1)
                            if 0 <= cx + dx < BLOCK_W and 0 <= cy + dy < BLOCK_H
                            and g[cy + dy][cx + dx] not in WALKABLE
                            and g[cy + dy][cx + dx] != PLATFORM), None)
                if bad:
                    errors.append(f"platform at ({min(xs)},{min(ys)}) touches void at {bad}; "
                                  f"platforms must sit on island floor")
        # ruined walls: straight 1-cell lines, horizontal len>=8 (two 3-col caps
        # + courses) or vertical len>=5; must not hang into the void
        seen_w = set()
        for y in range(BLOCK_H):
            for x in range(BLOCK_W):
                if g[y][x] != RUINWALL or (x, y) in seen_w:
                    continue
                comp = [(x, y)]
                seen_w.add((x, y))
                stack = [(x, y)]
                while stack:
                    cx, cy = stack.pop()
                    for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                        nx, ny = cx + dx, cy + dy
                        if (0 <= nx < BLOCK_W and 0 <= ny < BLOCK_H
                                and (nx, ny) not in seen_w and g[ny][nx] == RUINWALL):
                            seen_w.add((nx, ny))
                            stack.append((nx, ny))
                            comp.append((nx, ny))
                xs = [c[0] for c in comp]
                ys = [c[1] for c in comp]
                w, h = max(xs) - min(xs) + 1, max(ys) - min(ys) + 1
                if not ((h == 1 and w == len(comp)) or (w == 1 and h == len(comp))):
                    errors.append(f"ruined wall at ({min(xs)},{min(ys)}) must be a straight "
                                  f"1-cell horizontal or vertical line")
                elif h == 1 and w < 8:
                    errors.append(f"horizontal ruined wall at ({min(xs)},{min(ys)}) is {w} long; "
                                  f"needs >=8 (3-col caps + courses)")
                elif w == 1 and h < 5:
                    errors.append(f"vertical ruined wall at ({min(xs)},{min(ys)}) is {h} long; "
                                  f"needs >=5")
                if h == 1 and any(not (0 <= yy < BLOCK_H) or g[yy][cx] == "#"
                                  for cx, cy in comp for yy in (cy + 1, cy + 2, cy + 3)):
                    errors.append(f"horizontal ruined wall at ({min(xs)},{min(ys)}) needs 3 "
                                  f"non-void rows below (courses render there)")
    if not sk.spawn_zones:
        errors.append("no spawn_zone defined (block_architecture.md §3: at least one required)")
    errors += check_obstacle_islands(sk, min_obstacle_size)
    warnings += check_narrow_corridors(sk)
    return errors, warnings


def runs(length, inside):
    """(first, last) of every unbroken stretch of indices below `length` for which inside(i)."""
    out, start = [], None
    for i in range(length + 1):
        if i < length and inside(i):
            start = i if start is None else start
        elif start is not None:
            out.append((start, i - 1))
            start = None
    return out


def cells_of(rect):
    x, y, w, h = rect
    return [(xx, yy) for yy in range(y, y + h) for xx in range(x, x + w)]


def standing_spots(sk):
    """Cells of a room map where something is put when it is played."""
    return [sk.player_spawn, sk.exit] + [tuple(int(v) for v in m["at"].split(",")) for m in sk.markers]


def near_standing_spots(sk):
    return {(x + dx, y + dy) for x, y in standing_spots(sk) for dx in range(-4, 5) for dy in range(-4, 5)}


def entrances(sk):
    """Cells of the markers the player walks out of when the run starts: the wall right above the floor."""
    return [tuple(int(v) for v in m["at"].split(",")) for m in sk.markers
            if m.get("tag") == "Cinematic" and m.get("id") == "entrance"]


def gate_cells(sk, x, y):
    """What a gate standing at x,y shuts: its passage from wall to wall, three cells deep. Has to read
    the passage the way RoomMap._passage_at does."""
    spans = []
    for dx, dy in ((1, 0), (0, 1)):
        xs, ys = {x - dy, x + dy}, {y - dx, y + dx}
        for line in (-1, 0, 1):
            for way in (-1, 1):
                cx, cy = x + dy * line, y + dx * line
                while 0 <= cx < sk.w and 0 <= cy < sk.h and sk.grid[cy][cx] in WALKABLE:
                    xs.add(cx)
                    ys.add(cy)
                    cx, cy = cx + dx * way, cy + dy * way
        spans.append((max(xs) - min(xs) if dx else max(ys) - min(ys), xs, ys))
    _, xs, ys = min(spans, key=lambda s: s[0])
    return {(cx, cy) for cx in range(min(xs), max(xs) + 1) for cy in range(min(ys), max(ys) + 1)}


def check_gates(sk):
    """A gate that waits for a fight nobody can get to stays shut for good, and the run with it."""
    fights = {r["id"]: r["rect"] for r in sk.rooms if r["kind"] in ("Maze", "PreBoss")}
    errors = [f"{m['payload']} at {m['at']}: {m.get('id')!r} is not a fighting room, nothing would open it"
              for m in sk.markers if m.get("payload") in ("gate", "chest") and m.get("id") not in fights]
    if errors:
        return errors
    shut = [(m["id"], gate_cells(sk, *(int(v) for v in m["at"].split(","))))
            for m in sk.markers if m.get("payload") == "gate"]
    won = set()
    while True:                             # win every fight within reach, then see what that opened
        reach = floor_steps(sk, sk.player_spawn, set().union(*(c for room, c in shut if room not in won)))
        new = {room for room, (x, y, w, h) in fights.items() if room not in won
               and any(x <= cx < x + w and y <= cy < y + h for cx, cy in reach)}
        if not new:
            return [f"the gate of {room} never opens: every way to {room} is shut"
                    for room in sorted({room for room, _ in shut} - won)]
        won |= new


def floor_steps(sk, start, shut=()):
    """Walking distance in cells (4-way, like the game's flow field) from `start` to every
    floor cell it reaches without crossing the `shut` ones."""
    dist = {start: 0}
    queue = deque([start])
    while queue:
        x, y = queue.popleft()
        for nx, ny in ((x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)):
            if (0 <= nx < sk.w and 0 <= ny < sk.h and (nx, ny) not in dist
                    and sk.grid[ny][nx] in WALKABLE and (nx, ny) not in shut):
                dist[(nx, ny)] = dist[(x, y)] + 1
                queue.append((nx, ny))
    return dist


def validate_rooms(sk, min_obstacle_size=2):
    """`layout = rooms`. The playability rules are the block rules (3-tile clearance, no sealed
    pockets, nothing too small to see); the seam rows give way to a closed outer edge and a
    walkable path from spawn to exit."""
    errors = []
    g, W, H = sk.grid, sk.w, sk.h
    legend = ROOM_LEGEND[sk.style]
    for y, row in enumerate(g):
        if len(row) != W:
            errors.append(f"row {y} has {len(row)} chars, expected {W} like row 0")
        bad = sorted(set(row) - legend)
        if bad:
            errors.append(f"row {y}: {bad} not allowed in a {sk.style} room map (use {sorted(legend)})")
    for key in ("player_spawn", "exit"):
        if getattr(sk, key) is None:
            errors.append(f"missing '{key} = x,y'")
    if not sk.spawn_zones:
        errors.append("no spawn_zone defined")
    if errors:
        return errors, []

    def walk(x, y):
        return 0 <= x < W and 0 <= y < H and g[y][x] in WALKABLE

    floor = [(x, y) for y in range(H) for x in range(W) if walk(x, y)]
    edge = [c for c in floor if not (1 <= c[0] < W - 1 and 4 <= c[1] < H - 2)]
    if edge:
        errors.append(f"floor at {edge[0]} is too near the map edge: its walls need 4 rows "
                      f"above, 1 column beside and 2 rows below")

    # What separates two floors has to be big enough to draw. Seen from the south a crypt wall is a
    # cap plus two brick rows, a cave wall its lower edge plus three rows of rock.
    rows, cols = STYLES[sk.style]["room_wall"]
    for x in range(W):
        for y0, y1 in runs(H, lambda y: not walk(x, y)):
            if 0 < y0 and y1 < H - 1 and y1 - y0 + 1 < rows:
                errors.append(f"col {x}, rows {y0}-{y1}: {y1 - y0 + 1} between two floors, "
                              f"{sk.style} needs {rows} rows")
    for y in range(H):
        for x0, x1 in runs(W, lambda x: not walk(x, y)):
            if 0 < x0 and x1 < W - 1 and x1 - x0 + 1 < cols:
                errors.append(f"row {y}, cols {x0}-{x1}: {x1 - x0 + 1} between two floors, "
                              f"{sk.style} needs {cols} columns")
    if len(errors) > 12:
        errors = errors[:12] + [f"... and {len(errors) - 12} more"]

    core = {(x, y) for x, y in floor
            if all(walk(x + dx, y + dy) for dx in (-1, 0, 1) for dy in (-1, 0, 1))}
    narrow = [(x, y) for x, y in floor
              if not any((x + dx, y + dy) in core for dx in (-1, 0, 1) for dy in (-1, 0, 1))]
    if narrow:
        errors.append(f"{len(narrow)} walkable cells in passages narrower than 3 tiles, "
                      f"first at {narrow[0]} (player needs 24px clearance)")
    errors += check_obstacle_islands(sk, max(3, min_obstacle_size))

    if not walk(*sk.player_spawn):
        errors.append(f"player_spawn {sk.player_spawn} is not on floor")
    else:
        reach = floor_steps(sk, sk.player_spawn)
        if sk.exit not in reach:
            errors.append(f"exit {sk.exit} cannot be walked to from player_spawn")
        if len(reach) != len(floor):
            lost = next(c for c in floor if c not in reach)
            errors.append(f"{len(floor) - len(reach)} walkable cells cannot be reached from "
                          f"player_spawn, first at {lost}")

    def rects_overlap(a, b):
        return (a[0] < b[0] + b[2] and b[0] < a[0] + a[2]
                and a[1] < b[1] + b[3] and b[1] < a[1] + a[3])

    names = [r["id"] for r in sk.rooms]
    for i, r in enumerate(sk.rooms):
        x, y, w, h = r["rect"]
        if not r["id"] or names.count(r["id"]) > 1:
            errors.append(f"room {i}: id {r['id']!r} is missing or used twice")
        if r["kind"] not in ROOM_KINDS:
            errors.append(f"room {r['id']}: kind {r['kind']!r} is not one of {ROOM_KINDS}")
        if x < 0 or y < 0 or x + w > W or y + h > H:
            errors.append(f"room {r['id']}: rect {r['rect']} leaves the map")
        for other in sk.rooms[:i]:
            if rects_overlap(r["rect"], other["rect"]):
                errors.append(f"rooms {other['id']} and {r['id']} overlap")
    boss = [r["rect"] for r in sk.rooms if r["kind"] == "Boss"]
    if len(boss) != 1:
        errors.append(f"a room map needs exactly one Boss room, found {len(boss)}")
    elif not (boss[0][0] <= sk.exit[0] < boss[0][0] + boss[0][2]
              and boss[0][1] <= sk.exit[1] < boss[0][1] + boss[0][3]):
        errors.append(f"exit {sk.exit} is outside the Boss room")

    for m in sk.markers:
        x, y = (int(v) for v in m["at"].split(","))
        if (x, y) in entrances(sk):
            if walk(x, y) or not all(walk(x + dx, y + 1) for dx in (-2, -1, 0, 1)):
                errors.append(f"entrance {(x, y)} must be the wall cell right above 4 cells of floor")
        elif not walk(x, y):
            errors.append(f"marker {m.get('id', '?')} at {(x, y)} is not on floor")
    if not errors:
        errors = check_gates(sk)
    for d in sk.decals:
        (x, y), (_, _, w, h) = ([int(v) for v in d[key].split(",")] for key in ("at", "src"))
        if not walk(x + w // 2, y + h - 1):
            errors.append(f"decal at {(x, y)} has its foot {(x + w // 2, y + h - 1)} off the floor")
    return errors, []


# ---------------------------------------------------------------------------
# Wall / floor rendering
# ---------------------------------------------------------------------------
class TilePainter:
    """Accumulates tiles per layer, ONE tile per cell (later put replaces earlier).

    The game's LdtkLoader renders each LDtk layer as a single TileMapLayer via
    set_cell — one tile per cell, no stacking. Overlay-over-base effects must
    therefore use a higher layer (Cave_Pillars renders above Cave_Tiles), never
    stacked tiles within one layer.
    """

    def __init__(self):
        self.layers = defaultdict(dict)   # layer -> {(px, py): (srcx, srcy, flip)}

    def put(self, layer, x, y, src, flip=0, grid=GRID):
        self.layers[layer][(x * grid, y * grid)] = (src[0], src[1], flip)

    def put_px(self, layer, px, py, src_x, src_y, flip=0):
        self.layers[layer][(px, py)] = (src_x, src_y, flip)

    def tiles(self, layer):
        return [(px, py, s[0], s[1], s[2]) for (px, py), s in self.layers[layer].items()]


class TileOpacity:
    """Per-tile opacity check against the tileset PNG. Semi-transparent structural
    tiles (trims, some face tiles) were designed to stack over floor in LDtk;
    the game renders one tile per cell, so they need a floor underlay on
    Cave_Tiles with the tile itself overlaid on Cave_Pillars."""

    def __init__(self, sheet_path):
        from PIL import Image
        self.img = Image.open(sheet_path).convert("RGBA")
        self.cache = {}

    def opaque(self, src):
        if src not in self.cache:
            tile = self.img.crop((src[0], src[1], src[0] + GRID, src[1] + GRID))
            alpha = tile.getchannel("A")
            self.cache[src] = alpha.getextrema()[0] > 0
        return self.cache[src]

    def empty(self, src):
        return self.img.crop((src[0], src[1], src[0] + GRID, src[1] + GRID)).getchannel("A").getextrema()[1] == 0


def sheet_of(defs, layer):
    """The tile sheet a layer paints with."""
    tileset = defs.tilesets_by_uid[defs.layers[layer]["tilesetDefUid"]]
    return TileOpacity(os.path.normpath(os.path.join(os.path.dirname(PROJECT_PATH), tileset["relPath"])))


def render_structure(sk, rng, defs):
    """Floor flood + wall grammar. Returns (TilePainter, intgrid list)."""
    g = sk.grid
    p = TilePainter()
    intgrid = [0] * (BLOCK_W * BLOCK_H)
    opacity = sheet_of(defs, "Cave_Tiles")

    def ps(x, y, src):
        """Structural put: opaque tiles go straight to Cave_Tiles; tiles with
        transparent pixels get a floor underlay + overlay on Cave_Pillars."""
        if opacity.opaque(src):
            p.put("Cave_Tiles", x, y, src)
        else:
            p.put("Cave_Tiles", x, y, sk.floor)
            p.put("Cave_Pillars", x, y, src)

    def cell(x, y):
        if 0 <= x < BLOCK_W and 0 <= y < BLOCK_H:
            return g[y][x]
        return "#"  # out of bounds = solid

    # --- floor + intgrid ---
    for y in range(BLOCK_H):
        for x in range(BLOCK_W):
            ch = cell(x, y)
            if ch in WALKABLE:
                intgrid[y * BLOCK_W + x] = IG_SPAWNBLOCK if ch == "," else IG_FLOOR
                p.put("Cave_Tiles", x, y, FLOOR_PATH if ch == "-" else sk.floor)
            elif ch == "#":
                intgrid[y * BLOCK_W + x] = IG_WALL if 0 < x < BLOCK_W - 1 else 0

    # --- map border columns ---
    for y in range(BLOCK_H):
        p.put("Cave_Tiles", 0, y, BORDER_L)
        p.put("Cave_Tiles", BLOCK_W - 1, y, BORDER_R)

    # --- interior solid runs, column by column ---
    # classify per-column vertical runs of '#' (excluding border columns)
    runs_by_col = defaultdict(list)
    for x in range(1, BLOCK_W - 1):
        y = 0
        while y < BLOCK_H:
            if cell(x, y) == "#":
                y0 = y
                while y < BLOCK_H and cell(x, y) == "#":
                    y += 1
                runs_by_col[x].append((y0, y - 1))
            else:
                y += 1

    roles = {}   # (x, y) -> row role of solid cells, for the gap-ramp pass
    for x, runs in runs_by_col.items():
        for (y0, y1) in runs:
            h = y1 - y0 + 1
            left_open = cell(x - 1, y0) in WALKABLE or x == 1
            right_open = cell(x + 1, y0) in WALKABLE or x == BLOCK_W - 2
            edge_left = cell(x - 1, (y0 + y1) // 2) in WALKABLE
            edge_right = cell(x + 1, (y0 + y1) // 2) in WALKABLE

            if h == 1:
                # thin rim line (choke north lip): scallop overlay on Cave_Pillars.
                # Base tile continues whatever is above the rim (regular floor above ->
                # regular floor behind the scallops; corridor above -> darker dirt).
                # A rim segment resuming after a cut starts with the end-cap piece.
                base = RIM_BASE if cell(x, y0 - 1) == "-" else sk.floor
                p.put("Cave_Tiles", x, y0, base)
                piece = RIM_CAP_L if cell(x - 1, y0) in WALKABLE else rng.choice(RIM_PIECES)
                p.put("Cave_Pillars", x, y0, piece)
                continue

            at_top = y0 == 0
            # row roles from bottom: face_bot, face_mid, face_top, then void, then cap
            rows = {}
            rows[y1] = "face_bot"
            if y1 - 1 >= y0:
                rows[y1 - 1] = "face_mid"
            if y1 - 2 >= y0:
                rows[y1 - 2] = "face_top"
            for y in range(y0, max(y0, y1 - 2)):
                rows[y] = "void"
            if not at_top and h >= 4:
                rows[y0] = "cap"

            for y in range(y0, y1 + 1):
                role = rows[y]
                roles[(x, y)] = role
                if role == "cap":
                    p.put("Cave_Tiles", x, y, CAP_ROW)
                    if edge_left:
                        p.put("Cave_Pillars", x, y, CAP_CORNER_L)
                    elif edge_right:
                        p.put("Cave_Pillars", x, y, CAP_CORNER_R)
                    else:
                        p.put("Cave_Pillars", x, y, rng.choice(CAP_INNER))
                elif role == "void":
                    if edge_left:
                        ps(x, y, EDGE_L["void"])
                    elif edge_right:
                        ps(x, y, EDGE_R["void"])
                    else:
                        ps(x, y, VOID)
                elif role == "face_top":
                    if y == y0 and not at_top and cell(x, y0 - 1) in WALKABLE:
                        # run's top row with walkable above (ridge seen from behind):
                        # scalloped rim, base continues the tile above; segment
                        # resuming after a cut starts with the end-cap piece
                        base = RIM_BASE if cell(x, y0 - 1) == "-" else sk.floor
                        p.put("Cave_Tiles", x, y, base)
                        piece = (RIM_CAP_L if cell(x - 1, y) in WALKABLE
                                 else rng.choice(RIM_PIECES))
                        p.put("Cave_Pillars", x, y, piece)
                    elif edge_left:
                        ps(x, y, EDGE_L["face_top"])
                    elif edge_right:
                        ps(x, y, EDGE_R["face_top"])
                    else:
                        ps(x, y, rng.choice(FACE_TOP))
                elif role == "face_mid":
                    if edge_left:
                        ps(x, y, EDGE_L["face_mid"])
                    elif edge_right:
                        ps(x, y, EDGE_R["face_mid"])
                    else:
                        ps(x, y, rng.choice(FACE_MID))
                elif role == "face_bot":
                    if edge_left:
                        ps(x, y, EDGE_L["trim"])
                    elif edge_right:
                        ps(x, y, EDGE_R["trim"])
                    else:
                        ps(x, y, rng.choice(FACE_BOT))

            # gap side trims: only where a path cuts past the face rows
            # (plain-floor neighbors get nothing — pillars stay clean).
            # Partially transparent -> Cave_Pillars so the path shows through.
            if left_open and h >= 3 and cell(x - 1, y1 - 1) == "-":
                p.put("Cave_Pillars", x - 1, y1 - 1, GAP_EDGE_L)
            if right_open and h >= 3 and cell(x + 1, y1 - 1) == "-":
                p.put("Cave_Pillars", x + 1, y1 - 1, GAP_EDGE_R)

    # --- gap dressing: a walkable span cutting through a ridge face gets the
    # darker fill, side trims, and a 3-row shaded apron below (hand-painted
    # 03_Choke gap grammar; the shading comes from the shadows tileset) ---
    for y in range(BLOCK_H):
        x = 1
        while x < BLOCK_W - 1:
            if cell(x, y) in WALKABLE and roles.get((x - 1, y)) == "face_mid":
                gx0 = x
                while x < BLOCK_W - 1 and cell(x, y) in WALKABLE:
                    x += 1
                if roles.get((x, y)) == "face_mid" and x - gx0 <= 14:
                    span = list(range(gx0, x))
                    # The ramp formula (fill + side sticks + dotted apron) is
                    # designed for the choke's light-dirt corridor context —
                    # against plain floor every piece of it reads as floating
                    # clutter. Plain-floor gaps get NO dressing: the band's own
                    # cut edges already render clean rocky shoulders (doorway).
                    corridor_ctx = any(cell(gx, y - 2) == "-" for gx in span)
                    if not corridor_ctx:
                        continue  # x already advanced past the span
                    for gx in span:
                        p.put("Cave_Tiles", gx, y - 1, GAP_FILL)
                        p.put("Cave_Tiles", gx, y, GAP_FILL)
                    p.put("Cave_Tiles", span[0], y, GAP_SIDE_L)
                    p.put("Cave_Tiles", span[-1], y, GAP_SIDE_R)
                    # apron: rows at face_bot and two below, tapering to scallops.
                    # Row 128 is opaque (Cave_Tiles); rows 136/144 have transparent
                    # pixels and must overlay on Cave_Pillars (renders above) so
                    # the floor shows through in-game.
                    for row_i, ysrc in enumerate(APRON_YS):
                        yy = y + 1 + row_i
                        if yy >= BLOCK_H:
                            break
                        layer = "Cave_Tiles" if row_i == 0 else "Cave_Pillars"
                        if row_i < 2:
                            cols = span
                            xs_seq = apron_xs(len(cols))
                        else:
                            # last row: 2-tile scallop shoulders, narrow center taper
                            shoulder = 2 if len(span) >= 7 else 1
                            cols = span[shoulder:-shoulder]
                            if not cols:
                                break
                            xs_seq = apron_xs(len(cols), 240, 272)
                            for s in range(shoulder):
                                p.put("Cave_Tiles", span[s], yy, APRON_SCALLOP)
                                p.put("Cave_Tiles", span[-1 - s], yy, APRON_SCALLOP)
                        for gx, xs in zip(cols, xs_seq):
                            p.put(layer, gx, yy, (xs, ysrc))
                continue
            x += 1

    # --- SW shadows for interior blobs (pillar look) ---
    seen = set()
    for y in range(BLOCK_H):
        for x in range(1, BLOCK_W - 1):
            if cell(x, y) == "#" and (x, y) not in seen and cell(x - 1, y) in WALKABLE:
                # left edge of a blob: walk down its left side
                y0 = y
                while cell(x, y0 - 1) == "#" and cell(x - 1, y0 - 1) in WALKABLE:
                    y0 -= 1
                y1 = y0
                while cell(x, y1 + 1) == "#" and cell(x - 1, y1 + 1) in WALKABLE:
                    y1 += 1
                for yy in range(y0, y1 + 1):
                    seen.add((x, yy))
                if y1 - y0 + 1 >= 3:  # only meaningful blobs get shadows
                    seq = SHADOW_LEFT
                    for i, yy in enumerate(range(y0 + 1, min(y1 + 1, y0 + 1 + len(seq)))):
                        p.put("CavesShadows", x - 1, yy, seq[min(i, len(seq) - 1)])
    return p, {"Collision": intgrid}, {}


# ---------------------------------------------------------------------------
# Crypt rendering — brick walls + rule-baked floor
# ---------------------------------------------------------------------------
def bake_intgrid_rules(defs, layer_name, mask, oob=False):
    """Evaluate the project's active auto-rules for an IntGrid layer over a
    boolean mask (True = value 1). First matching rule wins per cell, exactly
    like LDtk (chance=1, no modulo/flip rules expected). Returns autoLayerTiles.

    oob=True treats out-of-bounds neighbors as value 1 — mirrors the layer's
    outOfBoundsValue=1 in LDtk, so island floors continue seamlessly across
    block seams instead of baking an edge line at every seam row.
    """
    ld = defs.layers[layer_name]
    ts = defs.tilesets_by_uid[ld["tilesetDefUid"]]
    grid = ts["tileGridSize"]
    sheet_cols = ts["pxWid"] // grid
    mask_w, mask_h = len(mask[0]), len(mask)

    rules = []
    for g in ld.get("autoRuleGroups", []):
        if not g.get("active", True):
            continue
        for r in g["rules"]:
            if r["active"]:
                tile_ids = r.get("tileRectsIds") or [[tid] for tid in r.get("tileIds", [])]
                rules.append((r["size"], r["pattern"], tile_ids[0][0], r["uid"]))

    def at(x, y):
        if not (0 <= x < mask_w and 0 <= y < mask_h):
            return oob
        return mask[y][x]

    tiles = []
    for y in range(mask_h):
        for x in range(mask_w):
            if not mask[y][x]:
                continue
            for size, pattern, tid, rule_uid in rules:
                half = size // 2
                match = True
                for i, pv in enumerate(pattern):
                    if pv == 0:
                        continue
                    nx, ny = x + i % size - half, y + i // size - half
                    hit = at(nx, ny)
                    if (pv > 0 and not hit) or (pv < 0 and hit):
                        match = False
                        break
                if match:
                    src = [(tid % sheet_cols) * grid, (tid // sheet_cols) * grid]
                    tiles.append({
                        "px": [x * GRID, y * GRID], "src": src, "f": 0, "t": tid,
                        "d": [rule_uid, y * mask_w + x], "a": 1,
                    })
                    break
    return tiles


def render_structure_crypt(sk, rng, defs):
    """Crypt: architectural brick walls; floor baked by CryptLayer auto-rules.
    Returns (painter, intgrids dict, autotiles dict)."""
    g = sk.grid
    p = TilePainter()
    intgrid = [0] * (BLOCK_W * BLOCK_H)

    def cell(x, y):
        if 0 <= x < BLOCK_W and 0 <= y < BLOCK_H:
            return g[y][x]
        return "#"

    def pick(variants):
        return variants[1] if rng.random() < 0.12 else variants[0]

    # collision + floor mask ('-' has no special meaning in crypt: plain floor)
    floor_mask = [[False] * BLOCK_W for _ in range(BLOCK_H)]
    for y in range(BLOCK_H):
        for x in range(BLOCK_W):
            ch = cell(x, y)
            if ch in WALKABLE:
                intgrid[y * BLOCK_W + x] = IG_SPAWNBLOCK if ch == "," else IG_FLOOR
                floor_mask[y][x] = True
            elif ch == "#":
                intgrid[y * BLOCK_W + x] = IG_WALL if 0 < x < BLOCK_W - 1 else 0

    # map border columns
    for y in range(BLOCK_H):
        p.put(CRYPT_WALL_LAYER, 0, y, CRYPT_BORDER_L)
        p.put(CRYPT_WALL_LAYER, BLOCK_W - 1, y, CRYPT_BORDER_R)

    # walls: per-column vertical runs — top row, then alternating brick courses
    for x in range(1, BLOCK_W - 1):
        y = 0
        while y < BLOCK_H:
            if cell(x, y) != "#":
                y += 1
                continue
            y0 = y
            while y < BLOCK_H and cell(x, y) == "#":
                y += 1
            y1 = y - 1
            for yy in range(y0, y1 + 1):
                i = yy - y0
                if i == 0:
                    src = pick(CRYPT_TOP)
                elif i % 2 == 1:
                    src = pick(CRYPT_COURSE_A)
                else:
                    src = pick(CRYPT_COURSE_B)
                p.put(CRYPT_WALL_LAYER, x, yy, src)

    # floor: CryptLayer IntGrid mask + rule-baked autoLayerTiles
    crypt_csv = [1 if floor_mask[i // BLOCK_W][i % BLOCK_W] else 0
                 for i in range(BLOCK_W * BLOCK_H)]
    auto = bake_intgrid_rules(defs, CRYPT_FLOOR_LAYER, floor_mask)

    return p, {"Collision": intgrid, CRYPT_FLOOR_LAYER: crypt_csv}, {CRYPT_FLOOR_LAYER: auto}


def render_rooms_crypt(sk, defs):
    """Crypt, `layout = rooms`: brick faces on walls that look south, a pale cap round every
    room, black beyond. Returns (painter, intgrids dict, autotiles dict)."""
    g, W, H = sk.grid, sk.w, sk.h
    p = TilePainter()

    def inside(x, y):
        return 0 <= x < W and 0 <= y < H

    floor = {(x, y) for y in range(H) for x in range(W) if g[y][x] in WALKABLE}
    face_lo = {(x, y - 1) for x, y in floor} - floor
    face_hi = {(x, y - 1) for x, y in face_lo} - floor - face_lo
    room = floor | face_lo | face_hi
    cap = {(x + dx, y + dy) for x, y in room for dx in (-1, 0, 1) for dy in (-1, 0, 1)
           if inside(x + dx, y + dy)} - room

    for x, y in face_hi:
        p.put(CRYPT_WALL_LAYER, x, y, CRYPT_FACE_UPPER[x % 2])
    for x, y in face_lo:
        p.put(CRYPT_WALL_LAYER, x, y, CRYPT_FACE_LOWER[x % 2])
    for x, y in room:
        if (x + 1, y) in cap:
            p.put(CRYPT_SHADOW_LAYER, x, y, CRYPT_SIDE_SHADE)

    def cap_tile(x, y):
        key = tuple(int(c in cap) for c in ((x, y - 1), (x, y + 1), (x + 1, y), (x - 1, y)))
        return CRYPT_CAPS.get(key, CRYPT_CAP_RUN[x % 2])

    for x, y in cap:
        p.put(CRYPT_CAP_LAYER, x, y, cap_tile(x, y))
        below = (x, y + 1)
        if inside(*below) and below not in room and below not in cap:
            p.put(CRYPT_WALL_LAYER, x, y + 1, CRYPT_DROP[x % 2])
            p.put(CRYPT_SHADOW_LAYER, x, y + 1, CRYPT_DROP_SHADE)

    # free-standing slabs: an island exactly 3 rows tall is the pack's own 3x3 wall piece
    solid = {(x, y) for y in range(H) for x in range(W)} - floor
    seen = set()
    for start in sorted(solid):
        if start in seen:
            continue
        comp, queue = {start}, deque([start])
        while queue:
            x, y = queue.popleft()
            for n in ((x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)):
                if n in solid and n not in comp:
                    comp.add(n)
                    queue.append(n)
        seen |= comp
        x0, x1 = min(c[0] for c in comp), max(c[0] for c in comp)
        y0, y1 = min(c[1] for c in comp), max(c[1] for c in comp)
        if y1 - y0 != 2 or len(comp) != (x1 - x0 + 1) * 3 or x0 == 0:
            continue
        for x, y in comp:
            col = 0 if x == x0 else 2 if x == x1 else 1
            p.layers[CRYPT_WALL_LAYER].pop((x * GRID, y * GRID), None)
            p.put(CRYPT_CAP_LAYER, x, y, (CRYPT_SLAB_XS[col], CRYPT_SLAB_YS[y - y0]))
        for y in range(y0, y1 + 1):
            p.put(CRYPT_SHADOW_LAYER, x0 - 1, y, CRYPT_SIDE_SHADE)

    # the doorway the run-start walk-out emerges from: arch over the face, stairs inside it
    for mx, my in entrances(sk):
        for dy in range(4):
            for dx in range(4):
                x, y = mx - 2 + dx, my - 3 + dy
                if (x, y) in cap:       # the arch is see-through at its shoulders: keep the cap under it
                    p.put(CRYPT_WALL_LAYER, x, y, cap_tile(x, y))
                if dx in (1, 2) and dy >= 2:
                    p.put(CRYPT_WALL_LAYER, x, y, (CRYPT_STAIRS[0] + (dx - 1) * GRID,
                                                   CRYPT_STAIRS[1] + (dy - 2) * GRID))
                p.put(CRYPT_CAP_LAYER, x, y, (CRYPT_ARCH[0] + dx * GRID, CRYPT_ARCH[1] + dy * GRID))

    collision = [0] * (W * H)           # 0 = void: solid in game, invisible in LDtk
    for x, y in cap | face_lo | face_hi:
        collision[y * W + x] = IG_WALL
    for x, y in floor:
        collision[y * W + x] = IG_SPAWNBLOCK if g[y][x] == "," else IG_FLOOR
    mask = [[(x, y) in room for x in range(W)] for y in range(H)]
    csv = [int(v) for row in mask for v in row]
    auto = bake_intgrid_rules(defs, CRYPT_FLOOR_LAYER, mask)
    return p, {"Collision": collision, CRYPT_FLOOR_LAYER: csv}, {CRYPT_FLOOR_LAYER: auto}


def render_rooms_caves(sk, rng, defs):
    """Caves, `layout = rooms`: rock faces on walls that look south, a lit line round every room,
    slopes where the outline steps, black beyond. Returns (painter, intgrids dict, autotiles dict)."""
    g, W, H = sk.grid, sk.w, sk.h
    p = TilePainter()
    opacity = sheet_of(defs, "Cave_Tiles")

    floor = {(x, y) for y in range(H) for x in range(W) if g[y][x] in WALKABLE}
    mouths = [(x, y) for x, y in sorted(floor) if (x, y - 1) not in floor]   # floor right under a face
    face = {(x, y - 3 + i): i for x, y in mouths for i in range(3)}          # cell -> row of the face
    room = floor | set(face)
    slope = {}                                                               # mouth -> which way it goes
    for x, y in mouths:
        for side, way in ((-1, "falls"), (1, "rises")):
            if (x + side, y - 1) in floor and (x + side, y - 2) not in floor:
                slope[(x, y)] = way
    sloping = {(x, y - 3 + i) for x, y in slope for i in range(3)}

    def rock(x, y, src):
        """See-through pieces go on the layer above, over floor."""
        if opacity.opaque(src):
            p.put("Cave_Tiles", x, y, src)
        else:
            p.put("Cave_Tiles", x, y, sk.floor)
            p.put("Cave_Pillars", x, y, src)

    for x, y in floor:
        p.put("Cave_Tiles", x, y, sk.floor)

    # --- faces ---
    texture = {}          # slopes keep one texture from end to end
    for x, y in mouths:
        way = slope.get((x, y))
        if way:
            before = (x - 1, y - 1) if way == "falls" else (x - 1, y + 1)
            texture[(x, y)] = texture.get(before) or rng.choice(CAVE_SLOPES[way])
            top = texture[(x, y)][x % 2]
        else:
            top = rng.choice(CAVE_FACES_RARE if rng.random() < 0.1 else CAVE_FACES)
        for i in range(3):
            c = (x, y - 3 + i)
            src = top
            if not way:
                if (x - 1, c[1]) in floor:
                    src = CAVE_FACE_OPEN_L
                elif (x + 1, c[1]) in floor:
                    src = CAVE_FACE_OPEN_R
                elif (x - 1, c[1]) not in room or slope.get((x - 1, y + 1)) == "rises":
                    src = CAVE_FACE_LIT
                elif (x + 1, c[1]) not in room or slope.get((x + 1, y + 1)) == "falls":
                    src = CAVE_FACE_DARK
            rock(*c, (src[0], src[1] + i * GRID))
        if src in (CAVE_FACE_LIT, CAVE_FACE_DARK) or way:       # a foot reaches onto the floor
            p.put("Cave_Pillars", x, y, (src[0], src[1] + 3 * GRID))

    # --- the outline: lower edges, side walls, corners ---
    for y in range(H):
        for x in range(W):
            if (x, y) in room:
                continue
            above, left, right = (x, y - 1), (x - 1, y), (x + 1, y)
            if above in floor:
                if right in floor and (x + 1, y + 1) in floor:
                    rock(x, y, CAP_CORNER_R)
                elif left in floor and (x - 1, y + 1) in floor:
                    rock(x, y, CAP_CORNER_L)
                elif right in floor or left in floor:
                    half, rest = CAVE_SILL_FALLS if right in floor else CAVE_SILL_RISES
                    rock(x, y, half)
                    p.put("Cave_Tiles", x, y + 1, rest)
                elif (x - 1, y - 1) not in room or (x + 1, y - 1) not in room:
                    corner, sill = CAVE_SILL_L if (x - 1, y - 1) not in room else CAVE_SILL_R
                    p.put("Cave_Pillars", x, y - 1, corner)
                    rock(x, y, sill)
                else:
                    rock(x, y, rng.choice(CAVE_SILLS))
            elif left in room or right in room:
                beside, col = (left, CAVE_LINE_R) if left in room else (right, CAVE_LINE_L)
                if face.get(beside) == 0:
                    if beside in sloping or face.get((x, y + 1)) == 0:
                        continue               # rock runs on into the next column: no line
                    row = 8
                elif beside in floor and (beside[0], y + 1) not in room:
                    row = 40
                else:
                    row = rng.choice((16, 24, 32))
                rock(x, y, (col, row))

    # --- shade: walls throw it on the floor to their left ---
    def shade(x, y, src):
        p.put("CavesShadows", x, y, src)

    for x, y in sorted(floor):
        starts_open = (x, y - 1) in floor and (x + 1, y - 1) in floor
        if (x + 1, y) in floor or not ((x, y - 1) not in floor or starts_open):
            continue
        last = y
        while (x, last + 1) in floor and (x + 1, last + 1) not in floor:
            last += 1
        if last == y:
            continue                           # a slope's step
        for yy in range(y, last + 1):
            shade(x, yy, CAVE_SHADE)
        if starts_open:
            p.layers["CavesShadows"].pop((x * GRID, y * GRID))
            shade(x, y + 1, CAVE_SHADE_TOP)
        elif (x + 1, y - 1) not in room:
            for i, src in enumerate(CAVE_SHADE_FACE):
                shade(x, y - 2 + i, src)
        if (x + 1, last + 1) in floor:
            shade(x, last, CAVE_SHADE_FOOT[0])
            shade(x + 1, last, CAVE_SHADE_FOOT[1])
        else:
            shade(x, last, CAVE_SHADE_LAST)

    for x, y in entrances(sk):                 # the cave mouth the player walks out of
        for dy in range(4):
            for dx in range(3):
                src = (CAVE_ARCH[0] + dx * GRID, CAVE_ARCH[1] + dy * GRID)
                c = (x - 1 + dx, y - 3 + dy)
                p.layers["Cave_Pillars"].pop((c[0] * GRID, c[1] * GRID), None)
                p.put("Cave_Tiles", *c, src)
                if dy > 0:
                    shade(*c, src)

    collision = [0] * (W * H)                  # unpainted = solid wall
    for x, y in floor:
        collision[y * W + x] = IG_SPAWNBLOCK if g[y][x] == "," else IG_FLOOR
    for x, y in room - floor:
        collision[y * W + x] = IG_WALL
    return p, {"Collision": collision}, {}


def draw_brick_walls(sk, rng, p):
    """`H` cells of a Nightmare Realm room map, and the doorway of every entrance that is in one."""
    walls, rims = set(), set()
    for x in range(sk.w):
        for y0, y1 in runs(sk.h, lambda y: sk.grid[y][x] == BRICKWALL):
            walls |= {(x, y) for y in range(y0, y1 + 1)}
            rims |= {(x, y) for y in range(y0, y1 - 1)}      # the two below it are brick
    course_rows = [rng.choice(NM_COURSE_ROWS) for _ in range(sk.w)]

    def joined(cells, x, y):
        return tuple(int(c in cells) for c in ((x, y - 1), (x, y + 1), (x + 1, y), (x - 1, y)))

    for x, y in walls:
        course = (NM_COURSES[x % len(NM_COURSES)], course_rows[x])
        if (x, y) in rims:
            n, s, e, w = joined(rims, x, y)
            p.put(NM_WALL_LAYER, x, y, course if (n, s, e, w) == (0, 0, 1, 1) else NM_RIMS[n, s, e, w])
        else:
            row = 1 if (x, y + 1) in walls else 2
            e, w = joined(walls, x, y)[2:]
            p.put(NM_WALL_LAYER, x, y, (course[0], course[1] + row * GRID) if e and w
                  else (NM_COURSE_END[e, w], 360 + row * GRID))
    for x, y in entrances(sk):
        for i in range(12):
            p.put(NM_WALL_LAYER, x - 2 + i % 4, y - 2 + i // 4,
                  (NM_DOOR[0] + i % 4 * GRID, NM_DOOR[1] + i // 4 * GRID))
        for i, row in enumerate(NM_CARPET):
            for dx, src in enumerate(row):
                if src:
                    p.put(NM_WALL_LAYER, x - 1 + dx, y + 1 + i, src)


def render_structure_nmrealm(sk, rng, defs):
    """Nightmare Realm: floating island over black void. Island floor baked by
    Ben's EtherealAutoLayer auto-rules; raised platforms (P) and ruined wall
    lines (W) rendered on Ethereal_Walls with Ben's grammar (decoded from his
    Entry + touched-up Isles). A room map closes on all four sides, its void is
    a hole one can shoot across, and it has brick walls (H).
    Returns (painter, intgrids dict, autotiles dict)."""
    g, W, H = sk.grid, sk.w, sk.h
    closed = sk.layout == "rooms"
    p = TilePainter()
    intgrid = [0] * (W * H)

    # collision + island mask ('-' has no special meaning here: plain floor;
    # platforms get floor beneath; ruined walls are walkable decor like Ben's)
    island = [[False] * W for _ in range(H)]
    plats = []
    walls = []
    seen = set()
    for y in range(H):
        for x in range(W):
            ch = g[y][x]
            if ch in WALKABLE or ch == RUINWALL:
                intgrid[y * W + x] = IG_SPAWNBLOCK if ch == "," else IG_FLOOR
                island[y][x] = True
            elif ch in (PLATFORM, BRICKWALL):
                intgrid[y * W + x] = IG_WALL
                island[y][x] = True
            elif ch == "#":
                intgrid[y * W + x] = IG_PIT if closed else IG_WALL if 0 < x < W - 1 else 0
            if ch in (PLATFORM, RUINWALL) and (x, y) not in seen:
                comp = [(x, y)]
                seen.add((x, y))
                stack = [(x, y)]
                while stack:
                    cx, cy = stack.pop()
                    for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                        nx, ny = cx + dx, cy + dy
                        if (0 <= nx < W and 0 <= ny < H
                                and (nx, ny) not in seen and g[ny][nx] == ch):
                            seen.add((nx, ny))
                            stack.append((nx, ny))
                            comp.append((nx, ny))
                (plats if ch == PLATFORM else walls).append(comp)

    # --- platforms: Ben's rectangle grammar (cap row / edged fill / 3-row face)
    for comp in plats:
        xs = [c[0] for c in comp]
        ys = [c[1] for c in comp]
        x0, x1, y0, y1 = min(xs), max(xs), min(ys), max(ys)
        for x in range(x0, x1 + 1):
            if x == x0:
                p.put(NM_WALL_LAYER, x, y0, NM_PLAT_TOP_TL)
            elif x == x1:
                p.put(NM_WALL_LAYER, x, y0, NM_PLAT_TOP_TR)
            else:
                p.put(NM_WALL_LAYER, x, y0, rng.choice(NM_PLAT_TOP_MID))
        for y in range(y0 + 1, y1 - 2):
            for x in range(x0, x1 + 1):
                src = (NM_PLAT_EDGE_L if x == x0 else
                       NM_PLAT_EDGE_R if x == x1 else NM_PLAT_FILL)
                p.put(NM_WALL_LAYER, x, y, src)
        face_pool = [fam for fam, wgt in NM_PLAT_FACE_COLS for _ in range(wgt)]
        for x in range(x0, x1 + 1):
            col = (NM_PLAT_FACE_L if x == x0 else
                   NM_PLAT_FACE_R if x == x1 else rng.choice(face_pool))
            for i, src in enumerate(col):
                p.put(NM_WALL_LAYER, x, y1 - 2 + i, src)

    # --- ruined wall lines
    for comp in walls:
        xs = [c[0] for c in comp]
        ys = [c[1] for c in comp]
        x0, x1, y0, y1 = min(xs), max(xs), min(ys), max(ys)
        if y0 == y1:
            # horizontal: 3-col end caps (with top row) + crumble courses below
            for i, cx in enumerate(range(x0, x0 + 3)):
                p.put(NM_WALL_LAYER, cx, y0, NM_HWALL_CAP_L[i])
                for r, ry in enumerate(NM_HWALL_CAP_ROWS):
                    p.put(NM_WALL_LAYER, cx, y0 + 1 + r, (NM_HWALL_CAP_COLS_L[i], ry))
            for i, cx in enumerate(range(x1 - 2, x1 + 1)):
                p.put(NM_WALL_LAYER, cx, y0, (NM_HWALL_CAP_COLS_R[i], 320))
                for r, ry in enumerate(NM_HWALL_CAP_ROWS):
                    p.put(NM_WALL_LAYER, cx, y0 + 1 + r, (NM_HWALL_CAP_COLS_R[i], ry))
            for cx in range(x0 + 3, x1 - 2):
                col = NM_HWALL_COURSE_VAR if rng.random() < 0.15 else NM_HWALL_COURSE
                for r, src in enumerate(col):
                    p.put(NM_WALL_LAYER, cx, y0 + 1 + r, src)
        else:
            # vertical: brick column, sometimes spire-capped (spills 1 col wide)
            p.put(NM_WALL_LAYER, x0, y0, NM_VWALL_TOP)
            for i, cy in enumerate(range(y0 + 1, y1 - 2)):
                p.put(NM_WALL_LAYER, x0, cy, NM_VWALL_BODY[i % 2])
            for i, src in enumerate(NM_VWALL_BOT):
                p.put(NM_WALL_LAYER, x0, y1 - 2 + i, src)
            if rng.random() < 0.35 and y0 >= 4 and 1 <= x0 - 1 and x0 + 1 <= W - 2:
                for i, src in enumerate(NM_SPIRE):
                    p.put(NM_WALL_LAYER, x0 - 1 + i % 3, y0 - 4 + i // 3, src)
    if closed:
        draw_brick_walls(sk, rng, p)

    # island floor: EtherealAutoLayer IntGrid + rule-baked tiles (a block's oob=island so
    # seams continue into the neighboring block instead of baking an edge line)
    nm_csv = [1 if island[i // W][i % W] else 0 for i in range(W * H)]
    auto = bake_intgrid_rules(defs, NM_FLOOR_LAYER, island, oob=not closed)

    return p, {"Collision": intgrid, NM_FLOOR_LAYER: nm_csv}, {NM_FLOOR_LAYER: auto}


def render_structure_warp(sk, rng, defs):
    """The Threshold: land over black void, painted by three stacked reality
    layers. Every walkable cell goes in the purple base mask; 'B' and 'R' cells
    additionally go in the blue / red masks, which bake on top. Each of the
    three is baked from its own Ben-authored 25-rule set with oob=True, so the
    cliff edges the rules draw continue across block seams rather than fencing
    every block. A room map closes on all four sides, its void is a hole one can
    shoot across, and the player steps out of a rift above the entrance.
    Returns (painter, intgrids dict, autotiles dict)."""
    g, W, H = sk.grid, sk.w, sk.h
    closed = sk.layout == "rooms"
    p = TilePainter()
    intgrid = [0] * (W * H)

    land = [[False] * W for _ in range(H)]
    blue = [[False] * W for _ in range(H)]
    red = [[False] * W for _ in range(H)]
    for y in range(H):
        for x in range(W):
            ch = g[y][x]
            if ch in WALKABLE:
                intgrid[y * W + x] = IG_SPAWNBLOCK if ch == "," else IG_FLOOR
                land[y][x] = True
                if ch == ZONE_BLUE:
                    blue[y][x] = True
                elif ch == ZONE_RED:
                    red[y][x] = True
            elif ch == "#":
                intgrid[y * W + x] = IG_PIT if closed else IG_WALL if 0 < x < W - 1 else 0

    with open(STYLES["warp"]["pack"], encoding="utf-8") as f:
        pack = json.load(f)

    # --- ground speckle -----------------------------------------------------
    # The AutoWarp rules paint a zone's glowing contour and leave its interior
    # transparent, so without this pass walkable land and void are both pure
    # black and the player cannot tell which is which. The speckle tiles are the
    # pack's own GROUND group; each cell takes the colour of the reality it sits
    # in, which is also what makes a 'B' or 'R' zone read as zone rather than as
    # an unexplained outline.
    ground = pack["ground_tiles"]
    for y in range(H):
        for x in range(W):
            if not land[y][x] or rng.random() >= sk.ground:
                continue
            variant = "blue" if blue[y][x] else "red" if red[y][x] else "purple"
            p.put(WARP_DETAIL_LAYER, x, y, tuple(rng.choice(ground[variant])))

    # --- rift landmarks -----------------------------------------------------
    # The biome's signature: a glowing tear where another reality shows through.
    #
    # Big rifts fill VOID blobs rather than sitting on walkable ground. Painting
    # them on land looked right in isolation and read wrong in play -- a bright
    # 15x15 glowing cross is the most obstacle-shaped thing on the screen, so
    # making it walkable teaches the player to distrust the biome's clearest
    # signal. Sketch a cross-shaped hole and the tear fills it exactly; sketch a
    # rounder one and the art clips to whatever is actually void, with the
    # AutoWarp contour still drawing the hole's edge underneath.
    #
    # Only the small pieces decorate walkable land, and their colour is picked
    # to CLASH with the ground they sit on: a red spark on the purple plane is
    # the premise of the biome in one tile.
    def rift_variant_for(x, y):
        here = "blue" if blue[y][x] else "red" if red[y][x] else "purple"
        return rng.choice([v for v in ("purple", "blue", "red") if v != here])

    by_id = {r["id"]: r for r in pack["rifts"]}
    big = [by_id[k] for k in ("big_cross", "window", "small_cross")]
    big.sort(key=lambda r: -r["w_cells"] * r["h_cells"])

    voids = []
    seen_void = set()
    for y in range(H):
        for x in range(W):
            if land[y][x] or (x, y) in seen_void or not (0 < x < W - 1):
                continue
            stack, comp = [(x, y)], []
            seen_void.add((x, y))
            while stack:
                cx, cy = stack.pop()
                comp.append((cx, cy))
                for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                    nx, ny = cx + dx, cy + dy
                    if (0 < nx < W - 1 and 0 <= ny < H
                            and not land[ny][nx] and (nx, ny) not in seen_void):
                        seen_void.add((nx, ny))
                        stack.append((nx, ny))
            voids.append(comp)

    for comp in voids:
        void_cells = set(comp)
        xs = [c[0] for c in comp]
        ys = [c[1] for c in comp]
        bw, bh = max(xs) - min(xs) + 1, max(ys) - min(ys) + 1
        if closed and max(bw, bh) > 2 * big[0]["w_cells"]:
            continue                       # what a room map's islands float in
        shape = next((r for r in big
                      if r["w_cells"] <= bw and r["h_cells"] <= bh), None)
        if shape is None:
            continue
        ox = min(xs) + (bw - shape["w_cells"]) // 2
        oy = min(ys) + (bh - shape["h_cells"]) // 2
        variant = rng.choice(("purple", "blue", "red"))
        for (dx, dy, sx, sy, _fl) in shape["variants"][variant]:
            if (ox + dx, oy + dy) in void_cells:
                p.put(WARP_DETAIL_LAYER, ox + dx, oy + dy, (sx, sy))

    for x, y in entrances(sk):             # the way in: a rift whose glow falls on the first row of land
        shape = by_id[WARP_ENTRANCE[0]]
        for (dx, dy, sx, sy, _fl) in shape["variants"][WARP_ENTRANCE[1]]:
            p.put(WARP_DETAIL_LAYER, x - shape["w_cells"] // 2 + dx, y - shape["h_cells"] + 2 + dy, (sx, sy))

    small = [by_id[k] for k in ("bar_h", "bar_v", "glow", "spark")]
    if closed:                             # there a bar across the ground is a shut gate (RoomGate)
        small = [by_id[k] for k in ("glow", "spark")]
    rift_taken = near_standing_spots(sk) if closed else set()
    for _ in range(max(0, sk.rifts)):
        shape = rng.choice(small)
        w, h = shape["w_cells"], shape["h_cells"]
        for _ in range(60):
            x = rng.randint(2, W - 2 - w)
            y = rng.randint(5, H - 6 - h)
            cells = [(x + dx, y + dy) for dx in range(w) for dy in range(h)]
            if any(not land[cy][cx] for cx, cy in cells):
                continue
            if any(c in rift_taken for c in cells):
                continue
            variant = rift_variant_for(x, y)
            for (dx, dy, sx, sy, _fl) in shape["variants"][variant]:
                p.put(WARP_DETAIL_LAYER, x + dx, y + dy, (sx, sy))
            rift_taken.update(cells)
            break

    # oob=False on the colour layers: a zone that runs off the block edge should
    # close itself there, otherwise the neighbouring block (which knows nothing
    # of this zone) shows a hard colour seam. Only the base plane is seamless.
    autotiles = {
        WARP_BASE_LAYER: bake_intgrid_rules(defs, WARP_BASE_LAYER, land, oob=not closed),
        WARP_BLUE_LAYER: bake_intgrid_rules(defs, WARP_BLUE_LAYER, blue),
        WARP_RED_LAYER: bake_intgrid_rules(defs, WARP_RED_LAYER, red),
    }
    intgrids = {"Collision": intgrid}
    for layer_name, mask in ((WARP_BASE_LAYER, land), (WARP_BLUE_LAYER, blue),
                             (WARP_RED_LAYER, red)):
        intgrids[layer_name] = [1 if mask[i // W][i % W] else 0 for i in range(W * H)]

    return p, intgrids, autotiles


# ---------------------------------------------------------------------------
# Decorator — prop stamps
# ---------------------------------------------------------------------------
def decorate_scratches(sk, painter, rng, pack):
    """nmrealm ground scarring: claw/hatch decals scattered with coverage that
    follows Ben's measured distance-to-void profile — dense halos around the
    holes (as if something punched through this layer and kept going), fading
    with distance. Painted on Ethereal_Floor over the baked island."""
    from collections import deque
    g = sk.grid
    profile = {int(k): v for k, v in pack["scratch_profile"].items()}
    units = pack["scratch_units"]
    if not units:
        return 0
    weights = [u["weight"] for u in units]
    avg_cells = sum(len(u["tiles"]) * u["weight"] for u in units) / sum(weights)
    scale = {"none": 0.0, "sparse": 0.6, "normal": 1.0, "dense": 1.4}[sk.density]

    # BFS distance to void ('#'), same metric the profile was measured with
    INF = 10 ** 9
    dist = [[INF] * BLOCK_W for _ in range(BLOCK_H)]
    dq = deque()
    for y in range(BLOCK_H):
        for x in range(BLOCK_W):
            if g[y][x] == "#":
                dist[y][x] = 0
                dq.append((x, y))
    while dq:
        x, y = dq.popleft()
        for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
            nx, ny = x + dx, y + dy
            if 0 <= nx < BLOCK_W and 0 <= ny < BLOCK_H and dist[ny][nx] > dist[y][x] + 1:
                dist[ny][nx] = dist[y][x] + 1
                dq.append((nx, ny))

    # patch gate: Ben paints scratches in contiguous swaths, not salt-and-pepper.
    # A coarse random field keeps ~55% of 6x6-cell patches (boosted to preserve
    # overall coverage) so placements pool into flowing fields.
    PATCH = 6
    gate = {}
    for sy in range((BLOCK_H // PATCH) + 2):
        for sx in range((BLOCK_W // PATCH) + 2):
            gate[(sx, sy)] = rng.random() < 0.55

    placed = 0
    cap = max(profile)
    for y in range(2, BLOCK_H - 2):
        for x in range(1, BLOCK_W - 1):
            if g[y][x] not in WALKABLE:
                continue
            if not gate[(x // PATCH, y // PATCH)]:
                continue
            cov = profile.get(min(dist[y][x], cap), 0.0) * scale / 0.55
            if rng.random() >= cov / avg_cells:
                continue
            u = rng.choices(units, weights=weights, k=1)[0]
            cells = [(x + t[0], y + t[1]) for t in u["tiles"]]
            if any(not (0 < cx < BLOCK_W - 1 and 0 <= cy < BLOCK_H)
                   or g[cy][cx] not in WALKABLE for cx, cy in cells):
                continue
            for t in u["tiles"]:
                painter.put(NM_DETAIL_LAYER, x + t[0], y + t[1], (t[2], t[3]))
            placed += 1
    return placed


def is_cloud(stamp):
    return stamp["layer"] == NM_PROP_LAYER and any(
        x <= sx < x + w * GRID and y <= sy < y + h * GRID
        for _, _, sx, sy, _ in stamp["tiles"] for x, y, w, h in NM_CLOUDS)


def paint_decals(sk, painter, defs, allowed):
    """The props a room map's sketch places by hand, with their shadows. Takes their cells, and the
    ones around them, out of `allowed`: no scattered prop lands there."""
    for d in sk.decals:
        sx, sy, w, h = (int(v) for v in d["src"].split(","))
        x, y = (int(v) for v in d["at"].split(","))
        for layer in (d["layer"], d["layer"] + "_Shadows"):
            sheet = sheet_of(defs, layer)
            for dy in range(h):
                for dx in range(w):
                    src = (sx + dx * GRID, sy + dy * GRID)
                    if not sheet.empty(src):
                        painter.put(layer, x + dx, y + dy, src)
        allowed -= {(xx, yy) for xx in range(x - 1, x + w + 1) for yy in range(y - 1, y + h + 1)}


def fill_void(sk, painter, rng, defs, pack):
    """What drifts in the emptiness round a room map's islands: the Nightmare Realm's clouds, and in
    the Threshold the lights of far-away rifts."""
    if sk.style == "nmrealm":
        layer, per_cells = NM_PROP_LAYER, 130
        sheet = sheet_of(defs, layer)
        pieces = [[(dx, dy, x + dx * GRID, y + dy * GRID) for dx in range(w) for dy in range(h)
                   if not sheet.empty((x + dx * GRID, y + dy * GRID))] for x, y, w, h in NM_CLOUDS]
    elif sk.style == "warp":
        layer, per_cells = WARP_DETAIL_LAYER, 220
        pieces = [[t[:4] for t in tiles] for r in pack["rifts"] if r["id"] in ("spark", "glow")
                  for tiles in r["variants"].values()]
    else:
        return
    void = [(x, y) for y in range(sk.h) for x in range(sk.w) if sk.grid[y][x] == "#"]
    free = set(void) - {(px // GRID, py // GRID) for px, py in painter.layers[layer]}
    for _ in range(len(void) // per_cells):
        x, y = rng.choice(void)
        piece = rng.choice(pieces)
        cells = {(x + dx, y + dy) for dx, dy, _, _ in piece}
        around = {(cx + i, cy + j) for cx, cy in cells for i in (-1, 0, 1) for j in (-1, 0, 1)}
        if around <= free:
            for dx, dy, sx, sy in piece:
                painter.put(layer, x + dx, y + dy, (sx, sy))
            free -= around


def decorate(sk, painter, rng, defs):
    with open(STYLES[sk.style]["pack"], encoding="utf-8") as f:
        pack = json.load(f)
    scratches = 0
    if sk.style == "nmrealm" and sk.scratches == "auto":
        scratches = decorate_scratches(sk, painter, rng, pack)
    stamps_by_class = defaultdict(list)
    for s in pack["stamps"]:
        stamps_by_class[s["class"]].append(s)
    grid2 = pack["grid"]  # 2px

    g = sk.grid
    if sk.layout == "rooms":            # tunnels stay bare, and so does whatever stands in a room
        floor_cells = [(x, y) for r in sk.rooms for x, y in cells_of(r["rect"]) if g[y][x] in WALKABLE]
        clear = near_standing_spots(sk)
        floor_cells = [c for c in floor_cells if c not in clear]
    else:
        floor_cells = [(x, y) for y in range(sk.h) for x in range(sk.w)
                       if g[y][x] == "."]  # plain floor only: keep paths/seams cleaner
    n_floor = sum(1 for y in range(sk.h) for x in range(sk.w) if g[y][x] in WALKABLE)
    allowed = set(floor_cells)
    if sk.layout == "rooms":
        paint_decals(sk, painter, defs, allowed)
        fill_void(sk, painter, rng, defs, pack)

    preset = STYLES[sk.style].get("density_presets", DENSITY_PRESETS)[sk.density]
    occupied = set()   # 8px cells already claimed by a stamp (loose spacing)

    def try_place(stamp, attempts=40):
        w_t = max(1, (stamp["w_cells"] * grid2 + GRID - 1) // GRID)   # width in 8px tiles
        h_t = max(1, (stamp["h_cells"] * grid2 + GRID - 1) // GRID)
        for _ in range(attempts):
            x, y = rng.choice(floor_cells)
            # keep off the seams so stitching always reads clean
            if y < 4 or y > sk.h - 5 - h_t:
                continue
            cells = [(x + dx, y + dy) for dx in range(w_t) for dy in range(h_t)]
            pad = [(x + dx, y + dy) for dx in range(-1, w_t + 1) for dy in range(-1, h_t + 1)]
            if any(c not in allowed for c in cells):
                continue
            if stamp["class"] != "debris" and any(c in occupied for c in pad):
                continue
            for c in cells:
                occupied.add(c)
            # paint: stamp coords are in 2px cells relative to stamp origin
            ox, oy = x * GRID, y * GRID
            for (dx, dy, sx, sy, fl) in stamp["tiles"]:
                painter.put_px(stamp["layer"], ox + dx * grid2, oy + dy * grid2, sx, sy, fl)
            if stamp["shadow_layer"]:
                for (dx, dy, sx, sy, fl) in stamp["shadow_tiles"]:
                    px_, py_ = ox + dx * grid2, oy + dy * grid2
                    if 0 <= px_ < sk.w * GRID and 0 <= py_ < sk.h * GRID:
                        painter.put_px(stamp["shadow_layer"], px_, py_, sx, sy, fl)
            return True
        return False

    placed = {c: 0 for c in preset}
    for cls in ("large", "medium", "small", "debris"):
        stamps = stamps_by_class.get(cls, [])
        # a room map's clouds drift in its void (fill_void), not over the ground
        pool = [s for s in stamps if sk.layout != "rooms" or not is_cloud(s)]
        if not pool:
            continue
        weights = [s["count"] for s in pool]
        target = round(preset[cls] * n_floor / 1000.0 * (sum(weights) / sum(s["count"] for s in stamps)))
        for _ in range(target):
            stamp = rng.choices(pool, weights=weights, k=1)[0]
            if try_place(stamp):
                placed[cls] += 1
    if scratches:
        placed["scratches"] = scratches
    return placed


# ---------------------------------------------------------------------------
# LDtk emission
# ---------------------------------------------------------------------------
class ProjectDefs:
    """Resolves identifiers -> uids from the parent .ldtk so nothing is hardcoded."""

    def __init__(self, project):
        self.project = project
        self.layers = {ld["identifier"]: ld for ld in project["defs"]["layers"]}
        self.tilesets = {ts["identifier"]: ts for ts in project["defs"]["tilesets"]}
        self.tilesets_by_uid = {ts["uid"]: ts for ts in project["defs"]["tilesets"]}
        self.entities = {ed["identifier"]: ed for ed in project["defs"]["entities"]}

    def entity_field(self, entity, field):
        ed = self.entities[entity]
        for fd in ed["fieldDefs"]:
            if fd["identifier"] == field:
                return fd
        raise KeyError(f"{entity}.{field}")

    def tile_id(self, tileset_uid, src):
        ts = self.tilesets_by_uid[tileset_uid]
        grid = ts["tileGridSize"]
        cwid = ts["pxWid"] // grid
        return (src[1] // grid) * cwid + (src[0] // grid)


def build_field(defs, entity, field, ftype, value, editor_val=None):
    fd = defs.entity_field(entity, field)
    inst = {"__identifier": field, "__type": ftype, "__value": value,
            "__tile": None, "defUid": fd["uid"], "realEditorValues": []}
    if editor_val is not None:
        inst["realEditorValues"] = [editor_val]
    return inst


def build_entities(sk, defs):
    ents = []
    for z in sk.spawn_zones:
        # rect is authored as top-left x,y + size in px; "full" covers the block
        # minus a 3-tile margin. The entity pivot is (0.5, 0.5), so px must be
        # the rect CENTER — px at the corner shoves half the zone off the block.
        if z.get("rect", "full") == "full":
            x, y, w, h = 24, 24, sk.w * GRID - 48, sk.h * GRID - 48
        else:
            x, y, w, h = (int(v) for v in z["rect"].split(","))
        cx_, cy_ = x + w // 2, y + h // 2
        ents.append({
            "__identifier": "EnemySpawnZone", "__grid": [cx_ // GRID, cy_ // GRID],
            "__pivot": [0.5, 0.5], "__tags": ["gameplay", "spawn"], "__tile": None,
            "__smartColor": "#CC2222", "iid": make_iid(), "width": w, "height": h,
            "defUid": defs.entities["EnemySpawnZone"]["uid"], "px": [cx_, cy_],
            "fieldInstances": [
                build_field(defs, "EnemySpawnZone", "phase", "LocalEnum.SpawnPhase",
                            z.get("phase", "Any"),
                            {"id": "V_String", "params": [z.get("phase", "Any")]}),
                build_field(defs, "EnemySpawnZone", "density", "LocalEnum.SpawnDensity",
                            z.get("density", "Medium"),
                            {"id": "V_String", "params": [z.get("density", "Medium")]}),
                build_field(defs, "EnemySpawnZone", "enemy_pool_override", "String", ""),
                build_field(defs, "EnemySpawnZone", "min_distance_from_player", "Float",
                            float(z.get("min_dist", 300))),
            ],
            "__worldX": cx_, "__worldY": cy_,
        })
    for m in sk.markers:
        gx, gy = (int(v) for v in m["at"].split(","))
        px = gx * GRID
        if (gx, gy) in entrances(sk) and STYLES[sk.style]["door_w"] % 2:
            px += GRID // 2         # an odd doorway has its middle inside a cell
        ents.append({
            "__identifier": "Marker", "__grid": [gx, gy], "__pivot": [0, 0],
            "__tags": ["gameplay", "marker"], "__tile": None, "__smartColor": "#FFCC22",
            "iid": make_iid(), "width": 8, "height": 8,
            "defUid": defs.entities["Marker"]["uid"], "px": [px, gy * GRID],
            "fieldInstances": [
                build_field(defs, "Marker", "tag", "LocalEnum.MarkerTag",
                            m.get("tag", "EventTrigger"),
                            {"id": "V_String", "params": [m.get("tag", "EventTrigger")]}),
                build_field(defs, "Marker", "id", "String", m.get("id", ""),
                            {"id": "V_String", "params": [m.get("id", "")]}),
                build_field(defs, "Marker", "payload", "String", m.get("payload", ""),
                            {"id": "V_String", "params": [m.get("payload", "")]}),
            ],
            "__worldX": px, "__worldY": gy * GRID,
        })
    for e in sk.extractions:
        gx, gy = (int(v) for v in e["at"].split(","))
        kind = e.get("kind", "Timed")
        ents.append({
            "__identifier": "Extraction", "__grid": [gx, gy], "__pivot": [0.5, 0.5],
            "__tags": ["gameplay", "extraction"], "__tile": None, "__smartColor": "#3FFF55",
            "iid": make_iid(), "width": 96, "height": 96,
            "defUid": defs.entities["Extraction"]["uid"], "px": [gx * GRID, gy * GRID],
            "fieldInstances": [
                build_field(defs, "Extraction", "kind", "LocalEnum.ExtractionType", kind,
                            {"id": "V_String", "params": [kind]}),
                build_field(defs, "Extraction", "unlock_radius", "Float",
                            float(e.get("radius", 48))),
                build_field(defs, "Extraction", "channel_seconds", "Float",
                            float(e.get("channel", 3))),
                build_field(defs, "Extraction", "notes", "String", ""),
            ],
            "__worldX": gx * GRID, "__worldY": gy * GRID,
        })
    if sk.layout == "rooms":
        ents += build_room_entities(sk, defs)
    return ents


def build_room_entities(sk, defs):
    """What a whole map has and a strip block does not: its rooms, and where the player
    starts and leaves."""
    def text(v):
        return {"id": "V_String", "params": [v]}

    ents = []
    for r in sk.rooms:
        x, y, w, h = (v * GRID for v in r["rect"])
        cx, cy = x + w // 2, y + h // 2        # Region's pivot is its centre
        ents.append({
            "__identifier": "Region", "__grid": [cx // GRID, cy // GRID],
            "__pivot": [0.5, 0.5], "__tags": ["gameplay", "region"], "__tile": None,
            "__smartColor": "#22CCCC", "iid": make_iid(), "width": w, "height": h,
            "defUid": defs.entities["Region"]["uid"], "px": [cx, cy],
            "fieldInstances": [
                build_field(defs, "Region", "kind", "LocalEnum.RegionKind", r["kind"], text(r["kind"])),
                build_field(defs, "Region", "id", "String", r["id"], text(r["id"])),
                build_field(defs, "Region", "enter_seal", "Bool", False),
                build_field(defs, "Region", "kill_quota", "Int", 0),
                build_field(defs, "Region", "timer_seconds", "Float", 0),
            ],
            "__worldX": cx, "__worldY": cy,
        })

    values = {"Player_Spawn_Pos": sk.player_spawn, "Level_Exit_Pos": sk.exit}
    unset = {"String": "", "Array<Int>": [], "Array<String>": [], "Point": None}
    numbers = {"Recommended_Player_Level": 1, "Boss_Intro_Delay": 1.5, "Boss_Camera_Zoom": 1}
    enums = {"Player_Facing": "Down", "Exit_Transition": "Fade"}
    fields = []
    for fd in defs.entities["Level_Instructions"]["fieldDefs"]:
        name, ftype = fd["identifier"], fd["__type"]
        value, editor = unset.get(ftype), None
        if name in values:
            cx, cy = values[name]
            value, editor = {"cx": cx, "cy": cy}, text(f"{cx},{cy}")
        elif name in numbers:
            value = numbers[name]
        elif name in enums:
            value = enums[name]
        elif name == "Tags":
            value, editor = ["rooms"], text("rooms")    # LdtkLoader: regions are rooms, not bands
        fields.append(build_field(defs, "Level_Instructions", name, ftype, value, editor))
    gx, gy = sk.player_spawn
    ents.append({
        "__identifier": "Level_Instructions", "__grid": [gx, gy], "__pivot": [0, 0],
        "__tags": [], "__tile": None, "__smartColor": "#00FF00", "iid": make_iid(),
        "width": 8, "height": 8, "defUid": defs.entities["Level_Instructions"]["uid"],
        "px": [gx * GRID, gy * GRID], "fieldInstances": fields,
        "__worldX": gx * GRID, "__worldY": gy * GRID,
    })
    return ents


def build_level(sk, defs, painter, intgrids, autotiles, level_uid, world_x, world_y):
    layer_instances = []
    for ld in defs.project["defs"]["layers"]:
        ident = ld["identifier"]
        ts_uid = ld.get("tilesetDefUid")
        ts = defs.tilesets_by_uid.get(ts_uid) if ts_uid else None
        li = {
            "__identifier": ident,
            "__type": ld["__type"],
            "__cWid": sk.w * GRID // ld["gridSize"],
            "__cHei": sk.h * GRID // ld["gridSize"],
            "__gridSize": ld["gridSize"],
            "__opacity": ld.get("displayOpacity", 1),
            "__pxTotalOffsetX": 0, "__pxTotalOffsetY": 0,
            "__tilesetDefUid": ts_uid,
            "__tilesetRelPath": ts["relPath"] if ts else None,
            "iid": make_iid(),
            "levelId": level_uid,
            "layerDefUid": ld["uid"],
            "pxOffsetX": 0, "pxOffsetY": 0,
            "visible": True,
            "optionalRules": [],
            "intGridCsv": [],
            "autoLayerTiles": [],
            "seed": random.randint(1000000, 9999999),
            "overrideTilesetUid": None,
            "gridTiles": [],
            "entityInstances": [],
        }
        if ld["__type"] == "IntGrid":
            li["intGridCsv"] = intgrids.get(ident) or [0] * (li["__cWid"] * li["__cHei"])
        if ident in autotiles:
            li["autoLayerTiles"] = autotiles[ident]
        if ident == "Entities":
            li["entityInstances"] = build_entities(sk, defs)
        if ident in painter.layers and ld["__type"] == "Tiles":
            tiles = []
            for (px, py, sx, sy, fl) in painter.tiles(ident):
                tiles.append({
                    "px": [px, py],
                    "src": [sx, sy],
                    "f": fl,
                    "t": defs.tile_id(ts_uid, (sx, sy)),
                    "d": [(py // ld["gridSize"]) * li["__cWid"] + (px // ld["gridSize"])],
                    "a": 1,
                })
            li["gridTiles"] = tiles
        layer_instances.append(li)

    biome_fd = None
    schema_fd = None
    # level fields live on the project defs
    for fd in defs.project["defs"]["levelFields"]:
        if fd["identifier"] == "biome":
            biome_fd = fd
        elif fd["identifier"] == "schema_version":
            schema_fd = fd

    return {
        "__header__": {
            "fileType": "LDtk Project JSON",
            "app": "LDtk",
            "doc": "https://ldtk.io/json",
            "schema": "https://ldtk.io/files/JSON_SCHEMA.json",
            "appAuthor": "Sebastien 'deepnight' Benard",
            "appVersion": defs.project["appBuildId"] if "appBuildId" in defs.project else "1.5.3",
            "url": "https://ldtk.io",
        },
        "identifier": sk.name,
        "iid": make_iid(),
        "uid": level_uid,
        "worldX": world_x, "worldY": world_y, "worldDepth": 0,
        "pxWid": sk.w * GRID, "pxHei": sk.h * GRID,
        "__bgColor": "#696A79", "bgColor": None,
        "useAutoIdentifier": False,
        "bgRelPath": None, "bgPos": None, "bgPivotX": 0.5, "bgPivotY": 0.5,
        "__smartColor": "#ADADB5", "__bgPos": None,
        "externalRelPath": None,
        "fieldInstances": [
            {"__identifier": "biome", "__type": "LocalEnum.BiomeId", "__value": sk.biome,
             "__tile": None, "defUid": biome_fd["uid"],
             "realEditorValues": [{"id": "V_String", "params": [sk.biome]}]},
            {"__identifier": "schema_version", "__type": "Int", "__value": 1,
             "__tile": None, "defUid": schema_fd["uid"],
             "realEditorValues": [{"id": "V_Int", "params": [1]}]},
        ],
        "layerInstances": layer_instances,
    }


def register_level(project, level, name):
    """Add/replace the level entry in the parent project."""
    project["levels"] = [lv for lv in project["levels"] if lv["identifier"] != name]
    entry = {k: level[k] for k in (
        "identifier", "iid", "uid", "worldX", "worldY", "worldDepth",
        "pxWid", "pxHei", "__bgColor", "bgColor", "useAutoIdentifier",
        "bgRelPath", "bgPos", "bgPivotX", "bgPivotY", "__smartColor", "__bgPos",
        "externalRelPath", "fieldInstances")}
    # relative to the .ldtk project file — must include the level subfolder
    entry["externalRelPath"] = os.path.basename(LEVELS_DIR) + "/" + name + ".ldtkl"
    entry["layerInstances"] = None
    project["levels"].append(entry)
    if project.get("nextUid", 0) <= level["uid"]:
        project["nextUid"] = level["uid"] + 1


# ---------------------------------------------------------------------------
# PNG preview
# ---------------------------------------------------------------------------
# Mirrors LdtkLoader's LAYER_Z map + default (-1) — keep in sync with
# scripts/systems/ldtk_loader.gd _render_tile_layer.
LOADER_LAYER_Z = {
    "Background": -5, "CavesBackground": -5, "CryptLayer": -5,
    "AutoWarpPurp": -5,
    "CryptTiles": -4, "EtherealAutoLayer": -4, "AutoWarpBlue": -4,
    "FloorAuto": -3, "Cave_Tiles": -3, "Ethereal_Floor": -3, "AutoWarpRed": -3,
    "Cave_Pillars": -2, "CavesShadows": -2,
    "CaveEntrances": -2, "Caves_PropsShadows": -2, "CryptProps_Shadows": -2,
    "CryptShadows": -2, "Ethereal_Shadows": -2, "Ethereal_Props_Shadows": -2,
    "Ethereal_Walls": -2, "Warp_floor": -2, "Warp_Prop_shadows": -2,
    "WallsAuto": -1,
    "Decoration": 2,
}


def render_preview(level, defs, out_path, scale=2, backdrop=(18, 18, 22, 255)):
    """Game-accurate preview: emulates LdtkLoader rendering, NOT LDtk's.

    - one tile per cell per layer (set_cell semantics: last tile in gridTiles wins)
    - layers sorted by the loader's z-index map; equal z = child add order
      (layerInstances order), later children render on top
    """
    from PIL import Image
    img = Image.new("RGBA", (level["pxWid"], level["pxHei"]), backdrop)
    tileset_cache = {}

    def tileset_img(ts_uid):
        if ts_uid not in tileset_cache:
            ts = defs.tilesets_by_uid[ts_uid]
            path = os.path.normpath(os.path.join(os.path.dirname(PROJECT_PATH), ts["relPath"]))
            tileset_cache[ts_uid] = Image.open(path).convert("RGBA")
        return tileset_cache[ts_uid]

    ordered = sorted(
        (li for li in level["layerInstances"]
         if (li["gridTiles"] or li["autoLayerTiles"]) and li["__tilesetDefUid"]),
        key=lambda li: LOADER_LAYER_Z.get(li["__identifier"], -1))
    for li in ordered:
        ts_uid = li["__tilesetDefUid"]
        ts = defs.tilesets_by_uid[ts_uid]
        gsz = ts["tileGridSize"]
        sheet = tileset_img(ts_uid)
        cells = {}                      # set_cell semantics: last tile per cell wins
        for t in li["autoLayerTiles"] + li["gridTiles"]:
            cells[(t["px"][0], t["px"][1])] = (t["src"][0], t["src"][1], t["f"])
        for (px, py), (sx, sy, fl) in cells.items():
            tile = sheet.crop((sx, sy, sx + gsz, sy + gsz))
            if fl & 1:
                tile = tile.transpose(Image.FLIP_LEFT_RIGHT)
            if fl & 2:
                tile = tile.transpose(Image.FLIP_TOP_BOTTOM)
            img.alpha_composite(tile, (px, py))
    if scale != 1:
        img = img.resize((img.width * scale, img.height * scale), Image.NEAREST)
    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    img.save(out_path)


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
def draw_sketch(sk, defs):
    """Paint a sketch that passed its checks: (painter, intgrids, autotiles, props placed)."""
    rng = random.Random(sk.seed)
    if sk.layout == "rooms" and sk.style == "caves":
        painted = render_rooms_caves(sk, rng, defs)
    elif sk.layout == "rooms" and sk.style == "crypt":
        painted = render_rooms_crypt(sk, defs)
    elif sk.style == "crypt":
        painted = render_structure_crypt(sk, rng, defs)
    elif sk.style == "nmrealm":
        painted = render_structure_nmrealm(sk, rng, defs)
    elif sk.style == "warp":
        painted = render_structure_warp(sk, rng, defs)
    else:
        painted = render_structure(sk, rng, defs)
    return *painted, decorate(sk, painted[0], rng, defs)


def compile_sketch(path, project, defs, preview_only=False, min_obstacle_size=2):
    sk = parse_sketch(path)
    errors, warnings = validate(sk, min_obstacle_size)
    if warnings:
        for w in warnings:
            print(f"  WARN {sk.name}: {w}")
    if errors:
        print(f"FAIL {path} ({sk.name}):")
        for e in errors:
            print(f"  - {e}")
        return False

    painter, intgrids, autotiles, placed = draw_sketch(sk, defs)
    preview_path = os.path.join(PREVIEW_DIR, sk.name + ".png")
    if sk.layout == "rooms":
        # at 2x a whole map would be a 3500 px image; outside it the game shows black
        render_preview(build_level(sk, defs, painter, intgrids, autotiles, 0, 0, 0), defs, preview_path,
                       scale=1, backdrop=(0, 0, 0, 255))
        n_floor = sum(ch in WALKABLE for row in sk.grid for ch in row)
        steps = floor_steps(sk, sk.player_spawn)[sk.exit]
        print(f"OK   {sk.name}: (preview only; `python tools/room_layouts.py {sk.style}` stores it for the game)")
        print(f"     props placed: {placed}   preview: {preview_path}")
        print(f"     map {sk.w * GRID}x{sk.h * GRID}px, {100 * n_floor / (sk.w * sk.h):.0f}% floor, "
              f"{len(sk.rooms)} rooms, spawn to exit {steps} steps ({steps * GRID}px walked square)")
        return True

    existing = {lv["identifier"]: lv for lv in project["levels"]}
    if sk.name in existing:
        level_uid = existing[sk.name]["uid"]
        world_x, world_y = existing[sk.name]["worldX"], existing[sk.name]["worldY"]
    else:
        level_uid = project.get("nextUid", 1000)
        world_y = STYLES[sk.style]["world_y"]
        # place at the end of this style's row in the LDtk world view
        row = [lv for lv in project["levels"] if lv["worldY"] == world_y]
        world_x = max((lv["worldX"] for lv in row), default=-600) + 700

    level = build_level(sk, defs, painter, intgrids, autotiles, level_uid, world_x, world_y)

    # Hand-touch-up layers survive recompiles: Ben owns the nmrealm scratch
    # layer (Ethereal_Floor), so if the block already exists on disk, carry its
    # tiles over instead of regenerating/clearing them.
    # Warp deliberately has NO preserved layer. The nmrealm case works because
    # Ethereal_Floor is Ben's alone -- the compiler never paints it, so handing
    # the old tiles back is lossless. Warp_floor is the opposite: it carries the
    # generated ground speckle and rifts, and this restore *replaces* gridTiles
    # rather than merging, so preserving it would silently erase every one of
    # them on the first recompile.
    preserve = {"nmrealm": ["Ethereal_Floor"]}.get(sk.style, [])
    existing_path = os.path.join(LEVELS_DIR, sk.name + ".ldtkl")
    if preserve and os.path.exists(existing_path):
        with open(existing_path, encoding="utf-8") as f:
            old = json.load(f)
        old_layers = {l["__identifier"]: l for l in old["layerInstances"]}
        for li in level["layerInstances"]:
            ident = li["__identifier"]
            if ident in preserve and ident in old_layers and old_layers[ident]["gridTiles"]:
                li["gridTiles"] = old_layers[ident]["gridTiles"]
                print(f"     preserved {len(li['gridTiles'])} hand-painted tiles on {ident}")

    render_preview(level, defs, preview_path)

    if not preview_only:
        out_path = os.path.join(LEVELS_DIR, sk.name + ".ldtkl")
        with open(out_path, "w", encoding="utf-8", newline="\n") as f:
            f.write(ldtk_text.level_text(level))
        register_level(project, level, sk.name)
        print(f"OK   {sk.name}: {out_path}")
    else:
        print(f"OK   {sk.name}: (preview only)")
    print(f"     props placed: {placed}   preview: {preview_path}")
    return True


def run_audit(paths, min_obstacle_size=2):
    """Parse and validate .block files; print a markdown summary.  No compilation."""
    rows = []
    for path in sorted(paths):
        try:
            sk = parse_sketch(path)
            errors, warnings = validate(sk, min_obstacle_size)
            rows.append((sk.name, errors, warnings))
        except Exception as exc:
            rows.append((os.path.basename(path), [f"parse error: {exc}"], []))

    print(f"\n## Block Obstacle Audit  (min_obstacle_size={min_obstacle_size})\n")
    print(f"| Block | Errors | Warnings |")
    print(f"|-------|--------|----------|")
    for name, errs, warns in rows:
        err_cell = "; ".join(errs) if errs else "(none)"
        warn_cell = "; ".join(warns) if warns else "(none)"
        print(f"| {name} | {err_cell} | {warn_cell} |")

    n_err_blocks = sum(1 for _, e, _ in rows if e)
    n_warn_blocks = sum(1 for _, _, w in rows if w)
    print(f"\n{n_err_blocks} block(s) with errors, "
          f"{n_warn_blocks} block(s) with warnings "
          f"({len(rows)} total).")
    return n_err_blocks == 0


def main():
    raw = list(sys.argv[1:])
    preview_only = False
    audit_mode = False
    min_obstacle_size = 2
    paths = []
    i = 0
    while i < len(raw):
        a = raw[i]
        if a == "--preview-only":
            preview_only = True
        elif a == "--audit":
            audit_mode = True
        elif a == "--min-obstacle-size":
            i += 1
            min_obstacle_size = int(raw[i])
        elif a.startswith("--min-obstacle-size="):
            min_obstacle_size = int(a.split("=", 1)[1])
        elif a.startswith("--"):
            print(f"unknown flag {a!r}", file=sys.stderr)
            sys.exit(1)
        else:
            paths.append(a)
        i += 1

    if audit_mode:
        if not paths:
            import glob as _glob
            paths = _glob.glob(
                os.path.join(ROOT, "blocks", "**", "*.block"), recursive=True)
        if not paths:
            print("no .block files found under blocks/")
            sys.exit(1)
        ok = run_audit(paths, min_obstacle_size)
        sys.exit(0 if ok else 1)

    if not paths:
        print(__doc__)
        sys.exit(1)

    with open(PROJECT_PATH, encoding="utf-8", newline="") as f:
        project_text = f.read()
    project = json.loads(project_text)
    defs = ProjectDefs(project)

    ok = True
    for path in paths:
        ok &= compile_sketch(path, project, defs, preview_only, min_obstacle_size)

    if ok and not preview_only:
        # splice first: it raises rather than hand back text that would lose anything
        spliced = ldtk_text.splice_levels(project_text, project)
        if spliced != project_text:
            with open(PROJECT_PATH, "w", encoding="utf-8", newline="\n") as f:
                f.write(spliced)
            print(f"Registered in {PROJECT_PATH}")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
