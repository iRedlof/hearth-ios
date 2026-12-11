"""Whether the brain holds a live ChargePoint session, and whether each account is paused."""

from __future__ import annotations

from homeassistant.components.binary_sensor import BinarySensorEntity
from homeassistant.core import HomeAssistant
from homeassistant.helpers.entity_platform import AddConfigEntryEntitiesCallback

from .accounts import Account
from .coordinator import HearthBrainConfigEntry, HearthBrainCoordinator
from .entity import HearthBrainAccountEntity, HearthBrainEntity, track_accounts
from .snapshot import text_at

PARALLEL_UPDATES = 0

SIGNED_IN_HEALTH = "signedIn"
# AccountState (brain/Sources/BrainCore/Accounts/AccountTypes.swift): active | paused.
PAUSED_STATE = "paused"


async def async_setup_entry(
    hass: HomeAssistant,
    entry: HearthBrainConfigEntry,
    async_add_entities: AddConfigEntryEntitiesCallback,
) -> None:
    async_add_entities([HearthBrainSignedIn(entry.runtime_data)])
    track_accounts(entry, _account_entities, async_add_entities)


def _account_entities(
    coordinator: HearthBrainCoordinator, account: Account
) -> list[BinarySensorEntity]:
    return [HearthBrainAccountPaused(coordinator, account)]


class HearthBrainSignedIn(HearthBrainEntity, BinarySensorEntity):
    """On while the brain's sign-in health is `signedIn`; unknown before it has booted."""

    def __init__(self, coordinator: HearthBrainCoordinator) -> None:
        super().__init__(coordinator, "signed_in")

    @property
    def is_on(self) -> bool | None:
        health = text_at(self.snapshot, "health")
        return None if health is None else health == SIGNED_IN_HEALTH


class HearthBrainAccountPaused(HearthBrainAccountEntity, BinarySensorEntity):
    """On while the account is paused (its acts and ChargePoint calls refused with 423)."""

    def __init__(self, coordinator: HearthBrainCoordinator, account: Account) -> None:
        super().__init__(coordinator, account, "paused")

    @property
    def is_on(self) -> bool | None:
        state = text_at(self.summary, "state")
        return None if state is None else state == PAUSED_STATE
