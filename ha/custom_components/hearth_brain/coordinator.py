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
- Every poll checks that the brain's role is the entry's instance (`check_role`): on a
  mismatch it raises a repair and neither relays the IP hold nor prunes fingerprints.
- The relay starts right after `/v1/brain`, before the accounts, as a background task, so
  neither a failing `/v1/accounts` nor a slow other instance holds it up.
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from typing import Any

from homeassistant.config_entries import ConfigEntry
from homeassistant.core import HomeAssistant, callback
from homeassistant.helpers import issue_registry as ir
from homeassistant.helpers.update_coordinator import DataUpdateCoordinator, UpdateFailed
from homeassistant.util import dt as dt_util

from .accounts import Account, first_bound, parse_accounts
from .api import BrainBadReply, BrainClient, BrainConnection, BrainUnreachable
from .const import (
    ACCOUNTS_PATH,
    BRAIN_PATH,
    DOMAIN,
    FAST_UPDATE_INTERVAL,
    FAST_WINDOW,
    ISSUE_WRONG_ROLE,
    LOGGER,
    SNAPSHOT_PATH,
    UPDATE_INTERVAL,
)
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
    # The first-bound account's summary (0.3 only): its Auto lease reaches the waitlist (F-83).
    primary_summary: Mapping[str, Any] | None = None

    @property
    def multi_account(self) -> bool:
        return self.brain is not None

    def account(self, account_id: str) -> Account | None:
        return next((a for a in self.accounts if a.id == account_id), None)


def _live(data: BrainData) -> bool:
    """Whether any account has a run, a place in line, Auto on or an Auto lease (QA-72)."""
    for account in data.accounts:
        status = account.summary.get("status")
        if not isinstance(status, Mapping):
            continue
        if any(status.get(key) is True for key in ("inLine", "charging", "autoOn", "autoOwner")):
            return True
        if status.get("autoLeaseUntil") is not None:
            return True
    return False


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
        # Until when the poll stays fast after a command (QA-72); None: no window open.
        self._fast_until: datetime | None = None

    @callback
    def poll_fast_for(self, window: timedelta = FAST_WINDOW) -> None:
        """A command passed through the integration: poll every 3 s for `window` (QA-72)."""
        self._fast_until = dt_util.utcnow() + window
        self.update_interval = FAST_UPDATE_INTERVAL

    def _choose_interval(self, data: BrainData) -> None:
        """3 s while anything the lease follows is live or a command's window is open, else 15 s."""
        window = self._fast_until is not None and dt_util.utcnow() < self._fast_until
        self.update_interval = FAST_UPDATE_INTERVAL if window or _live(data) else UPDATE_INTERVAL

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
            role_matches = check_role(self.hass, self.instance, brain)
            if role_matches:
                # Before the accounts, so a failing `/v1/accounts` never skips it; in the
                # background, so the other instance being slow never holds up this poll.
                self.config_entry.async_create_background_task(
                    self.hass,
                    relay_ip_hold(self.hass, brain, self.instance),
                    f"{DOMAIN} IP hold relay",
                )
            data = await self._poll_accounts(brain, prune=role_matches)
        except (BrainUnreachable, BrainBadReply) as err:
            raise UpdateFailed(str(err)) from err
        self._choose_interval(data)
        return data

    async def _get(self, path: str) -> dict[str, Any]:
        reply = await self.client.request("GET", path)
        if reply.status != 200:
            raise UpdateFailed(f"The brain answered {reply.status}")
        return reply.json_object()

    async def _poll_accounts(self, brain: Mapping[str, Any], *, prune: bool) -> BrainData:
        """`prune`: whether this list may drop the instance's fingerprints (its role matches)."""
        registry = await async_get_registry(self.hass)
        instance = self.instance
        # The fingerprints held before the list is fetched: one saved while it is in flight
        # (an account this list cannot show yet) is never dropped by it.
        async with registry.lock:
            held_before = registry.accounts_of(instance)
        parsed = parse_accounts(await self._get(ACCOUNTS_PATH))
        accounts = parsed.accounts
        if prune and parsed.complete:
            listed = {account.id for account in accounts}
            async with registry.lock:
                await registry.async_drop(instance, held_before - listed)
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
            primary_summary=None if primary is None else primary.summary,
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


@callback
def check_role(hass: HomeAssistant, instance: Instance, brain: Mapping[str, Any]) -> bool:
    """Whether the brain's `/v1/brain` role is the entry's instance.

    A mismatch (the add-on's role was changed under its entry) logs one warning and raises
    the instance's repair; the poll stops relaying the IP hold and pruning fingerprints for it.
    The repair clears on the first poll whose role matches again.
    """
    issue_id = instance.scoped(ISSUE_WRONG_ROLE)
    issues = ir.async_get(hass)
    raised = issues.async_get_issue(DOMAIN, issue_id) is not None
    role = brain.get("role")
    if role == instance.value:
        if raised:
            LOGGER.info("The %s add-on reports its own role again", instance.label)
            ir.async_delete_issue(hass, DOMAIN, issue_id)
        return True
    # Only a known role is quoted: the reply is external data.
    reported = role if role in {known.value for known in Instance} else "unknown"
    if not raised:
        LOGGER.warning(
            "The %s add-on reports the role %s, not %s; its IP hold is not relayed until it does",
            instance.label,
            reported,
            instance.value,
        )
        ir.async_create_issue(
            hass,
            DOMAIN,
            issue_id,
            is_fixable=False,
            is_persistent=False,
            severity=ir.IssueSeverity.ERROR,
            translation_key=issue_id,
            translation_placeholders={"expected": instance.value, "reported": reported},
        )
    return False
