"""The allowlisted views that proxy to the add-on."""

from __future__ import annotations

import json
from typing import Any

import pytest
from aiohttp import ClientConnectionError
from homeassistant.auth.const import GROUP_ID_USER
from homeassistant.auth.models import TOKEN_TYPE_SYSTEM, User
from homeassistant.config_entries import ConfigEntryDisabler, ConfigEntryState
from homeassistant.core import HomeAssistant
from homeassistant.helpers import issue_registry as ir

from custom_components.hearth_brain.const import CONF_ALLOWED_USERS, DOMAIN, ISSUE_SECRET_MISMATCH
from custom_components.hearth_brain.views import is_allowed

from .helpers import (
    BASE,
    COMMAND_URL,
    CREDENTIALS_URL,
    EMAIL,
    HOST,
    LOCATIONS_URL,
    PASSWORD,
    PUSH_KEY_URL,
    PUSH_REGISTER_URL,
    REQUEST_ID,
    REQUESTS_URL,
    SANDBOX_BASE,
    SANDBOX_HOST,
    SANDBOX_SECRET,
    SECRET,
    SETTINGS_URL,
    SNAPSHOT_URL,
    AiohttpClientMocker,
    MockConfigEntry,
    assert_never_logged,
    bearer_of,
    calls_to,
    make_entry,
    mock_legacy_brain,
    mock_snapshot,
    setup_both,
    setup_entry,
    snapshot,
    wire,
)

UNREACHABLE = {"error": "brain unreachable"}
COMMAND = {"command": "signIn", "source": "dashboard", "requestId": REQUEST_ID}
CREDENTIALS = {"email": EMAIL, "password": PASSWORD}
LOCATION_ID = "loc-0123456789abcdef"
SETTINGS = {"location": {"id": LOCATION_ID}, "acceptMode": "rightAway"}
PUSH_TOKEN = "c0ffee" * 16
REGISTRATION = {
    "deviceId": "4c0e3b1a-1d2e-4f5a-8b6c-7d8e9f0a4f2a",
    "environment": "production",
    "scope": "scope-home",
    "alertToken": PUSH_TOKEN,
}
PUSH_KEY = {
    "keyId": "TESTKEY001",
    "teamId": "TESTTEAM01",
    "key": "-----BEGIN PRIVATE KEY-----\nZmFrZQ==\n",
}

# (method, view path, upstream URL, JSON body)
ROUTES: list[tuple[str, str, str, dict[str, Any] | None]] = [
    ("get", "/api/hearth_brain/snapshot", SNAPSHOT_URL, None),
    ("get", "/api/hearth_brain/requests", REQUESTS_URL, None),
    ("post", "/api/hearth_brain/command", COMMAND_URL, COMMAND),
    ("post", "/api/hearth_brain/credentials", CREDENTIALS_URL, CREDENTIALS),
    ("delete", "/api/hearth_brain/credentials", CREDENTIALS_URL, None),
    ("get", "/api/hearth_brain/locations", LOCATIONS_URL, None),
    ("put", "/api/hearth_brain/settings", SETTINGS_URL, SETTINGS),
    ("post", "/api/hearth_brain/push", PUSH_REGISTER_URL, REGISTRATION),
    ("put", "/api/hearth_brain/push_key", PUSH_KEY_URL, PUSH_KEY),
    ("delete", "/api/hearth_brain/push_key", PUSH_KEY_URL, None),
]


@pytest.fixture
async def loaded(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> AiohttpClientMocker:
    """The integration set up with the admin allowlisted; upstream calls cleared."""
    mock_snapshot(aioclient_mock, json=snapshot())
    await setup_entry(hass, make_entry([hass_admin_user.id]))
    aioclient_mock.clear_requests()
    # A 0.2.x brain: the credentials views ask it for its accounts (404) first.
    mock_legacy_brain(aioclient_mock)
    return aioclient_mock


async def call(client: Any, method: str, path: str, body: dict[str, Any] | None) -> Any:
    if body is None:
        return await getattr(client, method)(path)
    return await getattr(client, method)(path, json=body)


async def test_view_rejects_user_not_allowlisted(
    hass: HomeAssistant, hass_client: Any, aioclient_mock: AiohttpClientMocker
) -> None:
    mock_snapshot(aioclient_mock, json=snapshot())
    await setup_entry(hass, make_entry(["someone-else"]))
    aioclient_mock.clear_requests()
    client = await hass_client()

    for method, path, _, body in ROUTES:
        response = await call(client, method, path, body)
        assert response.status == 403, path
        assert await response.json() == {"error": "forbidden"}

    assert aioclient_mock.call_count == 0


async def test_view_rejects_a_system_generated_user_even_when_listed(
    hass: HomeAssistant, hass_client_no_auth: Any, aioclient_mock: AiohttpClientMocker
) -> None:
    system = await hass.auth.async_create_system_user("Service", group_ids=[GROUP_ID_USER])
    refresh = await hass.auth.async_create_refresh_token(system, token_type=TOKEN_TYPE_SYSTEM)
    token = hass.auth.async_create_access_token(refresh)
    mock_snapshot(aioclient_mock, json=snapshot())
    await setup_entry(hass, make_entry([system.id]))
    aioclient_mock.clear_requests()
    client = await hass_client_no_auth()

    response = await client.get(
        "/api/hearth_brain/snapshot", headers={"Authorization": f"Bearer {token}"}
    )

    assert response.status == 403
    assert aioclient_mock.call_count == 0


async def test_view_rejects_an_inactive_user_even_when_listed(
    hass: HomeAssistant,
    hass_client: Any,
    hass_admin_user: User,
    loaded: AiohttpClientMocker,
) -> None:
    client = await hass_client()
    hass_admin_user.is_active = False

    response = await client.get("/api/hearth_brain/snapshot")

    # Home Assistant refuses an inactive user's token itself; never the brain.
    assert response.status in (401, 403)
    assert loaded.call_count == 0


async def test_views_require_home_assistant_auth(
    hass: HomeAssistant, hass_client_no_auth: Any, loaded: AiohttpClientMocker
) -> None:
    client = await hass_client_no_auth()
    for method, path, _, body in ROUTES:
        response = await call(client, method, path, body)
        assert response.status == 401, path
    assert loaded.call_count == 0


async def test_view_proxies_snapshot(
    hass: HomeAssistant, hass_client: Any, loaded: AiohttpClientMocker
) -> None:
    mock_snapshot(loaded, json=snapshot(health="retrying"))
    client = await hass_client()

    response = await client.get("/api/hearth_brain/snapshot")

    assert response.status == 200
    assert await response.json() == snapshot(health="retrying")
    assert response.headers["Cache-Control"] == "no-store"
    assert response.headers["Content-Type"].startswith("application/json")
    assert loaded.call_count == 1
    assert bearer_of(loaded.mock_calls[0]) == f"Bearer {SECRET}"


async def test_view_proxies_requests_with_only_known_query_parameters(
    hass: HomeAssistant, hass_client: Any, loaded: AiohttpClientMocker
) -> None:
    body = {"requests": snapshot()["requests"]}
    loaded.get(REQUESTS_URL, json=body)
    client = await hass_client()

    before = "0b9f6f2e-6a51-4c27-9d0e-2f1b2a3c4d5e"
    response = await client.get(
        "/api/hearth_brain/requests",
        params={"filter": "failed", "limit": "20", "before": before, "x": "y"},
    )

    assert response.status == 200
    assert await response.json() == body
    url = loaded.mock_calls[0][1]
    assert dict(url.query) == {"filter": "failed", "limit": "20", "before": before}


async def test_view_proxies_snapshot_with_only_its_client(
    hass: HomeAssistant, hass_client: Any, loaded: AiohttpClientMocker
) -> None:
    mock_snapshot(loaded, json=snapshot())
    client = await hass_client()

    response = await client.get("/api/hearth_brain/snapshot", params={"client": "iphone", "x": "y"})

    assert response.status == 200
    url = loaded.mock_calls[0][1]
    assert dict(url.query) == {"client": "iphone"}


async def test_view_proxies_command(
    hass: HomeAssistant, hass_client: Any, loaded: AiohttpClientMocker
) -> None:
    loaded.post(COMMAND_URL, status=202, json={"requestId": REQUEST_ID})
    mock_snapshot(loaded, json=snapshot())
    client = await hass_client()

    response = await client.post("/api/hearth_brain/command", json=COMMAND)

    assert response.status == 202
    assert await response.json() == {"requestId": REQUEST_ID}
    method, _, data, _ = loaded.mock_calls[0]
    assert method.lower() == "post"
    assert json.loads(data) == COMMAND
    assert bearer_of(loaded.mock_calls[0]) == f"Bearer {SECRET}"


@pytest.mark.parametrize(
    ("status", "body"),
    [
        (400, {"error": "requestId must be a UUID"}),
        (409, {"error": "watch-only"}),
        (429, {"error": "Too many commands waiting; try again shortly"}),
    ],
)
async def test_view_passes_brain_refusals_through(
    hass: HomeAssistant,
    hass_client: Any,
    loaded: AiohttpClientMocker,
    status: int,
    body: dict[str, str],
) -> None:
    loaded.post(COMMAND_URL, status=status, json=body)
    client = await hass_client()

    response = await client.post("/api/hearth_brain/command", json={**COMMAND, "command": "join"})

    assert response.status == status
    assert await response.json() == body


async def test_view_maps_an_unexpected_brain_error_to_502(
    hass: HomeAssistant, hass_client: Any, loaded: AiohttpClientMocker
) -> None:
    mock_snapshot(loaded, status=500, json={"error": "boom"})
    client = await hass_client()

    response = await client.get("/api/hearth_brain/snapshot")

    assert response.status == 502
    assert await response.json() == {"error": "brain error"}


async def test_view_refuses_a_reply_that_is_not_json(
    hass: HomeAssistant, hass_client: Any, loaded: AiohttpClientMocker
) -> None:
    mock_snapshot(loaded, status=200, text="<html>not the brain</html>")
    client = await hass_client()

    response = await client.get("/api/hearth_brain/snapshot")

    assert response.status == 502
    assert await response.json() == {"error": "brain error"}


@pytest.mark.parametrize("exc", [TimeoutError(), ClientConnectionError()])
async def test_views_answer_503_when_the_brain_is_unreachable(
    hass: HomeAssistant, hass_client: Any, loaded: AiohttpClientMocker, exc: Exception
) -> None:
    for method, _, url, _ in ROUTES:
        loaded.request(method, url, exc=exc)
    client = await hass_client()

    for method, path, _, body in ROUTES:
        response = await call(client, method, path, body)
        assert response.status == 503, path
        assert await response.json() == UNREACHABLE


async def test_upstream_401_is_503_with_one_log_line_and_a_repair(
    hass: HomeAssistant,
    hass_client: Any,
    loaded: AiohttpClientMocker,
    caplog: pytest.LogCaptureFixture,
) -> None:
    """A secret mismatch is reported once, and the repair clears when the brain answers."""
    mock_snapshot(loaded, status=401)
    client = await hass_client()
    caplog.clear()

    for _ in range(3):
        response = await client.get("/api/hearth_brain/snapshot")
        assert response.status == 503
        assert await response.json() == UNREACHABLE

    issues = ir.async_get(hass)
    assert issues.async_get_issue(DOMAIN, ISSUE_SECRET_MISMATCH) is not None
    mismatch_lines = [
        r for r in caplog.records if "add-on refused the shared secret" in r.getMessage()
    ]
    assert len(mismatch_lines) == 1
    assert mismatch_lines[0].levelname == "ERROR"

    loaded.clear_requests()
    mock_snapshot(loaded, json=snapshot())
    response = await client.get("/api/hearth_brain/snapshot")
    assert response.status == 200
    assert issues.async_get_issue(DOMAIN, ISSUE_SECRET_MISMATCH) is None
    assert_never_logged(caplog, SECRET)


async def test_view_refuses_a_body_over_4_kb_without_calling_the_brain(
    hass: HomeAssistant, hass_client: Any, loaded: AiohttpClientMocker
) -> None:
    client = await hass_client()
    big = {"email": EMAIL, "password": "x" * 5000}

    for path in ("/api/hearth_brain/credentials", "/api/hearth_brain/command"):
        response = await client.post(path, json=big)
        assert response.status == 413
        assert await response.json() == {"error": "The request body is too large"}

    assert loaded.call_count == 0


async def test_view_refuses_a_chunked_body_over_4_kb(
    hass: HomeAssistant, hass_client: Any, loaded: AiohttpClientMocker
) -> None:
    """No Content-Length: the view stops reading past 4 KB."""
    client = await hass_client()

    async def chunks() -> Any:
        for _ in range(10):
            yield b"x" * 1000

    response = await client.post("/api/hearth_brain/credentials", data=chunks())

    assert response.status == 413
    assert loaded.call_count == 0


async def test_credentials_post_not_logged(
    hass: HomeAssistant,
    hass_client: Any,
    loaded: AiohttpClientMocker,
    caplog: pytest.LogCaptureFixture,
) -> None:
    """Neither the password nor the email nor the bearer reaches any log, on any path."""
    client = await hass_client()
    outcomes: list[dict[str, Any]] = [
        {"status": 204},
        {"status": 400, "json": {"error": "Enter a valid email address"}},
        {"status": 401},
        {"exc": TimeoutError()},
        {"exc": ClientConnectionError(f"{EMAIL} {PASSWORD} Bearer {SECRET}")},
        {"status": 500, "text": f"password={PASSWORD} email={EMAIL}"},
    ]
    expected = [204, 400, 503, 503, 503, 502]

    for outcome, status in zip(outcomes, expected, strict=True):
        loaded.clear_requests()
        mock_legacy_brain(loaded)
        loaded.post(CREDENTIALS_URL, **outcome)
        response = await client.post("/api/hearth_brain/credentials", json=CREDENTIALS)
        assert response.status == status
        # The body is forwarded exactly once, unchanged.
        posts = [c for c in loaded.mock_calls if str(c[1]) == CREDENTIALS_URL]
        assert len(posts) == 1
        assert json.loads(posts[0][2]) == CREDENTIALS
    loaded.clear_requests()
    mock_legacy_brain(loaded)
    loaded.delete(CREDENTIALS_URL, status=204)
    response = await client.delete("/api/hearth_brain/credentials")
    assert response.status == 204

    assert_never_logged(caplog, PASSWORD, EMAIL, SECRET)


async def test_no_view_ever_logs_the_bearer(
    hass: HomeAssistant,
    hass_client: Any,
    loaded: AiohttpClientMocker,
    caplog: pytest.LogCaptureFixture,
) -> None:
    client = await hass_client()
    for outcome in ({"status": 200, "json": {}}, {"status": 401}, {"exc": TimeoutError()}):
        for method, path, url, body in ROUTES:
            loaded.clear_requests()
            loaded.request(method, url, **outcome)
            # An accepted command or settings change polls the snapshot straight after.
            mock_snapshot(loaded, json=snapshot())
            await call(client, method, path, body)
            await hass.async_block_till_done()

    assert_never_logged(caplog, SECRET, PASSWORD, EMAIL)


@pytest.mark.parametrize(
    ("kind", "listed", "expected"),
    [
        ("none", True, False),
        ("person", True, True),
        ("person", False, False),
        ("inactive", True, False),
        ("system", True, False),
    ],
)
async def test_is_allowed(
    hass: HomeAssistant, hass_admin_user: User, kind: str, listed: bool, expected: bool
) -> None:
    inactive = await hass.auth.async_create_user("Former")
    await hass.auth.async_deactivate_user(inactive)
    system = await hass.auth.async_create_system_user("Supervisor")
    user = {"none": None, "person": hass_admin_user, "inactive": inactive, "system": system}[kind]
    listed_ids = [hass_admin_user.id, inactive.id, system.id] if listed else ["someone-else"]
    entry = make_entry(listed_ids)

    assert is_allowed(user, entry) is expected


async def test_is_allowed_refuses_a_malformed_allowlist(
    hass: HomeAssistant, hass_admin_user: User
) -> None:
    """A string (not a list) of ids never matches by substring."""
    bad = MockConfigEntry(domain=DOMAIN, options={CONF_ALLOWED_USERS: hass_admin_user.id})

    assert is_allowed(hass_admin_user, bad) is False


async def test_views_answer_503_when_the_entry_is_disabled_or_removed(
    hass: HomeAssistant,
    hass_client: Any,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
) -> None:
    mock_snapshot(aioclient_mock, json=snapshot())
    entry = make_entry([hass_admin_user.id])
    await setup_entry(hass, entry)
    client = await hass_client()

    await hass.config_entries.async_set_disabled_by(entry.entry_id, ConfigEntryDisabler.USER)
    await hass.async_block_till_done()
    aioclient_mock.clear_requests()
    for method, path, _, body in ROUTES:
        response = await call(client, method, path, body)
        assert response.status == 503, path
        assert await response.json() == UNREACHABLE

    await hass.config_entries.async_remove(entry.entry_id)
    await hass.async_block_till_done()
    response = await client.get("/api/hearth_brain/snapshot")
    assert response.status == 503
    assert await response.json() == UNREACHABLE
    assert aioclient_mock.call_count == 0


LOCATIONS = {
    "locations": [
        {
            "id": LOCATION_ID,
            "name": "MG",
            "address": "1 Main St",
            "chargers": 4,
            "deviceIds": [1, 2, 3, 4],
            "bounds": {"neLat": 1.0, "neLon": 2.0, "swLat": 0.5, "swLon": 1.5},
        }
    ]
}
SETTINGS_REPLY = {
    "watchOnly": True,
    "location": {"name": "MG", "address": "1 Main St", "chargers": 4},
    "acceptMode": "rightAway",
    "alerts": {"offer": True, "accepted": True, "snoozed": True, "second": True, "move": True},
}


def snapshot_calls(mock: AiohttpClientMocker) -> int:
    return sum(1 for call_ in mock.mock_calls if str(call_[1]) == SNAPSHOT_URL)


async def test_view_proxies_locations_with_only_lat_and_lon(
    hass: HomeAssistant, hass_client: Any, loaded: AiohttpClientMocker
) -> None:
    loaded.get(LOCATIONS_URL, json=LOCATIONS)
    client = await hass_client()

    response = await client.get(
        "/api/hearth_brain/locations", params={"lat": "37.39", "lon": "-122.03", "x": "y"}
    )

    assert response.status == 200
    assert await response.json() == LOCATIONS
    assert response.headers["Cache-Control"] == "no-store"
    method, url, _, _ = loaded.mock_calls[0]
    assert method.lower() == "get"
    assert dict(url.query) == {"lat": "37.39", "lon": "-122.03"}
    assert bearer_of(loaded.mock_calls[0]) == f"Bearer {SECRET}"
    # A search changes nothing: no refresh.
    await hass.async_block_till_done()
    assert snapshot_calls(loaded) == 0


async def test_view_proxies_settings_and_refreshes_the_entities(
    hass: HomeAssistant, hass_client: Any, loaded: AiohttpClientMocker
) -> None:
    loaded.put(SETTINGS_URL, json=SETTINGS_REPLY)
    mock_snapshot(loaded, json=snapshot(health="retrying"))
    client = await hass_client()

    response = await client.put("/api/hearth_brain/settings", json=SETTINGS)
    await hass.async_block_till_done()

    assert response.status == 200
    assert await response.json() == SETTINGS_REPLY
    method, url, data, _ = loaded.mock_calls[0]
    assert method.lower() == "put"
    assert str(url) == SETTINGS_URL
    assert json.loads(data) == SETTINGS
    assert bearer_of(loaded.mock_calls[0]) == f"Bearer {SECRET}"
    assert snapshot_calls(loaded) == 1
    health = hass.states.get("sensor.hearth_brain_health")
    assert health is not None
    assert health.state == "retrying"


async def test_an_accepted_command_refreshes_the_entities_at_once(
    hass: HomeAssistant, hass_client: Any, loaded: AiohttpClientMocker
) -> None:
    loaded.post(COMMAND_URL, status=202, json={"requestId": REQUEST_ID})
    mock_snapshot(loaded, json=snapshot(spot=None))
    client = await hass_client()

    response = await client.post("/api/hearth_brain/command", json=COMMAND)
    await hass.async_block_till_done()

    assert response.status == 202
    assert snapshot_calls(loaded) == 1
    waitlist = hass.states.get("sensor.hearth_brain_waitlist")
    assert waitlist is not None
    assert waitlist.state == "Not in line"


@pytest.mark.parametrize(
    ("method", "path", "url", "body"),
    [
        ("post", "/api/hearth_brain/command", COMMAND_URL, COMMAND),
        ("put", "/api/hearth_brain/settings", SETTINGS_URL, SETTINGS),
    ],
)
async def test_a_refused_change_does_not_refresh(
    hass: HomeAssistant,
    hass_client: Any,
    loaded: AiohttpClientMocker,
    method: str,
    path: str,
    url: str,
    body: dict[str, Any],
) -> None:
    loaded.request(method, url, status=409, json={"error": "watch-only"})
    client = await hass_client()

    response = await call(client, method, path, body)
    await hass.async_block_till_done()

    assert response.status == 409
    assert snapshot_calls(loaded) == 0


@pytest.mark.parametrize(
    ("status", "body"),
    [
        (400, {"error": "watchOnly is changed only by the watchOnlyOn and watchOnlyOff commands"}),
        (409, {"error": "unknown-location"}),
        (409, {"error": "run-active"}),
        (503, {"error": "brain starting"}),
    ],
)
async def test_settings_refusals_pass_through(
    hass: HomeAssistant,
    hass_client: Any,
    loaded: AiohttpClientMocker,
    status: int,
    body: dict[str, str],
) -> None:
    loaded.put(SETTINGS_URL, status=status, json=body)
    client = await hass_client()

    response = await client.put("/api/hearth_brain/settings", json={"watchOnly": False})

    assert response.status == status
    assert await response.json() == body
    assert response.headers["Cache-Control"] == "no-store"


@pytest.mark.parametrize(
    ("status", "body"),
    [
        (400, {"error": "lat must be a number from -90 to 90"}),
        (429, {"error": "A search is already running; try again shortly"}),
        (502, {"error": "chargepoint unavailable"}),
    ],
)
async def test_locations_refusals_pass_through(
    hass: HomeAssistant,
    hass_client: Any,
    loaded: AiohttpClientMocker,
    status: int,
    body: dict[str, str],
) -> None:
    loaded.get(LOCATIONS_URL, status=status, json=body)
    client = await hass_client()

    response = await client.get("/api/hearth_brain/locations", params={"lat": "x", "lon": "0"})

    assert response.status == status
    assert await response.json() == body


@pytest.mark.parametrize(
    ("status", "reply"),
    [
        (502, {"json": {"error": "upstream said something else"}}),
        (502, {"text": "<html>proxy</html>"}),
        (503, {"json": {"error": "brain starting", "detail": "extra"}}),
        (503, {"text": "Service Unavailable"}),
    ],
)
async def test_other_brain_outages_are_a_brain_error(
    hass: HomeAssistant,
    hass_client: Any,
    loaded: AiohttpClientMocker,
    status: int,
    reply: dict[str, Any],
) -> None:
    """Only the brain's exact outage reasons pass through; anything else is a 502."""
    loaded.get(LOCATIONS_URL, status=status, **reply)
    client = await hass_client()

    response = await client.get("/api/hearth_brain/locations", params={"lat": "0", "lon": "0"})

    assert response.status == 502
    assert await response.json() == {"error": "brain error"}


async def test_an_accepted_change_while_the_entry_retries_does_not_refresh(
    hass: HomeAssistant,
    hass_client: Any,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
) -> None:
    """The entry waits to retry (the first poll failed): its own retry polls, not the view."""
    mock_snapshot(aioclient_mock, exc=TimeoutError())
    entry = make_entry([hass_admin_user.id])
    await setup_entry(hass, entry)
    assert entry.state is ConfigEntryState.SETUP_RETRY
    aioclient_mock.clear_requests()
    aioclient_mock.post(COMMAND_URL, status=202, json={"requestId": REQUEST_ID})
    client = await hass_client()

    response = await client.post("/api/hearth_brain/command", json=COMMAND)
    await hass.async_block_till_done()

    assert response.status == 202
    assert snapshot_calls(aioclient_mock) == 0


async def test_settings_and_locations_never_log_the_body_or_the_bearer(
    hass: HomeAssistant,
    hass_client: Any,
    loaded: AiohttpClientMocker,
    caplog: pytest.LogCaptureFixture,
) -> None:
    client = await hass_client()
    for outcome in (
        {"status": 200, "json": SETTINGS_REPLY},
        {"status": 409, "json": {"error": "unknown-location"}},
        {"status": 500, "text": f"{LOCATION_ID} Bearer {SECRET}"},
        {"exc": ClientConnectionError(f"{LOCATION_ID} Bearer {SECRET}")},
    ):
        loaded.clear_requests()
        loaded.put(SETTINGS_URL, **outcome)
        loaded.get(LOCATIONS_URL, **outcome)
        mock_snapshot(loaded, json=snapshot())
        await client.put("/api/hearth_brain/settings", json=SETTINGS)
        await client.get("/api/hearth_brain/locations", params={"lat": "1", "lon": "2"})
        await hass.async_block_till_done()

    assert_never_logged(caplog, SECRET, LOCATION_ID)


async def test_view_proxies_the_push_registration(
    hass: HomeAssistant, hass_client: Any, loaded: AiohttpClientMocker
) -> None:
    loaded.post(PUSH_REGISTER_URL, status=204)
    client = await hass_client()

    response = await client.post("/api/hearth_brain/push", json=REGISTRATION)

    assert response.status == 204
    method, _, data, _ = loaded.mock_calls[0]
    assert method.lower() == "post"
    assert json.loads(data) == REGISTRATION
    assert bearer_of(loaded.mock_calls[0]) == f"Bearer {SECRET}"


async def test_view_proxies_the_push_key(
    hass: HomeAssistant, hass_client: Any, loaded: AiohttpClientMocker
) -> None:
    reply = {"configured": True, "keyId": "TESTKEY001", "teamId": "TESTTEAM01"}
    loaded.put(PUSH_KEY_URL, status=200, json=reply)
    loaded.delete(PUSH_KEY_URL, status=204)
    client = await hass_client()

    response = await client.put("/api/hearth_brain/push_key", json=PUSH_KEY)
    assert response.status == 200
    assert await response.json() == reply
    assert json.loads(loaded.mock_calls[0][2]) == PUSH_KEY

    response = await client.delete("/api/hearth_brain/push_key")
    assert response.status == 204


@pytest.mark.parametrize(
    ("path", "url", "body"),
    [
        ("/api/hearth_brain/push", PUSH_REGISTER_URL, REGISTRATION),
        ("/api/hearth_brain/push_key", PUSH_KEY_URL, PUSH_KEY),
    ],
)
async def test_push_refusals_pass_through(
    hass: HomeAssistant,
    hass_client: Any,
    loaded: AiohttpClientMocker,
    path: str,
    url: str,
    body: dict[str, Any],
) -> None:
    refusal = {"error": "deviceId must be a UUID"}
    loaded.request("post" if path.endswith("push") else "put", url, status=400, json=refusal)
    client = await hass_client()

    method = client.post if path.endswith("push") else client.put
    response = await method(path, json=body)

    assert response.status == 400
    assert await response.json() == refusal


async def test_push_tokens_and_the_key_are_never_logged(
    hass: HomeAssistant,
    hass_client: Any,
    loaded: AiohttpClientMocker,
    caplog: pytest.LogCaptureFixture,
) -> None:
    client = await hass_client()
    for outcome in (
        {"status": 204},
        {"status": 400, "json": {"error": "alertToken must be a hex push token or null"}},
        {"status": 500, "text": f"{PUSH_TOKEN} {PUSH_KEY['key']}"},
        {"exc": ClientConnectionError(f"{PUSH_TOKEN} Bearer {SECRET}")},
    ):
        loaded.clear_requests()
        loaded.post(PUSH_REGISTER_URL, **outcome)
        loaded.put(PUSH_KEY_URL, **outcome)
        await client.post("/api/hearth_brain/push", json=REGISTRATION)
        await client.put("/api/hearth_brain/push_key", json=PUSH_KEY)

    assert_never_logged(caplog, SECRET, PUSH_TOKEN, "PRIVATE KEY", "ZmFrZQ")


# 0.3: two instances (Task 4).

# (method, route, brain path, body): every legacy route, with or without an `{instance}`.
LEGACY_ROUTES: list[tuple[str, str, str, dict[str, Any] | None]] = [
    ("get", "snapshot", "/v1/snapshot", None),
    ("get", "requests", "/v1/requests", None),
    ("post", "command", "/v1/command", COMMAND),
    ("post", "credentials", "/v1/credentials", CREDENTIALS),
    ("delete", "credentials", "/v1/credentials", None),
    ("get", "locations", "/v1/locations", None),
    ("put", "settings", "/v1/settings", SETTINGS),
    ("post", "push", "/v1/push/register", REGISTRATION),
    ("put", "push_key", "/v1/push/key", PUSH_KEY),
    ("delete", "push_key", "/v1/push/key", None),
]


def mock_every_route(mock: AiohttpClientMocker, base: str) -> None:
    for method, _, brain_path, _ in LEGACY_ROUTES:
        status = 204 if method == "delete" or brain_path == "/v1/credentials" else 200
        mock.request(
            method, f"{base}{brain_path}", status=status, json={} if status == 200 else None
        )


async def test_instances_never_cross_route(
    hass: HomeAssistant,
    hass_client: Any,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
) -> None:
    """instancesNeverCrossRoute: each `{instance}` reaches its own add-on, with its own secret."""
    # A bound account, so the legacy credentials routes have one to act on.
    await setup_both(
        hass, aioclient_mock, [hass_admin_user.id], [hass_admin_user.id], accounts=wire("accounts")
    )
    mock_every_route(aioclient_mock, BASE)
    mock_every_route(aioclient_mock, SANDBOX_BASE)
    client = await hass_client()

    for instance, host, secret in (
        ("production", HOST, SECRET),
        ("sandbox", SANDBOX_HOST, SANDBOX_SECRET),
    ):
        other = SANDBOX_HOST if instance == "production" else HOST
        for method, route, brain_path, body in LEGACY_ROUTES:
            aioclient_mock.mock_calls.clear()
            response = await call(client, method, f"/api/hearth_brain/{instance}/{route}", body)
            await hass.async_block_till_done()
            assert response.status < 300, (instance, route)
            mine = calls_to(aioclient_mock, host)
            forwarded = [c for c in mine if c[1].path == brain_path]
            assert len(forwarded) == 1, (instance, route)
            assert all(bearer_of(c) == f"Bearer {secret}" for c in mine)
            assert calls_to(aioclient_mock, other) == [], (instance, route)


async def test_unprefixed_views_are_production(
    hass: HomeAssistant,
    hass_client: Any,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
) -> None:
    """unprefixedIsProduction: today's builds keep reaching production, never the sandbox."""
    # A bound account, so the legacy credentials routes have one to act on.
    await setup_both(
        hass, aioclient_mock, [hass_admin_user.id], [hass_admin_user.id], accounts=wire("accounts")
    )
    mock_every_route(aioclient_mock, BASE)
    client = await hass_client()

    for method, route, brain_path, body in LEGACY_ROUTES:
        aioclient_mock.mock_calls.clear()
        response = await call(client, method, f"/api/hearth_brain/{route}", body)
        await hass.async_block_till_done()
        assert response.status < 300, route
        assert [c[1].path for c in calls_to(aioclient_mock, HOST)].count(brain_path) == 1
        assert calls_to(aioclient_mock, SANDBOX_HOST) == []


async def test_without_a_sandbox_entry_the_sandbox_is_unreachable(
    hass: HomeAssistant, hass_client: Any, loaded: AiohttpClientMocker
) -> None:
    """No fallback: a sandbox call never reaches production's add-on."""
    client = await hass_client()

    for method, route, _, body in LEGACY_ROUTES:
        response = await call(client, method, f"/api/hearth_brain/sandbox/{route}", body)
        assert response.status == 503, route
        assert await response.json() == UNREACHABLE
    assert loaded.call_count == 0


async def test_an_unknown_instance_is_404(
    hass: HomeAssistant, hass_client: Any, loaded: AiohttpClientMocker
) -> None:
    client = await hass_client()

    for instance in ("staging", "Production", "SANDBOX", "production2", "..", "%2e%2e", "phone"):
        response = await client.get(f"/api/hearth_brain/{instance}/snapshot")
        assert response.status == 404, instance
    assert loaded.call_count == 0


async def test_not_allowlisted_is_403_per_entry(
    hass: HomeAssistant,
    hass_client: Any,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
) -> None:
    """notAllowlistedIs403PerEntry: each instance checks its own entry's allowlist."""
    await setup_both(hass, aioclient_mock, [hass_admin_user.id], ["someone-else"])
    mock_every_route(aioclient_mock, BASE)
    client = await hass_client()

    for method, route, _, body in LEGACY_ROUTES:
        response = await call(client, method, f"/api/hearth_brain/sandbox/{route}", body)
        assert response.status == 403, route
        assert await response.json() == {"error": "forbidden"}
    assert calls_to(aioclient_mock, SANDBOX_HOST) == []

    response = await client.get("/api/hearth_brain/production/snapshot")
    assert response.status == 200


@pytest.mark.parametrize(
    ("status", "body"),
    [
        (423, {"error": "paused"}),
        (501, {"error": "brain-too-old"}),
        (404, {"error": "unknown-account"}),
    ],
)
async def test_the_0_3_refusals_pass_through(
    hass: HomeAssistant,
    hass_client: Any,
    loaded: AiohttpClientMocker,
    status: int,
    body: dict[str, str],
) -> None:
    loaded.post(COMMAND_URL, status=status, json=body)
    client = await hass_client()

    response = await client.post("/api/hearth_brain/command", json=COMMAND)

    assert response.status == status
    assert await response.json() == body


async def test_a_legacy_route_404_is_still_a_brain_error(
    hass: HomeAssistant, hass_client: Any, loaded: AiohttpClientMocker
) -> None:
    """Only the 0.3 routes read a 404 as a brain too old; the legacy ones are in every brain."""
    loaded.get(SNAPSHOT_URL, status=404, text="")
    client = await hass_client()

    response = await client.get("/api/hearth_brain/snapshot")

    assert response.status == 502
    assert await response.json() == {"error": "brain error"}
