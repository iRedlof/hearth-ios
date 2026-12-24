"""A fake Home Assistant for the brain-e2e.sh tests: never a real HA, brain or ChargePoint.

It serves, on 127.0.0.1 only:
- the hearth_brain integration views the script calls (`/api/hearth_brain/{sandbox,production}/...`),
  backed by a tiny in-memory sandbox brain (watch-only, Auto, line, settings, requests);
- the add-on log (`/api/hassio/addons/local_hearth_brain_sandbox/logs`);
- the websocket `supervisor/api` call for the add-on info;
- a fake GHCR (`/token`, `/v2/.../manifests/<tag>`) for the image digest.

Every request is appended to the JSONL file named by --request-log, so the tests can prove what the
script did and did not call. The scenario (--scenario) bends one behaviour:

  ok               everything answers as a healthy 0.3.0 sandbox
  role-production  the sandbox view answers role "production" (a misrouted entry)
  role-missing     the sandbox view answers no role at all
  leak             the add-on log carries the test account's email
  datadome         the sandbox reports a held ipHold
  datadome-midrun  the hold appears once watch-only is turned off
  prod-signin      production's signInsThisHour grows on every read
  hour-ageout      production's signInsThisHour drops 1 -> 0 (an old sign-in leaves the rolling
                   hour) while its sign-ins today stay the same: no sign-in happened
  masked-signin    signInsThisHour stays 1 (one ages out, one new) but sign-ins today rise 1 -> 2
  midnight         production's day rolls over: sign-ins today drop 3 -> 0
  join-fails       the join request finishes "failed"; no place was taken
  join-lost        ChargePoint takes the join but its reply is lost: the request finishes "failed", its
                   re-read fails too, so the place is held and the snapshot never shows it
  join-lost-blind  ... and the snapshot answers 502 from the join on
  join-lost-down   ... and ChargePoint can't be read: every leave fails before anything is sent
  join-lost-back   ... only the first leave: ChargePoint can be read again after it
  join-unseen-down the join finishes, but the snapshot never shows the place, and every leave fails likewise
  join-dropped     the brain restarts during the join: the request ends "dropped", the place is held
  join-unanswered  the join is taken, but the command itself is answered 502
  bound            the isolation probe's random install is answered 200 (not not-bound)
  not-test         the sandbox's one account has test false
  image-present    the Supervisor info also carries the right `image` (older Supervisors)
  image-wrong      ... an `image` that is not the add-on's
  built-locally    the Supervisor info says build true (a locally built image)
  not-local        the Supervisor info names another repository

The Supervisor info is fixtures/supervisor-addon-info.json: the real reply's key set (recorded
2026-12-11), with neutral values. The real Supervisor sends no `image`.
  ws-redirect      /api/websocket answers 302 to another host's websocket (it logs any token)
  health-<h>       the account's sign-in health starts as <h> (signedIn after a signIn command)
  join-slow        the join runs for JOIN_SLOW_SECONDS before it finishes (and the spot appears)
  reread-after     brain 0.3.12+: the join's row finishes at once, the snapshot names it in
                   `readingAfter`, and the spot appears REREAD_SECONDS later (the re-read)
  join-stuck       the join never finishes
  offer-after-join the join is answered with an offer (ACCEPT_PENDING) at once
  slow-auto        autoOn runs for SLOW_AUTO_SECONDS before it finishes
  spot-late        the join is in, but the snapshot shows no place for SPOT_LATE_SECONDS (a slow read)
  hold-in-line     the sandbox reports a DataDome hold once the join is in

Like the real brain, join, leave, autoOn, autoOff and checkPlugs run one at a time, in order: one
sent while another still runs waits behind it (a leave sent during a slow join leaves once the
join is in). Watch-only on and off apply at once.
  leave-fails      every leave finishes "failed" (the place stays)
  no-leave-target  a brain before 0.3.42: no capabilities.leaveTarget, and a leave with a target is 400
  target-missing   the snapshot names no target while in line
  target-wrong     the snapshot's target is another entry's (other stations than ChargePoint's)
  target-now-offer the place becomes an offer just before a leave that names a target is checked
  target-400       the brain says it takes a target, and answers one 400
  target-500       ... 500
  target-late      the target shows 2 s after the place (the brain reads the site's plugs between them)
  target-hangs     a leave that names a target never ends (a plain one does)
  leave-ignored    every leave finishes, and the place stays; leave-ignored-once: only the first
  line-502         production's snapshot answers 502 from the join on; line-502-once: one time
  refused-502      the target is refused, and production's snapshot answers 502 from then on;
                   refused-502-once: one time; refused-hangs: it takes 10 s to answer
  leave-blinks     the first leave finishes and is ignored, and the next two snapshots show no place
  leave-stuck      a plain leave never ends
  refused-role-502 the target is refused, and the sandbox's own admin/brain then answers 502 twice
  refused-role-gone  ... from then on
  late-*           (with --profile) a named leave that ends after the plain one was sent: late-overlap,
                   late-too-close: the plain one's call went out before the named one's answer, or 0.3 s
                   after it; late-no-call, late-not-ok: no
                   leave call, or one not answered 200; late-odd-line, late-no-timeline: it can't be read
  timeline-502, snapshot-502  the timeline, or the snapshot once the timeline was read, can't be read
                   (-once: one time); timeline-long: 130 more lines after the join
  refused-role-hangs  ... and it takes 10 s to answer, once
  refused-role-production  ... and it then says it is production
  snapshot-hangs   the sandbox's snapshot takes 25 s to answer from the join on
  offer-before-auto  an offer comes while Auto on is still in the brain's queue (3 s)
  autooff-fails    every autoOff finishes "failed" (Auto stays on)
  run-lingers      the run stays active after the leave
  autoon-fails-then-prod-hold  autoOn fails, and production turns blocked once autoOff arrives (so
                   only the clean-up can see the hold, just before its watch-only off)

Like the real brain (AccountRuntime+Run autoOn), autoOn with no run fails "Not in line at the saved
location: join first" unless the account is in line. The snapshot and request rows take the real
brain's shapes (fixtures/brain-snapshot.json and brain-requests.json, recorded on the sandbox
2026-12-11, stripped). `violations` in /_fake/state counts an autoOn while watch-only is off and a
watchOnlyOff while Auto is on: the script must never do either.
  prod-0216        production is 0.2.16: no admin/brain (404), only its legacy snapshot
  prod-0216-signin the same, and production's legacy sign-ins today grow on every read
  prod-blocked     production's legacy snapshot shows sign-in health "blocked"
  prod-capped      ... health "capped"
  prod-held        ... a signInHeldUntil in the future
  prod-held-past   ... a signInHeldUntil in the past (no hold)
  prod-alert       ... an alert naming DataDome
  prod-note        ... a request 10 minutes ago whose note names DataDome
  prod-note-old    ... such a request 3 hours ago (no hold)
  prod-midrun      production turns "blocked" once the sandbox's watch-only is turned off

`--nonce` makes it identify as the fake: tokenless GET /_fake/state answers {"nonce", ...}. Without
it, /_fake/state is 404 like a real Home Assistant, so the script must treat it as a real one.
Requests under /_fake/ (the script's probe, the tests' own state reads) are not logged.
"""

from __future__ import annotations

import argparse
import asyncio
import json
import math
import time
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
import uuid
from pathlib import Path
from typing import Any

from aiohttp import WSMsgType, web

TOKEN = "fake-ha-token-0123456789"
EMAIL = "sandbox.tester@example.invalid"
ACCOUNT_ID = "acc_7K3M9QZP"
VERSION = "0.3.0"
DIGEST = "sha256:" + "ab" * 32
REGISTRY_TOKEN = "fake-registry-token"
LOCATION_ID = "loc-sea41"
# Longer than the tests' BRAIN_E2E_WAIT_SECONDS (5), shorter than two of them.
JOIN_SLOW_SECONDS = 7
SLOW_AUTO_SECONDS = 6
SPOT_LATE_SECONDS = 8
QUEUED = ("join", "leave", "autoOn", "autoOff", "checkPlugs")
REREAD_SECONDS = 3  # the sandbox's re-read after a join: two paced reads


FIXTURES = Path(__file__).parent / "fixtures"
NOTES = {  # the real brain's notes (fixtures/brain-requests.json)
    "watchOnlyOff": "Watch-only is off; the brain acts when asked",
    "watchOnlyOn": "Watch-only is on; the brain won't act on ChargePoint",
    "join": "Joined the waitlist", "leave": "Left the waitlist",
    "autoOn": "Auto is on; watch-only is on, so Auto won't act until it's off",
    "autoOff": "Auto is off", "checkPlugs": "N of M free", "signIn": "Signed in",
}
STATIONS = [1, 2]  # what ChargePoint shows for the place in line
UNCERTAIN = "ChargePoint didn't confirm — check the ChargePoint app"  # CP_ACTION_UNCERTAIN
OFFER_CHANGED = "The offer changed — check again"  # ActionNotes.offerChanged
TARGET_KEYS = {"phase", "stationIds", "deviceId", "port", "startMs"}  # APIInput.targetKeys
NOT_IN_LINE = "Not in line at the saved location: join first"  # autoOn's (AutoState)
NOTHING_TO_LEAVE = "Not in line"  # ActionNotes.notOpen(.leave), after a fresh read at ChargePoint
CHECK_FAILED = "Couldn't check ChargePoint first; nothing was sent"  # ActionNotes.checkFailed


def fixture(name: str) -> Any:
    return json.loads((FIXTURES / name).read_text())


@dataclass
class Pace:
    """How slow everything is. The defaults (all 0) answer at once, as the other tests need."""

    delay: float = 0.0  # added to every Home Assistant call
    delay_from: str = "start"  # or "join", "leave": only from the first of those commands on
    join: float = 0.0  # ChargePoint's own time for a join and a leave, and the re-read after each
    leave: float = 0.0
    reread: float = 0.0
    # The read the run starts with once the place shows (the profile): the next command waits for it.
    profile: float = 0.0

    @property
    def live(self) -> bool:
        return self.join > 0 or self.leave > 0


class Brain:
    def __init__(self, scenario: str, pace: Pace) -> None:
        self.scenario = scenario
        self.pace = pace
        self.received: set[str] = set()  # the commands sent so far (Pace.delay_from)
        self.lane = 0.0  # when the brain's one command lane is free (live times only)
        self.place: dict[str, float] = {}  # when ChargePoint took the join and the last leave (epoch)
        self.leaving: tuple[str, float] | None = None  # the re-read after a leave
        self.watch_only = True
        self.auto = False
        self.run_active = False
        self.offer = False
        self.violations = 0
        self.row_shape = fixture("brain-requests.json")["requests"][0]
        self.in_line = False
        self.accept_mode = "rightAway"
        self.location: dict[str, Any] | None = {"id": LOCATION_ID, "name": "SEA41"}
        self.requests: list[dict[str, Any]] = []
        self.polls: dict[str, int] = {}
        self.prod_reads = 0
        self.held = scenario == "datadome"
        self.commands = 0
        self.health = scenario.removeprefix("health-") if scenario.startswith("health-") else "signedIn"
        self.prod_health = {"prod-blocked": "blocked", "prod-capped": "capped"}.get(scenario, "signedIn")
        self.prod_snapshot_reads = 0
        self.prod_failures = 0.0  # how many of production's next snapshot reads answer 502
        self.role_failures = 0.0  # the same for the sandbox's own admin/brain
        self.timeline_reads = 0
        self.snapshots_refused = 0  # snapshot-502*: from the first timeline read on
        self.target_from = 0.0  # when the target shows (target-late)
        self.role_hangs = False  # its next answer takes 10 s
        self.refused_a_target = False
        self.leaves_done = 0
        self.blinks = 0

    def production_snapshot(self) -> dict[str, Any]:
        """Production 0.2.16's legacy GET /v1/snapshot (the fields the script reads)."""
        self.prod_snapshot_reads += 1
        now = datetime.now(timezone.utc).astimezone()
        stamp = lambda delta: (now + delta).isoformat(timespec="seconds")  # noqa: E731
        held = {"prod-held": stamp(timedelta(hours=1)), "prod-held-past": stamp(-timedelta(hours=1))}
        alert = "Sign-in blocked by DataDome" if self.scenario == "prod-alert" else None
        logins = 3 + (self.prod_snapshot_reads if self.scenario == "prod-0216-signin" else 0)
        # The baseline reads admin/brain once; check 11 reads it again before its snapshot.
        after_baseline = self.prod_reads >= 2
        if self.scenario == "masked-signin":
            logins = 2 if after_baseline else 1
        elif self.scenario == "midnight":
            logins = 0 if after_baseline else 3
        requests = [{"id": "r1", "at": stamp(-timedelta(hours=5)), "command": "signIn",
                     "outcome": "finished", "note": None, "steps": []}]
        ago = {"prod-note": timedelta(minutes=10), "prod-note-old": timedelta(hours=3)}.get(self.scenario)
        if ago is not None:
            requests.insert(0, {"id": "r2", "at": stamp(-ago), "command": "signIn", "outcome": "failed",
                                "note": "Sign-in held after a DataDome block", "steps": []})
        return {"health": self.prod_health, "signInHeldUntil": held.get(self.scenario), "alert": alert,
                "nextSignInAt": None, "watchOnly": True,
                "signIn": {"loginsToday": logins, "failedLoginsToday": 1, "logoutsToday": 0},
                "requests": requests}

    def snapshot(self) -> dict[str, Any]:
        snap: dict[str, Any] = fixture("brain-snapshot.json")
        snap["requests"] = self.request_rows()  # first: what a row that just ended did shows with it
        reread = getattr(self, "reread", None)
        if reread and time.monotonic() >= reread[1]:
            self.in_line, self.reread, reread = True, None, None
            if self.scenario == "target-late":
                self.target_from = time.time() + 2
        if self.leaving and time.monotonic() >= self.leaving[1]:
            self.in_line, self.offer, self.leaving = False, False, None
        after = reread or self.leaving
        snap["readingAfter"] = after[0] if after else None
        spot = None
        blinks = self.blinks > 0  # leave-blinks: a snapshot without the place, which is still held
        self.blinks -= 1
        offer = self.in_line and self.offer
        late = self.scenario == "spot-late" and time.monotonic() < getattr(self, "joined_at", 0.0) + SPOT_LATE_SECONDS
        hidden = self.scenario.startswith(("join-lost", "join-unseen"))
        if self.in_line and not late and not blinks and not hidden:  # QueueSpotJSON's keys
            spot = {"position": 1 if offer else 3, "building": "x", "chargers": 0, "joinedAt": snap["now"],
                    "state": "ACCEPT_PENDING" if offer else "WAITING",
                    "offer": {"charger": "x", "offeredAt": snap["now"], "until": snap["now"]} if offer else None}
        snap.update({"health": self.health, "watchOnly": self.watch_only, "signInHeldUntil": None,
                     "spot": spot, "acceptMode": self.accept_mode})
        snap["run"] = {"active": self.run_active, "auto": self.auto, "deadline": None,
                       "source": "dashboard" if self.run_active else None,
                       "startedAt": snap["now"] if self.run_active else None,
                       "state": ("ACCEPT_PENDING" if offer else "WAITING") if self.run_active else None}
        # As the real brain (BrainPhone.target): a target whenever the queue is actionable, plain
        # WAITING included; its phase names the offer. Not a sign of an offer on its own.
        snap["target"] = self.shown_target() if self.in_line and not late and not hidden else None
        snap["capabilities"]["leaveTarget"] = self.scenario != "no-leave-target"
        snap["settings"].update({"acceptMode": self.accept_mode, "location": self.location,
                                 "watchOnly": self.watch_only})
        return snap

    def shown_target(self) -> dict[str, Any] | None:
        """TargetJSON's keys: the offer's charger, port and time are null while waiting."""
        if self.scenario == "target-missing" or time.time() < self.target_from:
            return None
        return {"phase": "ACCEPT_PENDING" if self.offer else "WAITING",
                "stationIds": [77] if self.scenario == "target-wrong" or self.scenario.startswith("refused-")
                else STATIONS,
                "deviceId": 1 if self.offer else None, "port": 1 if self.offer else None,
                "startMs": 1000 if self.offer else None}

    def allows_leave(self, target: dict[str, Any]) -> bool:
        """CommandTarget.allowsLeave for the two states this fake has, waiting and offered."""
        if self.offer:
            return target["phase"] == "ACCEPT_PENDING" and target.get("deviceId", 1) == 1
        ids = target.get("stationIds")
        return not ids or set(ids) == set(STATIONS)

    def request_rows(self) -> list[dict[str, Any]]:
        rows = []
        for row in self.requests:
            seen = self.polls.get(row["id"], 0)
            self.polls[row["id"]] = seen + 1
            # The first look sees it running, like a queued command on a real brain; a slow one
            # runs until its time.
            settle_at = row.get("settle_at", 0.0)
            running = seen == 0 or time.monotonic() < settle_at
            if not running and settle_at and not row.get("applied"):
                row["applied"] = True
                final, note = self.act(row.get("effect", row["command"]), row["id"], row.get("target"), settle_at)
                row["final"] = final
                if note:
                    row["note"] = note
            outcome = "running" if running else row["final"]
            rows.append({**self.row_shape, "id": row["id"], "command": row["command"], "outcome": outcome,
                         "source": "dashboard", "title": row["command"],
                         "note": None if running else row.get("note", NOTES.get(row["command"])),
                         "durationMs": None if running else 50})
        return list(reversed(rows))

    def act(self, word: str, request_id: str, target: Any, at: float | None = None) -> tuple[str, str | None]:
        """A queued command, its target looked at first."""
        if target is not None and self.scenario == "target-now-offer":
            self.offer = True
        if target is not None and not self.allows_leave(target):
            self.refused_a_target = True
            self.prod_failures = {"refused-502": math.inf, "refused-502-once": 1}.get(self.scenario, 0)
            self.role_failures = {"refused-role-502": 2, "refused-role-gone": math.inf}.get(self.scenario, 0)
            self.role_hangs = self.scenario == "refused-role-hangs"
            return "failed", OFFER_CHANGED
        if target is not None and self.scenario == "target-hangs":
            return "running", None
        return self.effect(word, request_id, at)

    def effect(self, word: str, request_id: str, at: float | None = None) -> tuple[str, str | None]:
        """A queued command's outcome and state change: at once, or when its row settles (`at`)."""
        moment = time.monotonic() if at is None else at
        if word == "join":
            if self.scenario == "join-fails":
                return "failed", None
            if self.scenario.startswith("join-lost"):
                self.in_line = True
                self.place["joined"] = time.time() - time.monotonic() + moment
                return "failed", UNCERTAIN
            self.place["joined"] = time.time() - time.monotonic() + moment
            if self.pace.live:
                self.offer = self.scenario == "offer-after-join"
                self.run_active = True
                self.reread = (request_id, moment + self.pace.reread)
                return "dropped" if self.scenario == "join-dropped" else "finished", None
            if self.scenario == "reread-after":
                self.run_active = True  # the run starts before the join's row ends (AccountRuntime)
                self.reread = (request_id, time.monotonic() + REREAD_SECONDS)
                return "finished", None
            self.in_line = self.run_active = True
            self.joined_at = time.monotonic()
            self.offer = self.scenario == "offer-after-join"
            self.prod_failures = {"line-502": math.inf, "line-502-once": 1}.get(self.scenario, 0)
            if self.scenario == "hold-in-line":
                self.held = True
            if self.scenario == "join-dropped":
                return "dropped", None
        elif word == "leave":
            if self.scenario == "leave-fails":
                return "failed", None
            self.leaves_done += 1
            if self.scenario in ("join-lost-down", "join-unseen-down") or (
                    self.scenario == "join-lost-back" and self.leaves_done == 1):
                return "failed", CHECK_FAILED
            if self.scenario == "leave-blinks" and self.leaves_done == 1:
                self.blinks = 2
                return "finished", None
            if self.scenario == "leave-ignored" or (self.scenario == "leave-ignored-once" and self.leaves_done == 1):
                return "finished", None
            if (self.pace.live or self.scenario == "join-fails") and ("joined" not in self.place or "left" in self.place):
                return "failed", NOTHING_TO_LEAVE
            self.place["left"] = time.time() - time.monotonic() + moment
            if self.pace.live:
                self.leaving = (request_id, moment + self.pace.reread)
            else:
                self.in_line = False
                self.offer = False
            if self.scenario != "run-lingers":
                self.run_active = False
        elif word == "autoOn":
            if self.scenario == "autoon-fails-then-prod-hold":
                return "failed", "Auto couldn't be saved; nothing changed"
            if not self.run_active and not self.in_line:
                return "failed", NOT_IN_LINE
            if not self.watch_only:
                self.violations += 1  # it was queued, and watch-only went off before it ran
            self.auto = True
            self.run_active = True
        elif word == "autoOff":
            if self.scenario == "autoon-fails-then-prod-hold":
                self.prod_health = "blocked"
            if self.scenario == "autooff-fails":
                return "failed", None
            self.auto = False
            if not self.in_line:
                self.run_active = False
        return "finished", None

    def events(self, limit: int = 100, before: str | None = None) -> dict[str, Any]:
        """The timeline (newest first), as JournalView writes it: each queued command and its ChargePoint calls."""
        lines: list[dict[str, Any]] = []
        named = next((r for r in self.requests if r.get("target") is not None), None)

        def line(row: dict[str, Any], answered: float, call: str, seconds: float, status: str = "200") -> None:
            ms = int((time.time() - time.monotonic() + answered) * 1000)
            lines.append({"id": f"{ms:013d}-{len(lines):08x}", "kind": "requestStep", "tone": "plain",
                          "detail": {"request": row["id"]},
                          "text": f"ChargePoint call · {call} · {status} · {int(seconds * 1000)} ms"})

        for row in self.requests:
            asked = int((time.time() - time.monotonic() + row.get("asked", 0.0)) * 1000)
            lines.append({"id": f"{asked:013d}-{len(lines):08x}", "kind": "request", "tone": "plain",
                          "detail": {"request": row["id"]}, "text": f"{row['command']} from Dashboard"})
            if row["command"] == "join" and self.scenario == "timeline-long":
                lines += [{"id": f"{asked:013d}-{len(lines) + n:08x}", "kind": "push", "tone": "plain",
                           "detail": {}, "text": "filler"} for n in range(130)]
            if row["command"] not in ("join", "leave") or not row.get("applied"):
                continue
            end, took = row["settle_at"], row["took"]
            if row["command"] == "join":
                line(row, end, "account host · join", took / 2)
                continue
            left = row["final"] == "finished"
            if row is not named and self.scenario in ("late-overlap", "late-too-close"):
                # Its call went out before the named one's answer, or too soon after it to tell.
                took = end - named["settle_at"] + (0.5 if self.scenario == "late-overlap" else -0.3)
            line(row, end - took / 2 if left else end, "map host · user status", took / 2 if left else took)
            if left and not (row is named and self.scenario == "late-no-call"):
                refused = row is named and self.scenario == "late-not-ok"
                line(row, end, "account host · leave", took / 2, "500" if refused else "200")
        if self.scenario == "late-odd-line":
            lines = [{**entry, "text": entry["text"].replace(" ms", "")} for entry in lines]
        lines.reverse()
        if before is not None:
            at = next((n for n, entry in enumerate(lines) if entry["id"] == before), len(lines))
            lines = lines[at + 1:]
        return {"events": lines[:limit]}

    def brain(self, role: str | None) -> dict[str, Any]:
        reply: dict[str, Any] = {
            "version": VERSION,
            "maxAccounts": 1,
            "accounts": 1,
            "gate": {"callsLastMinute": 0, "signInsThisHour": 0, "signInCap": 3},
            "ipHold": {
                "held": self.held,
                "until": "2026-12-10T12:00:00-08:00" if self.held else None,
                "cause": "dataDome" if self.held else None,
            },
        }
        if role is not None:
            reply["role"] = role
        return reply

    def command(self, body: dict[str, Any]) -> tuple[int, dict[str, Any]]:
        word = body.get("command")
        self.received.add(str(word))
        request_id = body.get("requestId")
        if body.get("source") not in ("iphone", "dashboard"):
            return 400, {"error": "source must be iphone or dashboard"}
        try:
            uuid.UUID(str(request_id))
        except ValueError:
            return 400, {"error": "requestId must be a UUID"}
        target = body.get("target")
        if target is not None:
            if word != "leave" or self.scenario in ("no-leave-target", "target-400"):
                return 400, {"error": "target is only for accept, snooze, rejoin, still and done"}
            if self.scenario == "target-500":
                return 500, {"error": "brain error"}
            if not isinstance(target, dict) or not set(target) <= TARGET_KEYS or "phase" not in target:
                return 400, {"error": "target must name a waitlist phase"}
        acting = word in ("join", "leave")
        if acting and self.watch_only:
            return 409, {"error": "watch-only"}
        final, note = "finished", None
        if word == "watchOnlyOff":
            if body.get("confirmed") is not True:
                return 400, {"error": "confirm"}
            if self.auto:
                self.violations += 1
            self.watch_only = False
        elif word == "watchOnlyOn":
            self.watch_only = True
        elif word == "signIn":
            self.health = "signedIn"
        elif word in QUEUED:
            if word == "autoOn" and self.watch_only is False:
                self.violations += 1
            now = time.monotonic()
            pending = [r["settle_at"] for r in self.requests
                       if r.get("settle_at", 0.0) > now and not r.get("applied")]
            delay = {("join", "join-slow"): JOIN_SLOW_SECONDS, ("join", "join-stuck"): math.inf,
                     ("leave", "leave-stuck"): math.inf, ("autoOn", "offer-before-auto"): 3,
                     ("autoOn", "slow-auto"): SLOW_AUTO_SECONDS}.get((word, self.scenario))
            if word == "autoOn" and self.scenario == "offer-before-auto":
                self.offer = True
            if self.pace.live and delay is None:
                refused = target is not None and not self.allows_leave(target)
                took = {"join": self.pace.join, "leave": 1.2 if refused else self.pace.leave}.get(word, 0.05)
                settle = max(now, self.lane) + took
                hangs = target is not None and self.scenario == "target-hangs"
                if not hangs:
                    self.lane = settle + (self.pace.reread if word in ("join", "leave") else 0)
                    self.lane += self.pace.profile if word == "join" else 0
                self.requests.append({"id": request_id, "command": word, "final": "finished",
                                      "settle_at": settle, "effect": word, "target": target, "took": took, "asked": now})
                self.commands += 1
                return 202, {"requestId": request_id}
            if pending or delay is not None:
                settle = (max(pending) + 0.05 if pending else now) + (delay or 0)
                self.requests.append({"id": request_id, "command": word, "final": "finished",
                                      "settle_at": settle, "effect": word})
                self.commands += 1
                return 202, {"requestId": request_id}
            final, note = self.act(word, str(request_id), target)
        else:
            return 400, {"error": "Unknown command"}
        row: dict[str, Any] = {"id": request_id, "command": word, "final": final}
        if note:
            row["note"] = note
        self.requests.append(row)
        self.commands += 1
        if self.scenario == "datadome-midrun" and word == "watchOnlyOff":
            self.held = True
        if self.scenario == "prod-midrun" and word == "watchOnlyOff":
            self.prod_health = "blocked"
        return 202, {"requestId": request_id}


def supervisor_info(scenario: str) -> dict[str, Any]:
    """The real reply's shape (fixtures/supervisor-addon-info.json), bent by the scenario."""
    info: dict[str, Any] = json.loads((FIXTURES / "supervisor-addon-info.json").read_text())
    info["version"] = VERSION
    if scenario == "image-present":
        info["image"] = "ghcr.io/iredlof/hearth-brain-amd64"
    elif scenario == "image-wrong":
        info["image"] = "ghcr.io/someone/other-image"
    elif scenario == "built-locally":
        info["build"] = True
    elif scenario == "not-local":
        info["repository"] = "a0d7b954"
    return info


def build_app(scenario: str, request_log: Path, nonce: str | None, pace: Pace) -> web.Application:
    brain = Brain(scenario, pace)
    prefix = "/api/hearth_brain/sandbox/admin/accounts/" + ACCOUNT_ID

    @web.middleware
    async def record(request: web.Request, handler: Any) -> web.StreamResponse:
        entry = {
            "t": time.time(),
            "method": request.method,
            "path": request.path,
            "query": request.query_string,
            "install": request.headers.get("X-Hearth-Install"),
            "ha_token": request.headers.get("Authorization") == f"Bearer {TOKEN}",
        }
        if request.path.startswith("/_fake/"):
            return await handler(request)
        body = await request.read()
        if body:
            try:
                entry["body"] = json.loads(body)
            except ValueError:
                entry["body"] = "<not json>"
        with request_log.open("a") as log:
            log.write(json.dumps(entry) + "\n")
        is_ha = request.path.startswith("/api/") and request.path != "/api/websocket"
        if is_ha and not entry["ha_token"]:
            return web.json_response({"message": "Unauthorized"}, status=401)
        if is_ha and pace.delay and (pace.delay_from == "start" or pace.delay_from in brain.received):
            await asyncio.sleep(pace.delay)
        return await handler(request)

    async def sandbox_brain(_: web.Request) -> web.Response:
        if brain.role_hangs:
            brain.role_hangs = False
            await asyncio.sleep(10)
        if brain.role_failures > 0:
            brain.role_failures -= 1
            return web.json_response({"error": "brain error"}, status=502)
        role = {"role-production": "production", "role-missing": None}.get(scenario, "sandbox")
        if scenario == "refused-role-production" and brain.refused_a_target:
            role = "production"
        return web.json_response(brain.brain(role))

    async def production_snapshot(request: web.Request) -> web.Response:
        if request.query_string:
            return web.json_response({"error": "the script reads production's snapshot plainly"}, status=400)
        if brain.prod_failures > 0:
            brain.prod_failures -= 1
            return web.json_response({"error": "brain error"}, status=502)
        if scenario == "refused-hangs" and brain.refused_a_target:
            await asyncio.sleep(10)
        return web.json_response(brain.production_snapshot())

    async def production_brain(_: web.Request) -> web.Response:
        if scenario.startswith("prod-") and scenario != "prod-signin":
            # 0.2.16 has no /v1/brain; the integration relays the brain's 404 as its error.
            return web.json_response({"error": "brain error"}, status=502)
        brain.prod_reads += 1
        count = 2 + (brain.prod_reads if scenario == "prod-signin" else 0)
        if scenario in ("hour-ageout", "masked-signin"):
            count = 1 if (scenario == "masked-signin" or brain.prod_reads == 1) else 0
        reply = brain.brain("production")
        reply["version"] = "0.2.15"
        reply["ipHold"] = {"held": False, "until": None, "cause": None}
        reply["gate"] = {"callsLastMinute": 1, "signInsThisHour": count, "signInCap": 10}
        return web.json_response(reply)

    async def accounts(_: web.Request) -> web.Response:
        summary = {
            "id": ACCOUNT_ID,
            "nickname": "Test",
            "test": scenario != "not-test",
            "state": "active",
            "phones": [],
            "status": {"health": brain.health, "inLine": brain.in_line, "charging": False,
                       "autoOn": brain.auto, "watchOnly": brain.watch_only},
        }
        return web.json_response({"accounts": [summary]})

    async def snapshot(_: web.Request) -> web.Response:
        if brain.timeline_reads and (scenario == "snapshot-502" or (
                scenario == "snapshot-502-once" and not brain.snapshots_refused)):
            brain.snapshots_refused += 1
            return web.json_response({"error": "brain error"}, status=502)
        if scenario == "snapshot-hangs" and "join" in brain.received:
            await asyncio.sleep(25)
        if scenario == "join-lost-blind" and "join" in brain.received:
            brain.request_rows()
            return web.json_response({"error": "bad gateway"}, status=502)
        return web.json_response(brain.snapshot())

    async def events(request: web.Request) -> web.Response:
        brain.timeline_reads += 1
        if scenario in ("late-no-timeline", "timeline-502") or (
                scenario == "timeline-502-once" and brain.timeline_reads == 1):
            return web.json_response({"error": "brain error"}, status=502)
        limit, before = int(request.query.get("limit", "100")), request.query.get("before")
        return web.json_response(brain.events(limit, before))

    async def requests(_: web.Request) -> web.Response:
        return web.json_response({"requests": brain.request_rows()})

    async def command(request: web.Request) -> web.Response:
        body = await request.json()
        status, reply = brain.command(body)
        if scenario == "join-unanswered" and body.get("command") == "join":
            return web.json_response({"error": "bad gateway"}, status=502)
        return web.json_response(reply, status=status)

    async def locations(_: web.Request) -> web.Response:
        return web.json_response({"locations": [
            {"id": LOCATION_ID, "name": "SEA41", "address": "1 Test Way", "chargers": 6,
             "deviceIds": [1, 2], "bounds": {}},
        ]})

    async def settings(request: web.Request) -> web.Response:
        body = await request.json()
        if "watchOnly" in body:
            return web.json_response({"error": "watchOnly"}, status=400)
        if "acceptMode" in body:
            brain.accept_mode = body["acceptMode"]
        if "location" in body:
            if body["location"] != {"id": LOCATION_ID}:
                return web.json_response({"error": "unknown-location"}, status=409)
            brain.location = {"id": LOCATION_ID, "name": "SEA41"}
        return web.json_response({"watchOnly": brain.watch_only, "acceptMode": brain.accept_mode,
                                  "location": brain.location, "alerts": {}})

    async def location_stations(_: web.Request) -> web.Response:
        # Brain 0.3.9: one charger read, one not yet (scenario "no-shared": an older brain).
        stations = [
            {"deviceId": 1, "name": "SEA41 - 11 P1", "level": "P1", "ports": 2, "portPowerKw": [6.6, 6.6],
             "maxPowerKw": 6.6, "twoPort": True, "excluded": False,
             "shared": {"source": "flag", "measuredAt": None, "kw": 3.3}, "autoExcluded": False,
             "includedShared": False},
            {"deviceId": 2, "name": "SEA41 - 12 P1", "level": "P1", "ports": 2, "portPowerKw": [6.6, 6.6],
             "maxPowerKw": 6.6, "twoPort": True, "excluded": False, "shared": None, "autoExcluded": False,
             "includedShared": False},
        ]
        reply: dict[str, Any] = {"location": {"id": LOCATION_ID, "name": "SEA41"},
                                 "checkedAt": "2026-12-12T09:00:00-08:00", "stations": stations,
                                 "sharedCheckedAt": "2026-12-12T09:00:30-08:00", "sharedRead": 1}
        if scenario == "no-shared":
            reply = {"location": reply["location"], "checkedAt": reply["checkedAt"],
                     "stations": [{k: v for k, v in s.items() if k not in ("shared", "autoExcluded",
                                                                           "includedShared")}
                                  for s in stations]}
        return web.json_response(reply)

    async def phone_snapshot(_: web.Request) -> web.Response:
        if scenario == "bound":
            return web.json_response(brain.snapshot())
        return web.json_response({"error": "not-bound"}, status=409)

    async def logs(_: web.Request) -> web.Response:
        lines = ["[info] Hearth Brain 0.3.0 (sandbox) listening on 8099",
                 "[info] Accepted checkPlugs 1b2c from dashboard"]
        if scenario == "leak":
            lines.append(f"[info] Signing in as {EMAIL.upper()}")
        return web.Response(text="\n".join(lines) + "\n")

    async def websocket(request: web.Request) -> web.StreamResponse:
        if scenario == "ws-redirect" and request.path == "/api/websocket":
            port = request.url.port
            raise web.HTTPFound(f"http://localhost:{port}/evil-websocket")
        ws = web.WebSocketResponse()
        await ws.prepare(request)
        await ws.send_json({"type": "auth_required"})
        authed = False
        async for msg in ws:
            if msg.type != WSMsgType.TEXT:
                break
            data = json.loads(msg.data)
            with request_log.open("a") as log:
                safe = {k: v for k, v in data.items() if k != "access_token"}
                log.write(json.dumps({"method": "WS", "path": request.path, "message": safe,
                                      "has_token": "access_token" in data}) + "\n")
            if data.get("type") == "auth":
                authed = data.get("access_token") == TOKEN
                await ws.send_json({"type": "auth_ok" if authed else "auth_invalid"})
                if not authed:
                    break
            elif authed and data.get("type") == "supervisor/api":
                ok = data.get("endpoint") == "/addons/local_hearth_brain_sandbox/info" and \
                    data.get("method") == "get"
                result = supervisor_info(scenario)
                await ws.send_json({"id": data.get("id"), "type": "result", "success": ok,
                                    "result": result if ok else None})
        return ws

    async def registry_token(request: web.Request) -> web.Response:
        return web.json_response({"token": REGISTRY_TOKEN})

    async def manifest(request: web.Request) -> web.Response:
        if request.headers.get("Authorization") != f"Bearer {REGISTRY_TOKEN}":
            return web.Response(status=401)
        if request.match_info["tag"] != VERSION:
            return web.json_response({"errors": [{"code": "MANIFEST_UNKNOWN"}]}, status=404)
        return web.Response(status=200, headers={"Docker-Content-Digest": DIGEST})

    async def state(_: web.Request) -> web.Response:
        brain.request_rows()  # a slow join that has settled holds its place now
        return web.json_response({"nonce": nonce, "watchOnly": brain.watch_only, "auto": brain.auto,
                                  "inLine": brain.in_line, "acceptMode": brain.accept_mode,
                                  "commands": brain.commands, "runActive": brain.run_active,
                                  "violations": brain.violations, "place": brain.place})

    app = web.Application(middlewares=[record])
    app.router.add_get("/api/hearth_brain/sandbox/admin/brain", sandbox_brain)
    app.router.add_get("/api/hearth_brain/production/admin/brain", production_brain)
    app.router.add_get("/api/hearth_brain/production/snapshot", production_snapshot)
    app.router.add_get("/api/hearth_brain/sandbox/admin/accounts", accounts)
    app.router.add_get(prefix + "/snapshot", snapshot)
    app.router.add_get(prefix + "/requests", requests)
    app.router.add_get(prefix + "/events", events)
    app.router.add_post(prefix + "/command", command)
    app.router.add_get(prefix + "/locations", locations)
    app.router.add_put(prefix + "/settings", settings)
    app.router.add_get(prefix + "/location/stations", location_stations)
    app.router.add_get("/api/hearth_brain/sandbox/phone/snapshot", phone_snapshot)
    app.router.add_get("/api/hassio/addons/local_hearth_brain_sandbox/logs", logs)
    app.router.add_get("/api/websocket", websocket)
    app.router.add_get("/evil-websocket", websocket)
    app.router.add_get("/token", registry_token)
    app.router.add_route("HEAD", "/v2/iredlof/hearth-brain-amd64/manifests/{tag}", manifest)
    if nonce:
        app.router.add_get("/_fake/state", state)
    return app


async def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--scenario", default="ok")
    parser.add_argument("--request-log", type=Path, required=True)
    parser.add_argument("--port-file", type=Path, required=True)
    parser.add_argument("--nonce")
    parser.add_argument("--delay", type=float, default=0.0, help="seconds added to every HA call")
    parser.add_argument("--delay-from", choices=("start", "join", "leave"), default="start")
    parser.add_argument("--live-times", nargs=3, type=float, default=(0.0, 0.0, 0.0),
                        metavar=("JOIN", "LEAVE", "REREAD"), help="ChargePoint's own times, one command at a time")
    parser.add_argument("--profile", type=float, default=0.0, help="the read a run starts with, after the re-read")
    args = parser.parse_args()
    pace = Pace(args.delay, args.delay_from, *args.live_times, args.profile)
    runner = web.AppRunner(build_app(args.scenario, args.request_log, args.nonce, pace), access_log=None)
    await runner.setup()
    site = web.TCPSite(runner, "127.0.0.1", 0)
    await site.start()
    port = site._server.sockets[0].getsockname()[1]  # type: ignore[union-attr]
    args.port_file.write_text(str(port))
    await asyncio.Event().wait()


if __name__ == "__main__":
    asyncio.run(main())
