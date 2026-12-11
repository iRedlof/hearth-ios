"""M3: the home IP's DataDome hold, relayed between the two instances on every poll.

Both brains call ChargePoint from the same home IP, but neither can see the other. Each
coordinator polls its brain's `GET /v1/brain` every 15 s; when that reports `ipHold.held` and
the hold's `source` is the polled instance itself, the hold is sent to the other instance's
brain as `PUT /v1/ip-hold {until, source}` (wire-0.3/request-ip-hold.json).

- A hold the brain only received from the other instance has the other's `source`, so it is
  never sent back (no ping-pong).
- It is sent on every poll while held: a brain that restarted gets it again within 15 s.
- No other instance (no entry, disabled), a brain that did not answer or one too old for the
  route (0.2.x answers 404) only logs at debug level: the poll itself never fails for it.
"""

from __future__ import annotations

import json
from collections.abc import Mapping
from typing import Any

from homeassistant.core import HomeAssistant

from .api import BrainClient, BrainConnection, BrainUnreachable
from .const import IP_HOLD_PATH, LOGGER
from .instances import Instance, entry_for
from .snapshot import flag_at, text_at, time_at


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
        LOGGER.debug("The IP hold could not be relayed to %s: %s", other.label, err)
        return
    if 200 <= reply.status < 300:
        LOGGER.debug("Relayed the IP hold from %s to %s", polled.label, other.label)
    else:
        LOGGER.debug("%s answered %s to the relayed IP hold", other.label, reply.status)
