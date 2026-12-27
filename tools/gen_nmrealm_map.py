"""Lay out Map_NMRealm_01, the Nightmare Realm as one map of rooms (`layout = rooms`).

    python tools/gen_nmrealm_map.py
    python tools/block_compiler.py blocks/nmrealm/Map_NMRealm_01.block     check it, draw a picture
    python tools/room_layouts.py nmrealm     store it: number 1 of the layouts a run can get

The rooms are islands and the corridors land bridges, so nearly everywhere the next fight can be
seen across the drop, and shot at: nobody can walk on the void, but shots cross it.

    Landing (a ruin with a door) -> Causeway (first fight), then a choice:
        West  tall, broken in the middle; the Reliquary (treasure) off to the side
        East  a ring round a hole, with the altar on it
    Both lead on to the Rest (merchant) -> Colossus (miniboss) -> Throne (boss)

Every way out of a fighting room starts shut (`gate`), and each of them holds a chest.
"""
from room_sketch import RoomSketch

m = RoomSketch("Map_NMRealm_01", "nmrealm", 240, 202, seed=3001, density="normal")
VOID, WALL, PLATFORM = "#", "H", "P"

# --- Land bridges, from island into island ---
for bridge in ((116, 32, 9, 20), (50, 62, 34, 9), (156, 62, 34, 9), (30, 28, 9, 24),
               (46, 104, 60, 9), (134, 104, 60, 9), (99, 118, 9, 30), (100, 160, 34, 9)):
    m.fill(*bridge)

m.room("Landing", "Safe", 97, 12, 46, 28)
m.blob(120, 26, 22, 12, phase=0.6, square=3.5)
m.fill(97, 10, 46, 9, VOID)      # the ruin's back wall stands on the brink
m.fill(103, 14, 34, 10)

m.room("Causeway", "Maze", 74, 46, 92, 48)
m.blob(120, 70, 44, 22, phase=1.0, amp=0.06, lobes=7, square=3.5)
m.blob(97, 72, 8, 6, phase=0.4, amp=0.15, lobes=3, ch=VOID)
m.blob(143, 66, 9, 5.5, phase=2.0, amp=0.15, lobes=3, ch=VOID)

m.room("West", "Maze", 8, 44, 50, 74)
m.blob(33, 62, 23, 16, phase=0.0, amp=0.07, lobes=5, square=3)
m.blob(33, 98, 23, 17, phase=1.5, amp=0.07, lobes=5, square=3)
m.fill(24, 74, 18, 14)
m.blob(34, 100, 7, 6, phase=1.0, amp=0.15, lobes=3, ch=VOID)

m.room("Reliquary", "Safe", 18, 12, 34, 20)
m.blob(35, 22, 15, 9, phase=2.2, amp=0.08, lobes=5, square=3)

m.room("East", "Maze", 182, 44, 50, 74)
m.blob(207, 81, 24, 35, phase=0.8, amp=0.05, lobes=7, square=3)
m.blob(207, 80, 10, 17, phase=0.3, amp=0.1, lobes=5, square=2.5, ch=VOID)

m.room("Rest", "Safe", 98, 98, 44, 26)
m.blob(120, 111, 20, 11, phase=1.2, amp=0.07, lobes=5, square=3)

m.room("Colossus", "PreBoss", 20, 140, 90, 50)
m.blob(65, 165, 43, 23, phase=0.2, amp=0.05, lobes=7, square=3.5)
m.blob(65, 164, 11, 7, phase=1.4, amp=0.12, lobes=5, ch=VOID)

m.room("Throne", "Boss", 126, 134, 96, 56)
m.blob(174, 162, 46, 26, phase=0.9, amp=0.04, lobes=7, square=3.5)
m.blob(152, 150, 5, 4, phase=0.0, amp=0.1, lobes=3, ch=VOID)
m.blob(196, 174, 6, 4.5, phase=1.0, amp=0.1, lobes=3, ch=VOID)

m.smooth()

# --- What stands on them: ruined brick, and slabs of rock ---
def brick(x, y, w, h=3):
    m.fill(x, y, w, h, WALL)


def slab(x, y, w, h):
    m.fill(x, y, w, h, PLATFORM)


brick(103, 14, 34)
brick(103, 14, 1, 11)
brick(136, 14, 1, 11)

brick(112, 58, 16)
slab(117, 78, 9, 6)

brick(20, 58, 13)
brick(41, 60, 1, 9)
slab(14, 92, 7, 6)

brick(200, 54, 14)
slab(190, 97, 7, 6)
brick(221, 74, 1, 11)

brick(36, 152, 14)
brick(84, 172, 1, 9)
slab(82, 152, 8, 6)
slab(38, 172, 9, 6)

brick(167, 146, 14)
slab(146, 168, 9, 6)
slab(194, 152, 9, 6)

# --- Every island has trees of its own colors to know it by ---
TREES = {    # Props.png: x, y in px, size in cells; the other colors are the same trees further on
    "twisted": (128, 8, 4, 7), "twisted_young": (160, 32, 4, 4), "twisted_shoot": (200, 40, 2, 3),
    "forked": (120, 88, 6, 5), "forked_young": (192, 104, 1, 3), "forked_shoot": (168, 112, 2, 2),
    "barred": (120, 144, 5, 5), "barred_young": (160, 160, 3, 3), "barred_shoot": (192, 168, 1, 2),
}
GREEN, TEAL, BLUE = (0, 0), (0, 208), (0, 424)
PINK, GOLD, RED = (608, 0), (608, 208), (608, 424)


def grove(kind, color, *spots):
    """spots = (size, x, y): size "" (full grown), "_young" or "_shoot"; x,y = the foot of the trunk."""
    for size, x, y in spots:
        sx, sy, w, h = TREES[kind + size]
        m.decal("Ethereal_Props", (sx + color[0], sy + color[1], w, h), x, y)


grove("twisted", GREEN, ("", 108, 34), ("_shoot", 113, 35))
grove("forked", GOLD, ("", 84, 60), ("_young", 90, 63), ("_shoot", 81, 63), ("", 153, 82), ("_shoot", 148, 84))
grove("twisted", PINK, ("", 16, 71), ("_young", 21, 71), ("_shoot", 25, 72), ("", 48, 97), ("_shoot", 52, 98))
grove("forked", PINK, ("", 27, 22), ("_shoot", 44, 20))
grove("barred", TEAL, ("", 192, 59), ("_young", 188, 62), ("", 221, 101), ("_young", 217, 104), ("_shoot", 223, 103))
grove("twisted", GREEN, ("", 107, 107), ("_young", 132, 108), ("_shoot", 111, 108))
grove("barred", RED, ("", 34, 166), ("_young", 30, 168), ("_shoot", 38, 167), ("", 92, 166), ("_young", 96, 169))
grove("twisted", BLUE, ("", 136, 171), ("_shoot", 140, 172), ("", 211, 158), ("_young", 215, 160), ("", 172, 144))

m.gate("Causeway", 66, 66)
m.gate("Causeway", 174, 66)
m.gate("West", 34, 38)
m.gate("West", 78, 108)
m.gate("East", 162, 108)
m.gate("Colossus", 117, 164)
m.chest("Causeway", 121, 52)
m.chest("West", 33, 80)
m.chest("East", 207, 108)
m.chest("Colossus", 65, 181)
m.marker("entrance", 120, 16, tag="Cinematic")
m.marker("altar", 207, 60, "altar")
m.marker("merchant", 120, 112, "merchant")
m.marker("miniboss", 65, 152, "miniboss")
m.marker("vault", 35, 21, tag="LootSpawn")

if __name__ == "__main__":
    m.write(player_spawn=(120, 26), exit_at=(174, 164))
