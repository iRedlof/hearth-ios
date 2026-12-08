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


def waitlist_text(snapshot: Mapping[str, Any]) -> str:
    """`#2 in line`, `In line` (place not read yet) or `Not in line`."""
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
