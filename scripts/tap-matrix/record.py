#!/usr/bin/env python3
"""Writes the tap-matrix pass record `releases/ios/<sha>.json` from one run (scripts/tap-matrix/run.sh).

Inputs: the run's results (TAPMATRIX-RESULT lines, JSONL), cases.json, the compiled intent table and
the coverage guard's summary. A row passes only when it had at least one case and every case passed;
a row not automated counts as `notRun` (or `substitute` where cases.json says the substitute is
approved). `result` is "passed" only with: 0 failed rows, 0 notRun rows, 0 unmapped anchors, 0
drawn elements no row covers (UNMAPPED-*), 0 harness faults, and failures only on rows listed in
docs/tap-matrix/known-failing.json (each naming its bug and an owner ruling; empty by default).

The record is never overwritten (an existing file is an error). Standard library only.
Usage: record.py --sha SHA --results R.jsonl --coverage C.json --out releases/ios/SHA.json
       [--xcode V] [--runtime V] [--device NAME] [--evidence DIR] [--started ISO] [--configs a,b]
"""
import argparse, collections, datetime, fnmatch, hashlib, json, os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import symptoms  # noqa: E402
import tile_times  # noqa: E402
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
HARNESS_VERSION = "1"


def load_results(path):
    """Every line, or a failed "*" result in place of one that doesn't parse: a line is never skipped."""
    out = []
    for line in open(path, encoding="utf-8"):
        line = line.strip()
        if "TAPMATRIX-RESULT " in line:
            line = line.split("TAPMATRIX-RESULT ", 1)[1]
        if not line:
            continue
        try:
            value = json.loads(line)
        except ValueError:
            value = None
        out.append(value if isinstance(value, dict) else
                   {"group": "*", "row": "*", "target": "results", "result": "failed", "detail": f"a line that doesn't parse: {line[:80]}"})
    return out


def known_allowed(entry, scope):
    """A known-failing row may fail only with its bug and ruling, in a scoped run citing the approval it is
    bound to: never in a full run or a later release. HOW it may fail is symptoms.py's."""
    if not entry or not entry.get("bug") or not entry.get("ruling"):
        return False
    bound = entry.get("approval")
    return bool(bound and scope and (scope.get("approval") or {}).get("id") == bound)


def source_at(sha):
    """Reads a file as it is at `sha` (None: not there)."""
    def read(path):
        p = subprocess.run(["git", "-C", REPO, "show", f"{sha}:{path}"], capture_output=True, text=True)
        return p.stdout if p.returncode == 0 else None
    return read


def sent_or_opened(results, in_scope):
    """Every passed tap that sent or opened anything, in full: check_record.py judges each of them again."""
    keep = lambda r: r.get("result") == "passed" and in_scope(r.get("row")) and any((r.get("facts") or {}).get(k) for k in ("sent", "opens"))
    return [{k: r.get(k) for k in ("group", "row", "case", "target", "outcome", "facts")} for r in results if keep(r)]


def unsent(groups, taps, passed_rows):
    """Cases of passed rows that declare a send, with no tap here that sent anything: (group, case)."""
    seen = collections.Counter(t.get("case") for t in taps if (t.get("facts") or {}).get("sent"))
    return [(g["id"], c["id"]) for g in groups for c in g.get("cases", [])
            if c["row"] in passed_rows and (c.get("expect") or {}).get("outcome") in ("sends", "appSends") and seen[c["id"]] != 1]


def reset_problem(reset, scoped):
    """Why an alarm reset fails the run (review of d140f8d2): it means a tap sent an alarm, lock or garage
    command. A scoped run taps nothing that may; a full run only what the reset's own case expects."""
    facts = reset.get("facts") or {}
    sent, left = facts.get("sent"), list(facts.get("expected") or [])
    if scoped or not isinstance(sent, list) or not sent:
        return f"a tap sent {sent}, and nothing in this run may"
    for s in sent:
        if s not in left:
            return f"a tap sent {sent}; its case expects {facts.get('expected')}"
        left.remove(s)
    return None


def scope_sha(scope):
    return hashlib.sha256(json.dumps(scope, sort_keys=True, ensure_ascii=False).encode()).hexdigest()


def completeness(args, cases, results, in_scope):
    """Review C2: a crashed, stopped or partial method can never pass. Every method the run meant to
    run exited 0 without the watchdog; every case of those methods (in scope) answered exactly once;
    every discovering group read its card (a DISCOVERY result)."""
    faults = []
    if not args.expected_methods or not os.path.exists(args.expected_methods):
        return [{"group": "*", "target": "methods", "detail": "no list of the methods the run meant to run"}]
    meant = [m.strip() for m in open(args.expected_methods, encoding="utf-8") if m.strip()]
    status = {}
    twice = collections.Counter()
    if args.methods and os.path.exists(args.methods):
        for line in open(args.methods, encoding="utf-8"):
            if line.strip():
                s = json.loads(line); status[s.get("method")] = s; twice[s.get("method")] += 1
    faults += [{"group": m, "target": "method", "detail": f"{n} exit statuses for one method"} for m, n in twice.items() if n > 1]
    for m in meant:
        s = status.get(m)
        if s is None:
            faults.append({"group": m, "target": "method", "detail": "no exit status: it crashed, was stopped or never ran"})
        elif s.get("rc") != 0 or s.get("watchdog"):
            faults.append({"group": m, "target": "method",
                           "detail": f"xcodebuild exit {s.get('rc')}" + (", stopped by the watchdog" if s.get("watchdog") else "")})
        if s is not None:
            # Rerun L: each method's results are counted again here, from the lines themselves.
            held = [r.get("n") for r in results if r.get("method") == m]
            if s.get("faults") != 0 or s.get("stored") != len(held) or held != list(range(1, len(held) + 1)):
                faults.append({"group": m, "target": "results", "detail": f"{s.get('stored')} results stored, {len(held)} here, {s.get('faults')} faults"})
            elif not held and not m.startswith("testSelf"):
                faults.append({"group": m, "target": "results", "detail": "no result at all"})
    results = [r for r in results if r.get("result") != "outOfScope" and r.get("row") != "RESET"]   # not cases
    groups = [g for g in cases.get("groups", []) if g.get("method") in meant]
    expected = {c["id"]: (g["id"], c["row"]) for g in groups for c in g.get("cases", []) if in_scope(c["row"])}
    seen = collections.Counter(r.get("case") for r in results if r.get("case"))
    for cid, (gid, row) in sorted(expected.items()):
        if seen[cid] != 1:
            faults.append({"group": gid, "target": cid, "detail": f"{seen[cid]} results for this case (exactly 1 needed)"})
    # Each case's result is its own: the group and the row it was written for (minor, re-review).
    for r in results:
        cid = r.get("case")
        if cid in expected and (r.get("group"), r.get("row")) != expected[cid]:
            faults.append({"group": r.get("group"), "target": cid,
                           "detail": f"a result for {cid} names {r.get('group')}/{r.get('row')}, not {expected[cid][0]}/{expected[cid][1]}"})
    for cid in sorted(set(seen) - set(expected)):
        faults.append({"group": "*", "target": cid, "detail": "a result for a case this run didn't mean to run"})
    # A pass is only a pass if it sent and opened nothing but what its case declares (review of 7f18434f, A).
    for r in results:
        problem = symptoms.pass_problem(groups, r) if r.get("result") == "passed" and in_scope(r.get("row")) else None
        if problem:
            faults.append({"group": r.get("group"), "target": f"{r.get('row')} {r.get('target')}", "detail": problem})
    discovered = {r.get("group") for r in results if r.get("row") == "DISCOVERY" and r.get("result") == "passed"}
    for g in groups:
        rules = ((g.get("discover") or {}).get("rules") or []) + (g.get("near") or [])
        if rules and any(in_scope(r["row"]) for r in rules) and g["id"] not in discovered:
            faults.append({"group": g["id"], "target": "discovery", "detail": "discovery never read this card"})
        if g.get("onlyKeys") and in_scope("DI-X-KEYS") and g["id"] not in discovered:   # read and exactly these, or its failure says why
            faults.append({"group": g["id"], "target": "keys", "detail": "its list of keys was never read, or isn't exactly the expected one"})
        # Each group answers for its own gated keys (cases.py GATED_KEYS): one widget's ↻ never stands for another's.
        for key in g.get("gated", []):
            if in_scope(key["row"]) and not any(r.get("group") == g["id"] and r.get("row") == key["row"]
                                                and re.search(key["target"], str(r.get("target"))) for r in results):
                faults.append({"group": g["id"], "target": key["target"], "detail": f"no result for its gated key ({key['row']})"})
    return faults


# The one difference between what is tested and what ships that stays, so every record says it.
TESTED_BUILD = "Debug, for the iOS Simulator"
RELEASE_BUILD = "not what was tested: the release is a signed Release build for iPhone, from the same commit and Xcode"


def main():
    ap = argparse.ArgumentParser()
    for a in ("--sha", "--results", "--coverage", "--out"):
        ap.add_argument(a, required=True)
    for a in ("--xcode", "--build-xcode", "--runtime", "--device", "--evidence", "--started", "--configs", "--build", "--mode", "--scope",
              "--methods", "--expected-methods", "--ci"):
        ap.add_argument(a, default="")
    ap.add_argument("--runner", default="scripts/tap-matrix/run.sh")
    args = ap.parse_args()
    docs = os.path.join(REPO, "docs", "tap-matrix")
    # A scoped gate (scopes.json): only the scope's rows get verdicts; the rest are outOfScope.
    scope = None
    if args.scope:
        scope = json.load(open(os.path.join(docs, "scopes.json"), encoding="utf-8")).get(args.scope)
        if not scope or not (scope.get("approval") or {}).get("text"):
            print(f"record: scope {args.scope!r} has no owner approval in scopes.json"); return 2
    in_scope = (lambda rid: True) if scope is None else (lambda rid: any(fnmatch.fnmatchcase(rid, p) for p in scope["rows"]))
    table = json.load(open(os.path.join(docs, "intent-table.json"), encoding="utf-8"))["rows"]
    cases = json.load(open(os.path.join(docs, "cases.json"), encoding="utf-8"))
    known = json.load(open(os.path.join(docs, "known-failing.json"), encoding="utf-8")).get("rows", {})
    coverage = json.load(open(args.coverage, encoding="utf-8"))
    results = everything = load_results(args.results)
    md = os.path.join(docs, "intent-table.md")
    by_row = collections.defaultdict(list)
    harness, unmapped = [], []
    # A scoped run doesn't tap its out-of-scope rows: each is listed, counted, and never a pass. The same
    # line for a row that IS in scope (or in a full run) is a fault: a gated row can't be skipped.
    not_tapped = [r for r in results if r.get("result") == "outOfScope"]
    resets = [r for r in results if r.get("row") == "RESET"]
    harness += [dict(r, detail=why) for r in resets for why in [reset_problem(r, scope is not None)] if why]
    table_ids = {t["id"] for t in table}
    for r in not_tapped:
        if in_scope(r.get("row")) or r.get("row") not in table_ids:
            harness.append(dict(r, detail=f"row {r.get('row')} was skipped as out of scope, but it isn't"))
    not_tapped = [r for r in not_tapped if not in_scope(r.get("row")) and r.get("row") in table_ids]
    results = [r for r in results if r.get("result") != "outOfScope" and r.get("row") != "RESET"]
    for r in results:
        if r.get("row") not in ("*", None) and not str(r.get("row", "")).startswith(("UNMAPPED", "AMBIGUOUS")) \
                and not in_scope(r["row"]):
            continue   # a shared group's out-of-scope row: not gated by this scope
        if r.get("row") == "*":
            harness.append(r)
        elif str(r.get("row", "")).startswith("UNMAPPED"):
            unmapped.append(r)
        else:
            by_row[r["row"]].append(r)
    harness += completeness(args, cases, everything, in_scope)
    practised = sum(1 for r in everything if "practice" in r)
    if practised:   # practice_cases.py: a run that left its sweeps out, whatever else it says of itself
        harness.append({"group": "*", "target": "practice", "detail": f"PRACTICE: {practised} results of a run that tapped only named cases"})
    # A hosted, sharded run (ci_assemble.py): its integrity faults (a failed or missing shard, a shard
    # on other products or another commit, a method reported twice) fail the run like any harness fault.
    ci = json.load(open(args.ci, encoding="utf-8")) if args.ci else None
    if ci is not None:
        harness += list(ci.get("faults") or [])
    rows, counts = [], collections.Counter()
    not_auto = cases.get("notAutomated", {})
    for t in table:
        rid = t["id"]
        got = by_row.get(rid, [])
        # Review item 2: a row the table marks as an open bug (MISMATCH (QA-nn)) is never "passed".
        # It fails as the known bug (blocking unless known-failing.json allows it by an owner ruling),
        # or, if every case passed, it is an unexpected pass: the fix landed and the table must say so,
        # or the assertion is blind. Either way the record can't pass until a human looks.
        bug = re.search(r"QA-\d+", t.get("flag", "")) if "MISMATCH" in t.get("flag", "").upper() else None
        approval = (not_auto.get(rid) or {}).get("approval") or {}
        signed_sub = bool((not_auto.get(rid) or {}).get("substitute") and approval.get("by"))
        if not in_scope(rid):
            entry = {"id": rid, "result": "outOfScope", "why": scope["outOfScope"]}
            skipped = sum(1 for r in not_tapped if r["row"] == rid)
            if skipped:
                entry["notTapped"] = skipped
        elif got and signed_sub and all(g.get("result") == "passed" for g in got):
            # An approved substitute backed by a live case (APP-HOME-UPDATE): the substitute, with its sign-off.
            entry = {"id": rid, "result": "substitute", "why": not_auto[rid].get("why"), "cases": len(got), "approval": approval}
        elif got:
            failed = [g for g in got if g.get("result") != "passed"]
            entry = {"id": rid, "result": "failed" if failed else "passed", "cases": len(got), "failedCases": len(failed)}
            if failed:
                entry["first"] = {"target": failed[0].get("target"), "detail": failed[0].get("detail")}
            # Allowed: the row by its ruling, AND every one of its failures its exact symptom, AND the source
            # the symptom stands on unchanged. One failure of any other kind and the row has failed.
            approval_id = ((scope or {}).get("approval") or {}).get("id")
            allowed_known = bool(failed) and known_allowed(known.get(rid), scope) \
                and all(symptoms.is_symptom(rid, g, approval_id) for g in failed) \
                and not symptoms.source_problems(rid, source_at(args.sha))
            if allowed_known:
                entry.update(result="knownFailing", allowed=True, bug=f"{known[rid]['bug']} ({known[rid]['ruling']})",
                             failures=[{k: g.get(k) for k in ("group", "target", "facts")} for g in failed])
                if rid in symptoms.LIMITS:
                    entry["limit"] = symptoms.LIMITS[rid]
            elif bug and failed:
                entry["bug"] = bug.group(0)
                if not (scope and rid in symptoms.RULES):   # a known bug all the same, and it blocks
                    entry.update(result="knownFailing", allowed=False)
            elif bug:
                entry["result"] = "unexpectedPass"; entry["bug"] = bug.group(0)
        elif rid in not_auto:
            approval, said = not_auto[rid].get("approval") or {}, not_auto[rid].get("exception")
            why_not = symptoms.exception_problem(rid, said, datetime.datetime.now(datetime.timezone.utc).date().isoformat()) if said else None
            signed = not said and bool(not_auto[rid].get("substitute") and approval.get("by"))
            entry = {"id": rid, "result": "substitute" if signed else "notRun", "why": not_auto[rid].get("why")}
            if signed:
                entry["approval"] = approval
            elif said and why_not is None:   # one release may go out with it, and the record says that nothing tapped it
                entry.update(result=symptoms.NOT_TAPPED, exception=said)
            elif said:
                entry["why"] = f"{why_not}. {entry['why']}"
        else:
            entry = {"id": rid, "result": "notRun", "why": "no case ran (a harness gap or a skipped group)"}
        counts[entry["result"]] += 1
        rows.append(entry)
    total_cases = sum(len(v) for v in by_row.values())
    # An allowed known failure is counted as one: never passed, and not among the failures that block.
    known_cases = sum(len(r["failures"]) for r in rows if r.get("allowed"))
    failed_cases = sum(1 for v in by_row.values() for g in v if g.get("result") != "passed") - known_cases
    # A failed case on no table row (AMBIGUOUS: a locator matched more than one element) fails the run.
    ids = {t["id"] for t in table}
    stray = [g for k, v in by_row.items() if k not in ids for g in v if g.get("result") != "passed"]
    # C1: the record is bound to the build that ran: built from this exact commit and its tree, with
    # every product hashed. A build from another commit (or of unknown origin) can't pass.
    build = json.load(open(args.build, encoding="utf-8")) if args.build and os.path.exists(args.build) else {}
    tree = subprocess.run(["git", "-C", REPO, "rev-parse", f"{args.sha}^{{tree}}"], capture_output=True, text=True).stdout.strip()
    build_ok = (build.get("builtFrom") == args.sha and build.get("tree") == tree
                and all(isinstance(build.get(k), str) and len(build[k]) == 64 for k in ("app", "widgets", "testBundle")))
    # I1: every intent-table row has exactly one verdict from the allowed set; anything else fails.
    allowed = {"passed", "substitute", "knownFailing", symptoms.NOT_TAPPED} | ({"outOfScope"} if scope else set())
    unknown = [r["id"] for r in rows if r["result"] not in allowed]
    # Review item 3: a gating run is a clean run (no --only, no reused build, no override env).
    mode = json.load(open(args.mode, encoding="utf-8")) if args.mode and os.path.exists(args.mode) else {"clean": False}
    blocking_known = [r["id"] for r in rows if r["result"] == "knownFailing" and not r.get("allowed")]
    passed = (mode.get("clean") is True and not blocking_known and counts["unexpectedPass"] == 0
              and build_ok and not unknown and counts["failed"] == 0 and not stray and counts["notRun"] == 0 and not harness and not unmapped
              and coverage.get("unmapped", 1) == 0 and not coverage.get("problems"))
    times = tile_times.tile_times(everything)
    record = {
        "sha": args.sha, "result": "passed" if passed else "failed", "runner": args.runner,
        "harness": HARNESS_VERSION, "startedAt": args.started,
        "endedAt": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z"),
        "xcode": args.xcode, "runtime": args.runtime, "device": args.device,
        "configs": [c for c in args.configs.split(",") if c], "commandSource": "loopback stub (127.0.0.1)",
        "table": {"path": "docs/tap-matrix/intent-table.md", "sha256": hashlib.sha256(open(md, "rb").read()).hexdigest(),
                  "rows": len(table)},
        "coverage": {k: coverage.get(k) for k in ("anchors", "unmapped", "stagesCovered")},
        "counts": dict(counts),
        "cases": {"total": total_cases, "passed": total_cases - failed_cases - known_cases, "failed": failed_cases, "knownFailing": known_cases},
        "drawnWithoutRow": [{"target": u.get("target"), "group": u.get("group")} for u in unmapped],
        "harnessFaults": [{"group": h.get("group"), "target": h.get("target"), "detail": h.get("detail")} for h in harness]
                         + [{"group": g.get("group"), "target": g.get("target"), "detail": g.get("detail")} for g in stray],
        # `xcode` above ran it; this one built it (release_xcode.py: it must be the release's).
        "build": dict(build, ok=build_ok, treeAtSha=tree, xcode=args.build_xcode, configuration=TESTED_BUILD),
        "releaseBuild": RELEASE_BUILD,
        "mode": mode,
        "overrides": [{"id": r["id"], "result": r["result"], "why": r.get("why") or r.get("bug")}
                      for r in rows if r["result"] in ("substitute", "knownFailing")],
        # The rows it goes out with though nothing tapped them, with the ruling.
        "exceptions": [dict(r["exception"], id=r["id"], result=r["result"]) for r in rows if r.get("exception")],
        # Every substitute with who signed it off, when, and the ruling's words.
        "approvals": [dict(r["approval"], id=r["id"], reason=r.get("why")) for r in rows if r.get("approval")],
        "rows": rows, "evidence": args.evidence,
        "sentOrOpened": sent_or_opened([r for r in everything if in_scope(r.get("row"))], in_scope),
        "tileTimes": times,
        "resets": [{"group": r.get("group"), "detail": r.get("detail"), "facts": r.get("facts")} for r in resets],
    }
    record["standsFor"] = "a release" if ci is not None else "one PR's own proof, never a release (run on the Mac alone)"
    if ci is not None:   # the workflow run that made it: check_record.py verifies it against GitHub
        record["ci"] = {k: v for k, v in ci.items() if k != "faults"}
        # How many of the cases ran where: counted from the very results "cases" counts, never from the plan.
        surface = {g["id"]: g["surface"] for g in cases["groups"]}
        ran = [r for v in by_row.values() for r in v]
        record["ranOn"] = {place: {"cases": len(here), "surfaces": sorted({surface.get(r.get("group"), "?") for r in here})}
                           for place in ("github", "mac") for here in [[r for r in ran if r.get("place") == place]]}
    if scope is not None:
        record["scope"] = args.scope
        record["scopeApproval"] = scope["approval"]
        # Review I5: the record is pinned to the exact scope definition it ran (rows, paths, baseline).
        record["scopeSha256"] = scope_sha(scope)
        record["outOfScopeNotTapped"] = {
            "count": len(not_tapped),
            "controls": [{"group": r.get("group"), "row": r["row"], "target": r.get("target"), "result": "outOfScope, not tapped"}
                         for r in not_tapped]}
        groups = cases.get("groups", [])
        gated = {g["surface"] for g in groups if g["surface"] in scope.get("surfaces", [])}
        record["outOfScope"] = {"surfaces": sorted({g["surface"] for g in groups} - gated),
                                "why": scope["outOfScope"], "rows": counts["outOfScope"]}
    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    fd = os.open(args.out, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644)   # never overwrite a record
    with os.fdopen(fd, "w") as f:
        json.dump(record, f, indent=1, sort_keys=True); f.write("\n")
    if not build_ok:
        print(f"record: the build isn't bound to {args.sha[:12]} (built from {build.get('builtFrom')}): the record fails")
    print(f"record {args.out}: {record['result']} · rows {dict(counts)} · cases {record['cases']} · "
          f"unmapped drawn {len(unmapped)} · harness faults {len(harness)}")
    print("".join(x + "\n" for x in tile_times.lines(times)), end="")
    return 0


if __name__ == "__main__":
    sys.exit(main())
