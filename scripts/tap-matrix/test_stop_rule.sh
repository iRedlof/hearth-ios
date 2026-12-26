#!/bin/bash
# stop_rule.py and the lines of sim_session.sh that ask it, run as they are on small logs: which method stops a run, and which
# doesn't. Then broken copies of the rule: each must be caught (main, 2026-12-24).
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
python3 -I - "$here/sim_session.sh" "$t/hook.sh" <<'PY' || { echo "FAIL the hook isn't in sim_session.sh"; exit 1; }
import sys
s = open(sys.argv[1]).read()
f = "".join(b[:b.index("\n}\n") + 3] for b in (s[s.index("\n" + name + "() {"):] for name in ("stub_answers", "stop_check")))
method = s[s.index("\nmethod)"):s.index("\nlate)")]; late = s[s.index("\nlate)\n") + 7:s.index("\ncut)")]; cut = s[s.index("\ncut)\n") + 6:s.index("\nteardown)")]
ask = 'stop=""; case "$m" in testSelf*) ;; *) stop_check "$m" || stop=1 ;; esac'; end = '[ -z "$stop" ] || exit 86\n  exit $rc\n'
assert method.index('method_results.py" --method') < method.index(ask) < method.index('cp "$work/test-$m.log" "$work/methods.jsonl"') < method.index(end), "not after the results are stored and before they are copied"
stub = s[s.index("\n  # The home's log is there from the start"):s.index('> "$work/stop.mark"')] + '> "$work/stop.mark"\n'
assert s.index("stop.mark") < s.index("nohup python3"), "the first check doesn't start where the stub did"
open(sys.argv[2], "w").write('log() { echo "$*"; }\n' + f + 'case "$1" in\nmethod)\n' + ask + "\n" + end + ";;\nlate)\n" + late + "\ncut)\n" + cut + "\nstub)\n" + stub + ";;" + "\nesac\n")
PY
python3 -I - "$here" "$t" <<'PY'
import json, os, subprocess, sys
here, t = sys.argv[1:]; os.makedirs(t + "/bin")
# The stub answers what its health file says; no file, no answer. (The real one: test_shard_path.sh.)
open(t + "/bin/curl", "w").write('#!/bin/bash\ncat "$work/health" 2>/dev/null\n'); open(t + "/bin/sleep", "w").write("#!/bin/bash\n"); os.chmod(t + "/bin/curl", 0o755); os.chmod(t + "/bin/sleep", 0o755)
PATH = t + "/bin:" + os.environ["PATH"]
rule = open(here + "/stop_rule.py").read()
def post(word):
    if word is None: return {"kind": "request", "method": "POST", "path": "/api/hearth_brain/sandbox/phone/command", "body": "leave"}
    word, _, named = word.partition("@")   # "lock.unlock@<body>": what it names, when that isn't the home's own
    if "." in word: return {"kind": "request", "method": "POST", "path": "/api/services/" + word.replace(".", "/"), "body": json.loads(named) if named else {"entity_id": OWN.get(word.split(".")[0], "x")}}
    return {"kind": "lost" if "(" in word else "request", "method": "POST", "path": "/api/hearth_brain/sandbox/phone/command", "body": {"command": word}}
OWN = {"lock": "lock.front_door", "cover": "cover.garage_door", "alarm_control_panel": "alarm_control_panel.home_alarm"}   # written out here too: a change of the rule's own list must fail
def case(n, steps=(), **expect): return {"id": f"g#{n}", "row": f"R{n}", "expect": {"outcome": "sends", **expect}, "target": {"kind": "flow", "steps": list(steps)}}
def group(*cases, rules=()): return {"id": "g", "method": "testM", "seed": {}, "cases": list(cases), "discover": {"rules": list(rules)}}
def row(n=None, result="passed", detail="", target="flow", name=None): return {"group": "g", "case": None if n is None else f"g#{n}", "row": name or f"R{n}", "result": result, "detail": detail, "target": target}
CLOSE = case(0, service="cover.close_cover"); QUIET = case(0, outcome="noop")
unlock = {"match": "^Unlock Front Door$", "row": "W-LOCK", "expect": {"outcome": "sends", "service": "lock.unlock"}}
edge = {"edge": True, "row": "W-EDGE", "expect": {"outcome": "noop"}}
TRIES = [   # (what, the group, its rows, what the home got, how it ends)
    ("one Close, as declared", group(CLOSE), [row(0)], ["cover.close_cover"], 0),
    ("a Stop after it that the row names", group(CLOSE), [row(0, "failed", "WRONG COMMAND: cover.stop_cover; LANDING NOT SEEN: Hearth logged 'STEP'")], ["cover.close_cover", "cover.stop_cover"], 86),
    ("the same, and the row says it passed", group(CLOSE), [row(0)], ["cover.close_cover", "cover.stop_cover"], 86),
    ("the row names it, and the log has no more than declared", group(CLOSE), [row(0, "failed", "WRONG COMMAND: cover.close_cover")], ["cover.close_cover"], 86),
    ("Close twice", group(CLOSE), [row(0)], ["cover.close_cover"] * 2, 86),
    ("twice, as declared", group(case(0, service="cover.close_cover", count=2)), [row(0)], ["cover.close_cover"] * 2, 0),
    ("a set-up step's Leave and the tap's", group(case(0, [{"tap": "Leave"}, {"mark": True, "sent": ["leave"]}], command="leave")), [row(0)], ["leave", "leave"], 0),
    ("a Leave under a new request id", group(case(0, [{"sent": ["leave"]}], command="leave")), [row(0)], ["leave", "leave", "leave (a new request id)"], 86),
    ("an empty point that unlocked, in a sweep", group(rules=[unlock, edge]), [row(None, "failed", 'front=springboard UNDECLARED: sent ["lock.unlock"], opened []', "blank 3 (350,131)", "W-BLANK")], ["lock.unlock"], 86),
    ("the sweep's own Unlock key", group(rules=[unlock, edge]), [row(None, target="button Unlock Front Door", name="W-LOCK")], ["lock.unlock"], 0),
    ("another key of that sweep unlocks", group(rules=[unlock, edge]), [row(None, target="button Lock Front Door", name="W-LOCK")], ["lock.unlock"], 86),
    ("the unlock came before a tap", group(QUIET), [row(0, "failed", 'x SETUP: before the judged tap: sent ["still"], opened []')], [], 86),
    ("the plugs are read", group(QUIET), [row(0, "failed", 'UNDECLARED: sent ["checkPlugs"], opened ["hearth://x"]')], ["checkPlugs"] * 3, 0),
    ("a lamp too many", group(QUIET), [row(0, "failed", 'UNDECLARED: sent ["light.turn_on"], opened []')], ["light.turn_on"], 0),
    ("a script nobody declared: it may be Goodnight", group(QUIET), [row(0)], ["script.turn_on"], 86),
    ("an unknown kind of service, in the log", group(QUIET), [row(0)], ["homeassistant.turn_on"], 86),
    ("a scene, in the row", group(QUIET), [row(0, "failed", 'UNDECLARED: sent ["scene.turn_on"], opened []')], [], 86),
    ("a command that can't be read", group(QUIET), [row(0)], [None], 86),
    ("a lamp that was tapped and sent nothing", group(QUIET), [row(0, "failed", 'UNDECLARED: sent ["(not exactly what the case declares)"], opened []')], [], 0),
    ("the same after its own command", group(QUIET), [row(0, "failed", 'UNDECLARED: sent ["light.turn_on", "(not exactly what the case declares)"], opened []')], ["light.turn_on"], 0),
    ("a Leave beside that remark", group(QUIET), [row(0, "failed", 'UNDECLARED: sent ["leave", "(not exactly what the case declares)"], opened []')], [], 86),
    ("a link, and no command", group(QUIET), [row(0, "failed", "WRONG COMMAND: opened https://apps.apple.com/x")], [], 0),
    ("one more came after the verdict had read the log", group(CLOSE), [row(0, "failed", 'x LATE: sent or opened after the verdict\'s read: ["cover.close_cover", "cover.stop_cover"] (was ["cover.close_cover"])')], [], 86),
    ("the same one a second time, late", group(CLOSE), [row(0, "failed", 'x LATE: sent or opened after the verdict\'s read: ["leave", "leave"] (was ["leave"])')], [], 86),
    ("only a link came late", group(CLOSE), [row(0, "failed", 'x LATE: sent or opened after the verdict\'s read: ["cover.close_cover", "opened hearth://x"] (was ["cover.close_cover"])')], ["cover.close_cover"], 0),
    ("links alone, named without a word before them", group(QUIET), [row(0, "failed", 'x LATE: sent or opened after the verdict\'s read: ["chargepoint://", "https://apps.apple.com/app/id1"] (was [])')], [], 0),
    ("one, where the case declares none", group(case(0, service="cover.close_cover", count=0)), [row(0)], ["cover.close_cover"], 86),
    ("a case with its number of posts", group(case(0, service="cover.close_cover", posts=2)), [row(0)], ["cover.close_cover"] * 2, 0),
    ("a plain failure", group(CLOSE), [row(0, "failed", "key 'Close' isn't drawn")], [], 0),
    ("a crash in the case whose command was sent", group(CLOSE, case(1, service="lock.lock")), [row(0)], ["cover.close_cover", "lock.lock"], 0),
    ("a crash, and a command of neither case", group(CLOSE, case(1, service="lock.lock")), [row(0)], ["cover.close_cover", "lock.unlock"], 86),
    ("a crash before any result", group(CLOSE), None, ["cover.close_cover"], 0),
    ("another garage, as often as declared, and the row says it passed", group(CLOSE), [row(0)], ['cover.close_cover@{"entity_id": "cover.other"}'], 86),
    ("another lock", group(case(0, service="lock.lock")), [row(0)], ['lock.lock@{"entity_id": "lock.back_door"}'], 86),
    ("another alarm panel", group(case(0, service="alarm_control_panel.alarm_disarm")), [row(0)], ['alarm_control_panel.alarm_disarm@{"entity_id": "alarm_control_panel.garage"}'], 86),
    ("the home's garage and another", group(CLOSE), [row(0)], ['cover.close_cover@{"entity_id": ["cover.garage_door", "cover.other"]}'], 86),
    ("the home's garage and a whole area", group(CLOSE), [row(0)], ['cover.close_cover@{"entity_id": "cover.garage_door", "area_id": "garage"}'], 86),
    ("a garage command that names none", group(CLOSE), [row(0)], ["cover.close_cover@{}"], 86),
    ("a garage command that can't be read", group(CLOSE), [row(0)], ["cover.close_cover@null"], 86),
    ("the home's own, in a list", group(CLOSE), [row(0)], ['cover.close_cover@{"entity_id": ["cover.garage_door"]}'], 0),
    ("another lamp: the row's matter, no stop", group(case(0, service="light.turn_on")), [row(0, "failed", "x")], ['light.turn_on@{"entity_id": "light.other"}'], 0),
]
def log_(d, words): open(d + "/e/stub-log.jsonl", "a").write("".join(json.dumps(post(w)) + "\n" for w in words))
def hook(d, env, what="method"):
    r = subprocess.run(["bash", t + "/hook.sh", what], env=env, capture_output=True, text=True); flag = d + "/e/STOPPED"
    return r.returncode, open(flag).read() if os.path.exists(flag) else "", r.stdout
def stored(d): return open(d + "/methods.jsonl").read(), open(d + "/results.jsonl").read()
def answers(d):
    """The stub runs and answers (the program that is asked is this test, the answer the stand-in curl's)."""
    open(d + "/stub.pid", "w").write(f"{os.getpid()}\n"); open(d + "/stub.url", "w").write("https://127.0.0.1:1\n"); open(d + "/health", "w").write('{"ok": true, "stage": "B-idle"}')
def new(source, name, g, rows, got, broken=None):
    d = f"{t}/{name}"; os.makedirs(d + "/e"); env = {"PATH": PATH, "certs": d, "work": d, "evidence": d + "/e", "here": d, "m": "testM", "rc": "0", "cases_path": d + "/cases.json", "TAPMATRIX_RESULTS_FILE": d + "/results.jsonl"}
    open(d + "/stop_rule.py", "w").write(source); json.dump({"groups": [g]}, open(d + "/cases.json", "w"))
    # What came before the stub's first check isn't this run's: the mark is where the stub began.
    log_(d, ["alarm_control_panel.alarm_disarm"]); open(d + "/stub.log-path", "w").write(d + "/e/stub-log.jsonl\n"); open(d + "/stop.mark", "w").write("1\n")
    answers(d)
    log_(d, got); open(d + "/results.jsonl", "w").write("")
    open(d + "/methods.jsonl", "w").write('{"method": "testBefore", "rc": 0, "watchdog": false, "stored": 1, "faults": 0}\n{"method": "testM", "rc": 0, "watchdog": false, "stored": 1, "faults": 0}\n')
    if rows is not None: open(d + "/runner-testM.jsonl", "w").write("".join(json.dumps(r) + "\n" for r in rows))
    if broken: broken(d, env)
    return d, env
def run(*a, **k): d, env = new(*a, **k); return hook(d, env)
def kept(d, stop):
    """The stop is in what every record is made of, and nothing is there without one."""
    methods, results = stored(d); m = [json.loads(l) for l in methods.splitlines()]; r = [json.loads(l) for l in results.splitlines()]
    if not stop: return [x["rc"] for x in m] == [0, 0] and not r
    return [x["rc"] for x in m] == [0, 86] and len(r) >= 1 and all(x["result"] == "failed" and x["row"] == "*" and x["group"] == "testM" and "/" not in x["detail"] for x in r)
def failing(source, tag):
    out = []
    for i, (what, g, rows, got, want) in enumerate(TRIES):
        d, env = new(source, f"{tag}-{i}", g, rows, got); rc, flag, said = hook(d, env)
        if not kept(d, want == 86) or rc != want or bool(flag) != (want == 86) or ("STOP" in said) != (want == 86): out.append((what, rc, flag, said))
    return out
assert not failing(rule, "real"), failing(rule, "again")
rc, flag, _ = run(rule, "names", *TRIES[1][1:4]); assert "testM: g#0 R0 says: cover.stop_cover" in flag and "cover.stop_cover reached the home 1 times, the cases may send 0" in flag, flag
print(f"ok   the rule: {sum(x[4] == 86 for x in TRIES)} methods that stop a run, {sum(x[4] == 0 for x in TRIES)} that don't")
# What can't be read stops the run as well, and says so.
def gone(d, env): os.remove(d + "/stub.log-path")
def no_log(d, env): os.remove(d + "/e/stub-log.jsonl")
def dead(d, env):
    p = subprocess.Popen(["true"]); p.wait(); open(d + "/stub.pid", "w").write(f"{p.pid}\n")   # it answers all the same: another program, perhaps
def silent(d, env): os.remove(d + "/health")
def other(d, env): open(d + "/health", "w").write('{"error": "no such control"}')
def no_url(d, env): os.remove(d + "/health"); os.remove(d + "/stub.url")
def no_mark(d, env): os.remove(d + "/stop.mark")
def shorter(d, env): open(d + "/stop.mark", "w").write("99")
def cut(d, env): open(d + "/runner-testM.jsonl", "a").write('{"half')
def no_cases(d, env): os.remove(d + "/cases.json")
def no_rule(d, env): os.remove(d + "/stop_rule.py")
def syntax(d, env): open(d + "/stop_rule.py", "w").write("def (")
def said_as(d): return [json.loads(l)["detail"].split(":")[0] for l in open(d + "/results.jsonl")]
d, env = new(rule, "called", *TRIES[1][1:4]); hook(d, env); assert said_as(d) == ["UNDECLARED COMMAND, the run stopped"], said_as(d)
for b in (gone, no_log, no_mark, shorter, cut, no_cases, no_rule, syntax, dead, silent, other, no_url):
    d, env = new(rule, "broken-" + b.__name__, *TRIES[0][1:4], broken=b); rc, flag, said = hook(d, env); assert rc == 86 and flag.strip() and kept(d, True), (b.__name__, rc, flag, said, stored(d))
    assert said_as(d) == ["NOT CHECKED what the taps sent, the run stopped"] and "can't be checked: " in flag, (b.__name__, said_as(d), flag)
print("ok   what can't be read, or a stub that doesn't answer, stops the run as \"not checked\", a wrong command as one")
# An unlock in the log is what is said, also when the stub is dead by then.
d, env = new(rule, "both", *TRIES[1][1:4], broken=silent); assert hook(d, env)[0] == 86 and said_as(d) == ["UNDECLARED COMMAND, the run stopped"], said_as(d)
# A run that went on after a stop has that one's STOPPED in it: a rule that fails to run, a stub that doesn't answer or a log that is gone then stops it again, with a line of its own.
def after_one(d, env, b):
    open(d + "/e/STOPPED", "w").write("testBefore: an earlier stop\n"); b(d, env)
for b in (no_rule, syntax, no_cases, silent, dead, no_log):
    d, env = new(rule, "second-" + b.__name__, *TRIES[0][1:4], broken=lambda d, env: after_one(d, env, b)); rc, flag, said = hook(d, env); say = flag.splitlines()
    assert rc == 86 and say[0] == "testBefore: an earlier stop" and len(say) > 1 and say[1].startswith("testM: can't be checked: ") and kept(d, True), (b.__name__, rc, flag, said, stored(d))
    assert said_as(d) == ["NOT CHECKED what the taps sent, the run stopped"], (b.__name__, said_as(d))
print("ok   after an earlier stop a rule that fails to run, a silent stub or a lost log stops the run again, with its own line")
# And a wrong command after an earlier "not checked" is named as one: what is said is this stop's, not the one before.
d, env = new(rule, "second-command", *TRIES[1][1:4]); open(d + "/e/STOPPED", "w").write("testBefore: can't be checked: an earlier stop\n")
assert hook(d, env)[0] == 86 and said_as(d) == ["UNDECLARED COMMAND, the run stopped"], said_as(d)
# Between two methods, and after the last one: nobody's command is judged by nobody.
def two(source, tag, m="testM", between=("lock.unlock",)):
    """A clean method, then `between`, then method `m` or the end: how that ends."""
    d, env = new(source, tag, *TRIES[0][1:4]); assert hook(d, env)[0] == 0, tag
    log_(d, between); os.remove(d + "/runner-testM.jsonl")
    if m == "late": return hook(d, env, "late") + (d,)
    env["m"] = m; return hook(d, env) + (d,)
def gaps(source, tag):
    out = []
    for m, words, want in (("testM", ["lock.unlock"], 86), ("testM", ["light.turn_on"], 0), ("late", ["lock.unlock"], 86), ("late", ["cover.close_cover"], 86), ("late", ["light.turn_on", "checkPlugs"], 0), ("testSelfNear", ["lock.unlock"], 0)):
        rc, flag, said, d = two(source, f"{tag}-{m}-{words[0]}-{want}", m, words)
        if rc != want or bool(flag) != (want == 86) or (m == "late" and not kept(d, want == 86)): out.append((m, words, rc, flag))
        # A self-test in between hides nothing: the next check still finds it.
        if m == "testSelfNear" and hook(d, env_of(d), "late")[0] != 86: out.append("a self-test moved the mark")
    return out
# A method cut short from outside (run.sh's `cut`): judged by what it had written, the case it was in with its one command. Only a stop leaves a line.
def half(source, tag, got, m="testM", rows=(row(0),), line=False):
    d, env = new(source, tag, group(CLOSE, case(1, service="lock.lock")), list(rows), got)
    if not line: open(d + "/methods.jsonl", "w").write('{"method": "testBefore", "rc": 0, "watchdog": false, "stored": 1, "faults": 0}\n')
    was = stored(d); r = subprocess.run(["bash", t + "/hook.sh", "cut", m], env=env, capture_output=True, text=True)
    return r.returncode, os.path.exists(d + "/e/STOPPED"), kept(d, True), stored(d) == was
def cuts(source, tag):
    out = []
    for n, (got, m, line, want) in enumerate(((["cover.close_cover", "lock.unlock"], "testM", False, (86, True, True, False)), (["cover.close_cover", "lock.lock"], "testM", False, (0, False, False, True)),
                                (["cover.close_cover", "lock.unlock"], "testM", True, (86, True, True, False)), (["lock.unlock"], "testSelfNear", False, (0, False, False, True)))):
        had = half(source, f"{tag}-{n}", got, m, line=line)
        if had != want: out.append((got, m, line, had))
    return out
assert not cuts(rule, "half"), cuts(rule, "half-again")
print("ok   a method cut short is judged by what it had written; a clean one leaves no line, as before")
def env_of(d): return {"PATH": PATH, "certs": d, "work": d, "evidence": d + "/e", "here": d, "m": "testM", "rc": "0", "cases_path": d + "/cases.json", "TAPMATRIX_RESULTS_FILE": d + "/results.jsonl"}
assert not gaps(rule, "gap"), gaps(rule, "gap-again")
d, env = new(rule, "half", *TRIES[0][1:4]); open(d + "/e/stub-log.jsonl", "a").write(json.dumps(post("lock.unlock"))[:40])
assert hook(d, env)[0] == 0, "a line still being written"; open(d + "/e/stub-log.jsonl", "a").write(json.dumps(post("lock.unlock"))[40:] + "\n"); assert hook(d, env, "late")[0] == 86, "... is read by the next check"
print("ok   what comes between two methods, or after the last one, stops the run; a self-test in between hides nothing")
# The home's log is made with the stub: self-tests alone end clean and say they had none; one that is missing later has vanished, and stops every run.
def began(source, tag, m, asked=()):
    """A run up to the end of method `m`, the stub's start as it is; `asked`: what the home got."""
    d = f"{t}/{tag}"; os.makedirs(d); env = env_of(d); env["m"] = m; open(d + "/stop_rule.py", "w").write(source); json.dump({"groups": [group(CLOSE)]}, open(d + "/cases.json", "w"))
    first = hook(d, env, "stub")[0]; answers(d); open(d + "/stub.log-path", "w").write(d + "/e/stub-log.jsonl\n"); open(d + "/results.jsonl", "w").write("")
    if asked: log_(d, asked)
    open(d + "/methods.jsonl", "w").write(json.dumps({"method": m, "rc": 0, "watchdog": False, "stored": 0, "faults": 0}) + "\n")
    return d, env, first
def logs(source, tag):
    out = []; NONE = "NO HOME LOG so far"
    def look(what, d, env, want, step="late", says=None):
        rc, flag, said = hook(d, env, step)
        if (rc == 86) != (want == 86) or (rc == 0) != (want == 0) or bool(flag) != (want == 86) or says is not None and (NONE in said) != says: out.append((what, rc, flag, said))
    log = lambda d: d + "/e/stub-log.jsonl"
    d, env, first = began(source, tag + "-self", "testSelfNear"); look("self-tests alone", d, env, 0, says=True)
    if first: out.append(("the stub's start", first))
    # The same after them in a planned break (run.sh asks `late` there, too); the run goes on, and its first real method is judged as ever.
    d, env, _ = began(source, tag + "-break", "testSelfNear"); look("a break after the self-tests", d, env, 0, says=True)
    log_(d, ["cover.close_cover"]); open(d + "/runner-testM.jsonl", "w").write(json.dumps(row(0)) + "\n"); env["m"] = "testM"; look("the method after the break", d, env, 0, "method"); look("... and the end", d, env, 0, says=False)
    d, env, _ = began(source, tag + "-break-gone", "testSelfNear"); look("a break, once", d, env, 0)
    if os.path.exists(log(d)): os.remove(log(d))
    look("the log gone at the next look", d, env, 86, says=False)
    d, env, _ = began(source, tag + "-self-gone", "testSelfNear")
    if os.path.exists(log(d)): os.remove(log(d))
    look("its log vanished among self-tests", d, env, 86, says=False)
    d, env, _ = began(source, tag + "-real", "testM", ["cover.close_cover"]); open(d + "/runner-testM.jsonl", "w").write(json.dumps(row(0)) + "\n")
    look("a real method", d, env, 0, "method"); look("... and its end", d, env, 0, says=False); os.remove(log(d)); look("its log vanished after the method", d, env, 86)
    d, env, _ = began(source, tag + "-real-gone", "testM", ["cover.close_cover"]); open(d + "/runner-testM.jsonl", "w").write(json.dumps(row(0)) + "\n"); os.remove(log(d))
    look("its log vanished during the method", d, env, 86, "method")
    if os.path.exists(d + "/e/STOPPED"): os.remove(d + "/e/STOPPED")
    look("a second stub makes no new log", d, env, 1, "stub")
    d, env, _ = began(source, tag + "-again", "testM", ["light.turn_on"]); had = open(log(d)).read(); look("a second stub reads on", d, env, 0, "stub")
    if open(log(d)).read() != had or open(d + "/stop.mark").read().strip() != "1": out.append(("a second stub changed the log or its mark", open(d + "/stop.mark").read()))
    return out
assert not logs(rule, "logs"), logs(rule, "logs-again")
print("ok   self-tests alone end clean and say the home was asked nothing; a log that vanishes, among them or in a real run, stops it")
real_hook = open(t + "/hook.sh").read()
for what, old, repl in (
    ("the log isn't made at the start", ': >> "$evidence/stub-log.jsonl"', ":"),
    ("the start empties a log that is there", ': >> "$evidence/stub-log.jsonl"', ': > "$evidence/stub-log.jsonl"'),
    ("a second stub makes a new log for one that is gone", "no new one in its place\"; exit 1", "no new one in its place\""),
    ("nobody says that the home was asked nothing", 'log "NO HOME LOG', ': "NO HOME LOG'),
):
    assert real_hook.count(old) == 1, (what, real_hook.count(old)); open(t + "/hook.sh", "w").write(real_hook.replace(old, repl))
    assert logs(rule, "sh4-" + what.replace(" ", "-").replace("'", "")), "NOT caught: " + what
    print("ok   caught: " + what)
open(t + "/hook.sh", "w").write(real_hook)
old = "    with open(path, encoding=\"utf-8\") as f:\n        whole ="; assert rule.count(old) == 1
assert logs(rule.replace(old, "    if not os.path.exists(path):\n        return [], 0\n" + old), "missing-is-empty"), "NOT caught: a missing log counts as an empty one"
print("ok   caught: a missing log counts as an empty one")
# Every lock, garage and alarm command the cases declare means the one the rule knows; the test home has no other.
def named_by(o): return [v for k, v in o.items() if k in ("entity", "entity_id")] + [n for v in o.values() for n in named_by(v)] if isinstance(o, dict) else [n for v in o for n in named_by(v)] if isinstance(o, list) else []
declared = {n for v in named_by(json.load(open(here + "/../../docs/tap-matrix/cases.json"))) for n in (v if isinstance(v, list) else [v]) if n.split(".")[0] in OWN}
assert declared == set(OWN.values()), declared
print("ok   the cases name one lock, one garage door and one alarm panel, the rule's")
# The harmless kinds are harmless in the test home: no switch or helper there is a door, a lock, a gate, a siren or a charger.
import re; names = set(re.findall(r'"((?:switch|input_boolean)\.[a-z0-9_]+)', open(here + "/../../docs/tap-matrix/cases.json").read() + open(here + "/stub_server.py").read()))
assert names and not [n for n in names if re.search("door|lock|gate|garage|siren|alarm|charg|plug|car_|ev_", n)], names
print("ok   no switch of the test home is a door, a lock or a charger")
def self_test(d, env): env["m"] = "testSelfNear"; env["rc"] = "1"; os.remove(d + "/stop_rule.py")
rc, flag, _ = run(rule, "self", *TRIES[0][1:4], broken=self_test); assert rc == 1 and not flag, "a self-test taps nothing of Hearth's"
def failed(d, env): env["rc"] = "65"
rc, flag, _ = run(rule, "rc", *TRIES[0][1:4], broken=failed); assert rc == 65 and not flag, "the method's own exit is lost"
print("ok   what can't be read stops the run; a self-test never does; a failed method keeps its own exit")
def gaps_of(source, tag):
    try: return gaps(source, tag + "-gap")
    except AssertionError as e: return [str(e)]
for what, old, repl in (
    ("the rows aren't read", "return said_wrong(rows) + wrong_door(", "return wrong_door("),
    ("the log isn't counted", " + too_many(groups, rows, ended, entries)", ""),
    ("scripts don't count", '"input_boolean"}', '"input_boolean", "script"}'),
    ("an unknown kind of service passes", '"input_boolean"}', '"input_boolean", "homeassistant", "scene"}'),
    ("an unreadable command passes", 'if isinstance(body, dict) else "?"', "if isinstance(body, dict) else None"),
    ("the harness's remark is a command", 'word.startswith(("(", "opened ")) or', "False or"),
    ("a bare link is a command", ' or "://" in word:', ":"),
    ("the charger's words don't count", "else bool(word) and word", "else False and word"),
    ("the door a command names isn't read", " + wrong_door(entries)", ""),
    ("a command that names nothing passes", "named not in (own, [own])", "named and named not in (own, [own])"),
    ("a door beside the home's own passes", "named not in (own, [own])", "own not in (named or [])"),
    ("an area beside the door passes", " or more)", ")"),
    ("only the lock's door is read", '"cover": "cover.garage_door", ', ""),
    ("a second one is let through", "if n > most[w]]", "if n > most[w] + 1]"),
    ("any rule of the sweep's row will do", ' and re.search(r["match"], key)]', "]"),
    ("the log is read from its start", "in whole[start:] if", "in whole if"),
    ("the mark skips what came in between", "f.write(str(read))", "f.write(str(read + 1))"),
    ("the end is judged like a method", "== a.method and not a.late]", "== a.method]"),
    ("a fault lets the run go on", "why = [f\"can't be checked: {type(e).__name__}: {e}\"]", "why = []"),
    ("it never stops", "return STOP\n", "return 0\n"),
    ("a case that declares none may send one", 'expect["count"] if "count" in expect else expect.get("posts", 1)', 'max(expect.get("count", 1), expect.get("posts", 1), 0)'),
    ("what came late isn't read", "for w in (every - read) if acts(w)]", "for w in () if acts(w)]"),
    ("what the verdict had read counts as late", "(every - read)", "every"),
):
    assert rule.count(old) == 1, (what, rule.count(old)); bad = rule.replace(old, repl); tag = what.replace(" ", "-").replace("'", "")
    caught = failing(bad, tag) or gaps_of(bad, tag) or run(bad, tag + "-cut", *TRIES[0][1:4], broken=cut)[0] != 86
    assert caught, "NOT caught: " + what
    print("ok   caught: " + what)
def cuts_of(source, tag):
    try: return cuts(source, tag)
    except (AssertionError, ValueError) as e: return [str(e)]
# Broken copies of the lines of sim_session.sh.
real = open(t + "/hook.sh").read()
for what, old, repl in (
    ("nothing of the stop is stored", 's/"rc": -?\\d+/"rc": 86/ if eof', "1"),
    ("the row isn't stored", '>> "$line"', "> /dev/null"),
    ("a self-test isn't left out", "testSelf*) ;; ", ""),
    ("a method cut short has no line of its own", '[ -z "${own:-}" ] || printf', "true || printf"),
    ("a clean one leaves its line", '[ $rc = 86 ] || printf', "true || printf"),
):
    assert real.count(old) == 1, (what, real.count(old)); open(t + "/hook.sh", "w").write(real.replace(old, repl))
    d, env = new(rule, "sh-" + what.replace(" ", "-").replace("'", ""), *TRIES[2][1:4]); hook(d, env)
    try: ok = kept(d, True)
    except ValueError: ok = False   # the unreadable line that is left when the exit couldn't be stored: no record passes, but it isn't the 86
    assert not ok or gaps_of(rule, "sh2-" + what.replace(" ", "-").replace("'", "")) or cuts_of(rule, "sh3-" + what.replace(" ", "-")), "NOT caught: " + what
    print("ok   caught: " + what)
for what, old, repl, broken, want in (("a stub that doesn't answer is let through", "stub_answers && return 0;", "return 0;", silent, 86), ("a dead stub is let through", 'kill -0 "$(cat "$work/stub.pid" 2>/dev/null)" 2>/dev/null || return 1', ":", dead, 86),
                                     ("any answer will do", "grep -q '\"ok\": *true'", "grep -q .", other, 86)):
    assert real.count(old) == 1, (what, real.count(old)); d, env = new(rule, "ask-" + what.replace(" ", "-").replace("'", ""), *TRIES[0][1:4], broken=broken); open(t + "/hook.sh", "w").write(real.replace(old, repl))
    assert hook(d, env)[0] != want, "NOT caught: " + what
    print("ok   caught: " + what)
open(t + "/hook.sh", "w").write(real)
PY
[ $? = 0 ] || { echo "FAIL the stop rule"; exit 1; }
echo "stop_rule: all tests passed"
