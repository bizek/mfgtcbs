"""Shared by everything that lays out room maps (gen_*_map.py, room_pieces.py, room_layouts.py): a grid
to carve floor into, and a whole map of rooms written as a .block sketch with `layout = rooms`.
Coordinates are 8px cells; everything starts solid (in the biomes that float in the void: open)."""
import math
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def narrow_cells(mask):
    """Cells of a grid of true and false that are true, but in no 3x3 square of nothing but true ones."""
    rows = [sum(1 << x for x, on in enumerate(row) if on) for row in mask]
    around = [0, *rows, 0]
    middles = [a & b & c for a, b, c in zip(around, around[1:], around[2:])]
    middles = [0, *(m & m << 1 & m >> 1 for m in middles), 0]
    fits = [a | b | c for a, b, c in zip(middles, middles[1:], middles[2:])]
    return [(x, y) for y, (row, fit) in enumerate(zip(rows, fits))
            for x in range(len(mask[y])) if row & ~(fit | fit << 1 | fit >> 1) and (row & ~(fit | fit << 1 | fit >> 1)) >> x & 1]


class Canvas:
    def __init__(self, w, h):
        self.grid = [["#"] * w for _ in range(h)]
        self.decals = []            # (layer, (px, px, cells, cells), x, y)

    def fill(self, x, y, w, h, ch="."):
        for row in self.grid[y:y + h]:
            row[x:x + w] = ch * w

    def solid(self, x, y, w, h):
        self.fill(x, y, w, h, "#")

    def shape(self, corners, ch="."):
        """Fill the outline through `corners`. Straight and 45-degree edges only: the tile sets have
        no other slope."""
        edges = list(zip(corners, corners[1:] + corners[:1]))
        for (ax, ay), (bx, by) in edges:
            assert ax == bx or ay == by or abs(ax - bx) == abs(ay - by), \
                f"edge {(ax, ay)}-{(bx, by)} is neither straight nor 45 degrees"
        for y in range(min(c[1] for c in corners), max(c[1] for c in corners)):
            mid = y + 0.5
            xs = sorted(ax + (mid - ay) * (bx - ax) / (by - ay)
                        for (ax, ay), (bx, by) in edges if min(ay, by) < mid < max(ay, by))
            for x0, x1 in zip(xs[::2], xs[1::2]):
                self.fill(round(x0 + 0.01), y, round(x1 + 0.01) - round(x0 + 0.01), 1, ch)

    def dent(self, side, x, y, length, depth, ch="#"):
        """Push a wall `depth` cells into the room, with 45-degree shoulders. x,y is the first cell of
        the dent on the wall's line; side = top | bottom | left | right is the wall it grows from."""
        dx, dy = {"top": (0, 1), "bottom": (0, -1), "left": (1, 0), "right": (-1, 0)}[side]
        ax, ay = abs(dy), abs(dx)                       # along the wall
        x, y = x + (dx < 0), y + (dy < 0)
        self.shape([(x, y), (x + ax * depth + dx * depth, y + ay * depth + dy * depth),
                    (x + ax * (length - depth) + dx * depth, y + ay * (length - depth) + dy * depth),
                    (x + ax * length, y + ay * length)], ch)

    def rock(self, x, y, w, h, cut=1):
        """Free-standing, with its corners cut off."""
        self.shape([(x + cut, y), (x + w - cut, y), (x + w, y + cut), (x + w, y + h - cut),
                    (x + w - cut, y + h), (x + cut, y + h), (x, y + h - cut), (x, y + cut)], "#")

    def blob(self, cx, cy, rx, ry, phase=0.0, amp=0.08, lobes=5, square=2.0, ch="."):
        """An uneven oval, the outline of the floating islands. `square` 2 = oval, 4 = nearly a box."""
        for y in range(len(self.grid)):
            for x in range(len(self.grid[0])):
                dx, dy = (x + 0.5 - cx) / rx, (y + 0.5 - cy) / ry
                reach = 1.0 + amp * math.sin(lobes * math.atan2(dy, dx) + phase)
                if abs(dx / reach) ** square + abs(dy / reach) ** square <= 1.0:
                    self.grid[y][x] = ch

    def smooth(self):
        """Drop every spit of land and every notch of void that is under three cells wide."""
        for _ in range(20):
            changed = False
            for land in (False, True):
                for x, y in narrow_cells([[(c != "#") == land for c in row] for row in self.grid]):
                    if 0 < x < len(self.grid[0]) - 1 and 0 < y < len(self.grid) - 1:
                        self.grid[y][x] = "#" if land else self._land_beside(x, y)
                        changed = True
            if not changed:
                return

    def _land_beside(self, x, y):
        return next((self.grid[y + j][x + i] for j in (-1, 0, 1) for i in (-1, 0, 1)
                     if self.grid[y + j][x + i] != "#"), ".")

    def decal(self, layer, src, x, y):
        """Paste a piece of the layer's prop sheet, src = (px, px, cells, cells), with its foot on x,y:
        the middle of its lowest row."""
        self.decals.append((layer, src, x, y))


class RoomSketch(Canvas):
    def __init__(self, name, style, w, h, seed, density="none", **header):
        super().__init__(w, h)
        self.name, self.style = name, style
        self.header = {"biome": "Caves", "style": style, "layout": "rooms", "density": density,
                       "seed": seed, **header}
        self.rooms, self.markers = [], []

    def room(self, name, kind, x, y, w, h):
        """A room's box. kind = Safe | Maze | PreBoss | Boss; carve its floor yourself."""
        self.rooms.append((name, kind, x, y, w, h))

    def marker(self, name, x, y, payload="", tag=""):
        self.markers.append(" ".join(f"{k}={v}" for k, v in
                (("tag", tag), ("id", name), ("payload", payload), ("at", f"{x},{y}")) if v))

    def gate(self, opener, x, y):
        """Shut the passage at x,y until the room `opener` is beaten."""
        self.marker(opener, x, y, "gate")

    def chest(self, room, x, y):
        self.marker(room, x, y, "chest")

    def text(self, player_spawn, exit_at):
        """The map as a .block sketch."""
        lines = [f"name = {self.name}"] + [f"{k} = {v}" for k, v in self.header.items()]
        lines += ["player_spawn = %d,%d" % player_spawn, "exit = %d,%d" % exit_at]
        lines += [f"room = id={n} kind={k} rect={x},{y},{w},{h}" for n, k, x, y, w, h in self.rooms]
        lines += [f"marker = {m}" for m in self.markers]
        lines += ["decal = layer=%s src=%d,%d,%d,%d at=%d,%d" % (layer, *src, x - src[2] // 2, y - src[3] + 1)
                  for layer, src, x, y in self.decals]
        # Nothing spawns in the safe rooms or the corridors: spawn zones are the fighting rooms.
        lines += [f"spawn_zone = rect={x * 8},{y * 8},{w * 8},{h * 8} phase=Any density=Medium"
                  for _, k, x, y, w, h in self.rooms if k != "Safe"]
        lines.append("grid:")
        lines += ["".join(row) for row in self.grid]
        return "\n".join(lines) + "\n"

    def write(self, player_spawn, exit_at):
        out = os.path.join(ROOT, "blocks", self.style, self.name + ".block")
        with open(out, "w", encoding="utf-8", newline="\n") as f:
            f.write(f"# Generated by tools/{os.path.basename(__import__('__main__').__file__)} - edit the layout there.\n")
            f.write(self.text(player_spawn, exit_at))
        print("wrote", out)
