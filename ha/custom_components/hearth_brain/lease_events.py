"""QA-72 (F-90): the brain's `hearth_brain_lease_changed` event refreshes its instance at once.

The brain fires it through the Supervisor's Home Assistant API proxy on each change of an
account's Auto owner, set or cleared: `{"instance": "production" | "sandbox", "account_id": ...}`,
nothing else. A join the brain makes on its own (no command through the integration, so no
3 s window) reaches the entities this way within a second instead of on the next 15 s poll.

- Only the event's `instance` is read, and it must name this entry's instance exactly; the
  account id is not used (the whole instance is refreshed). Anything else is ignored.
- The refresh is the coordinator's own requested refresh (`async_request_refresh`): one
  debouncer for it, commands and events alike, at most one per second
  (`REQUEST_REFRESH_COOLDOWN`), and never alongside the timer's poll. A flood of events (any HA
  admin can fire one) costs at most one brain poll a second.
- While the coordinator is backed off (a failing brain, or one before 0.3), an event polls
  nothing: the next backed-off poll stays as planned.
- Missing events cost only latency: the coordinator's poll still sees every change.
"""

from __future__ import annotations

from collections.abc import Mapping
from typing import Any

from homeassistant.core import Event, HomeAssistant, callback

from .const import EVENT_LEASE_CHANGED
from .coordinator import HearthBrainConfigEntry, HearthBrainCoordinator


@callback
def async_listen_lease_events(
    hass: HomeAssistant, entry: HearthBrainConfigEntry, coordinator: HearthBrainCoordinator
) -> None:
    """Refreshes `coordinator` on each lease event naming its instance, until the entry unloads."""
    instance = coordinator.instance.value

    @callback
    def for_this_instance(data: Mapping[str, Any]) -> bool:
        return data.get("instance") == instance

    @callback
    def lease_changed(_event: Event[Mapping[str, Any]]) -> None:
        coordinator.lease_changed()

    entry.async_on_unload(
        hass.bus.async_listen(EVENT_LEASE_CHANGED, lease_changed, event_filter=for_this_instance)
    )
