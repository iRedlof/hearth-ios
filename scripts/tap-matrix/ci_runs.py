#!/usr/bin/env python3
"""The other runs of the tap matrix at a record's commit (coordinator's ruling, 2026-12-22): a new run alone never
clears a failure of an earlier one.

  ci_runs.py list --repository OWNER/REPO --sha SHA --skip ID[,ID] --out F   the hosted runs, from GitHub
  ci_runs.py uploads --repository OWNER/REPO --run ID --out DIR              one run's shard uploads, for ci_assemble.py
  ci_runs.py history --root DIR --run ID --out F                             this Mac's own runs of the commit

Every run is listed with its result:
  no failure          what was tapped passed, as far as it got
  nothing was tapped  it was cancelled, or had no machine, before the first method
  not judged          the harness said so itself (`notJudged` names each row), or its Xcode was swapped under it, and
                      nothing else failed. What a run found before the swap is a failure like any other
  failed              a tap or a self-test failed (`failures` names each)
  unknown             GitHub or the Mac no longer has what it found
  not finished        it is still going
The last three need a reason, in releases/ios/<sha>.reasons.json beside the record (GitHub signed the record's bytes, so
nothing can be added to it), landed and reviewed in the record's own PR:
  {"<runId>": {"attempt": 1, "failed": [exactly the run's `failures`], "reason": "why it isn't the app", "reviewer": "who"}}
at_gate() asks GitHub again, so a run made after the record counts too. A list that can't be read refuses.
A record made on GitHub alone says that this Mac's runs aren't listed; one with a Mac part lists them.
Standard library only; `list` and the gate call `gh` (GH_TOKEN, `actions: read`).
"""
import argparse, glob, json, os, re, subprocess, sys, tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ci_assemble, ci_provenance  # noqa: E402

FINE = ("no failure", "nothing was tapped", "not judged")   # anything else needs a reason
# The harness's own words for a tap it couldn't judge. A wrong or second command is said first, so it never starts so.
NOT_JUDGED = re.compile(r"(LOG FAULT: |SETUP: )?not judged: ")


NEVER_JOINED = "its Mac part was handed over and never joined"


class Unreadable(Exception):
    pass


def gh(*args):
    rc, out, err = ci_provenance._gh(*args)
    if rc != 0:
        raise Unreadable(f"gh {' '.join(args[:2])[:120]}: {err[:120]}")
    return out


def failures_in(d):
    """(the names of what failed in one attempt's files, of the rows that weren't judged, how many methods ran)."""
    part = ci_assemble.read_part(d)
    signs = ci_assemble.failure_signs(d, part, (part or {}).get("methods") or [])
    unjudged = {id(s) for s in signs if s["row"] and NOT_JUDGED.match(s["detail"])}
    rows = {}
    for s in signs:
        if s["row"]:
            rows.setdefault(s["method"], []).append(id(s) in unjudged)
    # A method that failed only because of such rows failed for no other reason.
    explained = {m for m, all_ in rows.items() if m and all(all_)}
    names = [s["what"] for s in signs if id(s) not in unjudged and not (s["exit"] and s["method"] in explained)]
    return names, [s["what"] for s in signs if id(s) in unjudged], len(ci_assemble.read_jsonl(os.path.join(d, "methods.jsonl")))


def verdict(entry, dirs, faults, void=False):
    names, unjudged, ran = [], [], 0
    for d in dirs:
        more, some, count = failures_in(d)
        names += more; unjudged += some; ran += count
    names, entry = sorted(set(names)) + sorted(set(faults)), dict(entry, notJudged=sorted(set(unjudged)))
    if void:   # never a pass; a failure it had found stays one
        return dict(entry, result="failed" if names else "not judged", failures=names, methods=ran)
    result = ("unknown" if len(names) == len(set(faults)) else "failed") if names else "not judged" if unjudged else "no failure" if ran else "nothing was tapped"
    return dict(entry, result=result, failures=names, methods=ran)


def runs_at(slug, sha):
    """Every run of the workflow at the commit, newest first, or Unreadable."""
    name = os.path.basename(ci_provenance.WORKFLOW)
    out = gh("api", "--paginate", f"repos/{slug}/actions/workflows/{name}/runs?head_sha={sha}&per_page=100",
             "--jq", ".total_count, (.workflow_runs[] | tojson)")
    totals, runs = set(), {}
    try:
        for line in out.splitlines():
            v = json.loads(line)
            if isinstance(v, int):
                totals.add(v)
            else:
                runs[str(v["id"])] = v
    except (ValueError, KeyError, TypeError):
        raise Unreadable("GitHub's list of runs doesn't parse")
    if len(totals) != 1 or totals != {len(runs)} or any(r.get("head_sha") != sha for r in runs.values()):
        raise Unreadable(f"GitHub's list of runs isn't whole ({len(runs)} of {sorted(totals)})")
    return runs


def shard_uploads(slug, rid, names, parts):
    """A run's shard uploads, as ci_assemble.py reads them: a folder for each, filled for the last of each attempt only. A shard uploads
    every few minutes, always all it has: an earlier one says nothing more, and a run has a thousand of them."""
    os.makedirs(parts, exist_ok=True); last = {}
    for m in filter(None, (re.fullmatch(r"tapmatrix-(shard-\d+-a\d+)-c(\d+)", n) for n in names)):
        os.makedirs(os.path.join(parts, m[0][len("tapmatrix-"):]), exist_ok=True)
        last[m[1]] = max(int(m[2]), last.get(m[1], 0))
    for of, chunk in sorted(last.items()):
        name = f"{of}-c{chunk}"
        gh("run", "download", rid, "--repo", slug, "--name", f"tapmatrix-{name}", "--dir", os.path.join(parts, name))


def artifacts(slug, rid):
    return gh("api", "--paginate", f"repos/{slug}/actions/runs/{rid}/artifacts?per_page=100", "--jq", ".artifacts[] | select(.expired | not) | .name").split()


def read_run(slug, run):
    """One hosted run, judged from its own uploads over all its attempts."""
    rid, last = str(run["id"]), int(run["run_attempt"])
    entry = {"runId": rid, "attempt": last, "createdAt": run.get("created_at"), "conclusion": run.get("conclusion")}
    if run.get("status") != "completed":
        return dict(entry, result="not finished", failures=[f"run {rid} is still going ({run.get('status')})"], methods=0)
    base, jobs, faults, dirs = f"repos/{slug}/actions/runs/{rid}", {}, [], []
    for a in range(1, last + 1):
        jobs[str(a)] = [json.loads(line) for line in gh("api", "--paginate", f"{base}/attempts/{a}/jobs", "--jq", ".jobs[]").splitlines() if line.strip()]
    names = artifacts(slug, rid)
    with tempfile.TemporaryDirectory() as t:
        shard_uploads(slug, rid, names, os.path.join(t, "parts"))
        for name in names:
            if re.fullmatch(r"tapmatrix-record-a\d+", name):
                gh("run", "download", rid, "--repo", slug, "--name", name, "--dir", os.path.join(t, "records", name))
        here = ci_assemble.uploads(os.path.join(t, "parts"), faults)
        shards = {m.groups() for of in jobs.values() for j in of if (m := re.fullmatch(r"shard (\d+)/(\d+)", str(j.get("name"))))}
        for k, n in sorted(shards, key=lambda s: int(s[0])):
            ran = ci_assemble.attempts_run(jobs, int(k), int(n), faults)
            dirs += [d for d in ci_assemble.shard_uploads(f"shard {k}/{n}", ran, here.pop(f"shard-{k}", {}), faults).values() if d]
        faults += [f"{part}: uploads of a shard GitHub doesn't list" for part in here]
        entry = verdict(entry, dirs, faults)
        # A joining run holds what the Mac's part found, which no shard of its own does.
        joined, found = None, list(entry["failures"])
        for root, _, files in os.walk(os.path.join(t, "records")):
            if "ci.json" in files:
                with open(os.path.join(root, "ci.json"), encoding="utf-8") as f:
                    ci = json.load(f)
                joined = ci.get("shardsRunId"); found += ci.get("failures") or []
        if joined and joined != rid:
            entry["joined"] = joined
        if set(found) != set(entry["failures"]):
            entry.update(failures=sorted(set(found)), result="failed")
    return entry


def part_head(slug, rid):
    """The commit of the Mac's part handed over for a run (publish_part.sh), or None."""
    branch = f"tap-matrix-part/{rid}"
    out = gh("api", f"repos/{slug}/git/matching-refs/heads/{branch}", "--jq", ".[] | [.ref, .object.sha] | join(\" \")")
    return dict(line.split(" ", 1) for line in out.splitlines() if " " in line).get(f"refs/heads/{branch}")


def never_joined(slug, entries, own):
    """A Mac part that was handed over and is in no record: what it found isn't known here."""
    joined = {e.get("joined") for e in entries} | set(own)
    out = []
    for e in entries:
        if e["runId"] not in joined and e["result"] != "not finished" and not e.get("joined") and part_head(slug, e["runId"]):
            e = dict(e, result="failed" if e["result"] == "failed" else "unknown",
                     failures=[f for f in e["failures"] if f != NEVER_JOINED] + [NEVER_JOINED])
        out.append(e)
    return out


def others(slug, sha, own, known=()):
    """Every run at the commit but `own`. `known`: entries a signed record holds, used while the run is as it was then."""
    known = {e["runId"]: e for e in known}
    fresh = []
    for rid, run in sorted(runs_at(slug, sha).items()):
        if rid in own:
            continue
        e = known.get(rid)
        as_then = e and e.get("attempt") == run.get("run_attempt") and e.get("result") != "not finished"
        fresh.append(e if as_then else read_run(slug, run))
    # One that GitHub no longer lists stays as it was signed.
    fresh += [e for rid, e in known.items() if rid not in {f["runId"] for f in fresh} and rid not in own]
    return never_joined(slug, fresh, own)


def reason_problems(entries, reasons):
    """Why the reasons don't answer for the runs; [] when every failed run is covered, and nothing else is."""
    if not isinstance(reasons, dict):
        return ["the reasons file isn't a list of runs"]
    out = []
    by_id = {e["runId"]: e for e in entries}
    for rid in sorted(set(reasons) - {i for i, e in by_id.items() if e["result"] not in FINE}):
        out.append(f"a reason is given for run {rid}, " + ("which had no failure" if rid in by_id else "which isn't a run at this commit"))
    for rid, e in sorted(by_id.items()):
        if e["result"] in FINE:
            continue
        r = reasons.get(rid)
        what = f"run {rid} attempt {e['attempt']} at this commit: {e['result']} ({'; '.join(e['failures'][:3])[:200]})"
        if not isinstance(r, dict):
            out.append(f"{what}, with no written reason")
        elif r.get("attempt") != e["attempt"]:
            out.append(f"{what}: its reason is for attempt {r.get('attempt')}")
        elif e["result"] == "not finished":
            out.append(f"{what}: a reason can't answer for that yet")
        elif not isinstance(r.get("failed"), list) or sorted(map(str, r["failed"])) != sorted(e["failures"]):
            out.append(f"{what}: its reason doesn't name exactly what failed")
        elif not all(isinstance(r.get(k), str) and r[k].strip() for k in ("reason", "reviewer")):
            out.append(f"{what}: its reason has no {'reason' if not str(r.get('reason') or '').strip() else 'reviewer'}")
    return out


def at_gate(slug, sha, rec, reasons_text):
    """(the other runs, why the record can't count because of them): GitHub's list of now, the record's, the Mac's."""
    ci = rec.get("ci") or {}
    if not isinstance(ci.get("otherRuns"), list) or (ci.get("mac") and not isinstance(ci["mac"].get("otherRuns"), list)):
        return [], ["it doesn't list the other runs at its commit"]
    own = {str(ci.get("runId")): str(ci.get("runAttempt")), str(ci.get("shardsRunId")): str(ci.get("shardsRunAttempt"))}
    try:
        now = runs_at(slug, sha)
        entries = others(slug, sha, own, ci["otherRuns"])
        out = [f"GitHub's list of runs doesn't hold its own run {rid}" for rid in own if rid not in now]
        out += [f"its run {rid} was run again after it (attempt {now[rid].get('run_attempt')}, not {a})" for rid, a in own.items()
                if rid in now and str(now[rid].get("run_attempt")) != a]
        mac = ci.get("mac")
        if mac and part_head(slug, ci.get("shardsRunId")) != mac.get("commit"):
            out.append(f"its Mac part isn't the head of tap-matrix-part/{ci.get('shardsRunId')}")
    except (Unreadable, ValueError, KeyError, TypeError) as e:
        return [], [f"the other runs at its commit can't be read ({str(e)[:160]})"]
    entries += mac["otherRuns"] if mac else []
    try:
        reasons = json.loads(reasons_text) if reasons_text else {}
    except ValueError:
        reasons = None
    return entries, out + reason_problems(entries, reasons)


def history(root, run):
    """This Mac's runs of the commit, besides its part of `run`: run.sh keeps a folder for each (local-*, part-*/mac-*/attempt-*)."""
    out = []
    for name in sorted(os.listdir(root)) if os.path.isdir(root) else []:
        d = os.path.join(root, name)
        if name.startswith("local-") and os.path.isdir(d):
            out.append((f"mac-{name}", d))
        elif name.startswith("part-") and name != f"part-{run}":
            out += [("mac-" + os.path.relpath(a, root).replace(os.sep, "-"), a) for a in sorted(glob.glob(os.path.join(d, "mac-*", "attempt-*")))]
    entries = []
    for rid, d in out:
        part = ci_assemble.read_part(d) or {}
        entries.append(verdict({"runId": rid, "attempt": 1, "createdAt": part.get("startedAt"), "conclusion": "finished" if part.get("finished") else "stopped"},
                               [d], [], void=part.get("void") is True))
    return entries


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("what", choices=["list", "history", "uploads"]); ap.add_argument("--out", required=True)
    for a in ("--repository", "--sha", "--skip", "--root", "--run"):
        ap.add_argument(a, default="")
    a = ap.parse_args()
    try:
        if a.what == "uploads":
            shard_uploads(a.repository, a.run, artifacts(a.repository, a.run), a.out); return 0
        found = others(a.repository, a.sha, set(a.skip.split(","))) if a.what == "list" else history(a.root, a.run)
    except (Unreadable, ValueError, KeyError, TypeError) as e:
        print(f"ci_runs: the runs at {a.sha[:12] or a.run} can't be read: {e}", file=sys.stderr); return 1
    with open(a.out, "w", encoding="utf-8") as f:
        json.dump(found, f, indent=1, sort_keys=True)
    for e in found:
        print(f"{e['runId']} attempt {e['attempt']}: {e['result']}" + (f" ({'; '.join(e['failures'][:5])})" if e["failures"] else "")
              + (f"; not judged: {'; '.join(e['notJudged'])}" if e.get("notJudged") else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
