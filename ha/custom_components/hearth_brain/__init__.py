"""Hearth Brain: the companion integration of the Hearth Brain add-on (spec §5.4).

- Found through each add-on's Supervisor discovery (config_flow.py): one config entry for the
  production brain and one for the sandbox (instances.py).
- Owns each entry's `hearth_brain` entities, from one coordinator per entry polling its add-on
  (coordinator.py): a service device for the account bound first, and one device per account.
- Serves the allowlisted views `/api/hearth_brain/[{instance}/][phone/|admin/]…`, which forward
  to the instance's add-on with its shared secret (views.py).
- Refuses a ChargePoint account already in the other instance (fingerprints.py, M2; kept by
  instance, so removing an entry keeps them for the one re-added) and relays the home IP's
  DataDome hold between the instances (relay.py, M3).
- Refreshes an instance at once on its brain's `hearth_brain_lease_changed` event, so an Auto
  owner set or cleared reaches the entities within a second (lease_events.py, QA-72).
- Shows each account's alert as a persistent notification, and optionally sends it with the
  notify service chosen in the options (alerts.py, ruling P4).
"""

from __future__ import annotations

from typing import Final

from homeassistant.const import Platform
from homeassistant.core import HomeAssistant
from homeassistant.helpers import config_validation as cv
from homeassistant.helpers.typing import ConfigType

from . import redact  # noqa: F401  (installs the redacting log filter first)
from .alerts import AlertNotifier
from .const import DOMAIN
from .coordinator import HearthBrainConfigEntry, HearthBrainCoordinator
from .entity import AccountDevices
from .lease_events import async_listen_lease_events
from .views import async_register_views

PLATFORMS: Final = [Platform.BINARY_SENSOR, Platform.SENSOR]

CONFIG_SCHEMA: Final = cv.config_entry_only_config_schema(DOMAIN)


async def async_setup(hass: HomeAssistant, config: ConfigType) -> bool:
    """Registers the views once, so they answer even while the entry waits to retry."""
    async_register_views(hass)
    return True


async def async_setup_entry(hass: HomeAssistant, entry: HearthBrainConfigEntry) -> bool:
    coordinator = HearthBrainCoordinator(hass, entry)
    # Raises ConfigEntryNotReady while the add-on is down; a rediscovery reloads the entry.
    await coordinator.async_config_entry_first_refresh()
    entry.runtime_data = coordinator
    await hass.config_entries.async_forward_entry_setups(entry, PLATFORMS)
    AlertNotifier(hass, entry, coordinator).async_start()
    AccountDevices(hass, entry).async_start()
    async_listen_lease_events(hass, entry, coordinator)
    return True


async def async_unload_entry(hass: HomeAssistant, entry: HearthBrainConfigEntry) -> bool:
    return await hass.config_entries.async_unload_platforms(entry, PLATFORMS)
