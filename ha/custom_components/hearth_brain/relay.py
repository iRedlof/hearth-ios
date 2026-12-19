"""M3: the home IP's DataDome hold, relayed between the two instances by the poll.

Both brains call ChargePoint from the same home IP, but neither can see the other. Each
coordinator polls its brain's `GET /v1/brain` (every 15 s, or 3 s while Auto is live); when that
reports `ipHold.held` and the hold's `source` is the polled instance itself, the hold is sent to
the other instance's brain as `PUT /v1/ip-hold {until, source}` (wire-0.3/request-ip-hold.json).

- A hold the brain only received from the other instance has the other's `source`, so it is
  never sent back (no ping-pong).
- It is sent while held at most once every 15 s, whatever the poll interval (the coordinator
  polls every 3 s while Auto is live, QA-72): a brain that restarted gets it again within 15 s
  of the next poll.
- No other instance (no entry, disabled) logs at debug level. A brain that did not answer or
  refused the hold (0.2.x answers 404) logs a warning, at most one per instance an hour (the
  rest at debug level). The poll itself never fails for it.
"""

from __future__ import annotations

import json
from collections.abc import Mapping
from datetime import datetime, timedelta
from typing import Any, Final

from homeassistant.core import HomeAssistant
from homeassistant.util import dt as dt_util
from homeassistant.util.hass_dict import HassKey

from .api import BrainClient, BrainConnection, BrainUnreachable
from .const import IP_HOLD_PATH, LOGGER
from .instances import Instance, entry_for
from .snapshot import flag_at, text_at, time_at

RELAY_WARNING_INTERVAL: Final = timedelta(hours=1)
# When each instance's relay failure was last a warning (memory only).
DATA_RELAY_WARNED: Final[HassKey[Mapping[Instance, datetime]]] = HassKey(
    "hearth_brain_relay_warned"
)


def hold_to_relay(brain: Mapping[str, Any], polled: Instance) -> dict[str, str] | None:
    """The `PUT /v1/ip-hold` body for the polled instance's own hold, else None."""
    if flag_at(brain, "ipHold", "held") is not True:
        return None
    if text_at(brain, "ipHold", "source") != polled.value:
        return None
    until = text_at(brain, "ipHold", "until")
    if until is None or time_at(brain, "ipHold", "until") is None:
        return None
    return {"until": until, "source": polled.value}


async def relay_ip_hold(hass: HomeAssistant, brain: Mapping[str, Any], polled: Instance) -> None:
    """Sends the polled instance's own hold to the other instance (module docstring)."""
    body = hold_to_relay(brain, polled)
    if body is None:
        return
    other = polled.other
    entry = entry_for(hass, other)
    if entry is None:
        LOGGER.debug("No %s to relay the IP hold to", other.label)
        return
    client = BrainClient(hass, BrainConnection.from_data(entry.data), instance=other)
    payload = json.dumps(body, separators=(",", ":")).encode()
    try:
        reply = await client.request("PUT", IP_HOLD_PATH, body=payload)
    except BrainUnreachable as err:
        _failed(hass, other, f"did not answer ({err})")
        return
    if 200 <= reply.status < 300:
        LOGGER.debug("Relayed the IP hold from %s to %s", polled.label, other.label)
    else:
        _failed(hass, other, f"answered {reply.status}")


def _failed(hass: HomeAssistant, other: Instance, what: str) -> None:
    """A warning at most once an hour per instance; the others at debug level."""
    now = dt_util.utcnow()
    warned: Mapping[Instance, datetime] = hass.data.get(DATA_RELAY_WARNED, {})
    last = warned.get(other)
    if last is not None and now - last < RELAY_WARNING_INTERVAL:
        LOGGER.debug("The IP hold could not be relayed to %s: it %s", other.label, what)
        return
    hass.data[DATA_RELAY_WARNED] = {**warned, other: now}
    LOGGER.warning(
        "The IP hold could not be relayed to %s: it %s (the next failures are logged at debug "
        "level for an hour)",
        other.label,
        what,
    )
