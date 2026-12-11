"""Shared values and helpers for the hearth_brain tests.

The tests run on two test packages: pytest-homeassistant-custom-component (Home Assistant
2026.10.x, the owner's line) and Home Assistant's own pytest-homeassistant (the newest release).
They provide the same helpers under different module names.
"""

from __future__ import annotations

import copy
import json
import logging
from pathlib import Path
from typing import Any

import pytest
from homeassistant.core import HomeAssistant

try:
    from pytest_homeassistant.common import (
        MockConfigEntry,
        async_fire_time_changed,
        async_mock_service,
    )
    from pytest_homeassistant.test_util.aiohttp import (
        AiohttpClientMocker,
        AiohttpClientMockResponse,
    )
except ImportError:  # Home Assistant 2026.10.x
    from pytest_homeassistant_custom_component.common import (
        MockConfigEntry,
        async_fire_time_changed,
        async_mock_service,
    )
    from pytest_homeassistant_custom_component.test_util.aiohttp import (
        AiohttpClientMocker,
        AiohttpClientMockResponse,
    )

from custom_components.hearth_brain.const import CONF_ALLOWED_USERS, CONF_NOTIFY_SERVICE, DOMAIN
from custom_components.hearth_brain.instances import Instance

__all__ = [
    "AiohttpClientMockResponse",
    "AiohttpClientMocker",
    "MockConfigEntry",
    "async_fire_time_changed",
    "async_mock_service",
]

# The Supervisor's slug for the add-on (<repository hash>_hearth_brain) and the container
# hostname it gives it (the slug with "-" for "_", hassio.hostname_from_addon_slug).
SLUG = "a0d7b954_hearth_brain"
DISCOVERY_UUID = "5b3c1d1e2f3a4b5c6d7e8f9a0b1c2d3e"
HOST = "a0d7b954-hearth-brain"
PORT = 8099
SECRET = "0123456789abcdef" * 4
NEW_SECRET = "fedcba9876543210" * 4
BASE = f"http://{HOST}:{PORT}"
SNAPSHOT_URL = f"{BASE}/v1/snapshot"
REQUESTS_URL = f"{BASE}/v1/requests"
COMMAND_URL = f"{BASE}/v1/command"
CREDENTIALS_URL = f"{BASE}/v1/credentials"
LOCATIONS_URL = f"{BASE}/v1/locations"
SETTINGS_URL = f"{BASE}/v1/settings"
PUSH_REGISTER_URL = f"{BASE}/v1/push/register"
PUSH_KEY_URL = f"{BASE}/v1/push/key"
BRAIN_URL = f"{BASE}/v1/brain"
ACCOUNTS_URL = f"{BASE}/v1/accounts"
# The sandbox add-on (ha/hearth_brain_sandbox), from the same repository as production.
SANDBOX_SLUG = "a0d7b954_hearth_brain_sandbox"
SANDBOX_UUID = "6c4d2e2f3a4b5c6d7e8f9a0b1c2d3e4f"
SANDBOX_HOST = "a0d7b954-hearth-brain-sandbox"
SANDBOX_SECRET = "abcdef0123456789" * 4
SANDBOX_BASE = f"http://{SANDBOX_HOST}:{PORT}"
# The accounts in brain/Tests/Fixtures/wire-0.3/accounts.json.
MAIN_ID = "acc_FAKE0001"
FRIEND_ID = "acc_FAKE0002"
INSTALL_ID = "3f2b8c1a-9d4e-4b6f-8a1c-2e3d4f5a6b7c"
OTHER_INSTALL_ID = "9a8b7c6d-5e4f-4a3b-9c2d-1e0f9a8b7c6d"
# The brain's wire contract (Task 0): read from the brain's own fixtures, never copied.
WIRE = Path(__file__).parent.parent.parent / "brain" / "Tests" / "Fixtures" / "wire-0.3"
EMAIL = "owner.person@example.com"
PASSWORD = "Correct-Horse-9-Battery!"
REQUEST_ID = "6f1c2a3b-4d5e-4f60-8a9b-0c1d2e3f4a5b"

_SNAPSHOT: dict[str, Any] = {
    "now": "2026-12-08T09:30:00-08:00",
    "spot": {
        "position": 2,
        "building": "MG",
        "chargers": 4,
        "joinedAt": "2026-12-08T08:00:00-08:00",
    },
    "sessionStart": "2026-12-08T09:00:00-08:00",
    "watchOnlySince": "2026-12-01T00:00:00-08:00",
    "runDevice": None,
    "totals": {
        "today": {"requests": 5, "finished": 3, "failed": 1, "dropped": 1},
        "week": {"requests": 20, "finished": 15, "failed": 3, "dropped": 2},
    },
    "signIn": {
        "loginsToday": 2,
        "failedLoginsToday": 1,
        "logoutsToday": 1,
        "longestEndedMin": 45,
        "typicalMin": 30,
        "lastSignIn": "2026-12-08T09:00:00-08:00",
        "sessions": [{"start": "2026-12-08T09:00:00-08:00", "end": None}],
        "marks": [{"at": "2026-12-08T09:00:00-08:00", "ok": True}],
    },
    "calls": {
        "calls": 40,
        "refusedSignedOut": 2,
        "blocked": 0,
        "errors": 3,
        "pushesSent": 0,
        "pushesFailed": 0,
    },
    "requests": [
        {
            "id": REQUEST_ID,
            "at": "2026-12-08T09:00:00-08:00",
            "source": "iphone",
            "command": "signIn",
            "title": "Sign in",
            "outcome": "finished",
            "durationMs": 1200,
            "note": "",
            "steps": [],
        }
    ],
    "health": "signedIn",
    "watchOnly": True,
    "clockSynced": True,
    "alert": None,
    "nextSignInAt": None,
    "signInHeldUntil": None,
    "storeProblem": None,
    "run": {
        "active": False,
        "startedAt": None,
        "source": None,
        "state": None,
        "deadline": None,
        "auto": False,
    },
}


def snapshot(**overrides: Any) -> dict[str, Any]:
    """A brain snapshot (the shape of brain/Sources/BrainCore/API/SnapshotDTO.swift)."""
    return {**copy.deepcopy(_SNAPSHOT), **overrides}


def wire(name: str) -> Any:
    """One of the brain's 0.3 wire fixtures, parsed."""
    return json.loads(wire_bytes(name))


def wire_bytes(name: str) -> bytes:
    """One of the brain's 0.3 wire fixtures, byte for byte."""
    return (WIRE / f"{name}.json").read_bytes()


def base_of(instance: Instance) -> str:
    return BASE if instance is Instance.PRODUCTION else SANDBOX_BASE


def make_entry(
    allowed_users: list[str],
    notify_service: str | None = None,
    *,
    instance: Instance = Instance.PRODUCTION,
) -> MockConfigEntry:
    """A configured entry for the instance's add-on (production: HOST:PORT with SECRET)."""
    options: dict[str, Any] = {CONF_ALLOWED_USERS: allowed_users}
    if notify_service is not None:
        options[CONF_NOTIFY_SERVICE] = notify_service
    production = instance is Instance.PRODUCTION
    return MockConfigEntry(
        domain=DOMAIN,
        title="Hearth Brain" if production else "Hearth Brain sandbox",
        unique_id=DOMAIN if production else f"{DOMAIN}_sandbox",
        data={
            "host": HOST if production else SANDBOX_HOST,
            "port": PORT,
            "secret": SECRET if production else SANDBOX_SECRET,
            "slug": SLUG if production else SANDBOX_SLUG,
            "uuid": DISCOVERY_UUID if production else SANDBOX_UUID,
        },
        options=options,
    )


def mock_legacy_brain(mock: AiohttpClientMocker, base: str = BASE) -> None:
    """A 0.2.x brain: it has no `/v1/brain` (Hummingbird's plain 404)."""
    mock.get(f"{base}/v1/brain", status=404, text="")
    mock.get(f"{base}/v1/accounts", status=404, text="")


def mock_snapshot(mock: AiohttpClientMocker, **response: Any) -> None:
    """A 0.2.x brain whose `GET /v1/snapshot` answers `response` (the entities' only poll)."""
    mock_legacy_brain(mock)
    mock.get(SNAPSHOT_URL, **response)


def brain_info(instance: Instance, *, held: bool = False, source: str | None = None) -> Any:
    """`GET /v1/brain` (wire-0.3/brain.json) for the instance, with or without an IP hold."""
    info = wire("brain")
    info["role"] = instance.value
    if not held:
        info["ipHold"] = {"cause": None, "held": False, "source": None, "until": None}
    elif source is not None:
        info["ipHold"]["source"] = source
    return info


def mock_multi_brain(
    mock: AiohttpClientMocker,
    instance: Instance = Instance.PRODUCTION,
    *,
    brain: Any = None,
    accounts: Any = None,
    snapshots: dict[str, Any] | None = None,
) -> None:
    """A 0.3 brain: `/v1/brain`, `/v1/accounts` and each account's snapshot."""
    base = base_of(instance)
    mock.get(f"{base}/v1/brain", json=brain_info(instance) if brain is None else brain)
    listed = wire("accounts") if accounts is None else accounts
    mock.get(f"{base}/v1/accounts", json=listed)
    for account in listed["accounts"]:
        account_id = account["id"]
        body = snapshot() if snapshots is None else snapshots.get(account_id)
        url = f"{base}/v1/accounts/{account_id}/snapshot"
        if body is None:
            # Not in `snapshots`: this account's snapshot fails this poll.
            mock.get(url, status=500, json={"error": "boom"})
        else:
            mock.get(url, json=body)


async def setup_entry(hass: HomeAssistant, entry: MockConfigEntry) -> None:
    """Adds and sets up `entry`, waiting for the first refresh."""
    entry.add_to_hass(hass)
    await hass.config_entries.async_setup(entry.entry_id)
    await hass.async_block_till_done()


def bearer_of(call: tuple[Any, ...]) -> str | None:
    """The Authorization header of one recorded upstream call."""
    headers = call[3] or {}
    value = headers.get("Authorization")
    return None if value is None else str(value)


# The test package's own storage mock logs every write; Home Assistant's Store never does.
_TEST_STORAGE_LOGGERS = (
    "pytest_homeassistant_custom_component.common",
    "pytest_homeassistant.common",
)


def assert_never_logged(caplog: pytest.LogCaptureFixture, *values: str) -> None:
    """No captured record (message, arguments, exception or stack text) contains any value."""
    assert caplog.records, "expected the scenario to log something"
    for record in caplog.records:
        if record.name in _TEST_STORAGE_LOGGERS and record.getMessage().startswith(
            "Writing data to "
        ):
            continue
        rendered = [
            record.getMessage(),
            str(record.msg),
            repr(record.args),
            record.exc_text or "",
            record.stack_info or "",
            logging.Formatter().format(record),
        ]
        for value in values:
            for text in rendered:
                assert value not in text, f"{value!r} leaked in {record.name}: {text!r}"


NO_ACCOUNTS: dict[str, Any] = {"accounts": []}


async def setup_both(
    hass: HomeAssistant,
    mock: AiohttpClientMocker,
    production_users: list[str],
    sandbox_users: list[str],
    *,
    accounts: Any = None,
) -> tuple[MockConfigEntry, MockConfigEntry]:
    """Production and the sandbox, both 0.3 brains (no accounts unless given); calls cleared."""
    listed = NO_ACCOUNTS if accounts is None else accounts
    mock_multi_brain(mock, Instance.PRODUCTION, accounts=listed)
    mock_multi_brain(mock, Instance.SANDBOX, accounts=listed)
    production = make_entry(production_users)
    sandbox = make_entry(sandbox_users, instance=Instance.SANDBOX)
    await setup_entry(hass, production)
    await setup_entry(hass, sandbox)
    mock.mock_calls.clear()
    return production, sandbox


def calls_to(mock: AiohttpClientMocker, host: str) -> list[tuple[Any, ...]]:
    """The recorded upstream calls to one add-on host."""
    return [call for call in mock.mock_calls if call[1].host == host]
