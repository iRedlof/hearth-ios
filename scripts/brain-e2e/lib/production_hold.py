"""Whether production's legacy snapshot shows a sign-in hold or a DataDome block.

Usage: python3 -I production_hold.py <snapshot.json>

Production 0.2.x has no GET /v1/brain, so the cross-instance DataDome relay can't reach the
sandbox. Until production runs 0.3, brain-e2e.sh reads production's legacy snapshot (GET only)
and stops when any of these shows:
- health "blocked" (DataDome refused a sign-in) or "capped" (the sign-in cap);
- a signInHeldUntil that is still ahead, or that can't be read;
- an alert naming DataDome;
- a request in the last RECENT_HOURS whose note or step text names DataDome (a request with an
  unreadable time counts);
- an ipHold that is held (0.3's snapshot, if it carries one).

Prints `<reason>\t<until or empty>` and exits 0 for a hold; prints nothing and exits 0 when clear;
exits 2 when the file is not a snapshot (the caller treats that as "can't tell").
"""

from __future__ import annotations

import json
import sys
from datetime import datetime, timedelta, timezone
from typing import Any

RECENT_HOURS = 2
HELD_HEALTH = {"blocked": "sign-in health is blocked", "capped": "sign-in health is capped"}


def when(text: Any) -> datetime | None:
    if not isinstance(text, str):
        return None
    try:
        moment = datetime.fromisoformat(text)
    except ValueError:
        return None
    return moment if moment.tzinfo else None


def names_datadome(value: Any) -> bool:
    return isinstance(value, str) and "datadome" in value.lower()


def hold(snapshot: dict[str, Any], now: datetime) -> tuple[str, str] | None:
    health = snapshot.get("health")
    held_until = snapshot.get("signInHeldUntil")
    if health in HELD_HEALTH:
        return HELD_HEALTH[health], held_until if isinstance(held_until, str) else ""
    if held_until is not None:
        until = when(held_until)
        if until is None or until > now:
            return "a sign-in hold is in force", held_until if isinstance(held_until, str) else ""
    if names_datadome(snapshot.get("alert")):
        return "its alert names DataDome", ""
    ip_hold = snapshot.get("ipHold")
    if isinstance(ip_hold, dict) and ip_hold.get("held") is True:
        until = ip_hold.get("until")
        return "it reports an IP hold", until if isinstance(until, str) else ""
    recent = now - timedelta(hours=RECENT_HOURS)
    for row in snapshot.get("requests") or []:
        if not isinstance(row, dict):
            continue
        texts = [row.get("note")]
        for step in row.get("steps") or []:
            if isinstance(step, dict):
                texts += [step.get("label"), step.get("detail")]
        if not any(names_datadome(text) for text in texts):
            continue
        at = when(row.get("at"))
        if at is None or at >= recent:
            return "a recent request names DataDome", ""
    return None


def main() -> int:
    if len(sys.argv) != 2:
        return 2
    try:
        with open(sys.argv[1], encoding="utf-8") as file:
            snapshot = json.load(file)
    except (OSError, ValueError):
        return 2
    if not isinstance(snapshot, dict) or "health" not in snapshot:
        return 2
    found = hold(snapshot, datetime.now(timezone.utc))
    if found:
        print(f"{found[0]}\t{found[1]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
