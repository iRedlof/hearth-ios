"""Whether the brain holds a live ChargePoint session."""

from __future__ import annotations

from homeassistant.components.binary_sensor import BinarySensorEntity
from homeassistant.core import HomeAssistant
from homeassistant.helpers.entity_platform import AddConfigEntryEntitiesCallback

from .coordinator import HearthBrainConfigEntry, HearthBrainCoordinator
from .entity import HearthBrainEntity
from .snapshot import text_at

PARALLEL_UPDATES = 0

SIGNED_IN_HEALTH = "signedIn"


async def async_setup_entry(
    hass: HomeAssistant,
    entry: HearthBrainConfigEntry,
    async_add_entities: AddConfigEntryEntitiesCallback,
) -> None:
    async_add_entities([HearthBrainSignedIn(entry.runtime_data)])


class HearthBrainSignedIn(HearthBrainEntity, BinarySensorEntity):
    """On while the brain's sign-in health is `signedIn`; unknown before it has booted."""

    def __init__(self, coordinator: HearthBrainCoordinator) -> None:
        super().__init__(coordinator, "signed_in")

    @property
    def is_on(self) -> bool | None:
        health = text_at(self.snapshot, "health")
        return None if health is None else health == SIGNED_IN_HEALTH
