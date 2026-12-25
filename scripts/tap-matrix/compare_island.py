#!/usr/bin/env python3
"""Two sets of pictures of the open Island (testIslandPictures), stage by stage: did anything move? (QA-426)

Usage: compare_island.py FOLDER_A FOLDER_B [--self-test]
Each folder holds island__*.png with island__*.json. First two sets of the SAME build: if they differ, no comparison with another build shows anything.
Inside the Island every pixel must be the same, except in the named boxes of what runs by itself: each running clock (its own frame as read, 1 pt more
on each side) and the time bar (over the keys, on a stage with a clock). A box is compared by its frame (place and size) and by the edges of what is
drawn in it. Labels, but for a clock's digits, and every other element's frame must be the same too. Exit 0: nothing moved. 1: something did, or a
picture is missing. Standard library only."""
import collections, json, os, struct, sys, zlib

# Every picture a set must have (cases.py ISLAND_PICTURES and the open step; test_cases.sh compares the two lists).
NAMES = ["island__di-" + n + "-picture" for n in (
    "02-in-line", "04-offer", "04-offer-check-failed", "05-offer-auto-off", "06-offer-shared-busy", "07-offer-no-snoozes", "08-offer-snoozes-unknown", "09-offer-no-level",
    "10-offer-excluded", "18-offer-time-up", "19-snoozed", "20-on-hold", "21-not-charging", "22-unplugged", "23-charging", "27-complete", "28-overdue",
    "x-hold-up", "x-offer-no-deadline", "x-prompt-up", "x-snooze-now", "x-snooze-up")] + ["island__di-04-offer-picture-step"]


def png(data):
    """(width, height, rows of (r, g, b) bytes) of an 8 or 16 bit RGB(A) picture, not interlaced."""
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("no PNG")
    at, body, head = 8, b"", None
    while at < len(data):
        n, kind = struct.unpack(">I4s", data[at:at + 8]); part = data[at + 8:at + 8 + n]; at += 12 + n
        if kind == b"IHDR": head = struct.unpack(">IIBBBBB", part)
        elif kind == b"IDAT": body += part
    w, h, depth, colour, _, _, laced = head
    if depth not in (8, 16) or colour not in (2, 6) or laced:
        raise ValueError(f"a picture of another kind: {head}")
    size, step = depth // 8, (3 if colour == 2 else 4) * depth // 8
    raw, line, old, rows = zlib.decompress(body), w * step, bytearray(w * step), []
    for y in range(h):
        f, now = raw[y * (line + 1)], bytearray(raw[y * (line + 1) + 1:(y + 1) * (line + 1)])
        for i in range(line) if f else ():
            a, b, c = now[i - step] if i >= step else 0, old[i], old[i - step] if i >= step else 0
            if f == 1: add = a
            elif f == 2: add = b
            elif f == 3: add = (a + b) // 2
            else:
                p = a + b - c; pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                add = a if pa <= pb and pa <= pc else b if pb <= pc else c
            now[i] = (now[i] + add) & 255
        rows.append(b"".join(bytes(now[x:x + 3 * size:size]) for x in range(0, line, step))); old = now
    return w, h, rows


def boxes(info):
    """The named boxes of what runs by itself, in points: [name, x, y, width, height]."""
    clocks = [i for i in info["items"] if i["clock"]]
    out = [[f"clock {n + 1}", i["box"][0] - 1, i["box"][1] - 1, i["box"][2] + 2, i["box"][3] + 2] for n, i in enumerate(clocks)]
    keys = [i["box"] for i in info["items"] if i["key"]]
    if clocks and keys:
        x, _, w, _ = info["island"]; out.append(["time bar", x, min(k[1] for k in keys) - 28, w, 5])
    return out


def drawn(rows, box, scale):
    """The edges of what isn't black in the box, in pixels; None: nothing."""
    x0, y0, x1, y1 = (int(round(v * scale)) for v in (box[0], box[1], box[0] + box[2], box[1] + box[3]))
    hit = [(x, y) for y in range(max(y0, 0), min(y1, len(rows))) for x in range(max(x0, 0), min(x1, len(rows[0]) // 3)) if max(rows[y][3 * x:3 * x + 3]) > 40]
    return hit and [min(x for x, _ in hit), min(y for _, y in hit), max(x for x, _ in hit), max(y for _, y in hit)] or None


def compare(a, b):
    """What moved between two (info, (w, h, rows)): a list of words."""
    (ia, pa), (ib, pb) = a, b
    if ia["island"] != ib["island"] or pa[:2] != pb[:2] or ia["scale"] != ib["scale"]:
        return [f"the Island itself: {ia['island']} and {ib['island']}"]
    said, scale = [], ia["scale"]
    show = lambda i: [("a clock" if i["clock"] else i["label"]), i["key"], i["box"]]
    la, lb = [show(i) for i in ia["items"]], [show(i) for i in ib["items"]]
    na, nb = (collections.Counter(json.dumps(i) for i in l) for l in (la, lb))   # with their number: one of two equal items gone is a move too
    said += [f"only in the first ({n} times): {i}" for i, n in (na - nb).items()] + [f"only in the second ({n} times): {i}" for i, n in (nb - na).items()]
    named = boxes(ia)
    for box in named:
        ea, eb = drawn(pa[2], box[1:], scale), drawn(pb[2], box[1:], scale)
        if ea != eb: said.append(f"{box[0]}: drawn {ea} and {eb}")
    skip = [[int(round(v * scale)) for v in (x, y, x + w, y + h)] for _, x, y, w, h in named]
    x, y, w, h = (int(round(v * scale)) for v in ia["island"]); off = []
    for r in range(y, y + h):
        if pa[2][r] == pb[2][r]: continue
        off += [(c, r) for c in range(x, x + w) if pa[2][r][3 * c:3 * c + 3] != pb[2][r][3 * c:3 * c + 3] and not any(s[0] <= c < s[2] and s[1] <= r < s[3] for s in skip)]
    if off:
        said.append(f"{len(off)} pixels outside the named boxes, within x {min(c for c, _ in off) / scale:.1f} to {max(c for c, _ in off) / scale:.1f}, y {min(r for _, r in off) / scale:.1f} to {max(r for _, r in off) / scale:.1f} pt")
    return said


def missing(a, b):
    """What the two sets (names with both files) lack of the fixed list, or have beside it."""
    return [f"MISSING in the {w} set: {n}" for w, s in (("first", a), ("second", b)) for n in NAMES if n not in s] + [f"NOT ON THE LIST: {n}" for n in sorted((a | b) - set(NAMES))]


def load(folder, name):
    with open(os.path.join(folder, name + ".json"), encoding="utf-8") as f: info = json.load(f)
    with open(os.path.join(folder, name + ".png"), "rb") as f: return info, png(f.read())


def self_test():
    def picture(dot=(30, 5), clock=8, high=6, bar=20):
        rows = [bytearray(3 * 60) for _ in range(50)]
        def fill(x, y, w, h):
            for r in range(y, y + h): rows[r][3 * x:3 * (x + w)] = b"\xff" * (3 * w)
        fill(*dot, 3, 3); fill(6, 12, clock, high); fill(4, 21, bar, 2); fill(4, 45, 20, 4)
        return 60, 50, [bytes(r) for r in rows]
    item = lambda label, key, clock, *box: {"label": label, "key": key, "clock": clock, "box": list(box)}
    info = lambda clock="28:07", at=5: {"island": [0, 0, 60, 50], "scale": 1, "items": [item(clock, False, True, at, 11, 14, 8), item("Accept", True, False, 4, 45, 20, 4)]}
    same = (info(), picture())
    assert compare(same, (info("28:05"), picture())) == []
    for why, other in (("a dot moved 1 pixel", (info(), picture(dot=(31, 5)))), ("the clock grew", (info(), picture(high=7))), ("its frame moved", (info(at=6), picture())), ("the bar ends elsewhere", (info(), picture(bar=22)))):
        assert compare(same, other), why
    twice = info(); twice["items"].append(dict(twice["items"][1]))
    assert compare((twice, picture()), same) and compare(same, (twice, picture())), "one of two equal items is gone"
    whole = set(NAMES); assert len(NAMES) == len(whole) == 23 and missing(whole, whole) == []
    assert all(len(missing(whole - {n}, whole - {n})) == 2 and len(missing(whole, whole - {n})) == 1 for n in NAMES) and len(missing(set(), set())) == 46 and missing(whole | {"island__other"}, whole)
    # Every filter of a PNG, 8 and 16 bit, comes back as it was drawn.
    w, h, rows = picture()
    for deep in (1, 2):
        for f in range(5):
            step, old, body = 3 * deep, bytes(3 * w * deep), b""
            for r in rows:
                line = bytes(v for v in r for _ in range(deep)); out = bytearray()
                for i, v in enumerate(line):
                    a, b, c = line[i - step] if i >= step else 0, old[i], old[i - step] if i >= step else 0; p = a + b - c
                    paeth = min((abs(p - a), 0, a), (abs(p - b), 1, b), (abs(p - c), 2, c))[2]
                    out.append((v - [0, a, b, (a + b) // 2, paeth][f]) & 255)
                body += bytes([f]) + out; old = line
            chunk = lambda k, d: struct.pack(">I4s", len(d), k) + d + b"\0\0\0\0"
            data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8 * deep, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(body))
            assert png(data) == (w, h, rows), (deep, f)
    print("ok   compare_island.py: 5 planted moves seen, a picture missing in one set or in both is a failure, a clock's other digits are none, every PNG filter read")


def main():
    if "--self-test" in sys.argv: return self_test()
    a, b = sys.argv[1:3]
    of = lambda d: {n[:-5] for n in os.listdir(d) if n.startswith("island__") and n.endswith(".json") and os.path.exists(os.path.join(d, n[:-5] + ".png"))}
    bad = missing(of(a), of(b))
    for n in bad: print(n)
    for n in sorted(of(a) & of(b)):
        one, two = load(a, n), load(b, n); said = compare(one, two); bad += said
        print(("MOVED " if said else "same  ") + n + f" (at {one[0]['after']:.1f} and {two[0]['after']:.1f} s; boxes: {', '.join(x[0] for x in boxes(one[0])) or 'none'})" + "".join("\n      " + s for s in said))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
