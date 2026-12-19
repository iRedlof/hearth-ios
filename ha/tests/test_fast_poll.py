"""QA-72 (rulings F-90): the Auto lease reaches HA within 3 s of being set or cleared.

- The brain fires `hearth_brain_lease_changed` ({instance, account_id}) on each change of an
  account's Auto owner: the instance's coordinator refreshes at once through its one requested-
  refresh debouncer (at most once a second, never alongside the timer's poll), unless backed off.
- The coordinator polls every 3 s while any account has Auto on, is the Auto owner or holds a
  lease still in the future, and for 60 s after a command passed through the integration (how a
  phone's join starts); every 15 s otherwise.
- A failed poll, or a brain before 0.3 (its 404), steps back to 15 s, then 60 s (30 s while the
  last good poll showed an owner): never 3 s.
- The IP-hold relay's PUT keeps the 15 s cadence whatever the poll interval.
"""

from __future__ import annotations

import asyncio
import copy
from datetime import timedelta
from typing import Any

import pytest
from aiohttp import ClientConnectionError
from freezegun.api import FrozenDateTimeFactory
from homeassistant.auth.models import User
from homeassistant.core import HomeAssistant
from homeassistant.helpers import entity_registry as er
from homeassistant.util import dt as dt_util

from custom_components.hearth_brain.const import (
    BACKOFF_UPDATE_INTERVAL,
    DOMAIN,
    EVENT_LEASE_CHANGED,
    FAST_UPDATE_INTERVAL,
    OWNER_BACKOFF_UPDATE_INTERVAL,
    UPDATE_INTERVAL,
)
from custom_components.hearth_brain.coordinator import HearthBrainCoordinator
from custom_components.hearth_brain.instances import Instance
from custom_components.hearth_brain.proxy import refresh_after_change

from .helpers import (
    BASE,
    MAIN_ID,
    SANDBOX_HOST,
    SNAPSHOT_URL,
    AiohttpClientMocker,
    AiohttpClientMockResponse,
    MockConfigEntry,
    async_fire_time_changed,
    base_of,
    brain_info,
    calls_to,
    make_entry,
    mock_legacy_brain,
    mock_multi_brain,
    setup_entry,
    snapshot,
    wire,
)

FAST = FAST_UPDATE_INTERVAL
SNAPSHOTS = {MAIN_ID: snapshot(), "acc_FAKE0002": snapshot()}


def lease_in(seconds: int) -> str:
    """A lease time on the wire (UTC with a Z), `seconds` from now (negative: past)."""
    return (dt_util.utcnow() + timedelta(seconds=seconds)).strftime("%Y-%m-%dT%H:%M:%SZ")


def accounts(
    *,
    auto: bool = False,
    owner: bool = False,
    lease: str | None = None,
    in_line: bool = False,
    charging: bool = False,
) -> Any:
    """The wire's accounts, Main's status as given (the other account idle)."""
    listed = copy.deepcopy(wire("accounts"))
    for account in listed["accounts"]:
        account["status"].update(
            inLine=False, charging=False, autoOn=False, autoOwner=False, autoLeaseUntil=None
        )
    listed["accounts"][0]["status"].update(
        inLine=in_line,
        charging=charging,
        autoOn=auto,
        autoOwner=owner,
        autoLeaseUntil=lease,
        watchOnly=False,
    )
    return listed


def joined() -> Any:
    """In line with Auto on, the brain the owner (its lease 2 min ahead)."""
    return accounts(in_line=True, auto=True, owner=True, lease=lease_in(120))


def owner(hass: HomeAssistant, entry: MockConfigEntry) -> Any:
    entity_id = er.async_get(hass).async_get_entity_id(
        "sensor", DOMAIN, f"{entry.entry_id}_{MAIN_ID}_account_status"
    )
    state = hass.states.get(entity_id) if entity_id else None
    return None if state is None else state.attributes["auto_owner"]


def coordinator_of(entry: MockConfigEntry) -> HearthBrainCoordinator:
    coordinator = entry.runtime_data
    assert isinstance(coordinator, HearthBrainCoordinator)
    return coordinator


async def set_up(
    hass: HomeAssistant, user: User, mock: AiohttpClientMocker, listed: Any
) -> MockConfigEntry:
    mock_multi_brain(mock, Instance.PRODUCTION, accounts=listed, snapshots=SNAPSHOTS)
    entry = make_entry([user.id], instance=Instance.PRODUCTION)
    await setup_entry(hass, entry)
    return entry


async def advance(hass: HomeAssistant, freezer: FrozenDateTimeFactory, by: timedelta) -> None:
    freezer.tick(by)
    async_fire_time_changed(hass)
    await hass.async_block_till_done()


def answer(mock: AiohttpClientMocker, listed: Any) -> None:
    """From now on the brain answers `listed`; the calls recorded so far are dropped."""
    mock.clear_requests()
    mock_multi_brain(mock, Instance.PRODUCTION, accounts=listed, snapshots=SNAPSHOTS)


def unreachable(mock: AiohttpClientMocker) -> None:
    """From now on the brain does not answer (it is restarting)."""
    mock.clear_requests()
    mock.get(f"{BASE}/v1/brain", exc=ClientConnectionError())


def polls(mock: AiohttpClientMocker) -> int:
    return len([c for c in mock.mock_calls if c[1].path == "/v1/brain"])


def fire(hass: HomeAssistant, data: Any) -> None:
    hass.bus.async_fire(EVENT_LEASE_CHANGED, data)


def lease_event(instance: Instance = Instance.PRODUCTION) -> dict[str, str]:
    return {"instance": instance.value, "account_id": MAIN_ID}


# MARK: - Set and clear, within 3 s


async def test_a_lease_set_at_a_join_is_visible_within_3s(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    """Idle (15 s polls); a command passes through the integration (the join); the brain sets the
    lease: HA shows it within 3 s."""
    entry = await set_up(hass, hass_admin_user, aioclient_mock, accounts())
    assert owner(hass, entry) is False
    answer(aioclient_mock, accounts())
    refresh_after_change(hass, entry)  # the join's command, as the proxy calls it
    await hass.async_block_till_done()
    answer(aioclient_mock, joined())  # the join landed, the lease set
    await advance(hass, freezer, FAST)
    assert owner(hass, entry) is True, "set -> visible within 3 s"


async def test_a_lease_the_brain_set_alone_is_visible_at_once_by_its_event(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    """A join the brain made with no command through the integration (no window): its event
    refreshes the instance at once, long before the 15 s poll."""
    entry = await set_up(hass, hass_admin_user, aioclient_mock, accounts())
    answer(aioclient_mock, joined())
    await advance(hass, freezer, FAST)
    assert owner(hass, entry) is False, "idle: no 3 s poll, so not seen yet"
    fire(hass, lease_event())
    await hass.async_block_till_done()
    assert owner(hass, entry) is True, "seen at once, with no time passing"
    assert polls(aioclient_mock) == 1


async def test_a_cleared_lease_is_visible_within_3s(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    entry = await set_up(hass, hass_admin_user, aioclient_mock, joined())
    assert owner(hass, entry) is True
    answer(aioclient_mock, accounts())  # the leave: the lease cleared
    await advance(hass, freezer, FAST)
    assert owner(hass, entry) is False, "clear -> visible within 3 s"


# MARK: - The event


async def test_events_refresh_at_most_once_a_second(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    await set_up(hass, hass_admin_user, aioclient_mock, accounts())
    answer(aioclient_mock, accounts())
    for _ in range(5):
        fire(hass, lease_event())
    await hass.async_block_till_done()
    assert polls(aioclient_mock) == 1, "the first at once"
    await advance(hass, freezer, timedelta(milliseconds=1100))
    assert polls(aioclient_mock) == 2, "the other four as one, after the second"
    await advance(hass, freezer, timedelta(seconds=2))
    assert polls(aioclient_mock) == 2, "and nothing more: five events, two polls"


@pytest.mark.parametrize(
    "data",
    [
        {"instance": "sandbox", "account_id": MAIN_ID},
        {"account_id": MAIN_ID},
        {"instance": 1},
        {},
    ],
    ids=["other-instance", "no-instance", "not-a-string", "empty"],
)
async def test_another_instances_or_a_malformed_event_refreshes_nothing(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    data: Any,
) -> None:
    await set_up(hass, hass_admin_user, aioclient_mock, accounts())
    answer(aioclient_mock, accounts())
    fire(hass, data)
    await hass.async_block_till_done()
    assert polls(aioclient_mock) == 0


async def test_the_event_stops_with_the_entry(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
) -> None:
    entry = await set_up(hass, hass_admin_user, aioclient_mock, accounts())
    assert await hass.config_entries.async_unload(entry.entry_id)
    await hass.async_block_till_done()
    answer(aioclient_mock, accounts())
    fire(hass, lease_event())
    await hass.async_block_till_done()
    assert polls(aioclient_mock) == 0


# MARK: - What is live


@pytest.mark.parametrize(
    "status",
    [{"auto": True}, {"owner": True}, {"lease": "future"}],
    ids=["auto-on", "owner", "future-lease"],
)
async def test_auto_on_the_owner_or_a_future_lease_polls_every_3s(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    status: dict[str, Any],
) -> None:
    if status.get("lease") == "future":
        status = {"lease": lease_in(120)}
    entry = await set_up(hass, hass_admin_user, aioclient_mock, accounts(**status))
    assert coordinator_of(entry).update_interval == FAST


@pytest.mark.parametrize(
    "status",
    [{}, {"in_line": True}, {"charging": True}, {"lease": "past"}],
    ids=["idle", "in-line-only", "charging-only", "expired-lease"],
)
async def test_in_line_charging_or_an_expired_lease_alone_keep_the_15s_poll(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
    status: dict[str, Any],
) -> None:
    """No Auto, no owner, no lease ahead: every 15 s, as before (no extra brain load)."""
    if status.get("lease") == "past":
        status = {"lease": lease_in(-1)}
    entry = await set_up(hass, hass_admin_user, aioclient_mock, accounts(**status))
    assert coordinator_of(entry).update_interval == UPDATE_INTERVAL
    answer(aioclient_mock, accounts(**status))
    for _ in range(4):
        await advance(hass, freezer, FAST)
    assert polls(aioclient_mock) == 0, "no 3 s polls"
    await advance(hass, freezer, timedelta(seconds=4))
    assert polls(aioclient_mock) == 1, "the 15 s poll"


async def test_a_command_window_ends_back_at_the_15s_poll(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    """A command opens 60 s of 3 s polls; after it, exactly the 15 s poll again."""
    entry = await set_up(hass, hass_admin_user, aioclient_mock, accounts())
    coordinator = coordinator_of(entry)
    answer(aioclient_mock, accounts())
    refresh_after_change(hass, entry)
    await hass.async_block_till_done()
    assert coordinator.update_interval == FAST
    ticks = 0
    while coordinator.update_interval == FAST:
        await advance(hass, freezer, FAST)
        ticks += 1
        assert ticks <= 21, "the window is 60 s"
    assert ticks >= 20, f"3 s polls all through the 60 s window ({ticks})"
    # That last tick was a poll (it chose 15 s): from it, nothing for 13 s, then the 15 s poll.
    # (Home Assistant schedules on the whole second plus a fixed fraction: within 1 s of 15 s.)
    answer(aioclient_mock, accounts())
    await advance(hass, freezer, timedelta(seconds=13))
    assert polls(aioclient_mock) == 0
    await advance(hass, freezer, timedelta(seconds=3))
    assert polls(aioclient_mock) == 1


# MARK: - Back off from a dead or old brain


async def test_a_failed_poll_backs_off_to_15s_then_60s_and_a_restarted_brain_is_fast_again(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    """The brain restarts during a run with no owner published (Auto on): 15 s after the first
    failure, 60 s after the next, and 3 s once it answers with the run again. Even a command's
    window never polls a dead brain at 3 s."""
    entry = await set_up(hass, hass_admin_user, aioclient_mock, accounts(in_line=True, auto=True))
    coordinator = coordinator_of(entry)
    assert coordinator.update_interval == FAST
    unreachable(aioclient_mock)
    await advance(hass, freezer, FAST)
    assert polls(aioclient_mock) == 1
    assert coordinator.update_interval == UPDATE_INTERVAL, "the first failure: 15 s"
    refresh_after_change(hass, entry)  # a command meanwhile: its own poll, but no 3 s window
    await hass.async_block_till_done()
    assert coordinator.update_interval == BACKOFF_UPDATE_INTERVAL, "the next: 60 s"
    unreachable(aioclient_mock)
    await advance(hass, freezer, timedelta(seconds=58))
    assert polls(aioclient_mock) == 0, "nothing for 60 s (within HA's 1 s scheduling)"
    answer(aioclient_mock, joined())  # back up
    await advance(hass, freezer, timedelta(seconds=3))
    assert polls(aioclient_mock) == 1
    assert coordinator.update_interval == FAST, "answering with the run: 3 s again"
    assert owner(hass, entry) is True


async def test_with_an_owner_published_the_backoff_stops_at_30s(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    """The last good poll showed an owner: 15 s, then 30 s (not 60), so the owner a restarted
    brain publishes again reaches HA within 30 s even with no event."""
    entry = await set_up(hass, hass_admin_user, aioclient_mock, joined())
    coordinator = coordinator_of(entry)
    unreachable(aioclient_mock)
    await advance(hass, freezer, FAST)
    assert coordinator.update_interval == UPDATE_INTERVAL, "the first failure: 15 s"
    await advance(hass, freezer, UPDATE_INTERVAL + timedelta(seconds=1))
    assert polls(aioclient_mock) == 2
    assert coordinator.update_interval == OWNER_BACKOFF_UPDATE_INTERVAL, "the next: 30 s"
    unreachable(aioclient_mock)
    await advance(hass, freezer, timedelta(seconds=28))
    assert polls(aioclient_mock) == 0
    answer(aioclient_mock, joined())  # restarted, the owner published again (no event)
    await advance(hass, freezer, timedelta(seconds=3))
    assert polls(aioclient_mock) == 1
    assert owner(hass, entry) is True, "the restored owner within 30 s"
    assert coordinator.update_interval == FAST


async def test_an_event_while_backed_off_polls_nothing(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    """A failing brain is not polled sooner for an event: the backed-off poll stays as planned."""
    await set_up(hass, hass_admin_user, aioclient_mock, accounts(in_line=True, auto=True))
    unreachable(aioclient_mock)
    await advance(hass, freezer, FAST)
    assert polls(aioclient_mock) == 1
    unreachable(aioclient_mock)
    for _ in range(3):
        fire(hass, lease_event())
    await hass.async_block_till_done()
    assert polls(aioclient_mock) == 0, "no extra poll"
    await advance(hass, freezer, timedelta(seconds=13))
    assert polls(aioclient_mock) == 0
    await advance(hass, freezer, timedelta(seconds=3))
    assert polls(aioclient_mock) == 1, "only the next normal (15 s) poll"


async def test_an_event_during_a_timer_poll_never_overlaps_it(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    """One refresh path: an event while the timer's poll is in flight waits for it, then polls
    once after the cooldown, never alongside it nor straight after it."""
    await set_up(hass, hass_admin_user, aioclient_mock, accounts())
    started = asyncio.Event()
    release = asyncio.Event()
    in_flight = 0
    most = 0
    calls = 0

    async def slow_brain(method: str, url: Any, data: Any) -> Any:
        nonlocal in_flight, most, calls
        calls += 1
        in_flight += 1
        most = max(most, in_flight)
        started.set()
        await release.wait()
        in_flight -= 1
        return AiohttpClientMockResponse(method, url, json=brain_info(Instance.PRODUCTION))

    aioclient_mock.clear_requests()
    aioclient_mock.get(f"{BASE}/v1/brain", side_effect=slow_brain)  # registered first: it matches
    mock_multi_brain(aioclient_mock, Instance.PRODUCTION, accounts=accounts(), snapshots=SNAPSHOTS)
    freezer.tick(UPDATE_INTERVAL + timedelta(seconds=1))
    async_fire_time_changed(hass)
    await started.wait()  # the timer's poll is in flight
    fire(hass, lease_event())
    for _ in range(50):  # the event and its refresh request run (the poll stays blocked)
        await asyncio.sleep(0)
    assert calls == 1, "the event did not start a second poll alongside"
    release.set()
    async with asyncio.timeout(10):
        await hass.async_block_till_done(wait_background_tasks=True)
    assert calls == 1, "nor straight after it"
    await advance(hass, freezer, timedelta(milliseconds=1100))
    await hass.async_block_till_done(wait_background_tasks=True)
    assert calls == 2, "but once, after the cooldown"
    assert most == 1


async def test_a_brain_before_0_3_is_never_polled_fast(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    """Production's 0.2.x brain (404 on `/v1/brain`): 15 s, then 60 s, a command's window
    included."""
    mock_legacy_brain(aioclient_mock)
    aioclient_mock.get(SNAPSHOT_URL, json=snapshot())
    entry = make_entry([hass_admin_user.id])
    await setup_entry(hass, entry)
    coordinator = coordinator_of(entry)
    assert coordinator.update_interval == UPDATE_INTERVAL
    refresh_after_change(hass, entry)
    await hass.async_block_till_done()
    assert coordinator.update_interval == BACKOFF_UPDATE_INTERVAL
    await advance(hass, freezer, FAST)
    assert coordinator.update_interval == BACKOFF_UPDATE_INTERVAL


# MARK: - The relay keeps 15 s


async def test_the_ip_hold_relay_puts_at_most_every_15s_while_polling_fast(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    held = brain_info(Instance.PRODUCTION, held=True, source=Instance.PRODUCTION.value)
    aioclient_mock.put(f"{base_of(Instance.SANDBOX)}/v1/ip-hold", status=204)
    mock_multi_brain(aioclient_mock, Instance.SANDBOX, accounts={"accounts": []})
    mock_multi_brain(
        aioclient_mock, Instance.PRODUCTION, brain=held, accounts=joined(), snapshots=SNAPSHOTS
    )
    await setup_entry(hass, make_entry([hass_admin_user.id], instance=Instance.SANDBOX))
    entry = make_entry([hass_admin_user.id])
    await setup_entry(hass, entry)
    await hass.async_block_till_done(wait_background_tasks=True)
    assert coordinator_of(entry).update_interval == FAST
    aioclient_mock.mock_calls.clear()
    for _ in range(10):  # 30 s at 3 s
        freezer.tick(FAST)
        async_fire_time_changed(hass)
        await hass.async_block_till_done(wait_background_tasks=True)
    production_polls = len(
        [
            c
            for c in aioclient_mock.mock_calls
            if c[1].path == "/v1/brain" and c[1].host != SANDBOX_HOST
        ]
    )
    assert production_polls == 10
    puts = [c for c in calls_to(aioclient_mock, SANDBOX_HOST) if c[0] == "PUT"]
    assert len(puts) == 2, "one PUT per 15 s, not per 3 s poll"
