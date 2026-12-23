"""When a finished part of the Mac's may be run again (reviewer's rule, 2026-12-22): only if everything that failed in it is on
this closed list, where the harness never got to judge the case. The code decides, from the stored results alone.

A card that is drawn wrong, a key that isn't there, a base that doesn't come back, an alert, a late or undeclared command,
a crash, a watchdog stop, a self-test, a line that can't be read: none is on the list, so the part stays failed. So does a
listed row that sent or opened anything its case doesn't declare. One such row beside a listed one, and nothing is repeated.
At most LIMIT repeats of a part (the plan says so too), each whole, with its reasons written before its first tap
(repeat.json); the joining run works them out again and compares. Every attempt and reason is in the record and the gate's
summary. Standard library only.
"""
import collections, datetime, json, os, re

import ci_assemble

LIMIT = 2
PLUG_CHECK = "checkPlugs"   # the app's own look at the plug: a read, once per opening
TEST_FAILED = 65            # xcodebuild's exit status when a test failed; any other is something else
# (the reason, the whole detail it is written with, whether a tap may have come before it)
REASONS = (("missed window", re.compile(r"TIMING: .+", re.S), True),
           ("stage not set", re.compile(r"(stage|stub) not seeded"), False),
           ("card not placed", re.compile(r"the card isn't on the Home Screen|the widget isn't on the Home Screen \(texts drawn: (?!.*\"Hearth\").*", re.S), False))
CASES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "docs", "tap-matrix", "cases.json")


def declared(case):
    """What the case may send, in all: what its marks name, and what its judged tap has to send."""
    steps, expect = (case.get("target") or {}).get("steps") or [], case.get("expect") or {}
    out = [s for step in steps for s in step.get("sent") or []]
    return out + [expect[k] for k in ("service", "command") if expect.get(k)] * int(expect.get("count") or 1)


def listed(r, cases):
    """The reason this failed result is on the list for, or None."""
    detail = str(r.get("detail"))
    for name, words, tapped in REASONS:
        if not words.fullmatch(detail):
            continue
        facts = r.get("facts")
        if not tapped:
            return name if not facts else None   # written before any tap, so without facts
        case = cases.get(r.get("case"))
        if not case or not isinstance(facts, dict) or not isinstance(facts.get("sent"), list) or facts.get("opens") != []:
            return None
        extra = collections.Counter(facts["sent"]) - collections.Counter(declared(case) + [PLUG_CHECK])
        return None if extra else name
    return None


def reasons(d, part, cases=None):
    """([one line for each failed result, with its reason], None), or ([], why the attempt can't be repeated)."""
    if not part or part.get("finished") is not True:
        return [], "it didn't run to its end"
    if cases is None:
        with open(CASES, encoding="utf-8") as f:
            cases = {c["id"]: c for g in json.load(f)["groups"] for c in g["cases"]}
    failed = [r for r in ci_assemble.read_jsonl(os.path.join(d, "results.jsonl")) if r.get("result") == "failed"]
    out, why = [], {r.get("method"): listed(r, cases) for r in failed}
    for r in failed:
        reason = listed(r, cases)
        if not reason:
            return [], f"{r.get('row')} in {r.get('group')} is a failure ({str(r.get('detail'))[:100]})"
        out.append(f"{r.get('case') or r.get('group')} {r.get('row')}: {reason} ({str(r.get('detail'))[:100]})")
    ends = {m.get("method"): m for m in ci_assemble.read_jsonl(os.path.join(d, "methods.jsonl"))}
    for s in ci_assemble.failure_signs(d, part, part.get("methods") or []):
        if not s["row"] and not (s["exit"] and why.get(s["method"]) and ends[s["method"]].get("rc") == TEST_FAILED and ends[s["method"]].get("faults") == 0):
            return [], s["what"]
    return sorted(out), None if out else "nothing in it failed"


def seconds(iso):
    try:
        return datetime.datetime.strptime(str(iso), "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc).timestamp()
    except ValueError:
        return None


def read(d):
    """The attempt's repeat.json: {} without one, None when it can't be read."""
    path = os.path.join(d, "repeat.json")
    if not os.path.exists(path):
        return {}
    try:
        with open(path, encoding="utf-8") as f:
            note = json.load(f)
    except (OSError, ValueError):
        return None
    return note if isinstance(note, dict) and note else None


def attempt_faults(before, number, d):
    """Why attempt `number` may not follow `before`, the finished attempt ahead of it: (its number, directory, part.json), or None."""
    if d is None:
        return []
    note = read(d)
    if before is None:
        return [] if note == {} else [f"attempt {number} gives a reason for a repeat, and no finished attempt is before it"]
    first, of, part = before
    words, no = reasons(of, part)
    if no:
        return [f"attempt {number} repeats attempt {first}, which had finished: {no}"]
    if not note:
        return [f"attempt {number} repeats attempt {first} without a written reason"]
    if note.get("repeats") != first or note.get("reasons") != words:
        return [f"attempt {number}'s reason isn't what attempt {first} found"]
    written, ended = seconds(note.get("writtenAt")), seconds(part.get("endedAt"))
    taps = [r.get("at") for r in ci_assemble.read_jsonl(os.path.join(d, "results.jsonl"))]
    if written is None or ended is None or written < ended or not all(isinstance(t, (int, float)) and written <= t for t in taps if t is not None):
        return [f"attempt {number}'s reason wasn't written between attempt {first}'s end and its own first result"]
    return []
