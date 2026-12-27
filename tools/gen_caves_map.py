"""Lay out Map_Caves_01, the Cave as one folded map of rooms (`layout = rooms`).

    python tools/gen_caves_map.py
    python tools/block_compiler.py blocks/caves/Map_Caves_01.block     check it, draw a picture
    python tools/room_layouts.py caves     store it: number 1 of the layouts a run can get

The first biome, so the way is easy to read: one cavern after the other, down in a long S.

    Mouth -> Hollow (first fight)    -> Shaft (tall; Hoard off to the side)
          -> Forest (stone pillars)  -> Camp (merchant) -> Den (miniboss) -> Throne (boss)

Every way out of a fighting room starts shut (`gate`), and each of them holds a chest.
"""
from room_sketch import RoomSketch

m = RoomSketch("Map_Caves_01", "caves", 214, 200, seed=1001, density="normal")


def pillar(x, y, w=3, h=5):
    m.solid(x, y, w, h)


# --- The tunnels, from room into room; the rooms are carved over their ends ---
for tunnel in ((44, 23, 22, 8), (138, 30, 28, 9), (177, 84, 8, 26), (138, 74, 28, 9), (44, 89, 24, 8),
               (25, 102, 9, 30), (90, 146, 26, 9)):
    m.fill(*tunnel)

# --- Mouth: where the run starts ---
m.room("Mouth", "Safe", 14, 16, 34, 22)
m.shape([(20, 16), (42, 16), (48, 22), (48, 32), (42, 38), (20, 38), (14, 32), (14, 22)])

# --- Hollow: the first fight, about one screen ---
m.room("Hollow", "Maze", 62, 12, 82, 48)
m.shape([(74, 12), (134, 12), (144, 22), (144, 46), (130, 60), (76, 60), (62, 46), (62, 24)])
m.dent("top", 68, 12, 24, 3)
m.dent("top", 116, 12, 28, 5)
m.dent("bottom", 82, 59, 14, 4)
m.dent("bottom", 106, 59, 20, 3)
m.dent("left", 62, 33, 8, 3)
m.dent("right", 143, 41, 11, 3)
m.rock(95, 31, 14, 9, 2)
pillar(79, 24, 4, 6)
pillar(121, 26, 5, 7)
pillar(77, 41, 6, 7)
pillar(118, 44, 4, 6)

# --- Shaft: tall, with the Hoard off to the side ---
m.room("Shaft", "Maze", 160, 14, 38, 76)
m.shape([(168, 14), (188, 14), (198, 24), (198, 82), (190, 90), (168, 90), (160, 82), (160, 22)])
m.dent("right", 197, 40, 22, 6)
m.dent("left", 160, 46, 20, 5)
m.dent("top", 174, 14, 12, 3)
m.dent("right", 197, 73, 15, 3)
pillar(170, 27, 5, 7)
pillar(184, 32, 4, 6)
m.rock(174, 48, 8, 9, 2)
pillar(187, 66, 4, 6)
pillar(168, 73, 6, 6)
m.room("Hoard", "Safe", 168, 105, 30, 20)
m.shape([(173, 105), (191, 105), (198, 112), (198, 120), (193, 125), (175, 125), (168, 118), (168, 110)])

# --- Forest: pillars to fight between ---
m.room("Forest", "Maze", 62, 70, 84, 46)
m.shape([(72, 70), (136, 70), (146, 80), (146, 104), (134, 116), (74, 116), (62, 104), (62, 80)])
m.dent("top", 68, 70, 22, 2)
m.dent("top", 104, 70, 16, 4)
m.dent("bottom", 80, 115, 22, 4)
m.dent("bottom", 116, 115, 14, 2)
m.dent("right", 145, 90, 12, 3)
for px, py, pw, ph in ((75, 82, 4, 6), (91, 79, 4, 7), (107, 83, 5, 6), (124, 79, 4, 6), (84, 95, 5, 7), (100, 96, 4, 6),
                       (115, 95, 4, 7), (130, 93, 5, 6), (71, 100, 4, 6)):
    pillar(px, py, pw, ph)

# --- Camp: the merchant ---
m.room("Camp", "Safe", 12, 78, 36, 30)
m.shape([(19, 78), (39, 78), (48, 87), (48, 101), (41, 108), (21, 108), (12, 99), (12, 85)])
m.dent("top", 24, 78, 12, 3)

# --- Den: the miniboss, with a rock to run round ---
m.room("Den", "PreBoss", 14, 126, 82, 48)
m.shape([(24, 126), (84, 126), (96, 138), (96, 162), (84, 174), (28, 174), (14, 160), (14, 136)])
m.dent("top", 44, 126, 18, 3)
m.dent("bottom", 36, 173, 14, 3)
m.dent("bottom", 62, 173, 18, 4)
m.dent("left", 14, 144, 10, 3)
m.rock(47, 143, 18, 14, 3)
pillar(29, 139, 5, 6)
pillar(78, 138, 4, 6)
pillar(27, 156, 4, 6)
pillar(77, 156, 6, 7)

# --- Throne: the boss, and the way out ---
m.room("Throne", "Boss", 110, 134, 90, 50)
m.shape([(122, 134), (188, 134), (200, 146), (200, 172), (188, 184), (122, 184), (110, 172), (110, 146)])
m.dent("top", 118, 134, 24, 2)
m.dent("top", 168, 134, 24, 2)
m.dent("bottom", 134, 183, 12, 3)
m.dent("bottom", 164, 183, 12, 3)
m.dent("right", 199, 152, 14, 3)
m.rock(127, 146, 6, 8, 1)
m.rock(177, 146, 6, 8, 1)
m.rock(127, 164, 6, 8, 1)
m.rock(177, 164, 6, 8, 1)

m.gate("Hollow", 150, 34)
m.gate("Shaft", 181, 96)
m.gate("Shaft", 152, 78)
m.gate("Forest", 54, 92)
m.gate("Den", 102, 150)
m.chest("Hollow", 102, 18)
m.chest("Shaft", 180, 80)
m.chest("Forest", 96, 74)
m.chest("Den", 56, 164)
m.marker("entrance", 31, 15, tag="Cinematic")
m.marker("altar", 179, 64, "altar")
m.marker("merchant", 30, 92, "merchant")
m.marker("miniboss", 56, 164, "miniboss")
m.marker("vault", 183, 115, tag="LootSpawn")

if __name__ == "__main__":
    m.write(player_spawn=(31, 22), exit_at=(155, 160))
