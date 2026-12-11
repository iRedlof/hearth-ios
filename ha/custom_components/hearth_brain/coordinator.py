"""Polls one instance's add-on every 15 s for the entities, the alerts and the IP-hold relay.

- A 0.3 brain answers `GET /v1/brain`: then `GET /v1/accounts` and each account's
  `GET /v1/accounts/{id}/snapshot`. The "Hearth Brain" entities follow the account bound first
  (the one the legacy routes act on); each account also gets its own device. The poll relays
  the brain's own IP hold to the other instance (relay.py, M3) and drops the email fingerprints
  of accounts the brain no longer lists (fingerprints.py, M2).
- A 0.2.x brain has no `/v1/brain` (404): its one `GET /v1/snapshot` is the entities' only
  data, as before 0.3.
- The sandbox must be a 0.3 brain: its 404 on `/v1/brain` is a failed poll, never 0.2's path.
- Any failure of the brain, its accounts (a reply without an `accounts` list included) or
  (0.2.x) its snapshot makes every entity unavailable and removes nothing. One account's
  snapshot that fails (or times out) only leaves that account without one.
- The relay runs as a background task, so the other instance never holds up this poll.
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass, field
from typing import Any

from homeassistant.config_entries import ConfigEntry
from homeassistant.core import HomeAssistant
from homeassistant.helpers.update_coordinator import DataUpdateCoordinator, UpdateFailed

from .accounts import Account, first_bound, parse_accounts
from .api import BrainBadReply, BrainClient, BrainConnection, BrainUnreachable
from .const import ACCOUNTS_PATH, BRAIN_PATH, DOMAIN, LOGGER, SNAPSHOT_PATH, UPDATE_INTERVAL
from .fingerprints import async_get_registry
from .instances import Instance, instance_of_entry
from .relay import relay_ip_hold

type HearthBrainConfigEntry = ConfigEntry[HearthBrainCoordinator]


@dataclass(frozen=True, slots=True)
class BrainData:
    """One poll: the brain (None from a 0.2.x brain), its accounts and their snapshots."""

    brain: Mapping[str, Any] | None
    accounts: tuple[Account, ...] = ()
    # False when a listed summary was unreadable: then no account is taken as removed.
    accounts_complete: bool = True
    snapshots: Mapping[str, Mapping[str, Any]] = field(default_factory=dict)
    # What the "Hearth Brain" entities show: the first-bound account's (0.3), or the only one.
    primary: Mapping[str, Any] | None = None

    @property
    def multi_account(self) -> bool:
        return self.brain is not None

    def account(self, account_id: str) -> Account | None:
        return next((a for a in self.accounts if a.id == account_id), None)


class HearthBrainCoordinator(DataUpdateCoordinator[BrainData]):
    """The latest poll of one instance (module docstring)."""

    config_entry: HearthBrainConfigEntry

    def __init__(self, hass: HomeAssistant, entry: HearthBrainConfigEntry) -> None:
        self.instance: Instance = instance_of_entry(entry)
        super().__init__(
            hass,
            LOGGER,
            config_entry=entry,
            name=self.instance.scoped(DOMAIN),
            update_interval=UPDATE_INTERVAL,
        )
        self.client = BrainClient(
            hass, BrainConnection.from_data(entry.data), instance=self.instance
        )

    async def _async_update_data(self) -> BrainData:
        try:
            reply = await self.client.request("GET", BRAIN_PATH)
            if reply.status == 404:
                if not self.instance.is_production:
                    # The sandbox fails safe: only a 0.3 brain (role sandbox) runs as it.
                    raise UpdateFailed("The sandbox brain is older than 0.3")
                return BrainData(brain=None, primary=await self._get(SNAPSHOT_PATH))
            if reply.status != 200:
                raise UpdateFailed(f"The brain answered {reply.status}")
            brain = reply.json_object()
            data = await self._poll_accounts(brain)
        except (BrainUnreachable, BrainBadReply) as err:
            raise UpdateFailed(str(err)) from err
        # In the background: the other instance being slow never holds up this poll.
        self.config_entry.async_create_background_task(
            self.hass, relay_ip_hold(self.hass, brain, self.instance), f"{DOMAIN} IP hold relay"
        )
        return data

    async def _get(self, path: str) -> dict[str, Any]:
        reply = await self.client.request("GET", path)
        if reply.status != 200:
            raise UpdateFailed(f"The brain answered {reply.status}")
        return reply.json_object()

    async def _poll_accounts(self, brain: Mapping[str, Any]) -> BrainData:
        registry = await async_get_registry(self.hass)
        entry_id = self.config_entry.entry_id
        # The fingerprints held before the list is fetched: one saved while it is in flight
        # (an account this list cannot show yet) is never dropped by it.
        async with registry.lock:
            held_before = registry.accounts_of(entry_id)
        parsed = parse_accounts(await self._get(ACCOUNTS_PATH))
        accounts = parsed.accounts
        if parsed.complete:
            listed = {account.id for account in accounts}
            async with registry.lock:
                await registry.async_drop(entry_id, held_before - listed)
        snapshots = {
            account.id: snapshot
            for account in accounts
            if (snapshot := await self._account_snapshot(account.id)) is not None
        }
        primary = first_bound(accounts)
        return BrainData(
            brain=brain,
            accounts=accounts,
            accounts_complete=parsed.complete,
            snapshots=snapshots,
            primary=None if primary is None else snapshots.get(primary.id),
        )

    async def _account_snapshot(self, account_id: str) -> dict[str, Any] | None:
        """One account's snapshot, or None when it did not come (the poll goes on)."""
        try:
            reply = await self.client.request("GET", f"{ACCOUNTS_PATH}/{account_id}/snapshot")
        except BrainUnreachable as err:
            LOGGER.debug("An account's snapshot did not come: %s", err)
            return None
        try:
            if reply.status == 200:
                return reply.json_object()
        except BrainBadReply:
            pass
        LOGGER.debug("An account's snapshot answered %s", reply.status)
        return None
