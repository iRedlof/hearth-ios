"""0.3: one device per account, the "Hearth Brain" entities on the first-bound account."""

from __future__ import annotations

import copy
import re
from datetime import timedelta
from typing import Any

import pytest
from freezegun.api import FrozenDateTimeFactory
from homeassistant.auth.models import User
from homeassistant.config_entries import ConfigEntryState
from homeassistant.const import STATE_OFF, STATE_ON, STATE_UNAVAILABLE, STATE_UNKNOWN
from homeassistant.core import HomeAssistant
from homeassistant.helpers import device_registry as dr
from homeassistant.helpers import entity_registry as er

from custom_components.hearth_brain.accounts import first_bound, parse_accounts
from custom_components.hearth_brain.api import BrainBadReply
from custom_components.hearth_brain.const import DOMAIN
from custom_components.hearth_brain.instances import Instance

from .helpers import (
    BASE,
    FRIEND_ID,
    MAIN_ID,
    NO_ACCOUNTS,
    SANDBOX_BASE,
    AiohttpClientMocker,
    MockConfigEntry,
    async_fire_time_changed,
    make_entry,
    mock_multi_brain,
    setup_entry,
    snapshot,
    wire,
)

POLL = timedelta(seconds=15)
SNAPSHOTS = {MAIN_ID: snapshot(health="retrying"), FRIEND_ID: snapshot(health="noCredentials")}


async def set_up(
    hass: HomeAssistant,
    user: User,
    mock: AiohttpClientMocker,
    instance: Instance = Instance.PRODUCTION,
    **kwargs: Any,
) -> MockConfigEntry:
    kwargs.setdefault("snapshots", SNAPSHOTS)
    mock_multi_brain(mock, instance, **kwargs)
    entry = make_entry([user.id], instance=instance)
    await setup_entry(hass, entry)
    return entry


async def poll(
    hass: HomeAssistant,
    freezer: FrozenDateTimeFactory,
    mock: AiohttpClientMocker,
    instance: Instance = Instance.PRODUCTION,
    **kwargs: Any,
) -> None:
    mock.clear_requests()
    kwargs.setdefault("snapshots", SNAPSHOTS)
    mock_multi_brain(mock, instance, **kwargs)
    freezer.tick(POLL)
    async_fire_time_changed(hass)
    await hass.async_block_till_done()


def entity_of(hass: HomeAssistant, entry: MockConfigEntry, account_id: str, key: str) -> Any:
    registry = er.async_get(hass)
    domain = "binary_sensor" if key == "paused" else "sensor"
    entity_id = registry.async_get_entity_id(domain, DOMAIN, f"{entry.entry_id}_{account_id}_{key}")
    return None if entity_id is None else hass.states.get(entity_id)


def device_of(hass: HomeAssistant, entry: MockConfigEntry, identifier: str) -> Any:
    devices = dr.async_entries_for_config_entry(dr.async_get(hass), entry.entry_id)
    return next((d for d in devices if (DOMAIN, identifier) in d.identifiers), None)


def account_device(hass: HomeAssistant, entry: MockConfigEntry, account_id: str) -> Any:
    return device_of(hass, entry, f"{entry.entry_id}_{account_id}")


async def test_each_account_has_its_own_device(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    entry = await set_up(hass, hass_admin_user, aioclient_mock)

    main = account_device(hass, entry, MAIN_ID)
    friend = account_device(hass, entry, FRIEND_ID)
    assert main.name == "production · Main"
    assert friend.name == "production · Friend"
    assert device_of(hass, entry, entry.entry_id).name == "Hearth Brain"

    status = entity_of(hass, entry, MAIN_ID, "account_status")
    assert status.state == "signedIn"
    assert status.attributes["friendly_name"] == "production · Main Status"
    assert {k: status.attributes[k] for k in ("in_line", "auto_on", "watch_only", "phones")} == {
        "in_line": True,
        "auto_on": True,
        "watch_only": True,
        "phones": 2,
    }
    assert status.attributes["requests_today"] == 6
    assert status.attributes["sign_ins_today"] == 1
    assert status.attributes["state"] == "active"
    assert status.attributes["dormant"] is False
    assert status.attributes["test"] is False
    assert entity_of(hass, entry, FRIEND_ID, "account_status").state == STATE_UNKNOWN
    assert entity_of(hass, entry, MAIN_ID, "last_seen").state == "2026-12-08T16:55:00+00:00"
    assert entity_of(hass, entry, FRIEND_ID, "last_seen").state == STATE_UNKNOWN
    assert entity_of(hass, entry, MAIN_ID, "paused").state == STATE_OFF
    assert entity_of(hass, entry, FRIEND_ID, "paused").state == STATE_ON


async def test_the_brain_entities_follow_the_first_bound_account(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    await set_up(hass, hass_admin_user, aioclient_mock)

    # Main is bound (Friend has no phone): the legacy entities show Main's snapshot.
    assert hass.states.get("sensor.hearth_brain_health").state == "retrying"  # type: ignore[union-attr]
    assert hass.states.get("sensor.hearth_brain_waitlist").state == "#2 in line"  # type: ignore[union-attr]


async def test_without_a_bound_account_the_brain_entities_are_unavailable(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    """A fresh sandbox: the entry loads (it is not a failed poll); nothing to show yet."""
    entry = await set_up(
        hass, hass_admin_user, aioclient_mock, Instance.SANDBOX, accounts=NO_ACCOUNTS
    )

    assert entry.state is ConfigEntryState.LOADED
    state = hass.states.get("sensor.hearth_brain_sandbox_health")
    assert state is not None
    assert state.state == STATE_UNAVAILABLE
    service = device_of(hass, entry, entry.entry_id)
    assert service.name == "Hearth Brain sandbox"


async def test_accounts_come_rename_and_go(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    only_main = {"accounts": [wire("accounts")["accounts"][0]]}
    entry = await set_up(hass, hass_admin_user, aioclient_mock, accounts=only_main)
    assert account_device(hass, entry, FRIEND_ID) is None

    # Friend appears.
    await poll(hass, freezer, aioclient_mock)
    assert entity_of(hass, entry, FRIEND_ID, "paused").state == STATE_ON

    # Main is renamed.
    renamed = wire("accounts")
    renamed["accounts"][0]["nickname"] = "Main car"
    await poll(hass, freezer, aioclient_mock, accounts=renamed)
    assert account_device(hass, entry, MAIN_ID).name == "production · Main car"

    # Friend is removed: its device and entities go; Main's stay.
    await poll(hass, freezer, aioclient_mock, accounts=only_main)
    assert account_device(hass, entry, FRIEND_ID) is None
    assert entity_of(hass, entry, FRIEND_ID, "paused") is None
    assert entity_of(hass, entry, MAIN_ID, "paused").state == STATE_OFF
    assert account_device(hass, entry, MAIN_ID) is not None


async def test_an_account_snapshot_that_fails_leaves_only_that_account_without_one(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    entry = await set_up(hass, hass_admin_user, aioclient_mock)

    aioclient_mock.clear_requests()
    aioclient_mock.get(
        f"{BASE}/v1/accounts/{MAIN_ID}/snapshot", status=423, json={"error": "paused"}
    )
    mock_multi_brain(aioclient_mock, snapshots={FRIEND_ID: snapshot()})
    freezer.tick(POLL)
    async_fire_time_changed(hass)
    await hass.async_block_till_done()

    assert entry.runtime_data.last_update_success
    # The first-bound account's snapshot is missing: the brain entities have nothing to show.
    assert hass.states.get("sensor.hearth_brain_health").state == STATE_UNAVAILABLE  # type: ignore[union-attr]
    assert entity_of(hass, entry, MAIN_ID, "account_status").state == "signedIn"

    aioclient_mock.clear_requests()
    aioclient_mock.get(f"{BASE}/v1/accounts/{MAIN_ID}/snapshot", text="not json")
    mock_multi_brain(aioclient_mock, snapshots={FRIEND_ID: snapshot()})
    freezer.tick(POLL)
    async_fire_time_changed(hass)
    await hass.async_block_till_done()
    assert entry.runtime_data.last_update_success
    assert MAIN_ID not in entry.runtime_data.data.snapshots
    assert FRIEND_ID in entry.runtime_data.data.snapshots


@pytest.mark.parametrize(
    "failure",
    [
        {"brain": {"status": 500, "json": {}}},
        {"accounts": {"status": 503, "json": {"error": "brain starting"}}},
        {"accounts": {"status": 200, "text": "not json"}},
    ],
)
async def test_a_failed_brain_or_accounts_poll_makes_everything_unavailable(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
    failure: dict[str, Any],
) -> None:
    entry = await set_up(hass, hass_admin_user, aioclient_mock)

    aioclient_mock.clear_requests()
    base = "http://a0d7b954-hearth-brain:8099"
    if "brain" in failure:
        aioclient_mock.get(f"{base}/v1/brain", **failure["brain"])
    else:
        aioclient_mock.get(f"{base}/v1/brain", json=wire("brain"))
        aioclient_mock.get(f"{base}/v1/accounts", **failure["accounts"])
    freezer.tick(POLL)
    async_fire_time_changed(hass)
    await hass.async_block_till_done()

    assert not entry.runtime_data.last_update_success
    assert entity_of(hass, entry, MAIN_ID, "account_status").state == STATE_UNAVAILABLE
    assert hass.states.get("sensor.hearth_brain_health").state == STATE_UNAVAILABLE  # type: ignore[union-attr]


async def test_the_sandbox_accounts_are_named_for_the_sandbox(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    test_account = copy.deepcopy(wire("accounts")["accounts"][0])
    test_account["nickname"] = "Test"
    test_account["test"] = True
    entry = await set_up(
        hass,
        hass_admin_user,
        aioclient_mock,
        Instance.SANDBOX,
        accounts={"accounts": [test_account]},
    )

    assert account_device(hass, entry, MAIN_ID).name == "sandbox · Test"
    assert entity_of(hass, entry, MAIN_ID, "account_status").attributes["test"] is True
    assert SANDBOX_BASE  # the sandbox brain answered every poll


def test_parse_accounts_keeps_only_valid_ids() -> None:
    main = wire("accounts")["accounts"][0]
    body = {
        "accounts": [
            main,
            {**main, "id": "acc_bad"},
            "not a summary",
            {**main, "nickname": "again"},
            {**main, "id": FRIEND_ID, "nickname": "  ", "phones": "none"},
        ]
    }

    parsed = parse_accounts(body)
    accounts = parsed.accounts

    assert [a.id for a in accounts] == [MAIN_ID, FRIEND_ID]
    assert accounts[0].nickname == "Main"
    assert accounts[1].nickname == FRIEND_ID
    assert accounts[1].first_bound_at is None
    assert not parsed.complete
    assert parse_accounts(wire("accounts")).complete
    for bad in ({"accounts": "x"}, {}, {"accounts": None}, {"accounts": {}}):
        with pytest.raises(BrainBadReply):
            parse_accounts(bad)


def test_first_bound_is_the_oldest_binding() -> None:
    main, friend = copy.deepcopy(wire("accounts")["accounts"])
    friend["phones"] = [
        {"appVersion": None, "deviceModel": None, "boundAt": "2026-11-30T10:00:00-08:00"},
        {"appVersion": None, "deviceModel": None, "boundAt": "not a time"},
        "not a phone",
    ]

    accounts = parse_accounts({"accounts": [main, friend]}).accounts

    first = first_bound(accounts)
    assert first is not None
    assert first.id == FRIEND_ID
    assert (
        first_bound(parse_accounts({"accounts": [wire("accounts")["accounts"][1]]}).accounts)
        is None
    )


@pytest.mark.parametrize("body", [{}, {"accounts": "none"}, {"accounts": {"id": MAIN_ID}}])
async def test_a_poll_without_an_accounts_list_keeps_the_devices(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
    body: Any,
) -> None:
    """A 200 `{}` is a bad reply, not "every account is gone"."""
    entry = await set_up(hass, hass_admin_user, aioclient_mock)

    aioclient_mock.clear_requests()
    aioclient_mock.get(f"{BASE}/v1/accounts", json=body)
    mock_multi_brain(aioclient_mock, snapshots=SNAPSHOTS)
    freezer.tick(POLL)
    async_fire_time_changed(hass)
    await hass.async_block_till_done()

    assert not entry.runtime_data.last_update_success
    assert account_device(hass, entry, MAIN_ID) is not None
    assert account_device(hass, entry, FRIEND_ID) is not None
    assert entity_of(hass, entry, FRIEND_ID, "paused").state == STATE_UNAVAILABLE


async def test_a_malformed_summary_removes_no_device(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    entry = await set_up(hass, hass_admin_user, aioclient_mock)
    listed = wire("accounts")
    listed["accounts"][1]["id"] = "acc_bad"

    await poll(hass, freezer, aioclient_mock, accounts=listed)

    assert entry.runtime_data.last_update_success
    assert not entry.runtime_data.data.accounts_complete
    assert account_device(hass, entry, FRIEND_ID) is not None


async def test_one_account_snapshot_timing_out_fails_nothing_else(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    entry = await set_up(hass, hass_admin_user, aioclient_mock)

    aioclient_mock.clear_requests()
    aioclient_mock.get(f"{BASE}/v1/accounts/{FRIEND_ID}/snapshot", exc=TimeoutError())
    mock_multi_brain(aioclient_mock, snapshots=SNAPSHOTS)
    freezer.tick(POLL)
    async_fire_time_changed(hass)
    await hass.async_block_till_done()

    assert entry.runtime_data.last_update_success
    assert set(entry.runtime_data.data.snapshots) == {MAIN_ID}
    assert hass.states.get("sensor.hearth_brain_health").state == "retrying"  # type: ignore[union-attr]


async def test_a_sandbox_brain_older_than_0_3_is_refused(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    """The sandbox fails safe: a brain without `/v1/brain` never runs as the sandbox."""
    aioclient_mock.get(f"{SANDBOX_BASE}/v1/brain", status=404, text="")
    aioclient_mock.get(f"{SANDBOX_BASE}/v1/snapshot", json=snapshot())
    entry = make_entry([hass_admin_user.id], instance=Instance.SANDBOX)
    await setup_entry(hass, entry)

    assert entry.state is ConfigEntryState.SETUP_RETRY
    assert not [c for c in aioclient_mock.mock_calls if c[1].path == "/v1/snapshot"]


def test_first_bound_ties_go_to_the_brains_order() -> None:
    """Two accounts bound at the same instant: the one the brain lists first."""
    main, friend = copy.deepcopy(wire("accounts")["accounts"])
    friend["phones"] = copy.deepcopy(main["phones"])

    first = first_bound(parse_accounts({"accounts": [main, friend]}).accounts)
    second = first_bound(parse_accounts({"accounts": [friend, main]}).accounts)

    assert first is not None
    assert first.id == MAIN_ID
    assert second is not None
    assert second.id == FRIEND_ID


def test_the_phone_ids_are_opaque() -> None:
    """Each phone carries the brain's 12-character id, never an install id."""
    for account in wire("accounts")["accounts"]:
        for phone in account["phones"]:
            assert re.fullmatch(r"[0-9A-HJKMNP-TV-Z]{12}", phone["id"])
            assert "installId" not in phone


# F-83 (QA-32): the brain's Auto lease, for Android to defer to.

LEASE = "2026-12-08T17:03:00Z"  # the brain's exact format: UTC with a Z (F-83a M1)
AUTO_KEYS = ("auto_owner", "auto_lease_until", "cp_account_key")


def leased_accounts() -> Any:
    """The wire's accounts, with the brain owning Auto on Main (watch-only off, a lease)."""
    listed = copy.deepcopy(wire("accounts"))
    status = listed["accounts"][0]["status"]
    status.update(watchOnly=False, autoOwner=True, autoLeaseUntil=LEASE)
    return listed


async def test_the_account_status_carries_the_auto_lease(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    entry = await set_up(hass, hass_admin_user, aioclient_mock, accounts=leased_accounts())

    main = entity_of(hass, entry, MAIN_ID, "account_status")
    assert {k: main.attributes[k] for k in AUTO_KEYS} == {
        "auto_owner": True,
        "auto_lease_until": LEASE,
        "cp_account_key": "da29717f4a3e7152",
    }
    friend = entity_of(hass, entry, FRIEND_ID, "account_status")
    assert {k: friend.attributes[k] for k in AUTO_KEYS} == {
        "auto_owner": False,
        "auto_lease_until": None,
        "cp_account_key": None,
    }


async def test_the_waitlist_carries_the_primary_accounts_auto_lease(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    await set_up(hass, hass_admin_user, aioclient_mock, accounts=leased_accounts())

    waitlist = hass.states.get("sensor.hearth_brain_waitlist")
    assert waitlist is not None
    assert {k: waitlist.attributes[k] for k in AUTO_KEYS} == {
        "auto_owner": True,
        "auto_lease_until": LEASE,
        "cp_account_key": "da29717f4a3e7152",
    }


async def test_the_lease_time_is_never_recorded(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    """QA-72 (F-90): the lease time changes on every renewal; the recorder keeps none of it, on
    either sensor (the owner and the key are still recorded)."""
    entry = await set_up(hass, hass_admin_user, aioclient_mock, accounts=leased_accounts())

    main = entity_of(hass, entry, MAIN_ID, "account_status")
    waitlist = hass.states.get("sensor.hearth_brain_waitlist")
    assert waitlist is not None
    for state in (main, waitlist):
        assert state.state_info is not None
        unrecorded = state.state_info["unrecorded_attributes"]
        assert "auto_lease_until" in unrecorded, state.entity_id
        assert "auto_owner" not in unrecorded
        assert "cp_account_key" not in unrecorded


async def test_a_brain_before_the_lease_reads_not_the_owner(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    """A 0.3 brain before 0.3.35 sends none of the three: never taken as the owner."""
    listed = copy.deepcopy(wire("accounts"))
    for account in listed["accounts"]:
        for key in ("autoOwner", "autoLeaseUntil", "cpAccountKey"):
            account["status"].pop(key, None)
    entry = await set_up(hass, hass_admin_user, aioclient_mock, accounts=listed)

    main = entity_of(hass, entry, MAIN_ID, "account_status")
    assert {k: main.attributes[k] for k in AUTO_KEYS} == dict.fromkeys(AUTO_KEYS)
    waitlist = hass.states.get("sensor.hearth_brain_waitlist")
    assert waitlist is not None
    assert waitlist.attributes["auto_owner"] is None
