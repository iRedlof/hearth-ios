"""Polls one instance's add-on for the entities, the alerts and the IP-hold relay.

- Every 15 s; every 3 s while any account has Auto on, is the Auto owner or holds a lease still
  ahead, and for 60 s after a command passed through the integration (QA-72, F-90). A failed poll,
  or a brain before 0.3, steps back to 15 s, then 60 s (30 s while the last good poll showed an
  Auto owner). The brain's `hearth_brain_lease_changed` event refreshes at once unless backed
  off, through the same debouncer as a command's refresh: at most one a second, never alongside
  the timer's poll (lease_events.py).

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
from homeassistant.helpers.debounce import Debouncer
from homeassistant.helpers.update_coordinator import DataUpdateCoordinator, UpdateFailed
from homeassistant.util import dt as dt_util

from .accounts import Account, first_bound, parse_accounts
from .api import BrainBadReply, BrainClient, BrainConnection, BrainUnreachable
from .const import (
    ACCOUNTS_PATH,
    BACKOFF_UPDATE_INTERVAL,
    BRAIN_PATH,
    DOMAIN,
    FAST_UPDATE_INTERVAL,
    FAST_WINDOW,
    ISSUE_WRONG_ROLE,
    LOGGER,
    OWNER_BACKOFF_UPDATE_INTERVAL,
    REQUEST_REFRESH_COOLDOWN,
    SNAPSHOT_PATH,
    UPDATE_INTERVAL,
)
from .fingerprints import async_get_registry
from .instances import Instance, instance_of_entry
from .relay import hold_to_relay, relay_ip_hold
from .snapshot import flag_at, time_at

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


def _live(data: BrainData, now: datetime) -> bool:
    """Whether any account has Auto on, is the Auto owner or holds a lease after `now` (F-90).

    A place in line or a charge alone is not: the lease only follows Auto. An expired or
    unreadable lease is not either.
    """
    for account in data.accounts:
        summary = account.summary
        if flag_at(summary, "status", "autoOn") is True:
            return True
        if flag_at(summary, "status", "autoOwner") is True:
            return True
        until = time_at(summary, "status", "autoLeaseUntil")
        if until is not None and until > now:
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
            # One path for every requested refresh, a command's or a lease event's (F-90).
            request_refresh_debouncer=Debouncer(
                hass, LOGGER, cooldown=REQUEST_REFRESH_COOLDOWN.total_seconds(), immediate=True
            ),
        )
        self.client = BrainClient(
            hass, BrainConnection.from_data(entry.data), instance=self.instance
        )
        # Until when the poll stays fast after a command (QA-72); None: no window open.
        self._fast_until: datetime | None = None
        # Polls in a row that failed or found a brain before 0.3 (F-90 backoff).
        self._misses = 0
        # Whether the last good poll showed an Auto owner: the backoff then stops at 30 s.
        self._owner_seen = False
        # When the IP-hold relay last sent: it keeps the 15 s cadence whatever the interval.
        self._relayed_at: datetime | None = None

    @callback
    def poll_fast_for(self, window: timedelta = FAST_WINDOW) -> None:
        """A command passed through the integration: poll every 3 s for `window` (QA-72).

        Never while the brain is failing or before 0.3: the backoff stands.
        """
        self._fast_until = dt_util.utcnow() + window
        if self._misses == 0:
            self.update_interval = FAST_UPDATE_INTERVAL

    @callback
    def lease_changed(self) -> None:
        """The brain said an account's Auto owner changed: refresh now, through the one
        requested-refresh debouncer; while backed off, nothing (the next poll stays planned)."""
        if self._misses > 0:
            LOGGER.debug("A lease event while the %s poll is backed off: no extra poll", self.name)
            return
        self.config_entry.async_create_task(
            self.hass, self.async_request_refresh(), f"{DOMAIN} lease event refresh"
        )

    def _choose_interval(self, data: BrainData | None) -> None:
        """After every poll (F-90): a failed one (`data` None) or a brain before 0.3 steps back
        to 15 s, then 60 s (30 s while the last good poll showed an owner); otherwise 3 s while
        anything the lease follows is live or a command's window is open, else 15 s."""
        if data is None or data.brain is None:
            self._misses += 1
            if data is not None:
                self._owner_seen = False  # a brain before 0.3 publishes no owner
            backoff = OWNER_BACKOFF_UPDATE_INTERVAL if self._owner_seen else BACKOFF_UPDATE_INTERVAL
            self.update_interval = UPDATE_INTERVAL if self._misses == 1 else backoff
            return
        self._misses = 0
        self._owner_seen = any(
            flag_at(account.summary, "status", "autoOwner") is True for account in data.accounts
        )
        now = dt_util.utcnow()
        window = self._fast_until is not None and now < self._fast_until
        fast = window or _live(data, now)
        self.update_interval = FAST_UPDATE_INTERVAL if fast else UPDATE_INTERVAL

    def _relay_due(self) -> bool:
        """Whether the IP-hold relay may send now: at most once per 15 s (F-90)."""
        now = dt_util.utcnow()
        if self._relayed_at is not None and now - self._relayed_at < UPDATE_INTERVAL:
            return False
        self._relayed_at = now
        return True

    async def _async_update_data(self) -> BrainData:
        data: BrainData | None = None
        try:
            data = await self._poll()
        except (BrainUnreachable, BrainBadReply) as err:
            raise UpdateFailed(str(err)) from err
        else:
            return data
        finally:
            self._choose_interval(data)

    async def _poll(self) -> BrainData:
        """One poll: `/v1/brain`, then the accounts (module docstring)."""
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
        if role_matches and hold_to_relay(brain, self.instance) is not None and self._relay_due():
            # Before the accounts, so a failing `/v1/accounts` never skips it; in the
            # background, so the other instance being slow never holds up this poll.
            self.config_entry.async_create_background_task(
                self.hass,
                relay_ip_hold(self.hass, brain, self.instance),
                f"{DOMAIN} IP hold relay",
            )
        return await self._poll_accounts(brain, prune=role_matches)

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
