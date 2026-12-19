"""The base entities, and the account devices kept in step with the brain.

- `HearthBrainEntity`: one service device per config entry ("Hearth Brain", or "Hearth Brain
  sandbox"), whose entities show the account bound first (0.3) or the only one (0.2.x). They
  are unavailable while no account is bound.
- `HearthBrainAccountEntity`: one device per account, named `<instance> · <nickname>`, with
  its unique ids from the entry and the account id. `track_accounts` adds an account's entities
  when it first appears; `AccountDevices` renames a device when its nickname changes and
  removes it (with its entities) when the brain no longer lists the account.
"""

from __future__ import annotations

from collections.abc import Callable, Iterable, Mapping
from typing import Any

from homeassistant.core import HomeAssistant, callback
from homeassistant.helpers import device_registry as dr
from homeassistant.helpers.device_registry import DeviceEntryType, DeviceInfo
from homeassistant.helpers.entity import Entity
from homeassistant.helpers.update_coordinator import CoordinatorEntity

from .accounts import Account
from .const import DOMAIN
from .coordinator import HearthBrainConfigEntry, HearthBrainCoordinator


class HearthBrainEntity(CoordinatorEntity[HearthBrainCoordinator]):
    """Named "<instance title> <entity>", with a unique id from the config entry id."""

    _attr_has_entity_name = True

    def __init__(self, coordinator: HearthBrainCoordinator, key: str) -> None:
        super().__init__(coordinator)
        entry_id = coordinator.config_entry.entry_id
        self._attr_translation_key = key
        self._attr_unique_id = f"{entry_id}_{key}"
        self._attr_device_info = DeviceInfo(
            identifiers={(DOMAIN, entry_id)},
            name=coordinator.instance.label,
            manufacturer="Hearth",
            model="Hearth Brain add-on",
            entry_type=DeviceEntryType.SERVICE,
        )

    @property
    def available(self) -> bool:
        return super().available and self.coordinator.data.primary is not None

    @property
    def snapshot(self) -> Mapping[str, Any]:
        """The first-bound account's snapshot (only read while available)."""
        return self.coordinator.data.primary or {}

    @property
    def primary_summary(self) -> Mapping[str, Any] | None:
        """The first-bound account's summary; None from a 0.2.x brain, which lists none."""
        return self.coordinator.data.primary_summary


def account_device_id(entry_id: str, account_id: str) -> tuple[str, str]:
    return (DOMAIN, f"{entry_id}_{account_id}")


def account_device_name(coordinator: HearthBrainCoordinator, account: Account) -> str:
    return f"{coordinator.instance.value} · {account.nickname}"


class HearthBrainAccountEntity(CoordinatorEntity[HearthBrainCoordinator]):
    """One value of one account's summary; unavailable while the brain does not list it."""

    _attr_has_entity_name = True

    def __init__(self, coordinator: HearthBrainCoordinator, account: Account, key: str) -> None:
        super().__init__(coordinator)
        entry_id = coordinator.config_entry.entry_id
        self.account_id = account.id
        self._attr_translation_key = key
        self._attr_unique_id = f"{entry_id}_{account.id}_{key}"
        self._attr_device_info = DeviceInfo(
            identifiers={account_device_id(entry_id, account.id)},
            name=account_device_name(coordinator, account),
            manufacturer="Hearth",
            model="ChargePoint account",
            entry_type=DeviceEntryType.SERVICE,
        )

    @property
    def account(self) -> Account | None:
        return self.coordinator.data.account(self.account_id)

    @property
    def available(self) -> bool:
        return super().available and self.account is not None

    @property
    def summary(self) -> Mapping[str, Any]:
        account = self.account
        return {} if account is None else account.summary


@callback
def track_accounts(
    entry: HearthBrainConfigEntry,
    make: Callable[[HearthBrainCoordinator, Account], Iterable[Entity]],
    add: Callable[[Iterable[Entity]], None],
) -> None:
    """Adds `make`'s entities for each account a poll lists that the last one did not."""
    coordinator = entry.runtime_data
    added: frozenset[str] = frozenset()

    @callback
    def sync() -> None:
        nonlocal added
        if not coordinator.last_update_success:
            return
        data = coordinator.data
        new = [account for account in data.accounts if account.id not in added]
        listed = frozenset(account.id for account in data.accounts)
        # A dropped account's entities went with its device (AccountDevices): forgotten here.
        # An incomplete list removes nothing, so it forgets nothing either.
        added = listed if data.accounts_complete else added | listed
        if new:
            add([entity for account in new for entity in make(coordinator, account)])

    entry.async_on_unload(coordinator.async_add_listener(sync))
    sync()


class AccountDevices:
    """Keeps the entry's account devices named and removes the ones the brain dropped."""

    def __init__(self, hass: HomeAssistant, entry: HearthBrainConfigEntry) -> None:
        self._hass = hass
        self._entry = entry
        self._coordinator = entry.runtime_data

    @callback
    def async_start(self) -> None:
        self._entry.async_on_unload(self._coordinator.async_add_listener(self.async_update))
        self.async_update()

    @callback
    def async_update(self) -> None:
        coordinator = self._coordinator
        if not coordinator.last_update_success or not coordinator.data.multi_account:
            return
        # Renames only: an unreadable summary might be any account, so none is removed.
        complete = coordinator.data.accounts_complete
        entry_id = self._entry.entry_id
        registry = dr.async_get(self._hass)
        accounts = {account_device_id(entry_id, a.id): a for a in coordinator.data.accounts}
        for device in dr.async_entries_for_config_entry(registry, entry_id):
            identifier = next(iter(device.identifiers & accounts.keys()), None)
            if identifier is not None:
                name = account_device_name(coordinator, accounts[identifier])
                if device.name != name:
                    registry.async_update_device(device.id, name=name)
            elif complete and (DOMAIN, entry_id) not in device.identifiers:
                # An account the brain no longer has: its device and entities go.
                registry.async_update_device(device.id, remove_config_entry_id=entry_id)
