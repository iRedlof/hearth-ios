#!/usr/bin/env python3
"""Version B: one release whose taps were ALL made on our own Mac, because no shard of GitHub's could succeed (actions/runner-images#15553).

OFF. The switch is a file that isn't in the repository: docs/tap-matrix/mac-only.json. Only the owner's own yes puts it there, by a commit of its
own that a reviewer reads; no agent's ruling does. Without it every rule is as before: a run has at least one shard of GitHub's, and it succeeded.

{"by": "owner", "ruling": <the owner's own words>, "testflight": <which one>, "date": "YYYY-MM-DD", "until": "YYYY-MM-DD", at most 7 days later}

What stays: GitHub makes the build, the plan and the record, and signs it; its plan, build and assemble jobs have to pass. What is lost: no tap was
made on a machine that isn't ours. The record carries the file's words, the gate compares them with the commit's, and its summary says so first.
For one release: a committed record without a shard uses it up.
"""
import datetime, json

FILE = "docs/tap-matrix/mac-only.json"
WHOLE = "all"   # ci_plan.py --shards 0 --mac-surfaces all
DAYS = 7


def allowed(text):
    """(what the file says, None) or (None, why there has to be a shard). `text`: the file at the commit, or None."""
    if text is None:
        return None, f"at least one shard of GitHub's has to succeed (there is no {FILE})"
    try:
        said = json.loads(text)
        day, end = (datetime.date.fromisoformat(said[k]) for k in ("date", "until"))
    except (ValueError, KeyError, TypeError):
        return None, f"{FILE} can't be read, or doesn't say from when to when"
    if said.get("by") != "owner":
        return None, f"{FILE} isn't by the owner"
    if not all(isinstance(said.get(k), str) and said[k].strip() for k in ("ruling", "testflight")):
        return None, f"{FILE} doesn't give the owner's words and the TestFlight they are for"
    if not day <= end <= day + datetime.timedelta(days=DAYS):
        return None, f"{FILE} is for more than {DAYS} days, or ends before it begins"
    return said, None


def refusal(text, ci, today, earlier):
    """Why a record without any shard doesn't count; None: it does, this once. `today`: a date (UTC); `earlier`: every other record there ever
    was, or None when they can't be read."""
    said, why = allowed(text)
    if why:
        return why
    if not ci.get("mac"):
        return "it has no shard and no part of the Mac's"
    if ci.get("macOnly") != said:
        return f"its words on running without GitHub aren't {FILE}'s"
    if not said["date"] <= today.isoformat() <= said["until"]:
        return f"{FILE} holds from {said['date']} until {said['until']}, and today is {today.isoformat()}"
    if earlier is None:
        return "the earlier records can't be read"
    if any((r.get("ci") or {}).get("shardCount") == 0 for r in earlier if isinstance(r.get("ci"), dict)):
        return f"{FILE} was for one release, and an earlier record used it"
    return None
