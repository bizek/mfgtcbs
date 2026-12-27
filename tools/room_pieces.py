"""The rooms a run's map is put together from. Every maker draws ONE room in a box of its own, a little
different each time; room_layouts.py picks the rooms, places them and digs the passages between them.

The box is the room in the game (its LDtk Region). `spots` says what stands in it:
    start     entrance (the wall cell right above the floor), spawn
    fights    chest, and `altar` in one of them
    vault     vault            merchant  merchant
    miniboss  miniboss, chest  boss      exit

To add a room: write a maker that takes the random generator and returns a Piece, and list it in BIOMES.
"""
import math
import re

from room_sketch import Canvas, narrow_cells

FLOOR = {".", "B", "R"}
SIDES = ("top", "bottom", "left", "right")


class Misfit(Exception):
    """This try did not come out. The next one gets other random numbers."""


def thin_walls(grid, rows, cols):
    """Whether something solid between two floors is too thin to be drawn (block_compiler, room_wall)."""
    return any(least > 1 and re.search(r"[.BR][^.BR\n]{1,%d}[.BR]" % (least - 1), "\n".join(map("".join, lines)))
               for lines, least in ((grid, cols), (zip(*grid), rows)))


class Piece(Canvas):
    DEEPEST = 14            # furthest a passage is dug into a box to reach the floor
    MOUTH = 6               # rows of open floor there have to be where it comes out

    def __init__(self, rng, w, h):
        super().__init__(w, h)
        self.rng, self.w, self.h = rng, w, h
        self.spots = {}
        self.groves = []    # groups of trees, each a list of (size, x, y)
        self.kept_free = (0, 0, 0, 0)       # nothing is dropped in here
        self.headroom = 0   # rows above the box that are taken as well
        self.walls = (1, 1) # rows and columns a wall between two floors has to have (room_wall)
        self.shoulder = 0   # cells of floor on both sides of where a passage comes in
        self._doors = {}

    # --- putting things in ---
    def is_open(self, x, y, w, h):
        return (x >= 0 and y >= 0 and x + w <= self.w and y + h <= self.h
                and all(cell in FLOOR for row in self.grid[y:y + h] for cell in row[x:x + w]))

    def drop(self, w, h, gap, draw, tries=60):
        """draw(x, y) something w x h where it has `gap` cells of floor all round, if there is such a place."""
        fx, fy, fw, fh = self.kept_free
        for _ in range(tries):
            x = self.rng.randint(gap, max(gap, self.w - w - gap))
            y = self.rng.randint(gap, max(gap, self.h - h - gap))
            if (self.is_open(x - gap, y - gap, w + 2 * gap, h + 2 * gap)
                    and not (x < fx + fw and fx < x + w and y < fy + fh and fy < y + h)):
                draw(x, y)
                return

    def spot(self, name, clear, apart=12, where=None):
        """A place for `name` with `clear` cells of floor all round, `apart` from the other spots."""
        for _ in range(400):
            x, y = self.rng.randint(clear, self.w - 1 - clear), self.rng.randint(clear, self.h - 1 - clear)
            if (self.is_open(x - clear, y - clear, 2 * clear + 1, 2 * clear + 1) and (where is None or where(x, y))
                    and self.away_from_spots(x, y, apart)):
                self.spots[name] = (x, y)
                return
        raise Misfit(f"no place for the {name}")

    def trees(self):
        return [(x, y) for grove in self.groves for _, x, y in grove]

    def away_from_spots(self, x, y, apart):
        return all(max(abs(x - sx), abs(y - sy)) >= apart for sx, sy in [*self.spots.values(), *self.trees()])

    def by_a_wall(self, x, y):
        return not self.is_open(x, y - 6, 1, 6) or not self.is_open(x, y + 1, 1, 6)

    def check(self):
        if thin_walls(self.grid, *self.walls):
            raise Misfit("a wall is too thin")
        if narrow_cells([[c in FLOOR for c in row] for row in self.grid]):
            raise Misfit("the floor is too narrow")

    # --- letting passages in ---
    def cell_at(self, side, along, inward):
        """The cell `inward` lines from this side's edge (negative: outside the box)."""
        return {"top": (along, inward), "bottom": (along, self.h - 1 - inward),
                "left": (inward, along), "right": (self.w - 1 - inward, along)}[side]

    def door(self, side, at, width):
        """How many lines a passage has to be dug into the box, `at` cells along this side, before it is
        out on open floor. None: it would not come out clean there."""
        key = (side, at, width)
        if key not in self._doors:
            self._doors[key] = self._find_door(side, at, width)
        return self._doors[key]

    def _find_door(self, side, at, width):
        def cell(x, y):
            return self.grid[y][x] if 0 <= x < self.w and 0 <= y < self.h else "#"

        def line(inward):
            return [cell(*self.cell_at(side, i, inward)) for i in range(at, at + width)]

        depth = 0
        while any(c not in FLOOR for c in line(depth)):
            if depth == self.DEEPEST or any(c not in FLOOR and c != "#" for c in line(depth)):
                return None
            depth += 1
        if any(c not in FLOOR for k in range(depth, depth + self.MOUTH) for c in line(k)):
            return None
        beside = [i + side_of for i in range(self.shoulder) for side_of in (at - self.shoulder, at + width)]
        if any(cell(*self.cell_at(side, i, depth)) not in FLOOR for i in beside):
            return None
        for things, ahead, aside in ((self.spots.values(), 9, 4), (self.trees(), 4, 2)):
            for x, y in things:
                along, inward = (x, y) if side in ("top", "bottom") else (y, x)
                if side in ("bottom", "right"):
                    inward = (self.h if side == "bottom" else self.w) - 1 - inward
                if inward < depth + ahead and at - aside <= along < at + width + aside:
                    return None

        dug = {self.cell_at(side, i, k) for i in range(at, at + width) for k in range(-8, depth)}
        (ax, ay), (bx, by) = (self.cell_at(side, i, k) for i, k in ((at - 9, -8), (at + width + 8, depth + 9)))
        window = [["." if (x, y) in dug else cell(x, y) for x in range(min(ax, bx), max(ax, bx) + 1)]
                  for y in range(min(ay, by), max(ay, by) + 1)]
        return None if thin_walls(window, *self.walls) else depth


def wide(rng):
    return rng.randint(76, 90), rng.randint(43, 50)


def tall(rng):
    return rng.randint(42, 52), rng.randint(62, 76)


def compact(rng):
    return rng.randint(58, 68), rng.randint(46, 54)


# ---------------------------------------------------------------------------
# The Cave: rock on all sides, corners cut at 45 degrees, pillars and rocks
# ---------------------------------------------------------------------------
def cavern(rng, w, h, dents=0.55, cut=(6, 15)):
    p = Piece(rng, w, h)
    carve_cavern(p, 0, 0, w, h, dents, cut)
    return p


def carve_cavern(p, x, y, w, h, dents, cut):
    rng = p.rng
    nw, ne, se, sw = (rng.randint(cut[0], min(cut[1], w // 3, h // 3)) for _ in range(4))
    p.shape([(x + nw, y), (x + w - ne, y), (x + w, y + ne), (x + w, y + h - se),
             (x + w - se, y + h), (x + sw, y + h), (x, y + h - sw), (x, y + nw)])
    for side, first, last in (("top", nw, w - ne), ("bottom", sw, w - se), ("left", nw, h - sw), ("right", ne, h - se)):
        at = first + rng.randint(3, 8)
        while True:
            depth = rng.randint(2, 5)
            length = 2 * depth + rng.randint(4, 14)
            if at + length > last - 3:
                break
            if rng.random() < dents:
                p.dent(side, *{"top": (x + at, y), "bottom": (x + at, y + h - 1),
                               "left": (x, y + at), "right": (x + w - 1, y + at)}[side], length, depth)
            at += length + rng.randint(4, 12)


def pillars(p, count, gap=6):
    for _ in range(count):
        w, h = p.rng.randint(3, 6), p.rng.randint(5, 7)
        p.drop(w, h, gap, lambda x, y: p.solid(x, y, w, h))


def rocks(p, count, w, h, gap=7):
    """w, h: (smallest, biggest)."""
    for _ in range(count):
        rw, rh = p.rng.randint(*w), p.rng.randint(*h)
        p.drop(rw, rh, gap, lambda x, y: p.rock(x, y, rw, rh, 2 if rh > 7 else 1))


def middle_rock(p, w, h):
    rw, rh = p.rng.randint(*w), p.rng.randint(*h)
    p.rock((p.w - rw) // 2 + p.rng.randint(-3, 3), (p.h - rh) // 2 + p.rng.randint(-2, 2), rw, rh, p.rng.randint(2, 3))


def cave_fight(p):
    p.spot("chest", 4, where=p.by_a_wall)
    return p


def cave_hollow(rng):
    """A rock in the middle to run round."""
    p = cavern(rng, *rng.choice((wide, compact))(rng))
    middle_rock(p, (12, 19), (9, 13))
    pillars(p, 6)
    return cave_fight(p)


def cave_forest(rng):
    """Pillars to fight between."""
    p = cavern(rng, *rng.choice((wide, tall))(rng))
    pillars(p, 16)
    return cave_fight(p)


def cave_shaft(rng):
    """Tall, narrower halfway down."""
    p = cavern(rng, *tall(rng))
    rocks(p, 2, (8, 12), (8, 11))
    pillars(p, 4)
    return cave_fight(p)


def cave_lanes(rng):
    """Long rocks lying across it."""
    p = cavern(rng, *wide(rng))
    rocks(p, 3, (20, 30), (6, 8))
    pillars(p, 3)
    return cave_fight(p)


def cave_bend(rng):
    """Two caverns that broke through into each other."""
    w, h = rng.randint(74, 86), rng.randint(62, 72)
    p = Piece(rng, w, h)
    lying, standing = rng.randint(34, 38), rng.randint(38, 44)
    carve_cavern(p, 0, rng.choice((0, h - lying)), w, lying, 0.0, (6, 11))
    carve_cavern(p, rng.choice((0, w - standing)), 0, standing, h, 0.0, (6, 11))
    pillars(p, 9)
    return cave_fight(p)


def cave_start(rng):
    p = cavern(rng, rng.randint(32, 38), rng.randint(20, 25), dents=0.0, cut=(5, 8))
    p.spots = {"entrance": (p.w // 2, -1), "spawn": (p.w // 2, 6)}
    return p


def cave_side_room(rng):
    p = cavern(rng, rng.randint(31, 38), rng.randint(22, 29), dents=0.4, cut=(5, 9))
    p.spots = {"middle": (p.w // 2, p.h // 2)}
    return p


def cave_den(rng):
    p = cavern(rng, rng.randint(78, 86), rng.randint(46, 51), dents=0.35)
    if rng.random() < 0.6:
        middle_rock(p, (15, 20), (10, 14))
    else:
        rocks(p, 2, (9, 13), (9, 12), gap=9)
    pillars(p, 4, gap=8)
    p.spot("miniboss", 7)
    p.spot("chest", 4, where=p.by_a_wall)
    return p


def cave_throne(rng):
    p = cavern(rng, rng.randint(88, 94), rng.randint(50, 54), dents=0.35)
    aside, down = rng.randint(15, 20), rng.randint(10, 13)
    w, h = rng.choice(((6, 8), (8, 9), (5, 7)))
    for x in (aside, p.w - aside - w):
        for y in (down, p.h - down - h) if rng.random() < 0.7 else ((p.h - h) // 2,):
            if p.is_open(x - 5, y - 5, w + 10, h + 10):
                p.rock(x, y, w, h, 1)
    return boss_spots(p)


def boss_spots(p):
    """The way out is in the middle; the boss comes up a little above it (MainArena, 0.4 of the box)."""
    x, y = p.w // 2, p.h // 2 + 1
    if not p.is_open(x - 13, y - 16, 27, 26):
        raise Misfit("the boss has no room")
    p.spots["exit"] = (x, y)
    return p


# ---------------------------------------------------------------------------
# The Catacombs: built, so straight and the same on both sides
# ---------------------------------------------------------------------------
SLAB = 3                    # a free-standing wall is three rows tall: the pack's own piece
ALCOVE = 4


def hall(rng, w, h, corners=0.7):
    """A hall below an alcove for the chest, with its corners walled off."""
    w += w % 2
    p = Piece(rng, w, h + ALCOVE)
    p.fill(0, ALCOVE, w, h)
    niche = rng.choice((12, 16, 20, 24)) if w > 50 else 12
    p.fill((w - niche) // 2, 0, niche, ALCOVE)
    p.spots["chest"] = (w // 2, ALCOVE - 1)
    for y, chance in ((ALCOVE, corners), (None, corners - 0.2)):
        cw, ch = rng.randint(5, 9), rng.randint(4, 8)
        if rng.random() < chance:
            for x in (0, w - cw):
                p.solid(x, y if y is not None else p.h - ch, cw, ch)
    return p


def twice(p, x, y, w, h=SLAB):
    """The same wall on both sides."""
    p.solid(x, y, w, h)
    p.solid(p.w - x - w, y, w, h)


def spread(first, last, size, count):
    """Where to put `count` things of this size so that they share the room between first and last."""
    gap = (last - first - count * size) / (count + 1)
    return [round(first + gap + i * (gap + size)) for i in range(count)]


def crypt_nave(rng):
    """Two aisles of slabs."""
    p = hall(rng, *wide(rng))
    x, w = rng.randint(11, 16), rng.randint(9, 13)
    for y in spread(ALCOVE + 3, p.h - 3, SLAB, rng.choice((2, 3))):
        twice(p, x, y, w)
    return p


def crypt_tomb(rng):
    """A tomb in the middle to run round."""
    p = hall(rng, *rng.choice((wide, compact))(rng))
    w, h = 2 * rng.randint(9, 15), rng.randint(9, 12)
    p.solid((p.w - w) // 2, (p.h + ALCOVE - h) // 2, w, h)
    if p.w > 70:
        x, w = rng.randint(8, 12), rng.randint(7, 9)
        for y in (ALCOVE + 9, p.h - 12):
            twice(p, x, y, w)
    return p


def crypt_colonnade(rng):
    """Rows of short slabs."""
    p = hall(rng, *wide(rng), corners=0.4)
    for y in spread(ALCOVE + 3, p.h - 3, SLAB, 3):
        for x in spread(4, p.w - 4, 6, 5 if p.w < 82 else 6):
            p.solid(x, y, 6, SLAB)
    return p


def crypt_gallery(rng):
    """A long hall; walls reach into it from left and right in turn."""
    p = hall(rng, rng.randint(34, 42), rng.randint(60, 72), corners=0.3)
    count = rng.choice((2, 3, 4))
    left = rng.random() < 0.5
    for y in spread(ALCOVE + 8, p.h - 8, SLAB, count):
        w = p.w // 2 - rng.randint(4, 7)
        p.solid(0 if left else p.w - w, y, w, SLAB)
        left = not left
    return p


def crypt_crossing(rng):
    """Two halls that cross."""
    p = hall(rng, rng.randint(74, 84), rng.randint(56, 64), corners=0.0)
    w, h = round(p.w * rng.uniform(0.2, 0.27)), round((p.h - ALCOVE) * rng.uniform(0.2, 0.27))
    for y in (ALCOVE, p.h - h):
        twice(p, 0, y, w, h)
    if rng.random() < 0.5:
        w, h = 2 * rng.randint(5, 8), rng.randint(7, 9)
        p.solid((p.w - w) // 2, (p.h + ALCOVE - h) // 2, w, h)
    else:
        for y in (p.h // 2 - 8, p.h // 2 + 7):
            twice(p, p.w // 2 - 17, y, 9)
    return p


def crypt_cells(rng):
    """Cells along both long walls."""
    p = hall(rng, rng.randint(74, 86), rng.randint(46, 52), corners=0.0)
    deep = rng.randint(8, 10)
    for x in spread(0, p.w // 2 - 8, 3, 2):
        twice(p, x, ALCOVE, 3, deep)
        twice(p, x, p.h - deep, 3, deep)
    if rng.random() < 0.5:
        p.solid(p.w // 2 - 8, p.h // 2 + 1, 16, SLAB)
    return p


def crypt_start(rng):
    w = 2 * rng.randint(16, 19)
    p = Piece(rng, w, rng.randint(18, 22) + 3)
    p.fill(0, 3, w, p.h - 3)
    p.fill(w // 2 - 7, 0, 14, 3)
    p.spots = {"entrance": (w // 2, -1), "spawn": (w // 2, 6)}
    return p


def crypt_side_room(rng):
    w, h = 2 * rng.randint(12, 22), rng.randint(20, 27)
    p = Piece(rng, w, h)
    p.fill(0, 0, w, h)
    if w > 32:
        cw, ch = rng.randint(4, 7), rng.randint(4, 6)
        for x, y in rng.sample([(0, 0), (w - cw, 0), (0, h - ch), (w - cw, h - ch)], rng.choice((1, 2, 2, 4))):
            p.solid(x, y, cw, ch)
    p.spots = {"middle": (w // 2, h // 2)}
    return p


def crypt_ossuary(rng):
    p = hall(rng, rng.randint(80, 86), rng.randint(44, 48))
    if rng.random() < 0.6:                          # the tomb
        w, h = 2 * rng.randint(13, 16), rng.randint(9, 11)
        p.solid((p.w - w) // 2, (p.h + ALCOVE - h) // 2 - 1, w, h)
        for y in (ALCOVE + 9, p.h - 11):
            twice(p, rng.randint(8, 13), y, 8)
    else:                                           # four long slabs round an open floor
        for y in (ALCOVE + 11, p.h - 14):
            twice(p, rng.randint(12, 16), y, 12)
    p.spots["miniboss"] = (p.w // 2, p.h - 9)
    return p


def crypt_portal_hall(rng):
    p = hall(rng, rng.randint(90, 94), rng.randint(46, 50), corners=0.9)
    del p.spots["chest"]                            # nobody needs one after the boss
    if rng.random() < 0.75:
        x, w = rng.randint(12, 17), rng.randint(7, 10)
        for y in (ALCOVE + 10, p.h - 13):
            twice(p, x, y, w)
    else:
        twice(p, 17, p.h // 2, 10)
    return boss_spots(p)


# ---------------------------------------------------------------------------
# The Nightmare Realm: islands in the void, with ruined brick, slabs of rock and trees
# ---------------------------------------------------------------------------
BRICK, ROCK_SLAB = "H", "P"

TREES = {    # Props.png: x, y in px, size in cells; the other colors are the same trees further on
    "twisted": ((128, 8, 4, 7), (160, 32, 4, 4), (200, 40, 2, 3)),          # full grown, young, a shoot
    "forked": ((120, 88, 6, 5), (192, 104, 1, 3), (168, 112, 2, 2)),
    "barred": ((120, 144, 5, 5), (160, 160, 3, 3), (192, 168, 1, 2)),
}
TREE_COLORS = [(0, 0), (0, 208), (0, 424), (608, 0), (608, 208), (608, 424)]   # green teal blue pink gold red


def island(rng, w, h):
    p = Piece(rng, w, h)
    raise_land(p, 0, 0, w, h)
    p.smooth()
    return p


def raise_land(p, x, y, w, h):
    rng, amp = p.rng, p.rng.uniform(0.04, 0.08)
    p.blob(x + w / 2, y + h / 2, (w / 2 - 1) / (1 + amp), (h / 2 - 1) / (1 + amp), rng.uniform(0, 2 * math.pi), amp,
           rng.choice((5, 7, 9)), rng.uniform(2.7, 3.6))


def holes(p, count, rx, ry, gap=8):
    """rx, ry: (smallest, biggest) half width and half height."""
    for _ in range(count):
        x_r, y_r = p.rng.uniform(*rx), p.rng.uniform(*ry)
        w, h = math.ceil(2 * x_r * 1.12), math.ceil(2 * y_r * 1.12)
        p.drop(w, h, gap, lambda x, y: hole(p, x + w / 2, y + h / 2, x_r, y_r))


def hole(p, x, y, rx, ry):
    p.blob(x, y, rx, ry, p.rng.uniform(0, 2 * math.pi), 0.12, p.rng.choice((3, 5)), ch="#")
    p.smooth()


def bricks(p, lying, standing, gap=5):
    """Pieces of wall. Seen from the south one that lies across is three rows tall."""
    for _ in range(lying):
        w = p.rng.randint(11, 17)
        p.drop(w, 3, gap, lambda x, y: p.fill(x, y, w, 3, BRICK))
    for _ in range(standing):
        h = p.rng.randint(9, 12)
        p.drop(1, h, gap, lambda x, y: p.fill(x, y, 1, h, BRICK))


def slabs(p, count, gap=5):
    for _ in range(count):
        w, h = p.rng.randint(7, 10), p.rng.randint(5, 6)
        p.drop(w, h, gap, lambda x, y: p.fill(x, y, w, h, ROCK_SLAB))


def groves(p, count):
    """A few trees together: one grown, younger ones around it. room_layouts.py gives them their kind
    and color, so that every island has its own to know it by."""
    for _ in range(count):
        for _ in range(60):
            x, y = p.rng.randint(4, p.w - 5), p.rng.randint(7, p.h - 3)
            if p.is_open(x - 3, y - 6, 7, 8) and p.away_from_spots(x, y, 9):
                young = [(size, x + dx, y + dy) for size, dx, dy in
                         ((1, p.rng.choice((-6, 6)), p.rng.randint(0, 2)), (2, p.rng.choice((-4, 4)), p.rng.randint(1, 3)))
                         if p.rng.random() < 0.7 and p.is_open(x + dx - 2, y + dy - 3, 5, 4)]
                p.groves.append([(0, x, y)] + young)
                break


def nm_fight(p):
    p.spot("chest", 4)
    groves(p, 3)
    return p


def nm_causeway(rng):
    p = island(rng, *wide(rng))
    holes(p, 2, (7, 9), (5, 7))
    bricks(p, 1, rng.choice((0, 1)))
    slabs(p, 1)
    return nm_fight(p)


def nm_ring(rng):
    """A ring round one big hole."""
    p = island(rng, *rng.choice((tall, compact, wide))(rng))
    hole(p, p.w / 2, p.h / 2, p.w * rng.uniform(0.19, 0.24), p.h * rng.uniform(0.18, 0.24))
    bricks(p, 1, 1)
    slabs(p, 1)
    return nm_fight(p)


def nm_broken(rng):
    """Two islands that still hold together."""
    lying = rng.random() < 0.5
    w, h = (rng.randint(80, 90), rng.randint(40, 46)) if lying else (rng.randint(44, 50), rng.randint(68, 76))
    p = Piece(rng, w, h)
    if lying:
        cut = w // 2 + rng.randint(-4, 4)
        raise_land(p, 0, rng.choice((0, 4)), cut + 2, h - 4)
        raise_land(p, cut - 2, rng.choice((0, 4)), w - cut + 2, h - 4)
        p.fill(cut - 9, h // 2 - rng.randint(8, 10), 18, 18)
    else:
        cut = h // 2 + rng.randint(-4, 4)
        raise_land(p, rng.choice((0, 4)), 0, w - 4, cut + 2)
        raise_land(p, rng.choice((0, 4)), cut - 2, w - 4, h - cut + 2)
        p.fill(w // 2 - rng.randint(8, 10), cut - 7, 18, 14)
    p.smooth()
    holes(p, 1, (6, 7), (5, 6))
    bricks(p, 1, 1)
    slabs(p, 1)
    return nm_fight(p)


def nm_ruin(rng):
    """What is left of a house, with the chest inside it."""
    p = island(rng, *wide(rng))
    w, h = 2 * rng.randint(17, 20), rng.randint(20, 23)
    x, y = (p.w - w) // 2 + rng.randint(-4, 4), (p.h - h) // 2
    if not p.is_open(x - 4, y - 4, w + 8, h + 8):
        raise Misfit("the ruin hangs over the edge")
    gap = rng.randint(10, 12)
    p.fill(x, y, w, 3, BRICK)                                   # back wall
    p.fill(x, y, 1, h - rng.randint(4, 8), BRICK)
    p.fill(x + w - 1, y, 1, h - rng.randint(4, 8), BRICK)
    for bx, bw in ((x, (w - gap) // 2), (x + (w + gap) // 2, (w - gap) // 2)):
        if rng.random() < 0.6:
            p.fill(bx + 3 if bx == x else bx, y + h - 3, bw - 3, 3, BRICK)     # front wall, broken
    p.spots["chest"] = (x + w // 2, y + 8)
    slabs(p, 2)
    groves(p, 3)
    return p


def nm_shelves(rng):
    """Slabs of rock, no holes."""
    p = island(rng, *rng.choice((wide, compact, tall))(rng))
    slabs(p, 6, gap=6)
    bricks(p, 1, 0)
    return nm_fight(p)


def nm_start(rng):
    """A ruin with a door at the upper end of a small island; it stands out over the void."""
    ruin = 2 * rng.randint(13, 16)
    p = Piece(rng, ruin + 14, 31)
    middle = p.w // 2
    raise_land(p, 0, 3, p.w, 28)
    p.fill(0, 0, p.w, 13, "#")
    p.fill(middle - ruin // 2, 2, ruin, 12)
    p.fill(middle - ruin // 2, 2, ruin, 3, BRICK)
    p.fill(middle - ruin // 2, 2, 1, 11, BRICK)
    p.fill(middle + ruin // 2 - 1, 2, 1, 11, BRICK)
    p.smooth()
    p.spots = {"entrance": (middle, 4), "spawn": (middle, 14)}
    groves(p, 1)
    return p


def nm_side_room(rng):
    p = island(rng, rng.randint(36, 44), rng.randint(23, 27))
    p.spots = {"middle": (p.w // 2, p.h // 2)}
    groves(p, 2)
    return p


def nm_colossus(rng):
    p = island(rng, rng.randint(84, 90), rng.randint(47, 50))
    if rng.random() < 0.6:
        hole(p, p.w / 2 + rng.randint(-5, 5), p.h / 2, rng.uniform(9, 11), rng.uniform(6, 7))
    else:
        holes(p, 2, (5, 6), (4, 5), gap=10)
    bricks(p, 1, 1, gap=6)
    slabs(p, 2, gap=6)
    p.spot("miniboss", 6)
    return nm_fight(p)


def nm_throne(rng):
    p = island(rng, rng.randint(92, 96), rng.randint(52, 55))
    p.kept_free = (p.w // 2 - 14, p.h // 2 - 16, 29, 28)
    holes(p, 2, (4.5, 6), (4, 5), gap=6)
    slabs(p, 2)
    bricks(p, rng.choice((0, 1)), 1)
    boss_spots(p)
    groves(p, 4)
    return p


# ---------------------------------------------------------------------------
# The Threshold: islands of three realities, torn open by rifts
# ---------------------------------------------------------------------------
CROSS, WINDOW, SPARK = 15, 11, 7        # a hole has exactly the size of the rift that shows through it
BLUE, RED = "B", "R"


def tear(p, size, x, y):
    if size == CROSS:
        p.fill(x + 5, y, 5, 15, "#")
        p.fill(x, y + 5, 15, 5, "#")
    else:
        p.fill(x, y, size, size, "#")


def tears(p, *spots, gap=6):
    """spots = (size, x, y): how far the middle is across and down the island, 0 to 1."""
    for size, x, y in spots:
        x, y = round(p.w * x - size / 2), round(p.h * y - size / 2)
        if not all(p.is_open(x - i, y - j, size + 2 * i, size + 2 * j) for i, j in ((gap, 0), (0, gap), (gap - 2, gap - 2))):
            raise Misfit("a rift would cut the island up")
        tear(p, size, x, y)


def warp_fight(p):
    p.spot("chest", 4)
    return p


def warp_gate(rng):
    """One big rift, four small ones round it."""
    p = island(rng, rng.randint(84, 92), rng.randint(54, 58))
    across, down = rng.uniform(0.21, 0.25), rng.uniform(0.27, 0.3)
    tears(p, (CROSS, 0.5, 0.5), *((SPARK, x, y) for x in (across, 1 - across) for y in (down, 1 - down)))
    return warp_fight(p)


def warp_pair(rng):
    """Two big rifts, one above the other or side by side."""
    lying = rng.random() < 0.4
    p = island(rng, *((rng.randint(76, 86), rng.randint(44, 48)) if lying else (rng.randint(44, 50), rng.randint(68, 74))))
    sizes = [CROSS, WINDOW]
    rng.shuffle(sizes)
    a, b = rng.uniform(0.27, 0.31), rng.uniform(0.69, 0.73)
    tears(p, *((size, at, 0.5) if lying else (size, 0.5, at) for size, at in zip(sizes, (a, b))))
    return warp_fight(p)


def warp_windows(rng):
    """Three windows in a line."""
    lying = rng.random() < 0.5
    p = island(rng, *((rng.randint(84, 92), rng.randint(43, 47)) if lying else (rng.randint(42, 46), rng.randint(74, 78))))
    tears(p, *((WINDOW, at, 0.5) if lying else (WINDOW, 0.5, at) for at in (0.23, 0.5, 0.77)))
    return warp_fight(p)


def warp_sparks(rng):
    """Small rifts all over the place."""
    p = island(rng, *rng.choice((wide, compact, tall))(rng))
    torn = []
    for _ in range(7):
        p.drop(SPARK, SPARK, 6, lambda x, y: torn.append(tear(p, SPARK, x, y)))
    if len(torn) < 4:
        raise Misfit("too few rifts")
    return warp_fight(p)


def warp_broken(rng):
    """Two islands that still hold together, a window in each."""
    p = Piece(rng, rng.randint(82, 90), rng.randint(50, 58))
    half = p.w // 2
    high, low = 0, p.h - 40
    left, right = rng.sample((high, low), 2)
    raise_land(p, 0, left, half + 3, 40)
    raise_land(p, half - 3, right, p.w - half + 3, 40)
    p.fill(half - 9, p.h // 2 - 9, 18, 18)
    p.smooth()
    for x, y in ((half // 2, left + 20), (half + (p.w - half) // 2, right + 20)):
        tears(p, (WINDOW, x / p.w, y / p.h))
    return warp_fight(p)


def warp_start(rng):
    """The rift the player steps out of hangs over its flat upper edge."""
    p = Piece(rng, rng.randint(38, 42), 28)
    middle = p.w // 2
    raise_land(p, 0, 1, p.w, 27)
    p.fill(0, 0, p.w, 1, "#")
    p.fill(middle - 7, 1, 15, 9)
    p.smooth()
    p.headroom = 11
    p.spots = {"entrance": (middle, 0), "spawn": (middle, 12)}
    return p


def warp_side_room(rng):
    p = island(rng, rng.randint(37, 42), rng.randint(25, 29))
    p.spots = {"middle": (p.w // 2, p.h // 2)}
    return p


def warp_warden(rng):
    p = island(rng, rng.randint(88, 94), rng.randint(50, 54))
    if rng.random() < 0.6:
        across = rng.uniform(0.29, 0.33)
        tears(p, (WINDOW, across, 0.5), (WINDOW, 1 - across, 0.5))
    else:
        tears(p, (CROSS, 0.5, 0.5))
    p.spot("miniboss", 6)
    return warp_fight(p)


def warp_heart(rng):
    p = island(rng, rng.randint(92, 96), rng.randint(55, 58))
    across, down = rng.uniform(0.2, 0.24), rng.uniform(0.28, 0.31)
    if rng.random() < 0.7:
        tears(p, *((SPARK, x, y) for x in (across, 1 - across) for y in (down, 1 - down)))
    else:
        tears(p, (WINDOW, 0.2, 0.5), (WINDOW, 0.8, 0.5))
    return boss_spots(p)


BIOMES = {
    "caves": {
        "start": cave_start, "side_room": cave_side_room, "miniboss": cave_den, "boss": cave_throne,
        "fights": (cave_hollow, cave_forest, cave_shaft, cave_lanes, cave_bend),
    },
    "crypt": {
        "start": crypt_start, "side_room": crypt_side_room, "miniboss": crypt_ossuary, "boss": crypt_portal_hall,
        "fights": (crypt_nave, crypt_tomb, crypt_colonnade, crypt_gallery, crypt_crossing, crypt_cells),
    },
    "nmrealm": {
        "start": nm_start, "side_room": nm_side_room, "miniboss": nm_colossus, "boss": nm_throne,
        "fights": (nm_causeway, nm_ring, nm_broken, nm_ruin, nm_shelves),
    },
    "warp": {
        "start": warp_start, "side_room": warp_side_room, "miniboss": warp_warden, "boss": warp_heart,
        "fights": (warp_gate, warp_pair, warp_windows, warp_sparks, warp_broken),
    },
}
