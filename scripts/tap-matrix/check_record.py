#!/usr/bin/env python3
"""The release gate: refuses unless a passing tap-matrix record covers this exact commit.

A record `releases/ios/<X>.json` covers commit S when X == S, or when X is an ancestor of S and every
file changed from X to S is under `releases/ios/` (the record's own commit, as the brain's
ha/releases records land). It must say result "passed"; 0 failed cases; 0 unmapped anchors; nothing
drawn without a row; no harness fault; harness version current; and its table hash must equal the
intent table at S (a changed table needs a new run). Checked here, never taken from the record:
- C1: its build was made from X itself (builtFrom == X, tree == X's tree) with every product hashed;
- I1: every row of the table at S has exactly one verdict, from {passed, substitute, knownFailing};
  a missing, extra, duplicate or unknown verdict refuses. `substitute` only where cases.json at S
  approves it; `knownFailing` only where known-failing.json at S names the row with its bug and ruling;
- I2: every substitute and known-failing row is printed, by row, in the log and the job summary;
- review 2: an open-bug row is never "passed" (record.py marks it knownFailing or unexpectedPass;
  unexpectedPass is refused here);
- review 3: the record's run mode is clean (no --only, no reused build, no override env).
- a scoped record (run.sh --scope NAME) counts only with that scope's owner approval in
  docs/tap-matrix/scopes.json at S, once: on the commit it ran or its own record commit (nothing else
  changed), and no other record in releases/ios/ may cite the same approval. Rows outside the scope
  are `outOfScope`; inside it, the same verdicts as a full run.

- nothing vanished: what any earlier full, passed record in releases/ios/ tapped is still in cases.json at S, or its end
  is written in docs/tap-matrix/removed.json (vanished.py);
- every condition in docs/tap-matrix/release-conditions.json at S is proven on the record's own build, in
  releases/ios/<X>.conditions.json (conditions.py);
- a record made by the hosted, sharded run (tap-matrix-sim.yml; it has a `ci` block) counts only if
  ci_provenance.py verifies it against GitHub: its exact bytes attested by that workflow at X, in
  the run and attempt it names, on a GitHub-hosted runner; that run concluded success, with every
  one of its shard jobs;
- every other run of the matrix at X is known, from GitHub's list of now, and one with a failed tap or
  self-test has a written, reviewed reason in releases/ios/<X>.reasons.json (ci_runs.py): a new run
  alone never clears a failure;
- a record without that provenance (run.sh on the Mac) never counts for a release. --pr-proof accepts
  it, for one PR's own proof, and says so; the release workflow refuses the option.
  --require-attested (or TAPMATRIX_REQUIRE_ATTESTED=1) also refuses a record with a Mac part.

Usage: check_record.py <sha> [--repo DIR] [--require-attested | --pr-proof]     Exit 0 covered, 1 refused (with the reason).
Standard library only (the self-hosted runner needs nothing installed).
"""
import datetime, fnmatch, hashlib, json, os, re, subprocess, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import record, release_xcode, symptoms  # noqa: E402  (what a known-failing row may do: one definition)
import conditions, mac_only  # noqa: E402  (what the release waits for besides the record)
import vanished  # noqa: E402  (what an earlier record tapped is still in the list)
import scope_pins  # noqa: E402  (the pins and the approval's binding: one function for both scripts)

HARNESS_VERSION = "1"
# Scope approvals that are over (F-110's, given up unused): refused by id, whatever scopes.json says.
RETIRED_APPROVALS = {"TF-QA89-109-110"}


def git(repo, *args, check=True):
    p = subprocess.run(["git", "-C", repo, *args], capture_output=True, text=True)
    if check and p.returncode != 0:
        raise SystemExit(f"tap-matrix gate: git {' '.join(args)} failed: {p.stderr.strip()}")
    return p


def refuse(msg):
    print(f"::error::tap-matrix gate: {msg}")
    print("No TestFlight build ships without a passing tap-matrix record for its commit "
          "(owner HARD RULE 2026-12-20, plan.md §5). Run it on this commit: docs/tap-matrix/plan.md §4.1.")
    return 1


def record_files(x):
    """The only files a record-only commit may add: the signed record, and beside it the reasons and the release conditions' proof."""
    return {f"releases/ios/{x}.json", f"releases/ios/{x}.reasons.json", conditions.proof_file(x)}


def no_shard(raw):
    """Whether a record says that none of its taps were made on GitHub's machines (version B, mac_only.py)."""
    try:
        return json.loads(raw)["ci"]["shardCount"] == 0
    except (ValueError, KeyError, TypeError):
        return False


def runs_said(rec, runs):
    ci = rec.get("ci")
    if not ci:
        return ["PROOF FOR ONE PR ONLY: a run on the Mac, on its own word. No release counts on it."]
    return [f"Other runs at this commit: {len(runs)}" + ("" if ci.get("mac") else " (local runs not listed)") + ("." if not runs else ":")] \
        + [f"- {r['runId']} attempt {r['attempt']}: {r['result']}" + (f" ({'; '.join(r['failures'][:5])}), with a written reason" if r.get("failures") else "")
           + (f"; not judged: {'; '.join(r['notJudged'])}" if r.get("notJudged") else "") for r in runs]


def hosts(rec, permit=None):
    """Where it ran, for the log and the summary: said, never left to be found out. `permit`: version B's file in force at this release (mac_only.refusal)."""
    ci, b = rec.get("ci"), rec.get("build") or {}
    built = f"Tested build: {b.get('configuration')}, by {b.get('xcode')}. Release build: {rec.get('releaseBuild')}."
    if not ci:
        return [f"Ran on the Mac ({rec.get('xcode')}, {rec.get('runtime')}).", built]
    parts = [(s.get("job"), s) for s in ci.get("shards") or []] + [(f"the Mac's part {p.get('index')}", p) for p in (ci.get("mac") or {}).get("parts") or []]
    again = [f"{name}: attempt {last}" for name, s in parts if (last := max([a.get("attempt") or 0 for a in s.get("attempts") or []], default=0)) > 1]
    mac = ci.get("mac")
    repeated = [f"- {name}: attempt {a.get('attempt')} repeated attempt {a['repeats']}: {'; '.join(a.get('why') or ['no reason'])}"
                for name, s in parts for a in s.get("attempts") or [] if a.get("repeats")]
    on = {place: (rec.get("ranOn") or {}).get(place) or {} for place in ("github", "mac")}
    said = {place: f"{v.get('cases')} of {(rec.get('cases') or {}).get('total')} cases ran on {name} ({', '.join(v.get('surfaces') or [])})"
            for (place, v), name in zip(on.items(), ("GitHub", "the Mac"))}
    first = [f"NO TAP OF THIS RECORD WAS MADE ON A MACHINE OF GITHUB'S: all of them on our own Mac. docs/tap-matrix/mac-only.json says the owner "
             f"allowed it for {permit['testflight']} only, build {permit['build']}, from {permit['date']} until {permit['until']}: \"{permit['ruling']}\". "
             "That file is no proof of it."] if permit else []
    return first + [(f"A Mac run on GitHub's build: {said['github']}; {said['mac']}, on its own word" if mac else f"A run on GitHub: {said['github']}")
            + f". {ci.get('shardCount')} GitHub shard(s)" + (f" and {len(mac.get('parts') or [])} part(s) of the Mac's" if mac else "")
            + f", all on one build, with {rec.get('xcode')}, {rec.get('runtime')}.", built] + (["Run again: " + "; ".join(again) + "."] if again else []) \
        + (["Repeated after it had finished, because a case could not be judged:", *repeated] if repeated else [])


def summary(sha, x, rec, overrides, runs, kept, proven, permit=None):
    """I2: every override, by row, in the log and (on Actions) the job summary."""
    scoped = []
    if rec.get("scope"):
        o = rec.get("outOfScope") or {}
        scoped = [f"SCOPED gate {rec['scope']!r}: {(rec.get('scopeApproval') or {}).get('text')}.",
                  f"Not gated: {', '.join(o.get('surfaces', []))} ({o.get('rows')} rows): {o.get('why')}. "
                  "The next release needs the full matrix.",
                  f"Out-of-scope controls on the gated cards, not tapped: {(rec.get('outOfScopeNotTapped') or {}).get('count', 0)}."]
    where = hosts(rec, permit)   # first: nobody should have to look for how much of it GitHub ran
    lines = where[:1] + scoped + [f"tap-matrix gate: {sha[:12]} is covered by releases/ios/{x}.json "
             f"({rec.get('cases', {}).get('total')} cases, build {str((rec.get('build') or {}).get('app'))[:12]}, "
             f"{rec.get('endedAt')}).", *where[1:], *runs_said(rec, runs), kept, *proven,
             f"Overrides: {len(overrides)} row(s) without a live pass:"]
    lines += [f"- {rid}: {kind}: {why}" for rid, kind, why in sorted(overrides)]
    print("\n".join(lines))
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if path:
        with open(path, "a") as f:
            f.write("### Tap-matrix gate\n\n" + "\n".join(lines) + "\n")


def known_refusal(repo, sha, rid, entry, known, scope):
    """Why a knownFailing row isn't allowed, judged again here from the failures the record holds; None: allowed."""
    if not record.known_allowed(known, scope):
        return "knownFailing without its bug, ruling and scope approval"
    failures = entry.get("failures") or []
    if not failures:
        return "knownFailing with no failure to judge"
    for f in failures:
        if not symptoms.is_symptom(rid, f, scope["approval"]["id"]):
            return f"a failure that isn't its approved symptom ({f.get('group')} {f.get('target')})"

    def read(path):
        p = git(repo, "show", f"{sha}:{path}", check=False)
        return p.stdout if p.returncode == 0 else None
    changed = symptoms.source_problems(rid, read)
    return f"its symptom's source changed: {changed[0]}" if changed else None


def send_refusals(cases, rec, verdicts, in_scope):
    """The record's taps that sent or opened something, judged again here from cases.json at this commit."""
    taps, groups = rec.get("sentOrOpened"), cases.get("groups", [])
    if not isinstance(taps, list):
        return ["it doesn't list what its taps sent and opened"]
    out = [f"{t.get('row')} in {t.get('group')} ({t.get('target')}): {p}" for t in taps if (p := symptoms.pass_problem(groups, t))]
    passed = {rid for rid, v in verdicts.items() if v == "passed" and in_scope(rid)}
    out += [f"{cid} passed, but its send isn't listed" for _, cid in record.unsent(groups, taps, passed)]
    return out


def scope_refusals(repo, sha, x, rec, scopes, names):
    """A scoped record: its owner approval, used once, for the commit it ran."""
    out = []
    name = rec.get("scope")
    spec = scopes.get(name) if isinstance(scopes.get(name), dict) else None
    approval = (spec or {}).get("approval") or {}
    if not spec:
        return [f"scope {name!r} is not in scopes.json"]
    if not approval.get("text") or not approval.get("id"):
        return [f"scope {name!r} has no owner approval"]
    retired = RETIRED_APPROVALS & {approval["id"], (rec.get("scopeApproval") or {}).get("id")}
    if retired:
        return [f"the scope approval {sorted(retired)[0]} is retired: a release needs the full matrix"]
    # Review I5: pinned to the approved scope definition as it is at S (rows, paths, baseline).
    if rec.get("scopeSha256") != hashlib.sha256(json.dumps(spec, sort_keys=True, ensure_ascii=False).encode()).hexdigest():
        out.append("its scope definition isn't the one in scopes.json at this commit")
    # F-110: out of scope means unchanged since the baseline (TF 101): every file changed since it is
    # gated by this scope (`paths`) or isn't the app (`notApp`).
    base = spec.get("baselineCommit")
    if not base:
        out.append("the scope names no baselineCommit")
    else:
        d = git(repo, "diff", "--no-renames", "-z", "--name-only", base, sha, check=False)
        if d.returncode != 0:
            out.append(f"the baseline {base[:12]} isn't in this repository")
        else:
            pinned = spec.get("pinned") or {}
            allowed = spec.get("paths", []) + spec.get("notApp", [])
            stray = [f for f in d.stdout.split("\0") if f and f not in pinned and not any(fnmatch.fnmatchcase(f, p) for p in allowed)]
            if stray:
                out.append(f"{len(stray)} out-of-scope app file(s) changed since the baseline (e.g. {stray[0]}): "
                           "the scope no longer covers what changed")
            # A mixed file counts only with exactly the content that was approved, and the approval
            # only for the definition it was given for (scope_pins.py, the one shared check).
            out += scope_pins.problems(repo, sha, spec)
            out += scope_pins.redigest_problems(repo, sha, name, approval["id"])
    cited = rec.get("scopeApproval") or {}
    if cited.get("id") != approval["id"] or cited.get("text") != approval["text"]:
        out.append(f"its scope approval isn't the owner's ({approval['text']!r})")
    if (rec.get("mode") or {}).get("scope") != name:
        out.append("its run mode doesn't name the scope")
    # Once: only on the commit it ran, or that commit plus its own record file (no later commit).
    changed = [f for f in git(repo, "diff", "--no-renames", "-z", "--name-only", x, sha).stdout.split("\0") if f] if x != sha else []
    if not set(changed) <= record_files(x):
        out.append("a scoped record covers only the commit it ran (it is not reused for a later commit)")
    # Once, by history (review I5): every record ever added under releases/ios/ in S's history, even
    # one deleted since, that cites this approval and isn't this record is an earlier use. --full-history
    # and -m: also one added and deleted on a merged branch, or added by a merge itself.
    log = git(repo, "log", "--full-history", "-m", "--no-renames", "--diff-filter=A", "--format=%H", "--name-only", sha, "--", "releases/ios", check=False)
    commit = None
    for line in log.stdout.splitlines():
        line = line.strip()
        if len(line) == 40 and "/" not in line:
            commit = line; continue
        if not line.endswith(".json") or line == f"releases/ios/{x}.json" or commit is None:
            continue
        other = git(repo, "show", f"{commit}:{line}", check=False)
        try:
            cites = (json.loads(other.stdout).get("scopeApproval") or {}).get("id") if other.returncode == 0 else None
        except ValueError:
            cites = None
        if cites == approval["id"] and not any(f"already used by {line} " in o for o in out):
            out.append(f"the scope approval {approval['id']} was already used by {line} (added in {commit[:12]})")
    return out


def record_history(repo, sha):
    """[(the record's commit, the commit that wrote it, the record)]: every version of every record there ever was up to `sha`, also one changed or
    deleted since. None: the history can't be read, or isn't all here. A version that isn't a record never let anything out."""
    whole = git(repo, "rev-parse", "--is-shallow-repository", check=False)
    log = git(repo, "log", "--full-history", "-m", "--no-renames", "--diff-filter=AM", "--format=%H", "--name-only", sha, "--", "releases/ios", check=False)
    if whole.returncode != 0 or whole.stdout.strip() != "false" or log.returncode != 0:
        return None
    out, commit = [], None
    for line in filter(None, map(str.strip, log.stdout.splitlines())):
        if re.fullmatch(r"[0-9a-f]{40}", line):
            commit = line; continue
        name = re.fullmatch(r"releases/ios/([0-9a-f]{40})\.json", line)
        if not name:
            continue
        text = git(repo, "show", f"{commit}:{line}", check=False)
        if text.returncode != 0:
            return None
        try:
            held = json.loads(text.stdout)
        except ValueError:
            continue
        if isinstance(held, dict):
            out.append((name[1], commit, held))
    return out


def exception_refusal(repo, sha, x, rid, entry, said):
    """Why a row nothing tapped can't go out by its exception; None: it can, this once. An earlier record that used it, also one deleted
    since, is an earlier release's: by now the row must have its case."""
    today = datetime.datetime.now(datetime.timezone.utc).date().isoformat()
    problem = symptoms.exception_problem(rid, said, today)
    if problem:
        return problem
    if entry.get("exception") != said:
        return "its exception isn't the one in cases.json"
    held = record_history(repo, sha)
    if held is None:
        return "the earlier records can't be read"
    for name, _, other in held:
        if name != x and any(r.get("id") == rid and r.get("result") == symptoms.NOT_TAPPED for r in other.get("rows") or [] if isinstance(r, dict)):
            return f"its exception was for one release and was used by releases/ios/{name}.json: the row needs its tap case"
    return None


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    require_attested = "--require-attested" in sys.argv or os.environ.get("TAPMATRIX_REQUIRE_ATTESTED") == "1"
    pr_proof = "--pr-proof" in sys.argv
    if pr_proof and "/.github/workflows/ios-release.yml@" in os.environ.get("GITHUB_WORKFLOW_REF", ""):
        return refuse("--pr-proof is for one PR's own proof, never for a release")
    repo = sys.argv[sys.argv.index("--repo") + 1] if "--repo" in sys.argv else os.getcwd()
    if not args or len(args[0]) != 40:
        return refuse("usage: check_record.py <40-hex sha>")
    sha = args[0]
    if "--repo" in sys.argv:
        args = [a for a in args if a != repo]
    listing = git(repo, "ls-tree", "-z", "--name-only", f"{sha}:releases/ios", check=False)
    names = [n for n in listing.stdout.split("\0") if n.endswith(".json")] if listing.returncode == 0 else []
    table = git(repo, "show", f"{sha}:docs/tap-matrix/intent-table.md", check=False)
    if table.returncode != 0:
        return refuse(f"{sha[:12]} has no docs/tap-matrix/intent-table.md")
    table_sha = hashlib.sha256(table.stdout.encode()).hexdigest()
    compiled = git(repo, "show", f"{sha}:docs/tap-matrix/intent-table.json", check=False)
    rows = len(json.loads(compiled.stdout)["rows"]) if compiled.returncode == 0 else -1
    candidates = []
    for name in names:
        x = name[:-5]
        if len(x) != 40:
            continue
        if x == sha:
            candidates.append(x); continue
        if git(repo, "merge-base", "--is-ancestor", x, sha, check=False).returncode != 0:
            continue
        changed = [f for f in git(repo, "diff", "--no-renames", "-z", "--name-only", x, sha).stdout.split("\0") if f]
        # (A record without a shard whose version-B file changed is refused below, by mac_only.refusal, which says what changed.)
        more = {mac_only.FILE} if mac_only.FILE in changed and no_shard(git(repo, "show", f"{sha}:releases/ios/{x}.json", check=False).stdout) else set()
        if set(changed) <= record_files(x) | more:
            candidates.append(x)
    if not candidates:
        return refuse(f"no record in releases/ios/ covers {sha[:12]} (a record for an ancestor counts only "
                      "when nothing but its own record, reasons and conditions' proof changed since)")
    table_ids = json.loads(compiled.stdout)["rows"] if compiled.returncode == 0 else []
    table_ids = [r["id"] for r in table_ids]
    cases = git(repo, "show", f"{sha}:docs/tap-matrix/cases.json", check=False)
    # A substitute counts only with its sign-off (who and when) in cases.json at this commit.
    approved = {k: v["approval"] for k, v in (json.loads(cases.stdout).get("notAutomated", {}) if cases.returncode == 0 else {}).items()
                if v.get("substitute") and (v.get("approval") or {}).get("by") and (v.get("approval") or {}).get("date")}
    excepted = {k: v["exception"] for k, v in (json.loads(cases.stdout).get("notAutomated", {}) if cases.returncode == 0 else {}).items() if v.get("exception")}
    scopes_raw = git(repo, "show", f"{sha}:docs/tap-matrix/scopes.json", check=False)
    scopes = json.loads(scopes_raw.stdout) if scopes_raw.returncode == 0 else {}
    known_raw = git(repo, "show", f"{sha}:docs/tap-matrix/known-failing.json", check=False)
    known = json.loads(known_raw.stdout).get("rows", {}) if known_raw.returncode == 0 else {}

    def at_commit(path):
        p = git(repo, "show", f"{sha}:{path}", check=False)
        return p.stdout if p.returncode == 0 else None
    here = release_xcode.release_here()   # in the release workflow: the Xcode about to build it
    moved = release_xcode.why_not(here, at_commit) if here else None
    if moved:
        return refuse(f"this release would be {moved}" if moved.startswith("built") else moved)
    held = record_history(repo, sha)
    if held is None:
        return refuse("the earlier records can't be read, so nobody can tell whether a case vanished")
    # One full pass is enough, whatever was made of the record later.
    listed = {name: r for name, _, r in held if r.get("result") == "passed" and not r.get("scope")}

    def show(commit, path):
        if commit is None:
            return at_commit(path)
        p = git(repo, "show", f"{commit}:{path}", check=False)
        return p.stdout if p.returncode == 0 else None
    gone, kept = vanished.refusals(show, listed, candidates, lambda a, b: git(repo, "merge-base", "--is-ancestor", a, b, check=False).returncode == 0)
    if gone:
        return refuse(f"{len(gone)} thing(s) an earlier release's run tapped are gone: " + "; ".join(gone[:6]))
    reasons = []
    for x in candidates:
        raw = subprocess.run(["git", "-C", repo, "show", f"{sha}:releases/ios/{x}.json"], capture_output=True, check=True).stdout
        rec = json.loads(raw)
        why, runs, permit = [], [], None
        # A hosted run's record: from GitHub, at its exact bytes. A Mac record only as one PR's own proof.
        if "ci" in rec or str(rec.get("runner", "")).startswith("github-actions"):
            import ci_provenance  # noqa: E402  (here, so a copy of this script alone still runs a Mac record)
            alone = isinstance(rec.get("ci"), dict) and rec["ci"].get("shardCount") == 0
            if alone:   # version B: off unless the commit holds its file (mac_only.py)
                permit, no = mac_only.refusal(
                    show(x, mac_only.FILE), at_commit(mac_only.FILE), rec["ci"], datetime.datetime.now(datetime.timezone.utc).date(),
                    mac_only.release_build(os.environ), [r for name, _, r in held if name != x],
                    lambda app: mac_only.commit_fault(lambda *a: git(repo, *a, check=False), app, x, sha))
                why += [f"no shard of GitHub's in it: {no}"] if no else []
                alone = not no
            why += ci_provenance.refusals(x, rec, raw, os.environ.get("GITHUB_REPOSITORY", ""), alone)
            if not why:
                import ci_runs  # noqa: E402
                runs, why = ci_runs.at_gate(os.environ.get("GITHUB_REPOSITORY", ""), x, rec, at_commit(f"releases/ios/{x}.reasons.json"))
            on = rec.get("ranOn") or {}
            here, there = ((on.get(place) or {}).get("cases") for place in ("github", "mac"))
            if not (isinstance(here, int) and isinstance(there, int) and (here == 0 if alone else here > 0) and here + there == (rec.get("cases") or {}).get("total")
                    and (there > 0) == bool((rec.get("ci") or {}).get("mac"))):
                why.append(f"it doesn't say how many of its cases ran where ({here} on GitHub, {there} on the Mac)")
            if require_attested and (rec.get("ci") or {}).get("mac"):
                why.append("part of it ran on the Mac, and attested records are required")
        elif require_attested or not pr_proof:
            why.append("it is a Mac run's own record: one PR's proof, never a release's (docs/tap-matrix/plan.md §4.1)")
        if rec.get("sha") != x: why.append("its sha field doesn't match its name")
        if rec.get("result") != "passed": why.append(f"result is {rec.get('result')!r}")
        if rec.get("harness") != HARNESS_VERSION: why.append(f"harness {rec.get('harness')!r} is not {HARNESS_VERSION}")
        if (rec.get("cases") or {}).get("failed") != 0: why.append("failed cases")
        listed = sum(len(r.get("failures") or []) for r in rec.get("rows") or [] if r.get("result") == "knownFailing")
        if (rec.get("cases") or {}).get("knownFailing", 0) != listed: why.append("its known failures aren't all listed")
        if (rec.get("coverage") or {}).get("unmapped") != 0: why.append("unmapped anchors")
        if rec.get("drawnWithoutRow"): why.append("elements drawn without a row")
        if rec.get("harnessFaults"): why.append("harness faults")
        for r in rec.get("resets") or []:
            problem = record.reset_problem(r, bool(rec.get("scope")))
            if problem: why.append(f"an alarm reset in {r.get('group')}: {problem}")
        if (rec.get("table") or {}).get("sha256") != table_sha: why.append("the intent table changed since the run")
        # Review item 3: only a clean gating run counts.
        if (rec.get("mode") or {}).get("clean") is not True:
            why.append(f"not a clean gating run (mode {rec.get('mode')!r})")
        # Review I-1: built and tested from a fresh detached tree of the commit.
        if (rec.get("mode") or {}).get("freshTree") is not True:
            why.append("not run from a fresh tree of the commit")
        # C1: bound to the build that ran.
        b = rec.get("build") or {}
        x_tree = git(repo, "rev-parse", f"{x}^{{tree}}", check=False).stdout.strip()
        if b.get("builtFrom") != x: why.append(f"its build came from {b.get('builtFrom')!r}, not {x[:12]}")
        if b.get("tree") != x_tree: why.append("its build's tree isn't the commit's tree")
        if not all(isinstance(b.get(k), str) and len(b[k]) == 64 for k in ("app", "widgets", "testBundle")):
            why.append("its build products aren't all hashed")
        waits, proven = conditions.refusals(at_commit(conditions.FILE), at_commit(conditions.proof_file(x)), x, b, lambda *args: git(repo, *args, check=False))
        why += waits
        # Test what ships: the matrix's build comes from the Xcode that builds the release.
        other = release_xcode.why_not(b.get("xcode"), at_commit)
        if other: why.append(f"its build: {other}")
        # I1: one allowed verdict per table row, checked against the table at this commit.
        verdicts = {}
        for r in rec.get("rows") or []:
            if r.get("id") in verdicts: why.append(f"row {r.get('id')} has two verdicts")
            verdicts[r.get("id")] = r.get("result")
        missing = [i for i in table_ids if i not in verdicts]
        extra = [i for i in verdicts if i not in set(table_ids)]
        if missing: why.append(f"{len(missing)} table rows have no verdict (e.g. {missing[0]})")
        if extra: why.append(f"{len(extra)} verdicts name no table row (e.g. {extra[0]})")
        overrides = []
        scope_name = rec.get("scope")
        in_scope = lambda rid: True
        if scope_name:
            why += scope_refusals(repo, sha, x, rec, scopes, names)
            spec = scopes.get(scope_name) or {}
            in_scope = lambda rid, pats=spec.get("rows", []): any(fnmatch.fnmatchcase(rid, p) for p in pats)
        why += send_refusals(json.loads(cases.stdout) if cases.returncode == 0 else {}, rec, verdicts, in_scope)
        for rid, verdict in verdicts.items():
            if verdict == "passed":
                continue
            if verdict == "outOfScope" and scope_name and not in_scope(rid):
                continue
            if verdict == "substitute" and rid in approved:
                a = approved[rid]
                overrides.append((rid, "substitute", f"approved by {a['by']}, {a['date']}: {a.get('ruling', '')}".rstrip(": "))); continue
            entry = next(r for r in rec["rows"] if r.get("id") == rid)
            if verdict == symptoms.NOT_TAPPED:
                problem = exception_refusal(repo, sha, x, rid, entry, excepted.get(rid))
                if problem:
                    why.append(f"row {rid}: {problem}")
                else:
                    overrides.append((rid, symptoms.NOT_TAPPED.upper(), excepted[rid]["ruling"]))
                continue
            if verdict == "knownFailing" and known_refusal(repo, x, rid, entry, known.get(rid), scopes.get(scope_name) if scope_name else None) is None:
                overrides.append((rid, "knownFailing", f"{known[rid]['bug']} ({known[rid]['ruling']})"
                                  + (f" Limit: {symptoms.LIMITS[rid]}" if rid in symptoms.LIMITS else ""))); continue
            if verdict == "knownFailing":
                why.append(f"row {rid}: {known_refusal(repo, x, rid, entry, known.get(rid), scopes.get(scope_name) if scope_name else None)}")
                continue
            why.append(f"row {rid}: verdict {verdict!r} is not allowed")
        if not why:
            summary(sha, x, rec, overrides, runs, kept, proven, permit)
            return 0
        reasons.append(f"{x[:12]}: " + "; ".join(why[:6]))
    return refuse("no passing record: " + " | ".join(reasons))


if __name__ == "__main__":
    sys.exit(main())
