"""Polls the add-on's snapshot every 15 s for the entities."""

from __future__ import annotations

from typing import Any

from homeassistant.config_entries import ConfigEntry
from homeassistant.core import HomeAssistant
from homeassistant.helpers.update_coordinator import DataUpdateCoordinator, UpdateFailed

from .api import BrainBadReply, BrainClient, BrainConnection, BrainUnreachable
from .const import DOMAIN, LOGGER, SNAPSHOT_PATH, UPDATE_INTERVAL

type HearthBrainConfigEntry = ConfigEntry[HearthBrainCoordinator]


class HearthBrainCoordinator(DataUpdateCoordinator[dict[str, Any]]):
    """The latest `GET /v1/snapshot`; any failure makes every entity unavailable."""

    config_entry: HearthBrainConfigEntry

    def __init__(self, hass: HomeAssistant, entry: HearthBrainConfigEntry) -> None:
        super().__init__(
            hass,
            LOGGER,
            config_entry=entry,
            name=DOMAIN,
            update_interval=UPDATE_INTERVAL,
        )
        self.client = BrainClient(hass, BrainConnection.from_data(entry.data))

    async def _async_update_data(self) -> dict[str, Any]:
        try:
            reply = await self.client.request("GET", SNAPSHOT_PATH)
            if reply.status != 200:
                raise UpdateFailed(f"The brain answered {reply.status}")
            return reply.json_object()
        except (BrainUnreachable, BrainBadReply) as err:
            raise UpdateFailed(str(err)) from err
