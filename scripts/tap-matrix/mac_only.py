#!/usr/bin/env python3
"""Version B: one release whose taps were ALL made on our own Mac, because no shard of GitHub's could succeed (actions/runner-images#15553).

OFF. The switch is a file that isn't in the repository: docs/tap-matrix/mac-only.json. Without it every rule is as before: a run has at least one
shard of GitHub's, and it succeeded.

WHAT THE SWITCH IS NOT: proof that the owner said yes. "by": "owner" is a word in a file. The agents here work through the owner's own GitHub
account, so neither a commit's author nor an approval by that account shows who decided. The switch prevents accidents: nothing here happens unless
somebody writes this file on purpose, for one commit and one build. It is added only after the owner's own message in the main chat, never on an
agent's word, and a reviewer reads it.

{"by": "owner", "ruling": <the owner's own words>, "testflight": <which one>, "date": "YYYY-MM-DD", "until": "YYYY-MM-DD", at most 7 days later,
 "app": <the full sha of the commit that is released, the one this file is added to>, "build": <its TestFlight build number, "102">}

The tested commit is `app` and this file, nothing else. The build number is the release workflow's own run number, which GitHub gives every step: a
second dispatch has another one and is refused.

NO RENEWAL. Once the taps are made the file stays as it is, to the byte: another TestFlight, app, build, date or end is another permission, and that
takes the owner's word and a new run. A release that failed is re-run as the same run, which keeps its number; the job that uploads runs this check
itself, so no re-run skips it. Nobody starts the release workflow between naming the number and the release (docs/tap-matrix/plan.md §10.1a).

What stays: GitHub makes the build, the plan and the record, and signs it; its plan, build and assemble jobs have to pass. What is lost: no tap was
made on a machine that isn't ours. The gate's summary says so first. For one release: a committed record without a shard uses it up.
"""
import datetime, json, re

FILE = "docs/tap-matrix/mac-only.json"
WHOLE = "all"   # ci_plan.py --shards 0 --mac-surfaces all
DAYS = 7
RELEASE = "/.github/workflows/ios-release.yml@"


def day(v):
    """The date, only as YYYY-MM-DD: fromisoformat also takes 20261223 and 2026-W52-3."""
    if not isinstance(v, str):
        return None
    try:
        d = datetime.date.fromisoformat(v)
    except ValueError:
        return None
    return d if d.isoformat() == v else None


def allowed(text):
    """(what the file says, None) or (None, why there has to be a shard). `text`: the file at the commit, or None."""
    if text is None:
        return None, f"at least one shard of GitHub's has to succeed (there is no {FILE})"
    try:
        said = json.loads(text)
    except ValueError:
        said = None
    if not isinstance(said, dict):
        return None, f"{FILE} can't be read"
    first, last = day(said.get("date")), day(said.get("until"))
    if first is None or last is None:
        return None, f"{FILE} doesn't say from when to when, as YYYY-MM-DD"
    if said.get("by") != "owner":
        return None, f"{FILE} isn't by the owner"
    if not all(isinstance(said.get(k), str) and said[k].strip() for k in ("ruling", "testflight")):
        return None, f"{FILE} doesn't give the owner's words and the TestFlight they are for"
    if not isinstance(said.get("app"), str) or not re.fullmatch(r"[0-9a-f]{40}", said["app"]) \
            or not isinstance(said.get("build"), str) or not re.fullmatch(r"[1-9][0-9]*", said["build"]):
        return None, f"{FILE} doesn't name the app's full commit and the build number it is for"
    if not first <= last <= first + datetime.timedelta(days=DAYS):
        return None, f"{FILE} is for more than {DAYS} days, or ends before it begins"
    return said, None


def release_build(env):
    """The build number of the release under way, or None outside the release workflow (its CURRENT_PROJECT_VERSION is this number)."""
    return env.get("GITHUB_RUN_NUMBER") or None if RELEASE in env.get("GITHUB_WORKFLOW_REF", "") else None


def commit_fault(git, app, x, sha):
    """Why `x`, tested, isn't `app` and the file alone, or why the file came or changed together with something else; None: all in order.
    `git(*args)` runs git in the release's repo and has returncode and stdout."""
    def changed(a, b):
        p = git("diff", "--no-renames", "-z", "--name-only", a, b)
        return {f for f in p.stdout.split("\0") if f} if p.returncode == 0 else None
    if git("merge-base", "--is-ancestor", app, x).returncode != 0 or changed(app, x) != {FILE}:
        return f"the tested commit {x[:12]} isn't {app[:12]}, which {FILE} names, and that file alone"
    log = git("rev-list", "--full-history", f"{app}..{sha}", "--", FILE)
    wrote = log.stdout.split() if log.returncode == 0 else []
    if len(wrote) != 1:
        return f"{FILE} has to be written once, by one commit, and {len(wrote)} did"
    if changed(f"{wrote[0]}^1", wrote[0]) != {FILE}:
        return f"{wrote[0][:12]} writes {FILE} and changes something else too"
    return None


def differs(was, said):
    """What the file said when the taps were made and what it says now, by name."""
    return "; ".join(f"{k}: {was.get(k)!r} then, {said.get(k)!r} now" for k in sorted({*was, *said}) if was.get(k) != said.get(k)) or "how it is written"


def refusal(tested, now, ci, today, build, earlier, commits):
    """(the permission in force, which the summary prints, None), or (None, why a record without any shard doesn't count). `tested` and `now`: the file at the record's commit
    and at the release's; `today`: a date (UTC); `build`: release_build(); `earlier`: every other record there ever was, None when they can't be
    read; `commits(app)`: commit_fault's answer."""
    was, why = allowed(tested)
    said, why = (None, why) if why else allowed(now)
    if why:
        return None, why
    if not ci.get("mac"):
        return None, "it has no shard and no part of the Mac's"
    if ci.get("macOnly") != was:
        return None, f"its words on running without GitHub aren't {FILE}'s"
    if tested != now:
        return None, f"{FILE} isn't the one the taps were made under, and there is no renewal ({differs(was, said)})"
    if fault := commits(said["app"]):
        return None, fault
    if not day(said["date"]) <= today <= day(said["until"]):
        return None, f"{FILE} holds from {said['date']} until {said['until']}, and today is {today.isoformat()}"
    if build != said["build"]:
        return None, f"{FILE} is for build {said['build']}, and this is " + (f"build {build}" if build else "no run of the release workflow")
    if earlier is None:
        return None, "the earlier records can't be read"
    if any((r.get("ci") or {}).get("shardCount") == 0 for r in earlier if isinstance(r.get("ci"), dict)):
        return None, f"{FILE} was for one release, and an earlier record used it"
    return said, None
