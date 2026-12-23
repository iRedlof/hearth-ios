#!/usr/bin/env python3
"""The tap-matrix coverage guard (fails closed). Standard library only; run with `python3 -I`.

Every tappable element in the widget and Live Activity sources must have a row in the approved
intent table (`docs/tap-matrix/intent-table.md`), through `docs/tap-matrix/anchors.json`:

1. Source scan of Shared/ and HearthWidgets/ for `Button(intent:`, `GrownKey(intent:` (QA-177), `UsableKey(intent:` (QA-223), `Link(destination:`, `.widgetURL(`,
   `.onTapGesture`, `Toggle(... intent:`, bare key labels (`label()`, a key face drawn with no Button)
   -> anchors: "<file>::<Type>.<member>::<mechanism>::<symbol>[#n]". Line numbers are never part
   of an anchor (they drift).
2. Every anchor in the code must be in anchors.json (a new tappable element without an intent row
   fails), every anchors.json anchor must still exist in the code, and every row id it names must
   exist in the table.
3. Every ChargePoint card stage id (CpCardStageInputs / CpCardStageCatalog) must be listed in
   anchors.json `stages` (an `ALL` row covers it), and a new stage fails until it is.
4. Every `struct X: Widget` in HearthWidgets/ must be listed in anchors.json `widgets` with its
   families' blank-area rows.
5. F-103 (fail closed): a `.widgetURL(` or `Link(` in a ChargePoint widget / Live Activity source must
   map to a row whose expected outcome opens an app (an explicit key), an EXCEPTION row, or a
   MISMATCH row (a filed bug, reported as known-failing).
5d. Every system timer (`timerInterval:`, `style: .timer`) is counted in TIMERS with what keeps a tap on it from a key.
5c. Every `.contentShape(` and `.frame(min…:)` (F-109b: an enlarged touch area) is an anchor that
   must map to an EDGE row (taps 3 pt outside the control expect nothing).
5b. Every use of iOS's waiting look (QA-89's root cause: on a control's label it lost the tap to the
   widget's URL) is an anchor naming the rows whose taps it can steal; the harness proves them. It goes
   through `waitingLook` with one of CATCHERS: bare, it gives a tap on it to a key close by (an unlock,
   and a light switched by a tap on the waiting tile beside it, 2026-12-23). How far away the key is excuses
   nothing: a tap reached one 9 pt away.
6. `docs/tap-matrix/intent-table.json` must equal the compiled table (`table.py`).

Usage: coverage.py [--repo DIR] [--list] [--json OUT]
  --list   print every anchor found (for writing anchors.json)
Exit 0: covered. Exit 1: a gap, with one line per problem.
"""
import argparse, glob, json, os, re, sys

SCAN_DIRS = ["Shared", "HearthWidgets"]
WAITING_LOOK = "Shared/WaitingLook.swift"
# A system timer (a ticking text, bar or ring) gives a tap on it to a key close by as well: one on the garage's travel bar armed
# the home (2026-12-23). {file: (how many it draws, what keeps a tap on each from a key)}; another one fails until it is here.
TIMERS = {
    "Shared/WidgetProgressViews.swift": (3, "WidgetTapCatcher lies on the garage's bar and the rows' ticking line (AlarmCompactDoorRow), on the rail's line "
                                            "(AlarmHouseRail) and on a pressed key's ring; Stop, live with its ring, takes the tap itself"),
    "Shared/CpConfirmStepView.swift": (1, "in the question, under its catcher; every key answers busy while it runs"),
    "Shared/CpCard/CpCardView.swift": (1, "CpWidgetTapCatcher on the widget's countdown"),
    "Shared/CpLiveIslandViews.swift": (3, "CpLiveTapCatcher on the clock and the bar; the minimal ring has no key"),
    "Shared/Panels/BeaconPanelKey.swift": (2, "ChargePoint's working key: under CpWidgetTapCatcher on the card; in the question every key answers busy"),
}
# `allowsHitTesting(false)` keeps no tap from a key in a widget: it failed on the stamp and on the travel bar (2026-12-23).
NO_HIT_TESTING = {
    "Shared/WidgetGalleryView.swift": "the app's gallery", "Shared/ParityCatalog.swift": "the app's parity pages (Debug)",
    "HearthWidgets/ReadableConceptWidget.swift": "the concept widget (Debug)",
}
# What a `.waitingLook` may lay over its content: a catcher that takes the tap and does nothing.
CATCHERS = r"\{\s*(?:CpWidgetTapCatcher\(\)|WidgetTapCatcher\(kind: [\w.]+\)|stampCatcher)\s*\}"
# The DEBUG-only harness and probe sources are not shipping UI.
SKIP_FILES = {"Shared/TapProbe.swift", "Shared/TapMatrixSeams.swift"}
PATTERNS = [
    ("button-intent", re.compile(r"(?:Button|GrownKey|UsableKey)\(\s*intent:\s*([A-Za-z_][A-Za-z0-9_]*)")),
    ("button-intent", re.compile(r"(?:Button|GrownKey|UsableKey)\(\s*intent:\s*(\w+\(\w*\))")),
    ("toggle-intent", re.compile(r"Toggle\([^)]*intent:\s*([A-Za-z_][A-Za-z0-9_]*)")),
    ("link", re.compile(r'Link\(\s*destination:\s*(URL\(string:\s*"[^"]*"\)!?|[A-Za-z_][\w.]*)')),
    ("widget-url", re.compile(r"\.widgetURL\(\s*([A-Za-z_][\w.]*)")),
    ("tap-gesture", re.compile(r"\.onTapGesture")),
    ("bare-label", re.compile(r"^\s*(?:case [^:]+:\s*)?label\(\)\s*$")),
]
# A key face drawn with no Button / Link around it falls through to the widget's URL (QA-89).
KEY_FACES = re.compile(r"\b(BeaconPanelKey|CpConfirmStepKey|CpLiveIslandKey)\(")
WRAPPERS = re.compile(r"Button\(|Link\(|CpCardKeyButton\(|routed\(|label:|\{ *label|let label|label =|-> some View|\) \{\s*$")
CP_FILES = re.compile(r"^(Shared/CpCard/|Shared/Cp[A-Z]|HearthWidgets/CpLive|HearthWidgets/HearthWidgetBundle\.swift)")
DECL = re.compile(r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:public |private |fileprivate |internal )?(?:static )?(?:final )?"
                  r"(struct|class|enum|extension|func|var)\s+([A-Za-z_][A-Za-z0-9_]*)")


# (row, files, pattern, what): an approved substitute that is valid only while the pattern is absent.
WIDGET_SOURCES = ["HearthWidgets/**/*.swift", "Shared/**/*.swift"]
SUBSTITUTE_GUARDS = [
    ("CPB-CHECKING", WIDGET_SOURCES, r"\bCpHomeCheck\b", "the home-check card in widget code"),
    ("W-ALARM-TITLE", ["Shared/Alarm*.swift"], r"Readings ›|readingsURL|\bLink\(", "a title link on the Alarm widget"),
]

# (row, file, pattern, what): an approved substitute that is valid only while the pattern is present.
SUBSTITUTE_REQUIRES = [
    # CPW-X-LATEDONE (signed 2026-12-21, F-110b): the card leaves its asking step at the deadline itself;
    # QA-111's at-deadline test in HearthKit says so (review of bf707634).
    ("CPW-X-LATEDONE", "HearthKit/Tests/HearthKitTests/CpCardModelTests.swift",
     r"QA-111: at the deadline itself.*?func heldExpiresAtTheDeadline.*?until: 0\).*?card\.deadline == Self\.now.*?marker: \.expired",
     "CpCardModelTests' QA-111 at-deadline test (deadline == now shows the hourglass)"),
    # APP-HOME-UPDATE (glimpse-82): the update control only where UpdateSource has a URL, and that URL
    # is TestFlight's only for a TestFlight install; its unit test says so.
    ("APP-HOME-UPDATE", "Hearth/Home/HomeFooter.swift", r"if let url = updateSource\.url \{\s*Link\(destination: url\)",
     "the update Link drawn only when UpdateSource has a URL"),
    ("APP-HOME-UPDATE", "HearthKit/Sources/HearthKit/Home/UpdateSource.swift",
     r'case \.testFlight: return URL\(string: "itms-beta://"\)\s*case \.none: return nil', "itms-beta:// for TestFlight, nothing else"),
    ("APP-HOME-UPDATE", "HearthKit/Tests/HearthKitTests/UpdateSourceTests.swift", r'itms-beta://.*HearthUpdateSource\.none\.url == nil',
     "UpdateSourceTests' TestFlight and no-update assertions"),
    # A ruling, not a substitute: CPB-SOON-JOIN asserts today's Join (F-105 Q7) only while there is no
    # opens-later waitlist state; a new CpWaitlist case means the row must be re-ruled.
    ("CPB-SOON-JOIN", "HearthCore/Sources/HearthCore/ChargePoint.swift",
     r"enum CpWaitlist\b[^{]*\{\s*case notQueued\s*case inLine\([^)]*\)\s*\}", "CpWaitlist with only notQueued and inLine"),
    ("W-THERMO-LOCKCIRC", "HearthWidgets/HearthWidgetBundle.swift",
     r"struct CompactThermostatEntryView\b.*?content\.widgetURL\(thermostatReadingsURL\(", "the accessory's readings widgetURL"),
]


def link_spoken_label(lines, n):
    """The accessibilityLabel applied to THIS Link (review of bf707634): the first one in the modifier
    chain right after its content closure closes, never another view's within a few lines."""
    text = "\n".join(lines[n:n + 40])
    i = text.find('Link(destination: URL(string: "chargepoint://")!)')
    j = text.find("{", i)
    if i < 0 or j < 0:
        return None
    depth = 0
    for k in range(j, len(text)):
        depth += {"{": 1, "}": -1}.get(text[k], 0)
        if depth == 0:
            break
    else:
        return None
    chain = []   # the modifiers applied to the Link: only lines (or the rest of its line) starting with "."
    for part in text[k + 1:].split("\n"):
        part = part.strip()
        if not part:
            continue
        if not part.startswith("."):
            break
        chain.append(part)
    m = re.search(r"\.accessibilityLabel\(([^)]*)\)", " ".join(chain))
    return m.group(1).strip() if m else None


def strip_comment(line):
    out, i, in_str = [], 0, False
    while i < len(line):
        c = line[i]
        if c == '"' and (i == 0 or line[i - 1] != "\\"):
            in_str = not in_str
        if not in_str and line.startswith("//", i):
            break
        out.append(c); i += 1
    return "".join(out)


OPENERS = re.compile(r"\b(Button|Link|CpCardKeyButton|routed)\(")


def scan(repo):
    anchors, seen = [], {}
    for top in SCAN_DIRS:
        for root, _, files in os.walk(os.path.join(repo, top)):
            for name in sorted(files):
                if not name.endswith(".swift"):
                    continue
                path = os.path.join(root, name)
                rel = os.path.relpath(path, repo)
                if rel in SKIP_FILES:
                    continue
                # stack: [kind, ident, depth_at_decl, opened]; wraps: depths of open Button/Link bodies
                stack, wraps, depth = [], [], 0
                with open(path, encoding="utf-8") as f:
                    for lineno, raw in enumerate(f, 1):
                        line = strip_comment(raw.rstrip("\n"))
                        net = line.count("{") - line.count("}")
                        m = DECL.match(line)
                        if m:
                            stack.append([m.group(1), m.group(2), depth, False])
                        types = [e[1] for e in stack if e[0] in ("struct", "class", "enum", "extension")]
                        members = [e[1] for e in stack if e[0] in ("func", "var")]
                        where = f"{'.'.join(types)}.{members[-1] if members else 'body'}"
                        hits = []
                        for mech, rx in PATTERNS:
                            for hit in rx.finditer(line):
                                symbol = hit.group(1) if hit.groups() else ""
                                hits.append((mech, symbol.strip().rstrip(",")))
                        # QA-89's root cause (fix lane, proven on the Simulator): `.invalidatableContent()`
                        # on a widget control's label leaves WidgetKit no control there, so the tap falls
                        # to the widget's URL. Any occurrence inside a Button/Link body is an anchor.
                        # F-109b: a hit area larger than the drawn shape may overlap a neighbour. Every
                        # .contentShape( and frame(min…) is an anchor that must name its EDGE row.
                        if re.search(r"\.contentShape\(|\.frame\(\s*min(Width|Height):", line):
                            hits.append(("hit-shape", "contentShape" if "contentShape" in line else "frameMin"))
                        look = re.search(r"\binvalidatableContent\b|\.waitingLook\b", line)
                        if look and rel != WAITING_LOOK:
                            caught = re.search(r"\.waitingLook\s*(?:\([^{]*\))?\s*" + CATCHERS, line)
                            hits.append(("invalidatable-label", "waitingLook" if caught else "bare"))
                        face = KEY_FACES.search(line)
                        if face and not wraps and not OPENERS.search(line[:face.start()]):
                            hits.append(("key-face", face.group(1)))
                        for mech, symbol in hits:
                            base = f"{rel}::{where}::{mech}::{symbol}"
                            seen[base] = seen.get(base, 0) + 1
                            key = base if seen[base] == 1 else f"{base}#{seen[base]}"
                            anchors.append({"anchor": key, "file": rel, "line": lineno, "mechanism": mech,
                                            "symbol": symbol})
                        if OPENERS.search(line) and net > 0:
                            wraps.append(depth)
                        depth += net
                        while wraps and depth <= wraps[-1]:
                            wraps.pop()
                        if m and "{" in line and net <= 0:
                            stack.pop()          # a one-line declaration
                        elif m and "{" not in line and m.group(1) == "var" and not line.rstrip().endswith(("(", ",", "=")):
                            stack.pop()          # a stored property
                        for e in stack:
                            if depth > e[2]:
                                e[3] = True
                        while stack and stack[-1][3] and depth <= stack[-1][2]:
                            stack.pop()
    unique, keys = [], set()
    for a in anchors:
        k = (a["file"], a["line"], a["mechanism"])
        if k in keys:
            continue
        keys.add(k); unique.append(a)
    return unique


def stage_ids(repo):
    ids = set()
    for rel in ["CpCardStages/CpCardStageInputs.swift", "CpCardStages/CpCardStageCatalog.swift"]:
        path = os.path.join(repo, rel)
        if not os.path.exists(path):
            continue
        text = open(path, encoding="utf-8").read()
        ids |= set(re.findall(r'id:\s*"(\d\d-[a-z0-9-]+)"', text))
    return ids


def widget_structs(repo):
    names = set()
    for root, _, files in os.walk(os.path.join(repo, "HearthWidgets")):
        for name in files:
            if name.endswith(".swift"):
                text = open(os.path.join(root, name), encoding="utf-8").read()
                names |= set(re.findall(r"struct\s+(\w+)\s*:\s*Widget\b", text))
    return names


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo", default=os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..")))
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--json")
    args = ap.parse_args()
    repo = args.repo
    found = scan(repo)
    if args.list:
        for a in found:
            print(f'{a["anchor"]}\t{a["file"]}:{a["line"]}')
        return 0
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import table
    docs = os.path.join(repo, "docs", "tap-matrix")
    rows = table.parse(os.path.join(docs, "intent-table.md"))
    by_id = {r["id"]: r for r in rows}
    problems, notes = [], []
    compiled = table.compile_json(rows)
    json_path = os.path.join(docs, "intent-table.json")
    if not os.path.exists(json_path) or open(json_path, encoding="utf-8").read() != compiled:
        problems.append("intent-table.json is stale: run scripts/tap-matrix/table.py --write")
    spec = json.load(open(os.path.join(docs, "anchors.json"), encoding="utf-8"))
    mapped = spec.get("anchors", {})
    code_keys = {a["anchor"]: a for a in found}
    for key, a in code_keys.items():
        if key not in mapped:
            problems.append(f"UNMAPPED {a['file']}:{a['line']} {a['mechanism']} {a['symbol']}: a tappable element "
                            f"with no intent row ({key})")
    for key, ids in mapped.items():
        if key not in code_keys:
            problems.append(f"STALE anchor {key}: no longer in the code (remove it, or map the element's new anchor)")
        for rid in ids:
            if rid not in by_id:
                problems.append(f"UNKNOWN row {rid} in anchors.json for {key}")
    # 5. F-103, fail closed
    for key, a in code_keys.items():
        if a["mechanism"] == "hit-shape":
            if key in mapped and not any(r.endswith("-EDGE") for r in mapped.get(key, [])):
                problems.append(f"F-109b {a['file']}:{a['line']}: an enlarged touch area must map to an EDGE row")
            continue
        if a["mechanism"] == "invalidatable-label":
            # It must name the rows whose taps it can steal; the harness proves those rows on the
            # Simulator (QA-89: on the ChargePoint ↻ it sent the tap to the widget's URL).
            if a["symbol"] != "waitingLook":
                problems.append(f"WAITING LOOK {a['file']}:{a['line']}: without a catcher over it, a tap on it goes to a key close by; "
                                "use .waitingLook with the widget's catcher, on one line")
            for rid in mapped.get(key, []):
                notes.append(f"prove {rid}: {a['symbol']} at {a['file']}:{a['line']} (QA-89 root cause)")
            continue
        if a["mechanism"] not in ("widget-url", "link", "bare-label", "key-face") or not CP_FILES.match(a["file"]):
            continue
        ok = False
        for rid in mapped.get(key, []):
            r = by_id.get(rid)
            if not r:
                continue
            exp, flag = r["expected"].lower(), r["flag"].upper()
            if "EXCEPTION" in flag or "MISMATCH" in flag or "opens app" in exp or "opens chargepoint" in exp \
                    or "opens the" in exp or "testflight" in exp or "no-op" in exp:
                ok = True
                if "MISMATCH" in flag:
                    notes.append(f"known-failing {rid} ({r['flag']}) <- {a['file']}:{a['line']} {a['mechanism']}")
        if not ok and key in mapped:
            problems.append(f"F-103 {a['file']}:{a['line']} {a['mechanism']} {a['symbol']} maps to no app-open, "
                            "exception, no-op or filed-bug row")
    timers = {}
    for top in SCAN_DIRS:
        for path in glob.glob(os.path.join(repo, top, "**", "*.swift"), recursive=True):
            n = sum(len(re.findall(r"\btimerInterval:|\bstyle:\s*\.timer\b|\bProgressView\(\)|\b(?:TimelineView|phaseAnimator|keyframeAnimator|symbolEffect)\b", strip_comment(l))) for l in open(path, encoding="utf-8"))
            rel = os.path.relpath(path, repo)
            if n: timers[rel] = n
            if rel not in NO_HIT_TESTING and any(".allowsHitTesting(" in strip_comment(l) for l in open(path, encoding="utf-8")):
                problems.append(f"HIT TESTING {rel}: allowsHitTesting keeps no tap from a key in a widget; lay the widget's catcher over it")
    for rel in sorted(set(timers) | set(TIMERS)):
        if timers.get(rel, 0) != TIMERS.get(rel, (0,))[0]:
            problems.append(f"TIMER {rel}: draws {timers.get(rel, 0)} system timers, TIMERS knows {TIMERS.get(rel, (0,))[0]}: a tap on one can go to a key close by")
    look = os.path.join(repo, WAITING_LOOK)
    uses = [strip_comment(l) for l in open(look, encoding="utf-8")] if os.path.exists(look) else []
    if [l.strip() for l in uses if re.search(r"\binvalidatableContent\b", l)] != ["if isOn { invalidatableContent().overlay { catcher() } } else { self }"]:
        problems.append(f"WAITING LOOK {WAITING_LOOK}: must use invalidatableContent once, with the catcher over it")
    # 3. stages
    listed = set(spec.get("stages", []))
    for sid in sorted(stage_ids(repo) - listed):
        problems.append(f"STAGE {sid} has no intent rows (add it to anchors.json stages and to the table's ALL rows)")
    for sid in sorted(listed - stage_ids(repo)):
        problems.append(f"STAGE {sid} is listed but no longer in the catalog")
    # 4. widgets
    wl = spec.get("widgets", {})
    for w in sorted(widget_structs(repo)):
        if w not in wl:
            problems.append(f"WIDGET {w} has no intent rows (add it to anchors.json widgets)")
        else:
            for rid in wl[w].get("rows", []):
                if rid not in by_id:
                    problems.append(f"UNKNOWN row {rid} for widget {w}")
    # 5c. F-110a: every ChargePoint "Open app" key on the widget, the Live Activity and the island is
    # exactly Link(chargepoint://) spoken as cpOpenAppKeySpokenLabel; nothing else opens chargepoint://.
    for g in WIDGET_SOURCES:
        for path in sorted(glob.glob(os.path.join(repo, g), recursive=True)):
            lines = [strip_comment(l) for l in open(path, encoding="utf-8")]
            for n, line in enumerate(lines):
                if '"chargepoint://' not in line:
                    continue
                rel = os.path.relpath(path, repo)
                if 'Link(destination: URL(string: "chargepoint://")!)' not in line:
                    problems.append(f"SUBSTITUTE F-110a {rel}:{n + 1}: chargepoint:// opened other than by the Open-app Link")
                elif link_spoken_label(lines, n) != "cpOpenAppKeySpokenLabel":
                    problems.append(f"SUBSTITUTE F-110a {rel}:{n + 1}: an Open-app Link not spoken as cpOpenAppKeySpokenLabel "
                                    f"(its own label: {link_spoken_label(lines, n)})")
    # 5b. what an approved substitute relies on must stay in the code.
    for rid, path, pattern, what in SUBSTITUTE_REQUIRES:
        full = os.path.join(repo, path)
        text = "".join(strip_comment(l) for l in open(full, encoding="utf-8")) if os.path.exists(full) else ""
        if not re.search(pattern, text, re.S):
            problems.append(f"SUBSTITUTE {rid} {path}: {what} is gone; the approved substitute no longer holds")
    # 5. approved substitutes that hold only while something is NOT drawn (glimpse-82, 2026-12-20):
    # the day it is drawn, the substitute no longer holds and the row needs its case.
    for rid, globs, pattern, what in SUBSTITUTE_GUARDS:
        for path in sorted({f for g in globs for f in glob.glob(os.path.join(repo, g), recursive=True)}):
            for n, line in enumerate(open(path, encoding="utf-8"), 1):
                if re.search(pattern, strip_comment(line)):
                    problems.append(f"SUBSTITUTE {rid} {os.path.relpath(path, repo)}:{n}: {what} is drawn now; "
                                    "the approved substitute no longer holds (write its case)")
    summary = {"anchors": len(code_keys), "mapped": sum(1 for k in code_keys if k in mapped),
               "unmapped": sum(1 for k in code_keys if k not in mapped), "stagesCovered": len(listed & stage_ids(repo)),
               "rows": len(rows), "problems": problems, "knownFailing": sorted(set(notes))}
    if args.json:
        json.dump(summary, open(args.json, "w"), indent=1)
    for n in sorted(set(notes)):
        print("note:", n)
    for p in problems:
        print("FAIL:", p)
    print(f"tap-matrix coverage: {summary['anchors']} anchors, {summary['unmapped']} unmapped, "
          f"{summary['stagesCovered']} stages, {len(rows)} rows, {len(problems)} problems")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
