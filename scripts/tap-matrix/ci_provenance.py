#!/usr/bin/env python3
"""A hosted run's record is trusted only from GitHub, never from its own words (check_record.py).

A record whose `ci` block says a hosted run (.github/workflows/tap-matrix-sim.yml) made it counts
only if, checked against GitHub here:
- its exact bytes carry a build-provenance attestation (actions/attest, Sigstore) that
  `gh attestation verify` accepts for this repository and that workflow, on a GitHub-hosted runner;
  and the attestation's certificate names the record's commit as the source AND as the signing
  workflow's commit, and the record's run id and attempt as the run that signed it;
- that run attempt is the workflow's, ran on the record's commit, and concluded `success`;
- its jobs: `plan`, `build` and `assemble` passed, and exactly the record's `shardCount` shard jobs
  (`shard k/N`) exist, each concluded `success`, the same jobs (ids) the record names; the plan, the build and
  every shard ran on GitHub's machines (the attestation speaks only for the job that signed).
A record that also holds a Mac part was signed by a later run of the same workflow (`join`), at the same commit:
then the run that signed it and the run whose shards it holds are both checked. The Mac's part itself is taken as a
Mac record always was: from the Mac's own word, bound to the products' hashes. The record names it (`ci.mac`), and
--require-attested refuses it.
So nobody can hand-write a record, or reuse one from another commit, run or attempt.
Standard library only; it calls `gh` (GH_TOKEN, `actions: read`) and git.
"""
import json, os, subprocess, tempfile

WORKFLOW = ".github/workflows/tap-matrix-sim.yml"


HOSTED = "GitHub Actions"   # the runner group of GitHub's own machines, whatever label a job asked for


def elsewhere(job):
    """[why] when the job didn't run on a machine of GitHub's, else []."""
    group = job.get("runner_group_name")
    return [] if group == HOSTED else [f"ran on {job.get('runner_name') or 'no runner'!r} of group {group!r}, not on a machine of GitHub's"]


def _gh(*args):
    p = subprocess.run(["gh", *args], capture_output=True, text=True)
    return p.returncode, p.stdout, p.stderr.strip()


def _cert(entry):
    return (((entry or {}).get("verificationResult") or {}).get("signature") or {}).get("certificate") or {}


def attestation_refusals(slug, x, ci, raw):
    with tempfile.TemporaryDirectory() as d:
        path = os.path.join(d, f"{x}.json")
        with open(path, "wb") as f:
            f.write(raw)
        rc, out, err = _gh("attestation", "verify", path, "--repo", slug, "--signer-workflow", f"{slug}/{WORKFLOW}",
                           "--deny-self-hosted-runners", "--format", "json")
    if rc != 0:
        return [f"its provenance attestation doesn't verify ({(err or out).splitlines()[-1][:160] if (err or out) else rc})"]
    try:
        entries = json.loads(out)
    except ValueError:
        return ["gh attestation verify gave no JSON"]
    run_uri = f"https://github.com/{slug}/actions/runs/{ci.get('runId')}/attempts/{ci.get('runAttempt')}"
    signer = f"https://github.com/{slug}/{WORKFLOW}@"
    for e in entries if isinstance(entries, list) else []:
        c = _cert(e)
        if (c.get("sourceRepositoryDigest") == x and c.get("buildSignerDigest") == x
                and c.get("runInvocationURI") == run_uri and str(c.get("buildSignerURI", "")).startswith(signer)
                and c.get("runnerEnvironment") == "github-hosted"):
            return []
    seen = [(_cert(e).get("sourceRepositoryDigest"), _cert(e).get("runInvocationURI")) for e in entries or []]
    return [f"no attestation of it was signed by {WORKFLOW} at {x[:12]} in run {ci.get('runId')} "
            f"attempt {ci.get('runAttempt')} on a GitHub-hosted runner (found {seen[:3]})"]


def run_jobs(slug, x, run_id, attempt, what):
    """(the attempt's jobs by name, or None; why it doesn't count): this workflow's, at x, concluded success."""
    base = f"repos/{slug}/actions/runs/{run_id}/attempts/{attempt}"
    rc, raw, err = _gh("api", base)
    if rc != 0:
        return None, [f"its {what} {run_id} attempt {attempt} can't be read from GitHub ({err[:120]})"]
    run, out = json.loads(raw), []
    if run.get("head_sha") != x: out.append(f"its {what} is on {str(run.get('head_sha'))[:12]}, not {x[:12]}")
    if run.get("path") != WORKFLOW: out.append(f"its {what} is of {run.get('path')!r}, not {WORKFLOW}")
    if run.get("conclusion") != "success": out.append(f"its {what} concluded {run.get('conclusion')!r}")
    rc, raw, err = _gh("api", "--paginate", f"{base}/jobs", "--jq", ".jobs[]")
    if rc != 0:
        return None, out + [f"its {what}'s jobs can't be read from GitHub ({err[:120]})"]
    names = {}
    for line in raw.splitlines():
        if line.strip():
            j = json.loads(line); names.setdefault(j.get("name"), []).append(j)
    return names, out


def passed_job(names, name):
    got = names.get(name, [])
    if len(got) == 1 and got[0].get("conclusion") == "success":
        return [f"its {name} job {why}" for why in elsewhere(got[0])]
    return [f"its {name} job didn't pass ({[g.get('conclusion') for g in got] or 'missing'})"]


def run_refusals(slug, x, ci, alone=False):
    """The run that signed the record, and the run whose shards it holds (the same one, unless a Mac part was joined).
    alone: the gate found this commit allowed to have no shard at all (mac_only.py)."""
    signed, shards = (ci.get("runId"), ci.get("runAttempt")), (ci.get("shardsRunId"), ci.get("shardsRunAttempt"))
    names, out = run_jobs(slug, x, *signed, "run")
    if names is None:
        return out
    out += passed_job(names, "assemble")
    if shards != signed:
        names, more = run_jobs(slug, x, *shards, "shards' run")
        out += more
        if names is None:
            return out
    for name in ("plan", "build"):
        out += passed_job(names, name)
    n = ci.get("shardCount")
    listed = {s.get("index"): s for s in ci.get("shards") or []}
    if type(n) is not int or n < (0 if alone else 1) or sorted(listed) != list(range(1, n + 1)) or len(ci.get("shards") or []) != n:
        return out + [f"its shard list doesn't match its shard count ({n})"]
    for k in range(1, n + 1):
        got = names.get(f"shard {k}/{n}", [])
        if len(got) != 1:
            out.append(f"shard {k}/{n}: {len(got)} jobs in its run (exactly 1 needed)"); continue
        if got[0].get("conclusion") != "success":
            out.append(f"shard {k}/{n}: its job concluded {got[0].get('conclusion')!r}")
        out += [f"shard {k}/{n}: its job {why}" for why in elsewhere(got[0])]
        if listed[k].get("jobId") != got[0].get("id"):
            out.append(f"shard {k}/{n}: the record's job {listed[k].get('jobId')} isn't the run's ({got[0].get('id')})")
        elif listed[k].get("conclusion") != "success":
            out.append(f"shard {k}/{n}: the record says its job concluded {listed[k].get('conclusion')!r}")
    stray = sorted(nm for nm in names if nm and nm.startswith("shard ") and (n or any(j.get("conclusion") != "skipped" for j in names[nm])) and nm not in {f"shard {k}/{n}" for k in range(1, n + 1)})
    if stray:
        out.append(f"its run has shard jobs the record doesn't name: {', '.join(stray)}")
    return out


def refusals(x, rec, raw, slug, alone=False):
    """Why a hosted run's record (raw: its exact committed bytes) doesn't count; [] when it does."""
    ci = rec.get("ci")
    if not isinstance(ci, dict):
        return ["it names no hosted run"]
    if not slug:
        return ["no repository to check its provenance against (GITHUB_REPOSITORY)"]
    out = []
    if ci.get("repository") != slug: out.append(f"its run is in {ci.get('repository')!r}, not {slug}")
    if ci.get("workflow") != WORKFLOW: out.append(f"its run is of {ci.get('workflow')!r}, not {WORKFLOW}")
    if not all(str(ci.get(k, "")).isdigit() for k in ("runId", "runAttempt", "shardsRunId", "shardsRunAttempt")):
        return out + ["its run id or attempt isn't a number"]
    if (rec.get("mode") or {}).get("runner") != "github-actions": out.append("its run mode doesn't name the hosted runner")
    if out:
        return out
    return attestation_refusals(slug, x, ci, raw) + run_refusals(slug, x, ci, alone)
