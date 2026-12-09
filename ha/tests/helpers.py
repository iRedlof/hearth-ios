"""Shared values and helpers for the hearth_brain tests.

The tests run on two test packages: pytest-homeassistant-custom-component (Home Assistant
2026.10.x, the owner's line) and Home Assistant's own pytest-homeassistant (the newest release).
They provide the same helpers under different module names.
"""

from __future__ import annotations

import copy
import logging
from typing import Any

import pytest
from homeassistant.core import HomeAssistant

try:
    from pytest_homeassistant.common import (
        MockConfigEntry,
        async_fire_time_changed,
        async_mock_service,
    )
    from pytest_homeassistant.test_util.aiohttp import AiohttpClientMocker
except ImportError:  # Home Assistant 2026.10.x
    from pytest_homeassistant_custom_component.common import (
        MockConfigEntry,
        async_fire_time_changed,
        async_mock_service,
    )
    from pytest_homeassistant_custom_component.test_util.aiohttp import AiohttpClientMocker

from custom_components.hearth_brain.const import CONF_ALLOWED_USERS, CONF_NOTIFY_SERVICE, DOMAIN

__all__ = [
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


def make_entry(allowed_users: list[str], notify_service: str | None = None) -> MockConfigEntry:
    """A configured entry for the add-on at HOST:PORT with SECRET."""
    options: dict[str, Any] = {CONF_ALLOWED_USERS: allowed_users}
    if notify_service is not None:
        options[CONF_NOTIFY_SERVICE] = notify_service
    return MockConfigEntry(
        domain=DOMAIN,
        title="Hearth Brain",
        unique_id=DOMAIN,
        data={
            "host": HOST,
            "port": PORT,
            "secret": SECRET,
            "slug": SLUG,
            "uuid": DISCOVERY_UUID,
        },
        options=options,
    )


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


def assert_never_logged(caplog: pytest.LogCaptureFixture, *values: str) -> None:
    """No captured record (message, arguments, exception or stack text) contains any value."""
    assert caplog.records, "expected the scenario to log something"
    for record in caplog.records:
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
