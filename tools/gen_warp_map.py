"""Lay out Map_Warp_01, the Threshold as one map of rooms (`layout = rooms`).

    python tools/gen_warp_map.py
    python tools/block_compiler.py blocks/warp/Map_Warp_01.block     check it, draw a picture
    python tools/room_layouts.py warp     store it: number 1 of the layouts a run can get

A ring round the boss: his island lies in the middle, in sight across the drop from every fight
before it, and the last bridge to it opens only when the miniboss is dead.

    Rift (the way in) -> Gate (first fight), then a choice:
        Tide   blue ground, tall         -> Rest (merchant)  \\
        Ember  red ground, tall, altar   -> Trove (treasure) /  Warden (miniboss) -> Heart (boss)

Every way out of a fighting room starts shut (`gate`), and each of them holds a chest.
"""
from room_sketch import RoomSketch

m = RoomSketch("Map_Warp_01", "warp", 236, 222, seed=4001, density="normal", ground=0.22, rifts=16)
VOID, BLUE, RED = "#", "B", "R"

# --- Land bridges, from island into island ---
for bridge in ((40, 33, 40, 9), (30, 60, 50, 9), (30, 60, 9, 22), (156, 60, 50, 9), (197, 60, 9, 22),
               (30, 140, 9, 34), (40, 176, 40, 9), (197, 140, 9, 34), (156, 176, 40, 9), (114, 126, 9, 40)):
    m.fill(*bridge)

m.room("Rift", "Safe", 12, 22, 38, 28)
m.blob(31, 36, 17, 13, phase=0.5, square=3)
m.fill(24, 23, 15, 8)

m.room("Gate", "Maze", 72, 16, 92, 58)
m.blob(118, 45, 44, 27, phase=0.3, amp=0.05, lobes=7, square=3.5)

m.room("Tide", "Maze", 8, 78, 52, 74)
m.blob(34, 115, 24, 35, phase=1.1, amp=0.06, lobes=5, square=3, ch=BLUE)

m.room("Ember", "Maze", 176, 78, 52, 74)
m.blob(202, 115, 24, 35, phase=2.6, amp=0.06, lobes=5, square=3, ch=RED)

m.room("Rest", "Safe", 14, 166, 40, 28)
m.blob(34, 180, 18, 12, phase=0.9, square=3)

m.room("Trove", "Safe", 182, 166, 40, 28)
m.blob(202, 180, 18, 12, phase=2.0, square=3)

m.room("Warden", "PreBoss", 72, 156, 92, 52)
m.blob(118, 182, 44, 24, phase=0.8, amp=0.05, lobes=7, square=3.5)

m.room("Heart", "Boss", 72, 80, 92, 56)
m.blob(118, 108, 44, 26, phase=1.9, amp=0.04, lobes=9, square=3.5)


# --- Tears in the ground: holes of exactly the size of the rift that shows through ---
def cross(x, y):
    m.fill(x + 5, y, 5, 15, VOID)
    m.fill(x, y + 5, 15, 5, VOID)


def window(x, y):
    m.fill(x, y, 11, 11, VOID)


def small_cross(x, y):
    m.fill(x, y, 7, 7, VOID)


cross(111, 38)
small_cross(88, 28)
small_cross(141, 28)
small_cross(88, 54)
small_cross(141, 54)

window(28, 96)
cross(27, 121)

cross(195, 95)
window(196, 124)

window(94, 176)
window(131, 176)

small_cross(90, 92)
small_cross(139, 92)
small_cross(90, 118)
small_cross(139, 118)

m.smooth()

m.gate("Gate", 34, 73)
m.gate("Gate", 201, 73)
m.gate("Tide", 34, 159)
m.gate("Ember", 201, 159)
m.gate("Ember", 172, 180)
m.gate("Warden", 118, 146)
m.chest("Gate", 118, 24)
m.chest("Tide", 34, 114)
m.chest("Ember", 202, 116)
m.chest("Warden", 118, 200)
m.marker("entrance", 31, 22, tag="Cinematic")
m.marker("altar", 202, 88, "altar")
m.marker("merchant", 34, 180, "merchant")
m.marker("miniboss", 118, 186, "miniboss")
m.marker("vault", 202, 180, tag="LootSpawn")

if __name__ == "__main__":
    m.write(player_spawn=(31, 34), exit_at=(118, 106))
