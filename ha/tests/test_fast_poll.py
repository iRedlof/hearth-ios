"""QA-72: the Auto lease reaches HA within 3 s of being set or cleared.

The coordinator polls every 3 s while any account has a run, a place in line, Auto on or a lease
(and for 60 s after a command passed through the integration, which is how a join starts), and
every 15 s otherwise. A poll reads only the brain's own state: no ChargePoint call.
"""

from __future__ import annotations

import copy
from datetime import timedelta
from typing import Any

from freezegun.api import FrozenDateTimeFactory
from homeassistant.auth.models import User
from homeassistant.core import HomeAssistant
from homeassistant.helpers import entity_registry as er

from custom_components.hearth_brain.const import DOMAIN
from custom_components.hearth_brain.instances import Instance
from custom_components.hearth_brain.proxy import refresh_after_change

from .helpers import (
    MAIN_ID,
    AiohttpClientMocker,
    MockConfigEntry,
    async_fire_time_changed,
    make_entry,
    mock_multi_brain,
    setup_entry,
    snapshot,
    wire,
)

LEASE = "2026-12-08T17:03:00Z"
FAST = timedelta(seconds=3)
SNAPSHOTS = {MAIN_ID: snapshot(), "acc_FAKE0002": snapshot()}


def accounts(*, active: bool, lease: str | None = None) -> Any:
    """The wire's accounts: Main in line with Auto on (`active`) or idle; `lease`: the owner."""
    listed = copy.deepcopy(wire("accounts"))
    for account in listed["accounts"]:
        account["status"].update(
            inLine=False, charging=False, autoOn=False, autoOwner=False, autoLeaseUntil=None
        )
    main = listed["accounts"][0]["status"]
    if active:
        main.update(inLine=True, autoOn=True, watchOnly=False)
    if lease:
        main.update(autoOwner=True, autoLeaseUntil=lease)
    return listed


def owner(hass: HomeAssistant, entry: MockConfigEntry) -> Any:
    registry = er.async_get(hass)
    entity_id = registry.async_get_entity_id(
        "sensor", DOMAIN, f"{entry.entry_id}_{MAIN_ID}_account_status"
    )
    state = hass.states.get(entity_id) if entity_id else None
    return None if state is None else state.attributes["auto_owner"]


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
    mock.clear_requests()
    mock_multi_brain(mock, Instance.PRODUCTION, accounts=listed, snapshots=SNAPSHOTS)


def polls(mock: AiohttpClientMocker) -> int:
    return len([c for c in mock.mock_calls if c[1].path == "/v1/accounts"])


async def test_a_lease_set_at_a_join_is_visible_within_3s(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    """Idle (15 s polls); a command passes through the integration (the join); the brain sets the
    lease: HA shows it within 3 s."""
    entry = await set_up(hass, hass_admin_user, aioclient_mock, accounts(active=False))
    assert owner(hass, entry) is False
    answer(aioclient_mock, accounts(active=False))
    refresh_after_change(hass, entry)  # the join's command, as the proxy calls it
    await hass.async_block_till_done()
    answer(aioclient_mock, accounts(active=True, lease=LEASE))  # the join landed, the lease set
    await advance(hass, freezer, FAST)
    assert owner(hass, entry) is True, "set -> visible within 3 s"


async def test_a_cleared_lease_is_visible_within_3s(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    entry = await set_up(hass, hass_admin_user, aioclient_mock, accounts(active=True, lease=LEASE))
    assert owner(hass, entry) is True
    answer(aioclient_mock, accounts(active=False))  # the leave: the lease cleared
    await advance(hass, freezer, FAST)
    assert owner(hass, entry) is False, "clear -> visible within 3 s"


async def test_idle_keeps_the_15s_poll(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    """No run, no lease, no recent command: every 15 s, as before (no extra brain load)."""
    await set_up(hass, hass_admin_user, aioclient_mock, accounts(active=False))
    answer(aioclient_mock, accounts(active=False))
    for _ in range(4):
        await advance(hass, freezer, FAST)
    assert polls(aioclient_mock) == 0, "no 3 s polls while idle"
    await advance(hass, freezer, timedelta(seconds=4))
    assert polls(aioclient_mock) == 1, "the 15 s poll"


async def test_a_run_polls_every_3s_and_a_command_window_ends(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    entry = await set_up(hass, hass_admin_user, aioclient_mock, accounts(active=True))
    answer(aioclient_mock, accounts(active=True))
    for _ in range(3):
        await advance(hass, freezer, FAST)
    assert polls(aioclient_mock) == 3, "in line: every 3 s"
    # Back to idle, and a command's 60 s window passes: back to 15 s.
    answer(aioclient_mock, accounts(active=False))
    refresh_after_change(hass, entry)
    await hass.async_block_till_done()
    # The window is 60 s; the poll after it ends goes back to 15 s.
    for _ in range(23):
        await advance(hass, freezer, FAST)
    answer(aioclient_mock, accounts(active=False))
    for _ in range(4):
        await advance(hass, freezer, FAST)
    # 12 s at 3 s would be 4 polls; back at 15 s it is at most the one 15 s poll.
    assert polls(aioclient_mock) <= 1, "the window over and idle: back to 15 s"
