"""Lay out the maps of rooms the game picks from: every run gets another one (LevelData "room_map").

    python tools/room_layouts.py caves                 lay out, check, draw and store the biome's maps
    python tools/room_layouts.py all
    python tools/room_layouts.py caves --look 1 17 23  a picture of these maps, nothing is stored

Number 1 is the map laid out by hand (blocks/<biome>/Map_*.block); the numbers are those of the
Training Room's LAYOUT row and of the run reports. The others come out of this script. The same number
gives the same map until this file, room_pieces.py or a painter changes.

A map is a plan (which rooms there are and what leads where), a room for every part of it
(room_pieces.py), places for them, and passages between them. It has to pass the checks every room map
passes (block_compiler.validate_rooms: everything can be reached, every gate opens) and is drawn by the
same painters. A try that does not come out is thrown away, so what is stored can be played to its end.

Stored per biome in assets/Maps/RoomLayouts/<biome>.json, one map to a line, as the level an .ldtkl
would hold but with its tiles packed: some 30 KB instead of 4.5 MB. LdtkLoader reads both.
"""
import argparse
import array
import base64
import functools
import glob
import itertools
import json
import multiprocessing
import os
import random
import tempfile
import time
import zlib

from PIL import Image

import block_compiler as bc
import room_pieces
from room_pieces import SIDES, Misfit
from room_sketch import ROOT, RoomSketch

STORE = os.path.join(ROOT, "assets", "Maps", "RoomLayouts")

# What leads where. Every way out of a fight is shut until it is won (a gate), so a plan is also the
# order of a run. The vault hangs off one of the fights where the plan does not name it.
START = [("start", "fight1")]
END = [("merchant", "miniboss"), ("miniboss", "boss")]
PLANS = {
    # one fight after the other
    "line": START + [("fight1", "fight2"), ("fight2", "fight3"), ("fight3", "merchant")] + END,
    # the last fight can be left out
    "skip": START + [("fight1", "fight2"), ("fight2", "fight3"), ("fight2", "merchant"), ("fight3", "miniboss")] + END,
    # a choice of two fights, the merchant behind both
    "choice": START + [("fight1", "fight2"), ("fight1", "fight3"), ("fight2", "merchant"), ("fight3", "merchant")] + END,
    # one road leads past the merchant, the other one past the treasure
    "roads": START + [("fight1", "fight2"), ("fight1", "fight3"), ("fight2", "merchant"), ("fight3", "vault"),
                      ("vault", "miniboss")] + END,
    # the short road leads straight to the miniboss, the long one past the merchant
    "detour": START + [("fight1", "fight2"), ("fight1", "fight3"), ("fight2", "miniboss"), ("fight3", "merchant")] + END,
}
KINDS = {"fight1": "Maze", "fight2": "Maze", "fight3": "Maze", "miniboss": "PreBoss", "boss": "Boss"}   # else Safe

BIOMES = {
    # width: of a passage. shoulder: floor on both sides of where it comes into a room (straight walls
    # look wrong with a step of one cell in them). gap: cells between things that are not joined. cut: how
    # much of a bend's corner is cut off. margin: round the map. plans: how often each comes up; the first
    # biome is easy to read.
    "caves": {"width": 8, "gap": 6, "cut": 3, "margin": 9, "seed": 1000,
              "plans": {"line": 5, "skip": 3, "choice": 2, "detour": 1}},
    "crypt": {"width": 8, "gap": 5, "cut": 0, "margin": 9, "seed": 2000, "shoulder": 3,
              "plans": {"line": 2, "skip": 2, "choice": 2, "roads": 2, "detour": 2}},
    "nmrealm": {"width": 9, "gap": 6, "cut": 3, "margin": 12, "seed": 3000,
                "plans": {"line": 2, "skip": 2, "choice": 2, "roads": 2, "detour": 2}},
    "warp": {"width": 9, "gap": 6, "cut": 3, "margin": 12, "seed": 4000, "header": {"ground": 0.22, "rifts": 16},
             "plans": {"line": 2, "skip": 2, "choice": 2, "roads": 2, "detour": 2}},
}
MAX_CELLS = 60_000          # of the whole map; the ones laid out by hand have 43,000 to 52,000
MAX_SIDE = 290
GATE_AT = 5                 # cells from the room's box to the middle of its gate (three deep)
GATE_RUN = 9                # straight passage a gate needs before the first bend

OUT = {"top": (0, -1), "bottom": (0, 1), "left": (-1, 0), "right": (1, 0)}
FACING = {"top": "bottom", "bottom": "top", "left": "right", "right": "left"}


def overlap(a, b, gap=0):
    return (a[0] < b[0] + b[2] + gap and b[0] < a[0] + a[2] + gap
            and a[1] < b[1] + b[3] + gap and b[1] < a[1] + a[3] + gap)


def hull(rects):
    x, y = min(r[0] for r in rects), min(r[1] for r in rects)
    return x, y, max(r[0] + r[2] for r in rects) - x, max(r[1] + r[3] for r in rects) - y


class Passage:
    """From the door of one room to the door of another: squares as wide as the passage at both ends and
    in the bends, straight stretches between them."""
    def __init__(self, a, b, doors, squares, width):
        self.a, self.b, self.doors, self.squares, self.width = a, b, doors, squares, width
        self.rects = [hull([(*p, width, width), (*q, width, width)]) for p, q in zip(squares, squares[1:])]
        self.length = sum(abs(p[0] - q[0]) + abs(p[1] - q[1]) for p, q in zip(squares, squares[1:]))


class Layout:
    def __init__(self, style, rng):
        self.style, self.rng, self.how = style, rng, BIOMES[style]
        self.plan_name = rng.choices(list(self.how["plans"]), self.how["plans"].values())[0]
        self.plan = list(PLANS[self.plan_name])
        self.altar = rng.choice(("fight2", "fight3"))
        if not any("vault" in way for way in self.plan):
            self.plan.append((rng.choice([f for f in ("fight1", "fight2", "fight3") if f != self.altar]), "vault"))
        self.names = list(dict.fromkeys(name for way in self.plan for name in way))
        self.names.sort(key=self._step)
        self.pieces = self._make_pieces()
        self.at = {}                # room -> top left corner of its box
        self.passages = []

    def _step(self, name):
        """How many rooms lie before this one on the longest way to it: parents are placed first."""
        return max((1 + self._step(a) for a, b in self.plan if b == name), default=0)

    # --- the rooms ---
    def _make_pieces(self):
        rng, makers = self.rng, room_pieces.BIOMES[self.style]
        fights = dict(zip(("fight1", "fight2", "fight3"), rng.sample(makers["fights"], 3)))
        pieces = {}
        for name in self.names:
            make = fights.get(name) or makers.get(name) or makers["side_room"]
            piece = pieces[name] = make(rng)
            if name == self.altar:
                piece.spot("altar", 5, apart=14)
            piece.walls, piece.shoulder = bc.STYLES[self.style]["room_wall"], self.how.get("shoulder", 0)
            piece.check()
        self.fights = {name: make.__name__ for name, make in fights.items()}
        return pieces

    def box(self, name):
        (x, y), piece = self.at[name], self.pieces[name]
        return x, y - piece.headroom, piece.w, piece.h + piece.headroom

    # --- where they go ---
    def place(self):
        self.at["start"] = (0, 0)
        for name in self.names[1:]:
            parents = [a for a, b in self.plan if b == name]
            taken = [self.box(other) for other in self.at] + [rect for way in self.passages for rect in way.rects]
            places = []
            for _ in range(300):
                self.at[name] = self._beside(self.rng.choice(parents), name)
                box = self.box(name)
                if any(overlap(box, rect, self.how["gap"]) for rect in taken):
                    continue
                w, h = (side + 2 * self.how["margin"] for side in hull(taken + [box])[2:])
                if w * h <= MAX_CELLS and max(w, h) <= MAX_SIDE:
                    places.append((w * h + self.rng.uniform(0, 0.15) * MAX_CELLS, self.at[name]))
            for _, self.at[name] in sorted(places)[:40]:        # the smaller the map stays, the better
                ways = self._join(parents, name)
                if ways:
                    self.passages += ways
                    break
            else:
                raise Misfit(f"no place for the {name}")

    def _beside(self, anchor, name):
        """Across a passage from the anchor, mostly face to face with it, sometimes past its corner."""
        rng, piece = self.rng, self.pieces[name]
        x, y, w, h = self.box(anchor)
        far, past = rng.randint(12, 22), 34 if rng.random() < 0.35 else -16
        side = rng.choice(SIDES)
        if side in ("left", "right"):
            return (x + w + far if side == "right" else x - piece.w - far), rng.randint(y - piece.h - past, y + h + past)
        return rng.randint(x - piece.w - past, x + w + past), (y + h + far if side == "bottom" else y - piece.h - far)

    # --- the passages ---
    def _join(self, parents, name):
        ways = []
        for parent in parents:
            way = self._dig(parent, name, ways)
            if way is None:
                return None
            ways.append(way)
        return ways

    def _dig(self, a, b, beside):
        """A straight passage if there is one, else the best out of a handful with bends, else None."""
        width, gap = self.how["width"], self.how["gap"]
        gated = a in KINDS
        first = GATE_RUN if gated else gap
        taken = [self.box(name) for name in self.at if name not in (a, b)]
        taken += [rect for way in self.passages + beside for rect in way.rects]
        best, best_cost = None, 1e9
        for doors, squares in itertools.islice(self._routes(a, b), 80):
            legs = list(zip(squares, squares[1:]))
            if best and len(best.squares) == 2 and len(legs) > 1:
                break
            if len(legs) == 1:
                run = self._ahead(*legs[0], doors[0][0]) + width
                if run < (12 if gated else 10):
                    continue
            elif (self._ahead(*legs[0], doors[0][0]) < first or -self._ahead(*legs[-1], doors[1][0]) < gap):
                continue
            way = Passage(a, b, doors, squares, width)
            cost = way.length + 14 * (len(legs) - 1) + self.rng.uniform(0, 12)
            if cost >= best_cost or way.length > 90:
                continue
            if any(overlap(rect, self.box(own)) for rect in way.rects for own in (a, b)):
                continue
            if any(overlap(rect, other, gap) for rect in way.rects for other in taken):
                continue
            if self.pieces[a].door(*doors[0], width) is None or self.pieces[b].door(*doors[1], width) is None:
                continue
            best, best_cost = way, cost
        return best

    @staticmethod
    def _ahead(p, q, side):
        """How far q lies from p, straight out of this side."""
        return (q[0] - p[0]) * OUT[side][0] + (q[1] - p[1]) * OUT[side][1]

    def _routes(self, a, b):
        """Ways to get from a to b: ((side, along), (side, along)), [squares]. Straight ones first."""
        rng, width = self.rng, self.how["width"]
        (ax, ay), (bx, by) = self.at[a], self.at[b]
        pa, pb = self.pieces[a], self.pieces[b]

        def mouth(name, side, along):
            """The passage's first square outside this door."""
            (x, y), piece = self.at[name], self.pieces[name]
            return {"top": (x + along, y - width), "bottom": (x + along, y + piece.h),
                    "left": (x - width, y + along), "right": (x + piece.w, y + along)}[side]

        def sides_of(name):
            return [s for s in SIDES if not (name == "start" and s == "top")]

        def any_along(piece, side):
            return rng.randint(1, (piece.w if side in ("top", "bottom") else piece.h) - width - 1)

        for side in sides_of(a):
            if side in ("left", "right"):
                low, high = max(ay, by) + 1, min(ay + pa.h, by + pb.h) - width - 1
                spots = [((side, t - ay), (FACING[side], t - by)) for t in range(low, high + 1)]
            else:
                low, high = max(ax, bx) + 1, min(ax + pa.w, bx + pb.w) - width - 1
                spots = [((side, t - ax), (FACING[side], t - bx)) for t in range(low, high + 1)]
            for doors in rng.sample(spots, min(len(spots), 12)):
                p, q = mouth(a, *doors[0]), mouth(b, *doors[1])
                if self._ahead(p, q, side) > 0:
                    yield doors, [p, q]
        while True:
            sa, sb = rng.choice(sides_of(a)), rng.choice(SIDES)
            if sa == sb:
                continue
            doors = (sa, any_along(pa, sa)), (sb, any_along(pb, sb))
            p, q = mouth(a, *doors[0]), mouth(b, *doors[1])
            level = sa in ("left", "right")
            if sb != FACING[sa]:
                yield doors, [p, (q[0], p[1]) if level else (p[0], q[1]), q]
                continue
            axis = 0 if level else 1
            if abs(p[axis] - q[axis]) < 2 * self.how["gap"] or abs(p[1 - axis] - q[1 - axis]) < width + self.how["gap"]:
                yield doors, [p, p, q]      # no room for a double bend: _dig turns it down
                continue
            turn = rng.randint(min(p[axis], q[axis]) + self.how["gap"], max(p[axis], q[axis]) - self.how["gap"])
            yield doors, [p, (turn, p[1]) if level else (p[0], turn), (turn, q[1]) if level else (q[0], turn), q]

    # --- the finished sketch ---
    def sketch(self, seed):
        how, width = self.how, self.how["width"]
        x0, y0, w, h = hull([self.box(name) for name in self.at] + [r for way in self.passages for r in way.rects])
        x0, y0 = x0 - how["margin"], y0 - how["margin"]
        m = RoomSketch(f"Rooms_{self.style}_{seed}", self.style, w + 2 * how["margin"], h + 2 * how["margin"], seed,
                       density="normal", **how.get("header", {}))
        self.at = {name: (x - x0, y - y0) for name, (x, y) in self.at.items()}

        for name, (x, y) in self.at.items():
            piece = self.pieces[name]
            for row, cells in enumerate(piece.grid):
                m.grid[y + row][x:x + piece.w] = cells
            m.room(name, KINDS.get(name, "Safe"), x, y, piece.w, piece.h)
        if self.style == "warp":            # the two later fights are where another reality shows through
            for name, ground in zip(("fight2", "fight3"), self.rng.sample("BR", 2)):
                (x, y), piece = self.at[name], self.pieces[name]
                for row in m.grid[y:y + piece.h]:
                    row[x:x + piece.w] = [ground if c == "." else c for c in row[x:x + piece.w]]

        for way in self.passages:
            squares = [(x - x0, y - y0) for x, y in way.squares]
            for x, y, w, h in way.rects:
                m.fill(x - x0, y - y0, w, h)
            for name, (side, along) in zip((way.a, way.b), way.doors):
                piece, (x, y) = self.pieces[name], self.at[name]
                for inward in range(piece.door(side, along, width)):
                    for i in range(along, along + width):
                        cx, cy = piece.cell_at(side, i, inward)
                        if m.grid[y + cy][x + cx] == "#":
                            m.grid[y + cy][x + cx] = "."
            for before, bend, after in zip(squares, squares[1:], squares[2:]):
                self._round_off(m, before, bend, after)
            if way.a in KINDS:
                dx, dy = OUT[way.doors[0][0]]
                x, y = squares[0]
                m.gate(way.a, *{(1, 0): (x + GATE_AT, y + width // 2), (-1, 0): (x + width - 1 - GATE_AT, y + width // 2),
                                (0, 1): (x + width // 2, y + GATE_AT),
                                (0, -1): (x + width // 2, y + width - 1 - GATE_AT)}[dx, dy])
        if self.style in ("nmrealm", "warp"):
            m.smooth()
        self._furnish(m)
        spots = {f"{name}.{what}": (self.at[name][0] + x, self.at[name][1] + y)
                 for name, piece in self.pieces.items() for what, (x, y) in piece.spots.items()}
        return bc.parse_text(m.text(spots["start.spawn"], spots["boss.exit"]), m.name)

    def _round_off(self, m, before, bend, after):
        cut, width = self.how["cut"], self.how["width"]
        into = [(b > a) - (b < a) for a, b in zip(before, bend)]
        out = [(b > a) - (b < a) for a, b in zip(bend, after)]
        sx, sy = into[0] or -out[0], into[1] or -out[1]             # towards the outer corner
        for i in range(cut):
            for j in range(cut - i):
                m.grid[bend[1] + (width - 1 - j if sy > 0 else j)][bend[0] + (width - 1 - i if sx > 0 else i)] = "#"
                m.grid[bend[1] + (-1 - j if sy > 0 else width + j)][bend[0] + (-1 - i if sx > 0 else width + i)] = "."

    def _furnish(self, m):
        looks = self.rng.sample(list(itertools.product(room_pieces.TREES, room_pieces.TREE_COLORS)), len(self.at))
        for (name, (x, y)), (tree, (cx, cy)) in zip(self.at.items(), looks):
            piece = self.pieces[name]
            for what, (sx, sy) in piece.spots.items():
                here = (x + sx, y + sy)
                if what == "chest":
                    m.chest(name, *here)
                elif what in ("altar", "miniboss"):
                    m.marker(what, *here, what)
                elif what == "entrance":
                    m.marker(what, *here, tag="Cinematic")
                elif what == "middle":
                    m.marker(name, *here, **({"tag": "LootSpawn"} if name == "vault" else {"payload": name}))
            for size, tx, ty in (one for grove in piece.groves for one in grove):
                px, py, tw, th = room_pieces.TREES[tree][size]
                m.decal("Ethereal_Props", (px + cx, py + cy, tw, th), x + tx, y + ty)


def lay_out(style, seed):
    """The sketch of this seed's map, and why the tries before it were thrown away."""
    rng, failed = random.Random(seed), []
    while True:
        try:
            layout = Layout(style, rng)
            layout.place()
            sk = layout.sketch(seed)
        except Misfit as e:
            failed.append(str(e))
            continue
        errors, _ = bc.validate(sk)
        if not errors:
            return sk, failed
        failed.append("CHECK: " + errors[0])


# ---------------------------------------------------------------------------
# Drawing and storing
# ---------------------------------------------------------------------------
@functools.cache
def project_defs():
    with open(bc.PROJECT_PATH, encoding="utf-8") as f:
        return bc.ProjectDefs(json.load(f))


def make(style, number):
    """Map `number` of a biome as an .ldtkl would hold it."""
    if number == 1:
        sk = bc.parse_sketch(glob.glob(os.path.join(ROOT, "blocks", style, "Map_*.block"))[0])
        errors, _ = bc.validate(sk)
        if errors:
            raise SystemExit(f"{sk.name}: {errors[0]}")
    else:
        sk, _ = lay_out(style, BIOMES[style]["seed"] + number)
    painter, intgrids, autotiles, _ = bc.draw_sketch(sk, project_defs())
    return bc.build_level(sk, project_defs(), painter, intgrids, autotiles, 0, 0, 0)


def squeeze(raw):
    return [len(raw), base64.b64encode(zlib.compress(raw, 9)).decode()]


def pack(level):
    """The parts of a level the game reads (LdtkLoader), with tiles and cells packed."""
    layers = []
    for li in level["layerInstances"]:
        slim = {k: li[k] for k in ("__identifier", "__type", "__cWid", "__cHei", "__gridSize", "__tilesetDefUid")}
        given = len(slim)
        tiles = {}                  # one to a cell, the last one wins, like TileMapLayer.set_cell
        for t in li["autoLayerTiles"] + li["gridTiles"]:
            size = project_defs().tilesets_by_uid[li["__tilesetDefUid"]]["tileGridSize"]
            tiles[t["px"][1] // size, t["px"][0] // size] = (t["src"][0] // size, t["src"][1] // size)
        if tiles:
            cells = sorted(tiles)
            columns = ([x for _, x in cells], [y for y, _ in cells], [tiles[c][0] for c in cells], [tiles[c][1] for c in cells])
            slim["packedTiles"] = squeeze(array.array("i", itertools.chain(*columns)).tobytes())
        if li["__identifier"] == "Collision":
            slim["packedCells"] = squeeze(bytes(li["intGridCsv"]))
        if li["entityInstances"]:
            slim["entityInstances"] = [
                {**{k: e[k] for k in ("__identifier", "defUid", "__grid", "px", "width", "height")}, "fieldInstances": slim_fields(e)}
                for e in li["entityInstances"]]
        if len(slim) > given:
            layers.append(slim)
    return {"identifier": level["identifier"], "pxWid": level["pxWid"], "pxHei": level["pxHei"],
            "fieldInstances": slim_fields(level), "layerInstances": layers}


def slim_fields(owner):
    return [{k: f[k] for k in ("__identifier", "__value")} for f in owner["fieldInstances"]]


def packed_line(style, number):
    return json.dumps(pack(make(style, number)), separators=(",", ":"))


def store(style, count, workers):
    os.makedirs(STORE, exist_ok=True)
    path = os.path.join(STORE, style + ".json")
    lines = workers.map(functools.partial(packed_line, style), range(1, count + 1), chunksize=1)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write('{"layouts": [\n' + ",\n".join(lines) + "\n]}\n")
    return path


def look(style, numbers):
    """The maps side by side in one picture; it goes to the temp folder."""
    pictures = []
    for number in numbers:
        path = os.path.join(tempfile.gettempdir(), f"room_layout_{style}_{number}.png")
        bc.render_preview(make(style, number), project_defs(), path, scale=1, backdrop=(0, 0, 0, 255))
        with Image.open(path) as picture:
            pictures.append(picture.convert("RGB"))
    sheet = Image.new("RGB", (sum(p.width + 16 for p in pictures), max(p.height for p in pictures)), (60, 60, 72))
    x = 0
    for picture in pictures:
        sheet.paste(picture, (x, 0))
        x += picture.width + 16
    path = os.path.join(tempfile.gettempdir(), f"room_layouts_{style}.png")
    sheet.save(path)
    return path


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("style", choices=[*BIOMES, "all"])
    ap.add_argument("--count", type=int, default=60, help="how many maps to store per biome (60)")
    ap.add_argument("--look", type=int, nargs="+", metavar="N", help="draw these maps into one picture instead")
    args = ap.parse_args()
    styles = list(BIOMES) if args.style == "all" else [args.style]
    if args.look:
        for style in styles:
            print(look(style, args.look))
        return
    with multiprocessing.Pool(max(1, os.cpu_count() // 2)) as workers:
        for style in styles:
            began = time.time()
            path = store(style, args.count, workers)
            print(f"{style}: {args.count} maps, {os.path.getsize(path) // 1024} KB, {time.time() - began:.0f} s, {path}", flush=True)


if __name__ == "__main__":
    main()
