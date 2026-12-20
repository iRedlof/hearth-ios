"""Reading values out of a snapshot without trusting its shape.

The add-on is ours, but a reply is still external data: a missing or mistyped value reads as
None (the entity's state is then "unknown"), never as an exception.
"""

from __future__ import annotations

from collections.abc import Mapping
from datetime import datetime
from typing import Any

from homeassistant.util import dt as dt_util


def value_at(snapshot: Mapping[str, Any], *path: str) -> object:
    """The value at `path`, or None when any step is missing or not an object."""
    current: object = snapshot
    for key in path:
        if not isinstance(current, Mapping):
            return None
        current = current.get(key)
    return current


def count_at(snapshot: Mapping[str, Any], *path: str) -> int | None:
    """A non-negative whole number at `path` (bool is not a number here)."""
    value = value_at(snapshot, *path)
    if isinstance(value, bool) or not isinstance(value, int) or value < 0:
        return None
    return value


def flag_at(snapshot: Mapping[str, Any], *path: str) -> bool | None:
    value = value_at(snapshot, *path)
    return value if isinstance(value, bool) else None


def text_at(snapshot: Mapping[str, Any], *path: str) -> str | None:
    value = value_at(snapshot, *path)
    return value if isinstance(value, str) else None


def time_at(snapshot: Mapping[str, Any], *path: str) -> datetime | None:
    """An ISO-8601 time with an offset at `path`."""
    text = text_at(snapshot, *path)
    if text is None:
        return None
    parsed = dt_util.parse_datetime(text)
    return parsed if parsed is not None and parsed.tzinfo is not None else None


# The run's phases in the app's own words (HearthCore `cpRailHeadline`, with its hold and done
# tables `cpLiveHoldStatuses` / `cpLiveDoneStatuses`, and "Charging"), so Home Assistant says what
# the card says. Read only when the phone view gives no headline (tests/test_sensors.py checks
# this table against HearthCore's). A state not here (in line: `WAITING`, `IN_QUEUE`, ...) reads
# as the place in line.
RUN_PHASE_TEXT: dict[str, str] = {
    "ACCEPT_PENDING": "You're up",
    "PASS": "Snoozed",
    "PENDING_PLUG_IN": "On hold",
    "DIB_PENDING_PLUG_IN": "On hold",
    "CHARGING_FAULT": "Not charging",
    "DIB_PLUG_OUT": "Unplugged",
    "CHARGING": "Charging",
    "PENDING_PLUG_OUT": "Complete",
    "OVER_STAYED": "Overdue",
}
# The card's untimed in-line headlines (HearthCore `cpUntimedHeadline`): the sensor keeps the
# place in line for these ("#2 in line").
LINE_HEADLINES = frozenset({"In line", "Join", "Pending"})
# An offer on an excluded charger, which Auto lets lapse (HearthCore `CP_LIVE_EXCLUDED_WORD`).
EXCLUDED_OFFER_TEXT = "Excluded charger"


def run_phase_text(snapshot: Mapping[str, Any]) -> str | None:
    """The active run's phase as the card says it, or None (no run, or in line). From the phone
    view first: an excluded offer, then its rail headline; else the run's state; else a live
    session with no waitlist entry is "Charging", as the card is."""
    if flag_at(snapshot, "run", "active") is not True:
        return None
    state = text_at(snapshot, "run", "state")
    headline = text_at(snapshot, "phone", "display", "railHeadline")
    offered = state == "ACCEPT_PENDING" or headline == RUN_PHASE_TEXT["ACCEPT_PENDING"]
    if flag_at(snapshot, "phone", "offerExcluded") is True and offered:
        return EXCLUDED_OFFER_TEXT
    if headline and headline not in LINE_HEADLINES:
        return headline
    phase = RUN_PHASE_TEXT.get(state or "")
    if phase is not None:
        return phase
    if isinstance(value_at(snapshot, "phone", "state", "charging"), Mapping):
        return RUN_PHASE_TEXT["CHARGING"]
    return None


def waitlist_text(snapshot: Mapping[str, Any]) -> str:
    """The run's phase while a run is on (QA-77: `You're up`, `On hold`, `Charging`, ...), else
    `#2 in line`, `In line` (place not read yet) or `Not in line`."""
    phase = run_phase_text(snapshot)
    if phase is not None:
        return phase
    spot = value_at(snapshot, "spot")
    if not isinstance(spot, Mapping):
        return "Not in line"
    position = count_at(snapshot, "spot", "position")
    return f"#{position} in line" if position is not None else "In line"


def session_age_minutes(snapshot: Mapping[str, Any]) -> int | None:
    """Whole minutes from `sessionStart` to the brain's `now`; None when signed out."""
    start = time_at(snapshot, "sessionStart")
    now = time_at(snapshot, "now")
    if start is None or now is None or now < start:
        return None
    return int((now - start).total_seconds() // 60)
