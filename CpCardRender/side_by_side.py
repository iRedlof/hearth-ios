"""QA-73 PR 3's proof page: every APPROVED render (card-unify-real/proposed/, the prototype the
owner approved) beside the PORTED render of the same stage, surface, scheme and text size (this
branch's CpCardView, drawn by the CpCardRender harness), with the share of pixels that differ and a
diff image for each pair that differs. Differences are listed first, largest first.

usage: python3 -I side_by_side.py <approved-dir> <ported-dir> <out-dir>
"""
import html
import json
import os
import shutil
import sys

from PIL import Image, ImageChops, ImageFilter

APPROVED, PORTED, OUT = sys.argv[1], sys.argv[2], sys.argv[3]
E = html.escape
# A pixel differs when any channel moves by more than this, both images first blurred by BLUR px so
# glyph-edge anti-aliasing (a different Simulator runtime) drops out while a moved, missing or
# re-worded element still shows.
CHANNEL = 40
BLUR = 1.2
# A pair is listed as different when more than this share of its pixels differ.
LISTED = 0.001
SURFACES = ["lock", "widget-medium"]
WIDTH = {"lock": 374, "widget-medium": 350}

for sub in ["approved", "ported", "diff"]:
    os.makedirs(os.path.join(OUT, sub), exist_ok=True)


def wanted(name):
    return name.endswith(".png") and any(f"__{s}__" in name for s in SURFACES)


def compare(name):
    a_path, p_path = os.path.join(APPROVED, name), os.path.join(PORTED, name)
    if not os.path.exists(p_path):
        return {"name": name, "missing": True, "share": 1.0}
    shutil.copy(a_path, os.path.join(OUT, "approved", name))
    shutil.copy(p_path, os.path.join(OUT, "ported", name))
    a, p = Image.open(a_path).convert("RGBA"), Image.open(p_path).convert("RGBA")
    if a.size != p.size:
        return {"name": name, "share": 1.0, "size": f"{a.size} vs {p.size}"}
    diff = ImageChops.difference(a.filter(ImageFilter.GaussianBlur(BLUR)), p.filter(ImageFilter.GaussianBlur(BLUR)))
    mask = diff.convert("RGB").point(lambda v: 255 if v > CHANNEL else 0).convert("L")
    changed = mask.histogram()[255]
    share = changed / (a.size[0] * a.size[1])
    if share > LISTED:
        red = Image.new("RGBA", a.size, (255, 40, 40, 255))
        faded = Image.blend(a, Image.new("RGBA", a.size, (255, 255, 255, 255)), 0.7)
        Image.composite(red, faded, mask).save(os.path.join(OUT, "diff", name))
    return {"name": name, "share": share, "box": mask.getbbox()}


names = sorted(n for n in os.listdir(APPROVED) if wanted(n))
results = {r["name"]: r for r in (compare(n) for n in names)}
extra = sorted(n for n in os.listdir(PORTED) if wanted(n) and n not in results)
json.dump({"pairs": len(results), "listed": [r for r in results.values() if r["share"] > LISTED],
           "missing": [r["name"] for r in results.values() if r.get("missing")], "extra": extra},
          open(os.path.join(OUT, "differences.json"), "w"), indent=1, default=str)


def pair(name):
    r = results.get(name)
    if r is None:
        return ""
    surface = next(s for s in SURFACES if f"__{s}__" in name)
    w = WIDTH[surface]
    tag = "missing" if r.get("missing") else f"{r['share'] * 100:.2f}% differ" if r["share"] > LISTED else "same"
    cls = "same" if tag == "same" else "differ"
    diff = f'<img src="diff/{E(name)}" width="{w}" title="diff">' if os.path.exists(os.path.join(OUT, "diff", name)) else ""
    return (f'<div class="pair {cls}"><div class="tag">{E(name)} · <b>{E(tag)}</b></div>'
            f'<img src="approved/{E(name)}" width="{w}" title="approved">'
            f'<img src="ported/{E(name)}" width="{w}" title="ported">{diff}</div>')


stages = sorted({n.split("__")[0] for n in names if not n.startswith("levels__")})
listed = sorted((r for r in results.values() if r["share"] > LISTED), key=lambda r: -r["share"])
parts = ["<!doctype html><meta charset=utf-8><title>QA-73 PR 3: approved vs ported</title><style>",
         "body{font:13px -apple-system;background:#111;color:#ddd;margin:20px}h2{margin-top:28px}",
         ".pair{display:inline-block;margin:6px;vertical-align:top}.pair img{margin-right:6px;border-radius:8px}",
         ".tag{font-size:11px;margin-bottom:3px}.differ .tag b{color:#ff7a6a}.same .tag b{color:#7ad37a}",
         "table{border-collapse:collapse}td{padding:2px 8px;border-bottom:1px solid #333}</style>",
         f"<h1>QA-73 PR 3: approved (left) vs ported (right)</h1><p>{len(results)} pairs; "
         f"{len(listed)} differ by more than {LISTED * 100:.1f}% of pixels (after a {BLUR}px blur, a channel moved more than {CHANNEL}); "
         f"diff image third, changed pixels in red.</p>",
         "<h2>Differences, largest first</h2><table>"]
parts += [f'<tr><td><a href="#{E(r["name"])}">{E(r["name"])}</a></td><td>{r["share"] * 100:.2f}%</td></tr>' for r in listed]
parts.append("</table>")
for stage in stages:
    parts.append(f"<h2>{E(stage)}</h2>")
    for surface in SURFACES:
        for scheme in ["dark", "light"]:
            for size in ["default", "xxxl"]:
                name = f"{stage}__{surface}__{scheme}__{size}.png"
                parts.append(f'<a id="{E(name)}"></a>' + pair(name))
parts.append("<h2>Parking levels: 1, 3, 4, 5 and 6 levels</h2>")
for name in sorted(n for n in names if n.startswith("levels__")):
    parts.append(f'<a id="{E(name)}"></a>' + pair(name))
open(os.path.join(OUT, "index.html"), "w").write("\n".join(parts))
print(f"pairs={len(results)} listed={len(listed)} missing={sum(1 for r in results.values() if r.get('missing'))} extra={len(extra)}")
