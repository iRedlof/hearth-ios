#!/usr/bin/env python3
"""After each method: did a tap send a command to the lock, the alarm, the garage or the charger that no case declares? Then
the run stops by itself (main, 2026-12-24: twelve such commands ran on overnight because the one who watched was hung).

Three checks that don't lean on each other; any one stops the run, and so does whatever can't be read:
  - the failed rows say so themselves (WRONG COMMAND, UNDECLARED, SETUP: before the judged tap);
  - a lock, garage or alarm command in the stub's log names another one than the home's (HOME), or none that can be read: no case
    declares that, however often it may send the command (main, 2026-12-25);
  - the stub's log holds more of a command than the cases the method answered may send, whatever their rows say. It is read on from
    where the check before stopped (MARK), so what comes between two methods is judged with the later one. --late: after the last
    method, when nothing may be sent any more. A method cut short from outside is judged by what it had written (run.sh, `cut`).

Usage: stop_rule.py --cases CASES.json --method M --runner RUNNER.jsonl --log STUB.jsonl --mark MARK --flag STOPPED [--late]
Exit 0: go on. 86: stop, with the reasons in STOPPED. Never 0 on a fault. sim_session.sh stores a stop in the method's results, so
no record made of them can pass. Standard library only.

What it can't do:
  - stop inside a method: it looks when the method has ended.
  - stop GitHub's other shards: the other shards may finish; the run is red and never counts.
  - see what Hearth saves in the brain (PUT /phone/settings): that acts on nothing by itself and doesn't stop the run.
  - tell, by the log alone, a wrong command from the same one that a case declares and never sent: only the row says that.
  - tell, by the log, which script, scene or lamp a command names: only the row sees the wrong one of those. The charger's commands
    name no charger: the home has one, and a wrong or extra word is counted.
"""
import argparse, collections, json, os, re, sys

STOP = 86
NOT_ACTING = {"checkPlugs"}   # the app's own reading of the plugs
# All that is harmless; every other kind of service acts, a new one too (homeassistant.turn_on can open a door, a script can be Goodnight).
# The test home's switches and helpers are a coffee maker, guest mode and the like: test_stop_rule.sh refuses a door, a lock or a charger there.
HARMLESS = {"light", "climate", "fan", "switch", "input_boolean"}
# The one lock, garage door and alarm panel every case means (cases.py): test_stop_rule.sh holds this against all that the cases declare.
HOME = {"lock": "lock.front_door", "cover": "cover.garage_door", "alarm_control_panel": "alarm_control_panel.home_alarm"}
WIDER = {"target", "device_id", "area_id", "floor_id", "label_id"}   # beside an entity, these can move further doors
SAID = re.compile(r"WRONG COMMAND: (.*)|UNDECLARED: sent \[(.*?)\]|before the judged tap: sent \[(.*?)\]", re.S)
LATE = re.compile(r"LATE: sent or opened after the verdict's read: \[(.*?)\] \(was \[(.*?)\]\)", re.S)   # (all, those the verdict had read)


def acts(word):
    """`word`, as the harness names it (lock.unlock, leave): does it act on the lock, the alarm, the garage or the charger?"""
    if word.startswith(("(", "opened ")) or "://" in word:   # the harness's own remark, and a link: no command
        return False
    return word.split(".")[0] not in HARMLESS if "." in word else bool(word) and word.split(" (")[0] not in NOT_ACTING


def sent(entry):
    """The command a line of the stub's log is, or None."""
    path, body = entry.get("path") or "", entry.get("body")
    if entry.get("method") != "POST":
        return None
    if path.startswith("/api/services/"):
        return ".".join(path.split("/")[3:5])
    if path.endswith("/phone/command"):
        return str(body.get("command") or "?") if isinstance(body, dict) else "?"   # unreadable: it may be any of them
    return None


def wrong_door(entries):
    """The lock, garage and alarm commands that name anything but the home's own."""
    out = []
    for entry in entries:
        word, body = sent(entry), entry.get("body")
        own = HOME.get((word or "").split(".")[0])
        named = body.get("entity_id") if isinstance(body, dict) else None
        more = sorted(WIDER & set(body)) if isinstance(body, dict) else []
        if own and (named not in (own, [own]) or more):
            out.append(f"{word} named {named or 'nothing that can be read'}{''.join(' and a ' + m for m in more)}, not {own} alone")
    return out


def may_send(case):
    """The most of each command one case declares: its set-up steps' and the judged tap's."""
    most, expect = collections.Counter(), case["expect"]
    for step in case["target"].get("steps") or []:
        most.update(step.get("sent") or [])
    for word in {expect.get("command"), expect.get("service")} - {None}:
        most[word] += expect["count"] if "count" in expect else expect.get("posts", 1)
    return most


def said_wrong(rows):
    """The failed rows that name a command of ours no case declares."""
    out = []
    for r in rows:
        for m in SAID.finditer(r.get("detail") or "") if r.get("result") == "failed" else ():
            words = re.findall(r"[a-z_]+\.[a-z_]+|\"[^\"]+\"", m[0]) if m[1] is None else re.split(r"[,;] ?", m[1].split("; ")[0])
            named = [w.strip('" ') for w in words if acts(w.strip('" '))]
            if named:
                out.append(f"{r.get('case') or r.get('group')} {r.get('row')} says: {', '.join(named)}")
        for m in LATE.finditer(r.get("detail") or "") if r.get("result") == "failed" else ():
            every, read = (collections.Counter(re.findall(r'"([^"]+)"', part)) for part in m.groups())
            named = [w for w in (every - read) if acts(w)]
            if named:
                out.append(f"{r.get('case') or r.get('group')} {r.get('row')} says, late: {', '.join(named)}")
    return out


def swept(group, rows):
    """What a sweep's own taps may send: one tap a result, judged by the rule whose words match the key it names."""
    rules = [r for r in (group.get("discover") or {}).get("rules") or [] if r.get("match") and r["expect"].get("outcome") == "sends"]
    most = collections.Counter()
    for row in rows:
        kind, _, key = str(row.get("target")).partition(" ")
        if row.get("case") is None and row.get("group") == group["id"] and kind == "button":
            for rule in [r for r in rules if r.get("row") == row.get("row") and re.search(r["match"], key)][:1]:
                most.update(may_send({"expect": rule["expect"], "target": {}}))
    return most


def too_many(groups, rows, ended, entries):
    """What the log holds beyond all that the answered cases may send. A method that ended early has one more: the case it was in."""
    cases = [c for g in groups for c in g["cases"]]
    answered = {r.get("case") for r in rows}
    ran = [c for c in cases if c["id"] in answered] + ([] if ended else [c for c in cases if c["id"] not in answered][:1])
    most = sum([may_send(c) for c in ran] + [swept(g, rows) for g in groups], collections.Counter())
    seen = collections.Counter(w for w in map(sent, entries) if w and acts(w))
    return [f"{w} reached the home {n} times, the cases may send {most[w]}" for w, n in sorted(seen.items()) if n > most[w]]


def reasons(groups, rows, ended, entries):
    return said_wrong(rows) + wrong_door(entries) + too_many(groups, rows, ended, entries)


def lines(path):
    with open(path, encoding="utf-8") as f:
        return [json.loads(l) for l in f if l.strip()]


def unread(path, mark):
    """(what the log holds since the last check, how many lines it has now). A line still being written is left for the next one."""
    with open(mark, encoding="utf-8") as f:
        start = int(f.read())
    with open(path, encoding="utf-8") as f:
        whole = f.read().split("\n")[:-1]
    if not 0 <= start <= len(whole):
        raise ValueError(f"the log has {len(whole)} lines, {start} were read before")
    return [json.loads(l) for l in whole[start:] if l.strip()], len(whole)


def main():
    ap = argparse.ArgumentParser()
    for a in ("--cases", "--method", "--runner", "--log", "--mark", "--flag"):
        ap.add_argument(a, required=True)
    ap.add_argument("--late", action="store_true")
    a = ap.parse_args()
    try:
        with open(a.cases, encoding="utf-8") as f:
            groups = [g for g in json.load(f)["groups"] if g["method"] == a.method and not a.late]
        rows = [r for r in lines(a.runner) if "result" in r] if os.path.exists(a.runner) and not a.late else []   # none: it broke off before its first
        entries, read = unread(a.log, a.mark)
        answered = {r.get("case") for r in rows}
        why = [("after it had ended: " if a.late else "") + w for w in reasons(groups, rows, all(c["id"] in answered for g in groups for c in g["cases"]), entries)]
        with open(a.mark, "w", encoding="utf-8") as f:
            f.write(str(read))
    except Exception as e:   # not to be told apart from a wrong command, so it stops the run too
        why = [f"can't be checked: {type(e).__name__}: {e}"]
    if not why:
        return 0
    with open(a.flag, "a", encoding="utf-8") as f:
        f.write("".join(f"{a.method}: {w}\n" for w in why))
    print("\n".join(why))
    return STOP


if __name__ == "__main__":
    sys.exit(main())
