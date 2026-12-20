"""SCRATCH (QA-73 prototype): the card-unify page made of REAL renders only. Per stage: TODAY (the
existing real renders) beside PROPOSED (the prototype's real SwiftUI views, LAStageRender) for the
Lock Screen card, the widget, the island and the Lock Screen widgets. No HTML-drawn cards.

usage: python3 -I build_real_page.py <today-dir> <proposed-dir> <out-dir> [<sim-shots-dir>]
"""
import html
import json
import os
import shutil
import sys

TODAY, PROP, OUT = sys.argv[1], sys.argv[2], sys.argv[3]
SHOTS = sys.argv[4] if len(sys.argv) > 4 else None
E = html.escape
os.makedirs(os.path.join(OUT, "today"), exist_ok=True)
os.makedirs(os.path.join(OUT, "proposed"), exist_ok=True)
manifest = json.load(open(os.path.join(PROP, "manifest.json")))
for name in os.listdir(PROP):
    if name.endswith(".png"):
        shutil.copy(os.path.join(PROP, name), os.path.join(OUT, "proposed", name))
for name in os.listdir(TODAY):
    if name.endswith(".png") and "__dark__" in name:
        shutil.copy(os.path.join(TODAY, name), os.path.join(OUT, "today", name))

W = {"lock": 374, "widget-medium": 350, "expanded": 374, "compact": None, "minimal": 37,
     "lock-rect": 180, "lock-circ": 92, "lock-inline": 254}


def img(folder, sid, surface, tag, label):
    name = f"{sid}__{surface}__{tag}.png"
    path = os.path.join(OUT, folder, name)
    if not os.path.exists(path):
        return f'<figure class="none"><figcaption>{E(label)}</figcaption><div>none today</div></figure>'
    width = W.get(surface)
    style = f' width="{width}"' if width else ' style="height:37px"'
    return f'<figure><figcaption>{E(label)}</figcaption><img loading="lazy" src="{folder}/{name}"{style} alt=""></figure>'


def pair(sid, surface, title):
    cells = [img("today", sid, surface, "dark__default", "Today · dark"),
             img("proposed", sid, surface, "dark__default", "Proposed · dark"),
             img("proposed", sid, surface, "light__default", "Proposed · light"),
             img("today", sid, surface, "dark__xxxl", "Today · xxxLarge"),
             img("proposed", sid, surface, "dark__xxxl", "Proposed · xxxLarge"),
             img("proposed", sid, surface, "light__xxxl", "Proposed · light xxxLarge")]
    return f'<h4>{E(title)}</h4><div class="grid">{"".join(cells)}</div>'


def accessories(sid):
    cells = []
    for tag, label in (("dark__default", "dark"), ("light__default", "light"), ("dark__xxxl", "dark · xxxLarge"),
                       ("light__xxxl", "light · xxxLarge")):
        cells.append('<div class="acc">' + "".join(
            img("proposed", sid, s, tag, f"{name} · {label}")
            for s, name in (("lock-rect", "Rectangular"), ("lock-circ", "Circular"), ("lock-inline", "Inline"))) + "</div>")
    return ('<h4>Lock Screen widgets (#243, not shipped today; proposed with the tracker)</h4>'
            f'<div class="accs">{"".join(cells)}</div>')


def island(sid):
    cells = [img("today", sid, "expanded", "dark__default", "Today · expanded"),
             img("proposed", sid, "expanded", "dark__default", "Proposed · expanded"),
             img("proposed", sid, "expanded", "dark__xxxl", "Proposed · expanded xxxLarge"),
             img("today", sid, "compact", "dark__default", "Today · compact"),
             img("proposed", sid, "compact", "dark__default", "Proposed · compact (unchanged)"),
             img("proposed", sid, "minimal", "dark__default", "Proposed · minimal (unchanged)")]
    return f'<h4>Dynamic Island</h4><div class="grid">{"".join(cells)}</div>'


def section(n, s):
    facts = (f'Keys: <b>{E(" / ".join(s["cardKeys"]) or s["cardWorking"] or "none")}</b>'
             + (f' · caption “{E(s["cardCaption"])}”' if s["cardCaption"] else "")
             + f' · tracker: {E(s["tracker"])}'
             + f' · expanded island natural height {s["expandedNaturalHeight"]:.0f} / {s["expandedNaturalHeightXXXL"]:.0f} pt (xxxLarge)')
    return f"""
<section id="s{n}">
  <h2><span class="n">{n}</span>{E(s['title'])}</h2>
  <p class="cap">{E(s['caption'])}</p>
  <p class="facts">{facts}</p>
  {pair(s['id'], 'lock', 'Lock Screen Live Activity card')}
  {pair(s['id'], 'widget-medium', 'Home Screen widget (medium)')}
  {island(s['id'])}
  {accessories(s['id'])}
</section>"""


def shots():
    if not SHOTS or not os.path.isdir(SHOTS):
        return ""
    os.makedirs(os.path.join(OUT, "sim"), exist_ok=True)
    figs = []
    for name in sorted(os.listdir(SHOTS)):
        if name.endswith(".png"):
            shutil.copy(os.path.join(SHOTS, name), os.path.join(OUT, "sim", name))
            figs.append(f'<figure><figcaption>{E(name[:-4])}</figcaption><img loading="lazy" src="sim/{name}" width="300" alt=""></figure>')
    return f'<section><h2>Real Simulator screenshots</h2><div class="grid">{"".join(figs)}</div></section>'


def levels_section():
    """The in-line stages with 1, 3, 4, 5 and 6 parking levels (owner's question)."""
    rows = []
    for sid, title in (("01-joined-no-place", "Joined, no place yet"), ("02-in-line", "In line"),
                       ("03-in-line-auto-off", "In line, Auto off")):
        for n in (1, 3, 4, 5, 6):
            cells = [img("proposed", f"levels__{sid}-{n}levels", s, t, f"{label}")
                     for s, t, label in (("lock", "dark__default", "Card · default"), ("lock", "dark__xxxl", "Card · xxxLarge"),
                                         ("widget-medium", "dark__default", "Widget · default"),
                                         ("widget-medium", "dark__xxxl", "Widget · xxxLarge"))]
            rows.append(f'<h4>{E(title)} · {n} level{"s" if n > 1 else ""}</h4><div class="grid">{"".join(cells)}</div>')
    shot = ""
    if SHOTS and os.path.exists(os.path.join(SHOTS, "home-02-in-line-5levels.png")):
        shot = ('<h4>Real Simulator Home Screen · 5 levels</h4><figure><img loading="lazy" '
                'src="sim/home-02-in-line-5levels.png" width="300" alt=""></figure>')
    return f"""<section id="levels"><h2>Parking levels: 1 / 3 / 4 / 5 / 6</h2>
<p class="cap">Every level is a row while they fit; the rows tighten (thinner bar, no gap) to keep them all. When they
don't all fit (6 levels, or larger text) the levels with the most free chargers come first, as many as fit, and one muted
line says how many more (“+2 more levels”). Never “…”, never a cut row; the header, the tracker and Leave never give way.
Counts: P1 3/12, P2 12/14, P3 17/18, P4 15/22, P5 22/22, P6 10/10.</p>{shot}{"".join(rows)}</section>"""


toc = " · ".join(f'<a href="#s{i + 1}">{i + 1}</a>' for i in range(len(manifest)))
CSS = """
body { margin: 0; background: #f4f4f6; color: #1c1c1e; font: 15px/1.45 -apple-system, system-ui, sans-serif; }
main { max-width: 1320px; margin: 0 auto; padding: 24px; }
.top, section { background: #fff; border-radius: 14px; padding: 12px 18px; margin: 0 0 16px; box-shadow: 0 1px 3px #0001; }
h2 { font-size: 18px; margin: 0; display: flex; gap: 10px; align-items: center; }
h4 { margin: 14px 0 6px; font-size: 13px; text-transform: uppercase; letter-spacing: .04em; color: #6c6c70; }
.n { background: #f28c28; color: #fff; border-radius: 999px; min-width: 28px; height: 28px; display: inline-flex;
     align-items: center; justify-content: center; font-size: 14px; }
.cap { margin: 4px 0; color: #3a3a3c; } .facts { margin: 2px 0 6px; color: #6c6c70; font-size: 13px; }
.grid { display: flex; flex-wrap: wrap; gap: 14px; align-items: flex-start; }
.accs { display: flex; flex-wrap: wrap; gap: 14px; } .acc { display: flex; gap: 8px; align-items: center; flex-wrap: wrap; }
figure { margin: 0; } figcaption { font-size: 11px; font-weight: 600; color: #8e8e93; text-transform: uppercase; margin-bottom: 4px; }
figure img { display: block; border-radius: 6px; } .none div { color: #aeaeb2; font-size: 13px; padding: 8px 0; }
"""
page = f"""<!doctype html><html lang="en"><head><meta charset="utf-8">
<title>ChargePoint one card: real renders (QA-73 prototype)</title><style>{CSS}</style></head><body><main>
<h1>ChargePoint: one card for the Lock Screen and the widget (real SwiftUI renders)</h1>
<div class="top">
<p>Every picture here is drawn by the app's real SwiftUI views; nothing is drawn in HTML. <b>Today</b>: the current
Lock Screen card, widget and island (the F-89 render set, dark, default text and xxxLarge). <b>Proposed</b>: the
prototype branch <code>proto/qa73-unified-card</code>: one view (<code>CpCardView</code>) and one model
(<code>CpCardModel</code>) for the Live Activity and the widget. The 5-milestone tracker sits in the main panel
under the header: a thick track with an icon at each step (queue, bell, plug, bolt, check): done filled and muted,
the current one orange and larger with its side-state badge, future ones outlined. No tracker text (the rail says the
state; VoiceOver hears “Step 2 of 5, Your turn”). Plus #243's Lock Screen widgets with their own tracker.</p>
<p>Stages: {toc}</p></div>
{levels_section()}
{shots()}
{"".join(section(i + 1, s) for i, s in enumerate(manifest))}
</main></body></html>"""
open(os.path.join(OUT, "index.html"), "w").write(page)
print("wrote", os.path.join(OUT, "index.html"), len(manifest), "stages")
