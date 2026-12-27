"""Lay out Map_Crypt_01, the Catacombs as one folded map of rooms (`layout = rooms`).

    python tools/gen_crypt_map.py
    python tools/block_compiler.py blocks/crypt/Map_Crypt_01.block     check it, draw a picture
    python tools/room_layouts.py crypt     store it: number 1 of the layouts a run can get

Every room has one job, and there are two ways down:

    Entry -> Nave (first big fight)
      east: Gallery (long hall, Vault off to the side) -> Ossuary (miniboss)  -> Portal hall
      west: Chapel (altar) -> Merchant -> long corridor                       -> Portal hall
    A cross corridor joins Merchant and Ossuary, so a route can be changed halfway.

Every way out of a fighting room starts shut (`gate`), and each of them holds a chest (`chest`);
both markers carry the id of the room that opens them. scripts/systems/room_director.gd plays it.
"""
from room_sketch import RoomSketch

m = RoomSketch("Map_Crypt_01", "crypt", 216, 214, seed=2001, density="normal")
floor, solid = m.fill, m.solid


def room(name, kind, x, y, w, h):
    m.room(name, kind, x, y, w, h)
    floor(x, y, w, h)


def slab(x, y, w):
    """Free-standing wall, 3 rows tall: cover to fight around."""
    solid(x, y, w, 3)


# --- Entry: a quiet room behind the doorway ---
room("Entry", "Safe", 14, 16, 34, 20)
floor(24, 13, 14, 3)
floor(48, 24, 14, 8)

# --- Nave: the first big fight, about one screen, three doors ---
room("Nave", "Maze", 62, 12, 84, 46)
solid(62, 12, 8, 6)
solid(138, 12, 8, 6)
floor(92, 8, 24, 4)
for sx in (75, 122):
    for sy in (22, 33, 44):
        slab(sx, sy, 11)
floor(72, 58, 8, 14)            # door south, to the Chapel
floor(146, 38, 8, 8)            # door east, to the Gallery

# --- East route: long hall, vault on a dead end, then the miniboss ---
room("Gallery", "Maze", 154, 26, 30, 66)
solid(154, 26, 7, 6)
floor(184, 34, 4, 8)            # two alcoves
floor(184, 76, 4, 8)
floor(184, 56, 6, 6)
room("Vault", "Safe", 190, 48, 20, 20)
floor(164, 92, 10, 14)
room("Ossuary", "PreBoss", 108, 106, 82, 46)
solid(108, 106, 8, 7)
solid(182, 143, 8, 9)
solid(134, 124, 30, 10)         # the tomb: a ring to kite round
slab(120, 115, 8)
slab(115, 141, 8)
slab(168, 141, 8)
floor(126, 152, 10, 14)

# --- West route: altar, merchant, then the long way round ---
room("Chapel", "Maze", 36, 72, 52, 28)
solid(36, 72, 6, 6)
solid(82, 72, 6, 6)
floor(48, 69, 16, 3)
floor(44, 100, 8, 16)
room("Merchant", "Safe", 16, 116, 46, 28)
solid(16, 116, 6, 7)
solid(54, 137, 8, 7)
floor(28, 144, 8, 46)
floor(28, 182, 40, 8)
floor(62, 126, 46, 8)           # cross corridor to the Ossuary

# --- Portal hall: the boss, and the way out ---
room("PortalHall", "Boss", 68, 166, 92, 42)
for cx in (68, 150):
    for cy in (166, 200):
        solid(cx, cy, 10, 8)
for sx in (82, 138):
    for sy in (177, 196):
        slab(sx, sy, 8)

m.gate("Nave", 76, 60)
m.gate("Nave", 148, 41)
m.gate("Gallery", 186, 58)
m.gate("Gallery", 168, 94)
m.gate("Chapel", 47, 102)
m.gate("Ossuary", 32, 146)
m.gate("Ossuary", 130, 154)
m.chest("Nave", 103, 11)
m.chest("Gallery", 185, 79)
m.chest("Chapel", 55, 72)
m.chest("Ossuary", 149, 137)
m.marker("entrance", 31, 12, tag="Cinematic")
m.marker("altar", 60, 86, "altar")
m.marker("merchant", 39, 130, "merchant")
m.marker("miniboss", 149, 142, "miniboss")
m.marker("vault", 200, 58, tag="LootSpawn")

if __name__ == "__main__":
    m.write(player_spawn=(31, 19), exit_at=(114, 192))
