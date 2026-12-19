"""M2: no ChargePoint account in both instances (the email fingerprint)."""

from __future__ import annotations

import asyncio
import hashlib
import hmac
import json
from typing import Any

import pytest
from aiohttp import ClientConnectionError
from freezegun.api import FrozenDateTimeFactory
from homeassistant.auth.models import User
from homeassistant.core import HomeAssistant

from custom_components.hearth_brain.const import BACKOFF_UPDATE_INTERVAL
from custom_components.hearth_brain.fingerprints import (
    InvalidCredentialsBody,
    async_get_registry,
    email_from_body,
)
from custom_components.hearth_brain.instances import Instance

from .helpers import (
    BASE,
    FRIEND_ID,
    INSTALL_ID,
    MAIN_ID,
    NO_ACCOUNTS,
    SANDBOX_BASE,
    SANDBOX_HOST,
    AiohttpClientMocker,
    AiohttpClientMockResponse,
    assert_never_logged,
    async_fire_time_changed,
    base_of,
    calls_to,
    make_entry,
    mock_legacy_brain,
    mock_multi_brain,
    mock_snapshot,
    setup_both,
    setup_entry,
    snapshot,
    wire,
    wire_bytes,
)

STORAGE = "hearth_brain.accounts"
EMAIL = wire("request-credentials")["email"]
PASSWORD = wire("request-credentials")["password"]
BODY = wire_bytes("request-credentials")
PHONE = {"X-Hearth-Install": INSTALL_ID}
JSON = {"Content-Type": "application/json"}
# The test account, bound to one phone (the sandbox's one account).
TEST_ACCOUNTS = {"accounts": [wire("accounts")["accounts"][0]]}
REFUSED = wire("error-account-in-other-instance")
# Each way to save: (route under /api/hearth_brain/{instance}/, brain path, headers).
SAVES: dict[str, tuple[str, str, dict[str, str]]] = {
    "legacy": ("credentials", "/v1/credentials", JSON),
    "phone": ("phone/credentials", "/v1/phone/credentials", {**JSON, **PHONE}),
    "account": (
        f"admin/accounts/{MAIN_ID}/credentials",
        f"/v1/accounts/{MAIN_ID}/credentials",
        JSON,
    ),
}


def mock_saves(mock: AiohttpClientMocker, instance: Instance, status: int = 204) -> None:
    base = base_of(instance)
    mock.get(f"{base}/v1/phone/link", json=wire("phone-link-bound"))
    for _, brain_path, _ in SAVES.values():
        mock.post(f"{base}{brain_path}", status=status)
        mock.delete(f"{base}{brain_path}", status=status)


async def save(
    client: Any, instance: Instance, kind: str, body: bytes = BODY, *, path: str | None = None
) -> Any:
    route, _, headers = SAVES[kind]
    return await client.post(
        path or f"/api/hearth_brain/{instance.value}/{route}", data=body, headers=headers
    )


async def forget(client: Any, instance: Instance, kind: str) -> Any:
    route, _, headers = SAVES[kind]
    return await client.delete(f"/api/hearth_brain/{instance.value}/{route}", headers=headers)


def stored(hass_storage: dict[str, Any]) -> dict[str, Any]:
    return dict(hass_storage[STORAGE]["data"])


def fingerprint_of(hass_storage: dict[str, Any], email: str) -> str:
    key = bytes.fromhex(stored(hass_storage)["key"])
    return hmac.new(key, email.strip().lower().encode(), hashlib.sha256).hexdigest()


@pytest.fixture
async def both(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> tuple[Any, Any]:
    entries = await setup_both(
        hass, aioclient_mock, [hass_admin_user.id], [hass_admin_user.id], accounts=TEST_ACCOUNTS
    )
    mock_saves(aioclient_mock, Instance.PRODUCTION)
    mock_saves(aioclient_mock, Instance.SANDBOX)
    return entries


@pytest.mark.parametrize("held_by", list(SAVES))
@pytest.mark.parametrize("refused_on", list(SAVES))
async def test_a_fingerprint_refuses_the_other_instance(
    hass: HomeAssistant,
    hass_client: Any,
    aioclient_mock: AiohttpClientMocker,
    both: tuple[Any, Any],
    held_by: str,
    refused_on: str,
) -> None:
    """fingerprintRefusesCrossInstance: the sandbox holds it, so production refuses it on every
    route (legacy, phone or account), forwarding nothing."""
    client = await hass_client()
    response = await save(client, Instance.SANDBOX, held_by)
    assert response.status == 204
    aioclient_mock.mock_calls.clear()

    # The same address, typed differently.
    other_case = json.dumps({"email": f"  {EMAIL.upper()} ", "password": "another"}).encode()
    response = await save(client, Instance.PRODUCTION, refused_on, other_case)

    assert response.status == 409
    assert await response.json() == REFUSED
    assert aioclient_mock.mock_calls == []


async def test_the_check_runs_both_ways_and_on_the_unprefixed_route(
    hass: HomeAssistant, hass_client: Any, aioclient_mock: AiohttpClientMocker, both: Any
) -> None:
    client = await hass_client()
    assert (
        await save(client, Instance.PRODUCTION, "legacy", path="/api/hearth_brain/credentials")
    ).status == 204

    response = await save(client, Instance.SANDBOX, "account")

    assert response.status == 409
    assert not [
        c for c in calls_to(aioclient_mock, SANDBOX_HOST) if c[1].path.endswith("/credentials")
    ]


async def test_the_same_instance_may_save_its_account_again(
    hass: HomeAssistant, hass_client: Any, both: Any
) -> None:
    client = await hass_client()

    for kind in SAVES:
        response = await save(client, Instance.SANDBOX, kind)
        assert response.status == 204, kind


@pytest.mark.parametrize("kind", list(SAVES))
async def test_a_forget_clears_the_fingerprint(
    hass: HomeAssistant, hass_client: Any, both: Any, kind: str
) -> None:
    """fingerprintClearedOnForget: once the sandbox forgets it, production may save it."""
    client = await hass_client()
    assert (await save(client, Instance.SANDBOX, kind)).status == 204
    assert (await save(client, Instance.PRODUCTION, "legacy")).status == 409

    assert (await forget(client, Instance.SANDBOX, kind)).status == 204

    assert (await save(client, Instance.PRODUCTION, "legacy")).status == 204


async def test_a_refused_forget_keeps_the_fingerprint(
    hass: HomeAssistant, hass_client: Any, aioclient_mock: AiohttpClientMocker, both: Any
) -> None:
    client = await hass_client()
    assert (await save(client, Instance.SANDBOX, "account")).status == 204
    aioclient_mock.clear_requests()
    aioclient_mock.delete(
        f"{SANDBOX_BASE}/v1/accounts/{MAIN_ID}/credentials", exc=ClientConnectionError()
    )

    assert (await forget(client, Instance.SANDBOX, "account")).status == 503

    assert (await save(client, Instance.PRODUCTION, "account")).status == 409


async def test_removing_the_account_clears_the_fingerprint(
    hass: HomeAssistant, hass_client: Any, aioclient_mock: AiohttpClientMocker, both: Any
) -> None:
    client = await hass_client()
    assert (await save(client, Instance.SANDBOX, "account")).status == 204
    aioclient_mock.delete(
        f"{SANDBOX_BASE}/v1/accounts/{MAIN_ID}", status=404, json={"error": "unknown-account"}
    )

    # A removal the brain refused keeps it.
    response = await client.delete(f"/api/hearth_brain/sandbox/admin/accounts/{MAIN_ID}")
    assert response.status == 404
    assert (await save(client, Instance.PRODUCTION, "account")).status == 409

    aioclient_mock.clear_requests()
    aioclient_mock.delete(f"{SANDBOX_BASE}/v1/accounts/{MAIN_ID}", status=204)
    mock_saves(aioclient_mock, Instance.PRODUCTION)
    response = await client.delete(f"/api/hearth_brain/sandbox/admin/accounts/{MAIN_ID}")
    assert response.status == 204

    assert (await save(client, Instance.PRODUCTION, "account")).status == 204


async def test_a_removal_the_brain_did_not_answer_keeps_the_fingerprint(
    hass: HomeAssistant, hass_client: Any, aioclient_mock: AiohttpClientMocker, both: Any
) -> None:
    client = await hass_client()
    assert (await save(client, Instance.SANDBOX, "account")).status == 204
    aioclient_mock.delete(f"{SANDBOX_BASE}/v1/accounts/{MAIN_ID}", exc=TimeoutError())

    response = await client.delete(f"/api/hearth_brain/sandbox/admin/accounts/{MAIN_ID}")

    assert response.status == 503
    assert (await save(client, Instance.PRODUCTION, "account")).status == 409


async def test_a_save_the_brain_refused_records_nothing(
    hass: HomeAssistant, hass_client: Any, aioclient_mock: AiohttpClientMocker, both: Any
) -> None:
    client = await hass_client()
    aioclient_mock.clear_requests()
    aioclient_mock.post(
        f"{SANDBOX_BASE}/v1/accounts/{MAIN_ID}/credentials",
        status=400,
        json={"error": "Enter a valid email address"},
    )
    mock_saves(aioclient_mock, Instance.PRODUCTION)

    assert (await save(client, Instance.SANDBOX, "account")).status == 400

    assert (await save(client, Instance.PRODUCTION, "account")).status == 204


async def test_an_unbound_phone_records_nothing(
    hass: HomeAssistant, hass_client: Any, aioclient_mock: AiohttpClientMocker, both: Any
) -> None:
    """An unbound install's save is the integration's own 409 `not-bound`: nothing is forwarded."""
    client = await hass_client()
    aioclient_mock.clear_requests()
    aioclient_mock.get(f"{SANDBOX_BASE}/v1/phone/link", json=wire("phone-link-unbound"))
    mock_saves(aioclient_mock, Instance.PRODUCTION)

    response = await save(client, Instance.SANDBOX, "phone")

    assert response.status == 409
    assert await response.json() == wire("error-not-bound")
    assert [c[1].path for c in calls_to(aioclient_mock, SANDBOX_HOST)] == ["/v1/phone/link"]
    assert (await save(client, Instance.PRODUCTION, "phone")).status == 204


async def test_a_legacy_save_on_a_0_3_brain_is_the_first_bound_accounts(
    hass: HomeAssistant,
    hass_client: Any,
    aioclient_mock: AiohttpClientMocker,
    both: Any,
    hass_storage: dict[str, Any],
) -> None:
    client = await hass_client()
    sandbox_entry = both[1]

    assert (await save(client, Instance.SANDBOX, "legacy")).status == 204

    # Kept by instance, not by config entry.
    assert sandbox_entry.entry_id not in stored(hass_storage)["fingerprints"]
    assert stored(hass_storage)["fingerprints"]["sandbox"] == {
        MAIN_ID: fingerprint_of(hass_storage, EMAIL)
    }


async def test_a_legacy_save_with_no_bound_account_records_nothing(
    hass: HomeAssistant,
    hass_client: Any,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    hass_storage: dict[str, Any],
) -> None:
    await setup_both(hass, aioclient_mock, [hass_admin_user.id], [hass_admin_user.id])
    client = await hass_client()

    response = await save(client, Instance.SANDBOX, "legacy")

    # No account to act on: the integration's own `not-bound`, and nothing is forwarded.
    assert response.status == 409
    assert await response.json() == wire("error-not-bound")
    assert [c[1].path for c in aioclient_mock.mock_calls] == ["/v1/accounts"]
    assert all(not accounts for accounts in stored(hass_storage)["fingerprints"].values())


async def test_a_0_2_brains_one_account_is_kept_then_dropped_when_it_becomes_0_3(
    hass: HomeAssistant,
    hass_client: Any,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
    hass_storage: dict[str, Any],
) -> None:
    """M5: 0.3's first boot deletes 0.2's credentials, so its fingerprint goes with them."""
    mock_snapshot(aioclient_mock, json=snapshot())
    production = make_entry([hass_admin_user.id])
    await setup_entry(hass, production)
    aioclient_mock.post(f"{BASE}/v1/credentials", status=204)
    client = await hass_client()

    assert (await save(client, Instance.PRODUCTION, "legacy")).status == 204
    assert list(stored(hass_storage)["fingerprints"]["production"]) == ["legacy"]

    # Promoted to 0.3: no account yet. A 0.2 brain is polled at most the 60 s backoff apart.
    aioclient_mock.clear_requests()
    mock_multi_brain(aioclient_mock, accounts=NO_ACCOUNTS)
    freezer.tick(BACKOFF_UPDATE_INTERVAL)
    async_fire_time_changed(hass)
    await hass.async_block_till_done()

    assert stored(hass_storage)["fingerprints"]["production"] == {}


async def test_a_poll_drops_the_fingerprint_of_an_account_the_brain_no_longer_has(
    hass: HomeAssistant,
    hass_client: Any,
    aioclient_mock: AiohttpClientMocker,
    both: Any,
    freezer: FrozenDateTimeFactory,
) -> None:
    client = await hass_client()
    assert (await save(client, Instance.SANDBOX, "account")).status == 204

    aioclient_mock.clear_requests()
    mock_saves(aioclient_mock, Instance.PRODUCTION)
    mock_multi_brain(aioclient_mock, Instance.PRODUCTION, accounts=TEST_ACCOUNTS)
    mock_multi_brain(aioclient_mock, Instance.SANDBOX, accounts=NO_ACCOUNTS)
    freezer.tick(15)
    async_fire_time_changed(hass)
    await hass.async_block_till_done()

    assert (await save(client, Instance.PRODUCTION, "account")).status == 204


async def test_removing_and_re_adding_an_entry_keeps_its_fingerprints(
    hass: HomeAssistant,
    hass_client: Any,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    both: tuple[Any, Any],
) -> None:
    """The brain still holds the account when its entry goes: the fingerprint is the
    instance's, and the re-added entry adopts it."""
    client = await hass_client()
    assert (await save(client, Instance.SANDBOX, "account")).status == 204

    await hass.config_entries.async_remove(both[1].entry_id)
    await hass.async_block_till_done()
    assert (await save(client, Instance.PRODUCTION, "account")).status == 409

    again = make_entry([hass_admin_user.id], instance=Instance.SANDBOX)
    await setup_entry(hass, again)
    assert again.entry_id != both[1].entry_id
    assert (await save(client, Instance.PRODUCTION, "account")).status == 409
    assert (await save(client, Instance.PRODUCTION, "legacy")).status == 409
    # Its own instance may still save it.
    assert (await save(client, Instance.SANDBOX, "account")).status == 204


async def test_two_saves_at_once_cannot_both_pass(
    hass: HomeAssistant, hass_client: Any, aioclient_mock: AiohttpClientMocker, both: Any
) -> None:
    client = await hass_client()

    responses = await asyncio.gather(
        save(client, Instance.PRODUCTION, "account"), save(client, Instance.SANDBOX, "account")
    )

    assert sorted(r.status for r in responses) == [204, 409]


@pytest.mark.parametrize(
    "body",
    [
        b"",
        b"not json",
        b"[]",
        b'"x"',
        b"{}",
        b'{"email": 7, "password": "x"}',
        b'{"email": "   ", "password": "x"}',
        b'{"email": null}',
        # A repeated key could be one email here and another in the brain.
        b'{"email": "a@example.invalid", "email": "b@example.invalid", "password": "x"}',
        # A BOM: the brain's decoder might read past it.
        b'\xef\xbb\xbf{"email": "a@example.invalid", "password": "x"}',
        b'\xff\xfe{"email"}',
        b"[" * 5000,
    ],
)
async def test_a_body_without_one_email_is_400_and_never_forwarded(
    hass: HomeAssistant,
    hass_client: Any,
    aioclient_mock: AiohttpClientMocker,
    both: Any,
    body: bytes,
) -> None:
    client = await hass_client()

    for kind in SAVES:
        response = await save(client, Instance.SANDBOX, kind, body)
        assert response.status in (400, 413), kind
        if response.status == 400:
            assert await response.json() == {
                "error": "The credentials body must be a JSON object with an email"
            }
    assert aioclient_mock.mock_calls == []


def test_email_from_body() -> None:
    assert email_from_body(BODY) == EMAIL
    with pytest.raises(InvalidCredentialsBody):
        email_from_body(b'{"a": {"b": 1, "b": 2}, "email": "x@example.invalid"}')


@pytest.mark.parametrize(
    ("kind", "response", "status"),
    [
        ("legacy", {"exc": ClientConnectionError()}, 503),
        # The resolve reply follows the relay's rules: the brain's own reasons pass through.
        ("legacy", {"status": 503, "json": {"error": "brain starting"}}, 503),
        ("legacy", {"status": 423, "json": {"error": "paused"}}, 423),
        ("legacy", {"status": 500, "json": {"error": "boom"}}, 502),
        ("legacy", {"status": 200, "text": "not json"}, 502),
        # A 200 without an accounts list is not "no account": it fails closed.
        ("legacy", {"status": 200, "json": {}}, 502),
        ("legacy", {"status": 200, "json": {"accounts": {"id": MAIN_ID}}}, 502),
        ("phone", {"exc": TimeoutError()}, 503),
        ("phone", {"status": 500, "json": {}}, 502),
        ("phone", {"status": 503, "json": {"error": "brain starting"}}, 503),
        ("phone", {"status": 409, "json": {"error": "not-bound"}}, 409),
        ("phone", {"status": 400, "json": {"error": "X-Hearth-Install is missing"}}, 400),
        ("phone", {"status": 200, "json": {"bound": True, "account": {"id": "acc_bad"}}}, 502),
        # Another 2xx is never relayed as if the save had been made.
        ("phone", {"status": 204}, 502),
        ("legacy", {"status": 201, "json": TEST_ACCOUNTS}, 502),
    ],
)
async def test_a_save_whose_account_cannot_be_resolved_is_not_forwarded(
    hass: HomeAssistant,
    hass_client: Any,
    aioclient_mock: AiohttpClientMocker,
    both: Any,
    kind: str,
    response: dict[str, Any],
    status: int,
) -> None:
    aioclient_mock.clear_requests()
    resolve = "/v1/accounts" if kind == "legacy" else "/v1/phone/link"
    aioclient_mock.get(f"{SANDBOX_BASE}{resolve}", **response)
    client = await hass_client()

    reply = await save(client, Instance.SANDBOX, kind)

    assert reply.status == status
    if "json" in response and reply.status != 502:
        assert await reply.json() == response["json"]
    assert [c[1].path for c in aioclient_mock.mock_calls] == [resolve]


async def test_a_sandbox_legacy_save_needs_a_0_3_brain(
    hass: HomeAssistant, hass_client: Any, aioclient_mock: AiohttpClientMocker, both: Any
) -> None:
    """The sandbox has no 0.2 account: a 404 there is a brain error, never the `legacy` key."""
    aioclient_mock.clear_requests()
    aioclient_mock.get(f"{SANDBOX_BASE}/v1/accounts", status=404, text="")
    client = await hass_client()

    reply = await save(client, Instance.SANDBOX, "legacy")

    assert reply.status == 502
    assert [c[1].path for c in aioclient_mock.mock_calls] == ["/v1/accounts"]


@pytest.mark.parametrize("body", [{}, {"accounts": "none"}, {"accounts": None}])
async def test_a_poll_without_an_accounts_list_keeps_every_fingerprint(
    hass: HomeAssistant,
    hass_client: Any,
    aioclient_mock: AiohttpClientMocker,
    both: Any,
    freezer: FrozenDateTimeFactory,
    body: Any,
) -> None:
    """A 200 that is not the brain's list fails the poll; it never reads as "no accounts"."""
    client = await hass_client()
    assert (await save(client, Instance.SANDBOX, "account")).status == 204

    aioclient_mock.clear_requests()
    mock_saves(aioclient_mock, Instance.PRODUCTION)
    mock_multi_brain(aioclient_mock, Instance.PRODUCTION, accounts=TEST_ACCOUNTS)
    aioclient_mock.get(f"{SANDBOX_BASE}/v1/accounts", json=body)
    mock_multi_brain(aioclient_mock, Instance.SANDBOX, accounts=TEST_ACCOUNTS)
    freezer.tick(15)
    async_fire_time_changed(hass)
    await hass.async_block_till_done(wait_background_tasks=True)

    assert not both[1].runtime_data.last_update_success
    assert (await save(client, Instance.PRODUCTION, "account")).status == 409


async def test_a_list_with_a_malformed_summary_prunes_nothing(
    hass: HomeAssistant,
    hass_client: Any,
    aioclient_mock: AiohttpClientMocker,
    both: Any,
    freezer: FrozenDateTimeFactory,
) -> None:
    """A summary without a valid id might be the held account: nothing is dropped for it."""
    client = await hass_client()
    assert (await save(client, Instance.SANDBOX, "account")).status == 204
    malformed = {"accounts": [{**TEST_ACCOUNTS["accounts"][0], "id": "acc_bad"}]}

    aioclient_mock.clear_requests()
    mock_saves(aioclient_mock, Instance.PRODUCTION)
    mock_multi_brain(aioclient_mock, Instance.PRODUCTION, accounts=TEST_ACCOUNTS)
    mock_multi_brain(aioclient_mock, Instance.SANDBOX, accounts=malformed)
    freezer.tick(15)
    async_fire_time_changed(hass)
    await hass.async_block_till_done(wait_background_tasks=True)

    assert both[1].runtime_data.last_update_success
    assert (await save(client, Instance.PRODUCTION, "account")).status == 409


async def test_a_save_during_the_accounts_fetch_is_never_pruned(
    hass: HomeAssistant,
    hass_client: Any,
    aioclient_mock: AiohttpClientMocker,
    both: Any,
    freezer: FrozenDateTimeFactory,
) -> None:
    """The prune only drops fingerprints held before the list was fetched."""
    client = await hass_client()
    registry = await async_get_registry(hass)
    fetching = asyncio.Event()
    release = asyncio.Event()

    async def slow_accounts(method: str, url: Any, data: Any) -> Any:
        fetching.set()
        await release.wait()
        return AiohttpClientMockResponse(method, url, json=NO_ACCOUNTS)

    aioclient_mock.clear_requests()
    mock_saves(aioclient_mock, Instance.PRODUCTION)
    mock_multi_brain(aioclient_mock, Instance.PRODUCTION, accounts=TEST_ACCOUNTS)
    aioclient_mock.get(f"{SANDBOX_BASE}/v1/brain", json=wire("brain") | {"role": "sandbox"})
    aioclient_mock.get(f"{SANDBOX_BASE}/v1/accounts", side_effect=slow_accounts)
    freezer.tick(15)
    async_fire_time_changed(hass)
    await fetching.wait()
    # The account is created and saved while the poll waits for its (older) list.
    await registry.async_record(Instance.SANDBOX, FRIEND_ID, registry.fingerprint(EMAIL))
    release.set()
    await hass.async_block_till_done(wait_background_tasks=True)

    assert FRIEND_ID in registry.accounts_of(Instance.SANDBOX)
    assert (await save(client, Instance.PRODUCTION, "account")).status == 409


async def test_the_key_lives_only_in_storage(
    hass: HomeAssistant,
    hass_client: Any,
    aioclient_mock: AiohttpClientMocker,
    both: tuple[Any, Any],
    hass_storage: dict[str, Any],
    caplog: pytest.LogCaptureFixture,
) -> None:
    """noSecretsLogged: no email, password, install id, key or fingerprint in any log line,
    and the key and fingerprint never reach a brain."""
    client = await hass_client()
    for kind in SAVES:
        await save(client, Instance.SANDBOX, kind)
        await save(client, Instance.PRODUCTION, kind)
        await forget(client, Instance.SANDBOX, kind)
    await save(client, Instance.SANDBOX, "phone")

    data = stored(hass_storage)
    key = data["key"]
    fingerprint = fingerprint_of(hass_storage, EMAIL)
    assert len(bytes.fromhex(key)) == 32
    assert data["fingerprints"]["sandbox"] == {MAIN_ID: fingerprint}
    assert EMAIL not in json.dumps(hass_storage[STORAGE])
    assert PASSWORD not in json.dumps(hass_storage[STORAGE])
    sent = " ".join(f"{c[1]} {c[2]!r} {c[3]!r}" for c in aioclient_mock.mock_calls)
    assert key not in sent
    assert fingerprint not in sent
    assert_never_logged(caplog, EMAIL, EMAIL.upper(), PASSWORD, INSTALL_ID, key, fingerprint)


async def test_the_key_survives_a_restart(
    hass: HomeAssistant, hass_storage: dict[str, Any]
) -> None:
    key = "ab" * 32
    fingerprint = "cd" * 32
    hass_storage[STORAGE] = {
        "version": 1,
        "key": STORAGE,
        "data": {
            "key": key,
            "fingerprints": {
                "sandbox": {MAIN_ID: fingerprint, "acc_bad": fingerprint, FRIEND_ID: "short"},
                "production": {"legacy": fingerprint},
                # 0.3.0 before the final review keyed by config entry: those are not kept.
                "01JENTRYID000000000000000": {MAIN_ID: "ef" * 32},
                "staging": "not a mapping",
            },
        },
    }

    registry = await async_get_registry(hass)

    assert (
        registry.fingerprint(EMAIL)
        == hmac.new(bytes.fromhex(key), EMAIL.encode(), hashlib.sha256).hexdigest()
    )
    assert registry.accounts_of(Instance.SANDBOX) == {MAIN_ID}
    assert registry.accounts_of(Instance.PRODUCTION) == {"legacy"}
    assert registry.held_elsewhere(Instance.PRODUCTION, fingerprint)
    assert registry.held_elsewhere(Instance.SANDBOX, fingerprint)
    assert not registry.held_elsewhere(Instance.PRODUCTION, "ef" * 32)


@pytest.mark.parametrize(
    "data",
    [
        {"key": "short", "fingerprints": {}},
        {"fingerprints": {"sandbox": {MAIN_ID: "cd" * 32}}},
        ["not", "a", "mapping"],
        {"key": "AB" * 32},
    ],
)
async def test_an_unreadable_store_starts_over(
    hass: HomeAssistant,
    hass_storage: dict[str, Any],
    caplog: pytest.LogCaptureFixture,
    data: Any,
) -> None:
    hass_storage[STORAGE] = {"version": 1, "key": STORAGE, "data": data}

    registry = await async_get_registry(hass)

    assert registry.accounts_of(Instance.SANDBOX) == frozenset()
    new_key = stored(hass_storage)["key"]
    assert len(bytes.fromhex(new_key)) == 32
    assert [r for r in caplog.records if "fingerprints were unreadable" in r.getMessage()]
    assert_never_logged(caplog, new_key)


@pytest.mark.parametrize("fingerprints", [["cd" * 32], {"sandbox": ["cd" * 32]}])
async def test_stored_fingerprints_that_are_not_a_mapping_are_dropped(
    hass: HomeAssistant, hass_storage: dict[str, Any], fingerprints: Any
) -> None:
    hass_storage[STORAGE] = {
        "version": 1,
        "key": STORAGE,
        "data": {"key": "ab" * 32, "fingerprints": fingerprints},
    }

    registry = await async_get_registry(hass)

    assert not registry.held_elsewhere(Instance.PRODUCTION, "cd" * 32)


async def test_the_registry_loads_once(hass: HomeAssistant, hass_storage: dict[str, Any]) -> None:
    first, second = await asyncio.gather(async_get_registry(hass), async_get_registry(hass))

    assert first is second
    assert first.fingerprint(EMAIL) == fingerprint_of(hass_storage, EMAIL)


async def test_a_legacy_brain_entry_alone_still_refuses_the_other(
    hass: HomeAssistant,
    hass_client: Any,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
) -> None:
    """Migration step 2: production is 0.2.15; the check holds from the side that has it."""
    mock_snapshot(aioclient_mock, json=snapshot())
    await setup_entry(hass, make_entry([hass_admin_user.id]))
    mock_multi_brain(aioclient_mock, Instance.SANDBOX, accounts=TEST_ACCOUNTS)
    await setup_entry(hass, make_entry([hass_admin_user.id], instance=Instance.SANDBOX))
    mock_legacy_brain(aioclient_mock)
    aioclient_mock.post(f"{BASE}/v1/credentials", status=204)
    mock_saves(aioclient_mock, Instance.SANDBOX)
    client = await hass_client()

    assert (await save(client, Instance.PRODUCTION, "legacy")).status == 204

    assert (await save(client, Instance.SANDBOX, "account")).status == 409


@pytest.mark.parametrize("kind", list(SAVES))
async def test_the_brains_duplicate_email_refusal_passes_through_and_records_nothing(
    hass: HomeAssistant,
    hass_client: Any,
    aioclient_mock: AiohttpClientMocker,
    both: Any,
    kind: str,
) -> None:
    """Within one instance the brain refuses a second account with the same email."""
    aioclient_mock.clear_requests()
    aioclient_mock.get(f"{SANDBOX_BASE}/v1/phone/link", json=wire("phone-link-bound"))
    aioclient_mock.get(f"{SANDBOX_BASE}/v1/accounts", json=TEST_ACCOUNTS)
    aioclient_mock.get(f"{BASE}/v1/accounts", json=TEST_ACCOUNTS)
    aioclient_mock.post(
        f"{SANDBOX_BASE}{SAVES[kind][1]}", status=409, json={"error": "duplicate-email"}
    )
    mock_saves(aioclient_mock, Instance.PRODUCTION)
    client = await hass_client()

    response = await save(client, Instance.SANDBOX, kind)

    assert response.status == 409
    assert await response.json() == {"error": "duplicate-email"}
    assert (await save(client, Instance.PRODUCTION, kind)).status == 204


async def test_a_save_holds_no_lock_while_the_brain_answers(
    hass: HomeAssistant, hass_client: Any, aioclient_mock: AiohttpClientMocker, both: Any
) -> None:
    """A slow brain never stalls the other instance's saves of other emails."""
    client = await hass_client()
    started = asyncio.Event()
    release = asyncio.Event()

    async def slow_save(method: str, url: Any, data: Any) -> Any:
        started.set()
        await release.wait()
        return AiohttpClientMockResponse(method, url, status=204)

    aioclient_mock.clear_requests()
    aioclient_mock.post(f"{SANDBOX_BASE}/v1/accounts/{MAIN_ID}/credentials", side_effect=slow_save)
    mock_saves(aioclient_mock, Instance.PRODUCTION)
    slow = asyncio.ensure_future(save(client, Instance.SANDBOX, "account"))
    await started.wait()

    other = json.dumps({"email": "someone.else@example.invalid", "password": "x"}).encode()
    assert (await save(client, Instance.PRODUCTION, "account", other)).status == 204
    # The same email while the sandbox's save is in flight: refused, never both.
    assert (await save(client, Instance.PRODUCTION, "account")).status == 409

    release.set()
    assert (await slow).status == 204
    assert (await save(client, Instance.PRODUCTION, "account")).status == 409


async def test_a_refused_save_releases_its_reservation(
    hass: HomeAssistant, hass_client: Any, aioclient_mock: AiohttpClientMocker, both: Any
) -> None:
    client = await hass_client()
    aioclient_mock.clear_requests()
    aioclient_mock.post(f"{SANDBOX_BASE}/v1/accounts/{MAIN_ID}/credentials", exc=TimeoutError())
    mock_saves(aioclient_mock, Instance.PRODUCTION)

    assert (await save(client, Instance.SANDBOX, "account")).status == 503

    assert (await save(client, Instance.PRODUCTION, "account")).status == 204


async def test_a_forget_never_drops_a_fingerprint_saved_while_it_ran(
    hass: HomeAssistant, hass_client: Any, aioclient_mock: AiohttpClientMocker, both: Any
) -> None:
    """The forget drops only the fingerprint it saw before its call."""
    client = await hass_client()
    registry = await async_get_registry(hass)
    assert (await save(client, Instance.SANDBOX, "account")).status == 204
    started = asyncio.Event()
    release = asyncio.Event()

    async def slow_forget(method: str, url: Any, data: Any) -> Any:
        started.set()
        await release.wait()
        return AiohttpClientMockResponse(method, url, status=204)

    aioclient_mock.clear_requests()
    aioclient_mock.delete(
        f"{SANDBOX_BASE}/v1/accounts/{MAIN_ID}/credentials", side_effect=slow_forget
    )
    mock_saves(aioclient_mock, Instance.PRODUCTION)
    forgetting = asyncio.ensure_future(forget(client, Instance.SANDBOX, "account"))
    await started.wait()
    newer = registry.fingerprint("newer@example.invalid")
    await registry.async_record(Instance.SANDBOX, MAIN_ID, newer)
    release.set()

    assert (await forgetting).status == 204
    assert registry.held_elsewhere(Instance.PRODUCTION, newer)
    # The forgotten email itself is free again.
    assert (await save(client, Instance.PRODUCTION, "account")).status == 204


async def test_two_saves_to_one_instance_each_hold_their_own_reservation(
    hass: HomeAssistant, hass_client: Any, aioclient_mock: AiohttpClientMocker, both: Any
) -> None:
    """Sandbox saves A and B of one email: A ends (refused, nothing recorded) while B is in
    flight. B's reservation still stands, so production is refused until B is done."""
    client = await hass_client()
    started = asyncio.Event()
    release = asyncio.Event()

    async def slow_save(method: str, url: Any, data: Any) -> Any:
        started.set()
        await release.wait()
        return AiohttpClientMockResponse(method, url, status=204)

    aioclient_mock.clear_requests()
    aioclient_mock.get(f"{SANDBOX_BASE}/v1/accounts", json=TEST_ACCOUNTS)
    aioclient_mock.post(f"{SANDBOX_BASE}/v1/credentials", side_effect=slow_save)
    aioclient_mock.post(
        f"{SANDBOX_BASE}/v1/accounts/{MAIN_ID}/credentials",
        status=400,
        json={"error": "Enter a valid email address"},
    )
    mock_saves(aioclient_mock, Instance.PRODUCTION)
    # An accepted save refreshes its instance's entities.
    mock_multi_brain(aioclient_mock, Instance.PRODUCTION, accounts=TEST_ACCOUNTS)
    mock_multi_brain(aioclient_mock, Instance.SANDBOX, accounts=TEST_ACCOUNTS)
    save_b = asyncio.ensure_future(save(client, Instance.SANDBOX, "legacy"))
    await started.wait()

    assert (await save(client, Instance.SANDBOX, "account")).status == 400  # save A
    assert (await save(client, Instance.PRODUCTION, "account")).status == 409

    release.set()
    assert (await save_b).status == 204
    assert (await save(client, Instance.PRODUCTION, "account")).status == 409


async def test_a_forget_never_drops_a_re_save_of_the_same_email(
    hass: HomeAssistant, hass_client: Any, aioclient_mock: AiohttpClientMocker, both: Any
) -> None:
    """Forget, then the same email saved again while the forget is in flight: the brain holds
    it again, so the record the re-save made stays."""
    client = await hass_client()
    assert (await save(client, Instance.SANDBOX, "account")).status == 204
    started = asyncio.Event()
    release = asyncio.Event()

    async def slow_forget(method: str, url: Any, data: Any) -> Any:
        started.set()
        await release.wait()
        return AiohttpClientMockResponse(method, url, status=204)

    aioclient_mock.clear_requests()
    aioclient_mock.delete(
        f"{SANDBOX_BASE}/v1/accounts/{MAIN_ID}/credentials", side_effect=slow_forget
    )
    aioclient_mock.post(f"{SANDBOX_BASE}/v1/accounts/{MAIN_ID}/credentials", status=204)
    mock_saves(aioclient_mock, Instance.PRODUCTION)
    mock_multi_brain(aioclient_mock, Instance.PRODUCTION, accounts=TEST_ACCOUNTS)
    mock_multi_brain(aioclient_mock, Instance.SANDBOX, accounts=TEST_ACCOUNTS)
    forgetting = asyncio.ensure_future(forget(client, Instance.SANDBOX, "account"))
    await started.wait()

    assert (await save(client, Instance.SANDBOX, "account")).status == 204
    release.set()

    assert (await forgetting).status == 204
    assert (await save(client, Instance.PRODUCTION, "account")).status == 409
