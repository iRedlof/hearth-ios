"""The phone routes: `/api/hearth_brain/{instance}/phone/…` (ruling M1)."""

from __future__ import annotations

from typing import Any

import pytest
from homeassistant.auth.models import User
from homeassistant.core import HomeAssistant
from multidict import CIMultiDict

from .helpers import (
    BASE,
    HOST,
    INSTALL_ID,
    MAIN_ID,
    SANDBOX_BASE,
    SANDBOX_HOST,
    SANDBOX_SECRET,
    SECRET,
    AiohttpClientMocker,
    assert_never_logged,
    bearer_of,
    calls_to,
    setup_both,
    wire,
    wire_bytes,
)

# (method, phone route, brain path, body)
PHONE_ROUTES: list[tuple[str, str, str, Any]] = [
    ("get", "snapshot", "/v1/phone/snapshot", None),
    ("get", "requests", "/v1/phone/requests", None),
    ("post", "command", "/v1/phone/command", wire("request-phone-watch-only-off")),
    ("post", "credentials", "/v1/phone/credentials", wire("request-credentials")),
    ("delete", "credentials", "/v1/phone/credentials", None),
    ("get", "locations", "/v1/phone/locations", None),
    ("get", "location/stations", "/v1/phone/location/stations", None),
    ("put", "settings", "/v1/phone/settings", wire("request-phone-settings")),
    ("post", "push", "/v1/phone/push/register", {"deviceId": INSTALL_ID}),
    ("post", "diagnostics", "/v1/phone/diagnostics", wire("request-phone-diagnostics")),
    ("get", "link", "/v1/phone/link", None),
    ("post", "link", "/v1/phone/link", wire("request-phone-link-create")),
    ("delete", "link", "/v1/phone/link", None),
]
PHONE = {"X-Hearth-Install": INSTALL_ID}


def mock_phone_routes(mock: AiohttpClientMocker, base: str, status: int = 200) -> None:
    # The credentials views read the install's link first.
    mock.get(f"{base}/v1/phone/link", status=status, json=wire("phone-link-bound"))
    for method, _, brain_path, _ in PHONE_ROUTES:
        mock.request(method, f"{base}{brain_path}", status=status, json={})


async def call(
    client: Any, method: str, path: str, body: Any, headers: dict[str, str] | None = None
) -> Any:
    kwargs: dict[str, Any] = {"headers": PHONE if headers is None else headers}
    if body is not None:
        kwargs["json"] = body
    return await getattr(client, method)(path, **kwargs)


def hearth_headers(upstream_call: tuple[Any, ...]) -> dict[str, str]:
    headers = upstream_call[3] or {}
    return {k: v for k, v in headers.items() if k.lower().startswith("x-hearth-")}


@pytest.fixture
async def both(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> AiohttpClientMocker:
    await setup_both(hass, aioclient_mock, [hass_admin_user.id], [hass_admin_user.id])
    return aioclient_mock


async def test_every_phone_route_reaches_its_own_instance(
    hass: HomeAssistant, hass_client: Any, hass_admin_user: User, both: AiohttpClientMocker
) -> None:
    mock_phone_routes(both, BASE)
    mock_phone_routes(both, SANDBOX_BASE)
    client = await hass_client()

    for instance, host, secret, other in (
        ("production", HOST, SECRET, SANDBOX_HOST),
        ("sandbox", SANDBOX_HOST, SANDBOX_SECRET, HOST),
    ):
        for method, route, brain_path, body in PHONE_ROUTES:
            both.mock_calls.clear()
            path = f"/api/hearth_brain/{instance}/phone/{route}"
            response = await call(client, method, path, body)
            await hass.async_block_till_done()
            assert response.status == 200, (instance, method, route)
            mine = calls_to(both, host)
            forwarded = [c for c in mine if c[1].path == brain_path and c[0].lower() == method]
            assert len(forwarded) == 1, (instance, method, route)
            assert all(bearer_of(c) == f"Bearer {secret}" for c in mine)
            assert hearth_headers(forwarded[0]) == {
                "X-Hearth-Install": INSTALL_ID,
                "X-Hearth-User": hass_admin_user.id,
            }
            assert calls_to(both, other) == []


async def test_the_query_keys_are_todays_allowlists(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    mock_phone_routes(both, BASE)
    client = await hass_client()

    for route, query, kept in (
        ("snapshot", {"client": "iphone", "x": "y"}, {"client": "iphone"}),
        (
            "requests",
            {"filter": "failed", "limit": "5", "accountId": "acc_X"},
            {"filter": "failed", "limit": "5"},
        ),
        ("locations", {"lat": "1", "lon": "2", "installId": INSTALL_ID}, {"lat": "1", "lon": "2"}),
    ):
        both.mock_calls.clear()
        response = await client.get(
            f"/api/hearth_brain/production/phone/{route}", params=query, headers=PHONE
        )
        assert response.status == 200
        assert dict(both.mock_calls[0][1].query) == kept


async def test_a_spoofed_install_header_is_stripped(
    hass: HomeAssistant, hass_client: Any, hass_admin_user: User, both: AiohttpClientMocker
) -> None:
    """spoofedInstallHeaderStripped: only the integration's own X-Hearth-* reach the brain."""
    mock_phone_routes(both, BASE)
    client = await hass_client()
    spoofed = {
        "X-Hearth-Install": INSTALL_ID.upper(),
        "X-Hearth-User": "someone-else",
        "X-Hearth-Account": MAIN_ID,
        "x-hearth-role": "production",
    }

    response = await client.get("/api/hearth_brain/production/phone/snapshot", headers=spoofed)

    assert response.status == 200
    upstream = both.mock_calls[0]
    # The install id is the caller's (validated, in lowercase); the user is the signed-in one.
    assert hearth_headers(upstream) == {
        "X-Hearth-Install": INSTALL_ID,
        "X-Hearth-User": hass_admin_user.id,
    }
    assert set(upstream[3]) == {"Authorization", "Accept", "X-Hearth-Install", "X-Hearth-User"}


@pytest.mark.parametrize(
    "headers",
    [
        {},
        {"X-Hearth-Install": ""},
        {"X-Hearth-Install": "not-a-uuid"},
        {"X-Hearth-Install": INSTALL_ID.replace("-", "")},
        {"X-Hearth-Install": f"{{{INSTALL_ID}}}"},
        {"X-Hearth-Install": f"urn:uuid:{INSTALL_ID}"},
        {"X-Hearth-Install": f"{INSTALL_ID}\x00"},
        {"X-Hearth-Install": INSTALL_ID[:-1] + "g"},
    ],
)
async def test_a_bad_install_id_is_400(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker, headers: dict[str, str]
) -> None:
    """badInstallIdIs400: nothing is forwarded without exactly one valid install id."""
    mock_phone_routes(both, BASE)
    client = await hass_client()

    for method, route, _, body in PHONE_ROUTES:
        path = f"/api/hearth_brain/production/phone/{route}"
        try:
            response = await call(client, method, path, body, headers)
        except ValueError:
            # aiohttp itself refuses to send a header with a NUL in it.
            continue
        assert response.status == 400, (method, route)
        assert await response.json() == {
            "error": "X-Hearth-Install must be the app's install id (a UUID)"
        }
    assert both.mock_calls == []


async def test_two_install_headers_are_400(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    client = await hass_client()
    headers = CIMultiDict([("X-Hearth-Install", INSTALL_ID), ("X-Hearth-Install", INSTALL_ID)])

    response = await client.get("/api/hearth_brain/production/phone/snapshot", headers=headers)

    assert response.status == 400
    assert both.mock_calls == []


async def test_a_brain_too_old_for_the_phone_routes_is_501(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    """brainTooOldOnPhoneRoute: a 0.2.x brain's 404 tells the app to use the legacy routes."""
    for method, _, brain_path, _ in PHONE_ROUTES:
        both.request(method, f"{BASE}{brain_path}", status=404, text="")
    both.get(f"{BASE}/v1/phone/link", status=404, text="")
    client = await hass_client()

    for method, route, _, body in PHONE_ROUTES:
        both.mock_calls.clear()
        path = f"/api/hearth_brain/production/phone/{route}"
        response = await call(client, method, path, body)
        assert response.status == 501, (method, route)
        assert await response.json() == wire("error-brain-too-old")
        # A credentials save is never forwarded to a brain that cannot place it.
        if route == "credentials" and method == "post":
            assert [c[1].path for c in both.mock_calls] == ["/v1/phone/link"]


@pytest.mark.parametrize(
    ("status", "fixture"),
    [(409, "error-not-bound"), (409, "error-account-bound"), (409, "error-accounts-full")],
)
async def test_the_brains_phone_refusals_pass_through(
    hass: HomeAssistant,
    hass_client: Any,
    both: AiohttpClientMocker,
    status: int,
    fixture: str,
) -> None:
    both.post(f"{BASE}/v1/phone/link", status=status, json=wire(fixture))
    client = await hass_client()

    response = await client.post(
        "/api/hearth_brain/production/phone/link",
        data=wire_bytes("request-phone-link-pick"),
        headers={**PHONE, "Content-Type": "application/json"},
    )

    assert response.status == status
    assert await response.json() == wire(fixture)


@pytest.mark.parametrize("fixture", ["phone-link-bound", "phone-link-unbound"])
async def test_the_link_passes_through(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker, fixture: str
) -> None:
    both.get(f"{BASE}/v1/phone/link", json=wire(fixture))
    client = await hass_client()

    response = await client.get("/api/hearth_brain/production/phone/link", headers=PHONE)

    assert response.status == 200
    assert await response.json() == wire(fixture)


async def test_a_link_body_is_forwarded_byte_for_byte_and_refreshes(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    both.post(f"{BASE}/v1/phone/link", json=wire("phone-link-bound"))
    client = await hass_client()
    body = wire_bytes("request-phone-link-create")

    response = await client.post(
        "/api/hearth_brain/production/phone/link",
        data=body,
        headers={**PHONE, "Content-Type": "application/json"},
    )
    await hass.async_block_till_done()

    assert response.status == 200
    posts = [c for c in both.mock_calls if c[1].path == "/v1/phone/link"]
    assert posts[0][2] == body
    # The new binding shows at once: the instance's brain was polled again.
    assert [c for c in calls_to(both, HOST) if c[1].path == "/v1/accounts"]


async def test_a_phone_command_reaches_the_brain_byte_for_byte_with_its_via(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    """`via` (brain 0.3.2: where on the phone the command came from) passes through untouched."""
    both.post(f"{BASE}/v1/phone/command", json={})
    client = await hass_client()
    body = wire_bytes("request-phone-command")
    assert b'"via" : "card"' in body

    response = await client.post(
        "/api/hearth_brain/production/phone/command",
        data=body,
        headers={**PHONE, "Content-Type": "application/json"},
    )
    await hass.async_block_till_done()

    assert response.status == 200
    posts = [c for c in calls_to(both, HOST) if c[1].path == "/v1/phone/command"]
    assert len(posts) == 1
    assert posts[0][2] == body


async def test_not_allowlisted_is_403_before_the_install_check(
    hass: HomeAssistant,
    hass_client: Any,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
) -> None:
    await setup_both(hass, aioclient_mock, [hass_admin_user.id], ["someone-else"])
    client = await hass_client()

    for method, route, _, body in PHONE_ROUTES:
        path = f"/api/hearth_brain/sandbox/phone/{route}"
        response = await call(client, method, path, body, {})
        assert response.status == 403, (method, route)
    assert aioclient_mock.mock_calls == []


async def test_phone_routes_require_home_assistant_auth(
    hass: HomeAssistant, hass_client_no_auth: Any, both: AiohttpClientMocker
) -> None:
    client = await hass_client_no_auth()

    for method, route, _, body in PHONE_ROUTES:
        response = await call(client, method, f"/api/hearth_brain/production/phone/{route}", body)
        assert response.status == 401, (method, route)
    assert both.mock_calls == []


async def test_there_is_no_unprefixed_phone_route(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    client = await hass_client()

    for path in ("/api/hearth_brain/phone/snapshot", "/api/hearth_brain/staging/phone/link"):
        response = await client.get(path, headers=PHONE)
        assert response.status == 404, path
    assert both.mock_calls == []


async def test_the_install_id_and_user_are_never_logged(
    hass: HomeAssistant,
    hass_client: Any,
    hass_admin_user: User,
    both: AiohttpClientMocker,
    caplog: pytest.LogCaptureFixture,
) -> None:
    client = await hass_client()
    for outcome in (
        {"status": 200, "json": {}},
        {"status": 404, "text": ""},
        {"exc": TimeoutError()},
    ):
        for method, route, brain_path, body in PHONE_ROUTES:
            both.clear_requests()
            both.get(f"{BASE}/v1/phone/link", **outcome)
            both.request(method, f"{BASE}{brain_path}", **outcome)
            await call(client, method, f"/api/hearth_brain/production/phone/{route}", body)
            await hass.async_block_till_done()

    assert_never_logged(caplog, INSTALL_ID, INSTALL_ID.upper(), hass_admin_user.id, SECRET)


async def test_the_phone_snapshots_account_block_passes_through(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    body = {"health": "signedIn", "account": wire("snapshot-account")}
    both.get(f"{BASE}/v1/phone/snapshot", json=body)
    client = await hass_client()

    response = await client.get("/api/hearth_brain/production/phone/snapshot", headers=PHONE)

    assert response.status == 200
    assert await response.json() == body


async def test_a_push_registration_with_a_widget_token_is_forwarded_byte_for_byte(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    """Brain 0.3.2: the phone's WidgetKit push token rides in the registration; the integration
    passes the body through untouched (it never reads, logs or drops a token)."""
    both.post(f"{SANDBOX_BASE}/v1/phone/push/register", status=204)
    client = await hass_client()
    body = wire_bytes("request-phone-push-register")

    response = await client.post(
        "/api/hearth_brain/sandbox/phone/push",
        data=body,
        headers={**PHONE, "Content-Type": "application/json"},
    )
    await hass.async_block_till_done()

    assert response.status == 204
    posts = [c for c in both.mock_calls if c[1].path == "/v1/phone/push/register"]
    assert len(posts) == 1
    assert posts[0][2] == body
    assert not [c for c in calls_to(both, HOST) if c[1].path == "/v1/phone/push/register"]


async def test_the_snapshots_widget_push_capability_passes_through(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    body = {"capabilities": {"auto": True, "stop": True, "widgetPush": True}}
    both.get(f"{SANDBOX_BASE}/v1/phone/snapshot", json=body)
    client = await hass_client()

    response = await client.get("/api/hearth_brain/sandbox/phone/snapshot", headers=PHONE)

    assert response.status == 200
    assert await response.json() == body


async def test_the_stations_list_reaches_the_installs_own_account_without_a_query(
    hass: HomeAssistant, hass_client: Any, hass_admin_user: User, both: AiohttpClientMocker
) -> None:
    """Brain 0.3.6's charger list: the phone route of the account this install is bound to."""
    stations = {
        "location": {"id": "loc-00000000fa4e0001", "name": "Main garage"},
        "checkedAt": "2026-12-12T03:42:00Z",
        "stations": [
            {
                "deviceId": 101,
                "name": "SEA41 - 27 P3",
                "level": "P3",
                "ports": 2,
                "portPowerKw": [6.6, 6.6],
                "maxPowerKw": 6.6,
                "twoPort": True,
                "excluded": False,
            }
        ],
    }
    both.get(f"{SANDBOX_BASE}/v1/phone/location/stations", json=stations)
    client = await hass_client()

    response = await client.get(
        "/api/hearth_brain/sandbox/phone/location/stations",
        params={"accountId": MAIN_ID, "installId": INSTALL_ID},
        headers=PHONE,
    )

    assert response.status == 200
    assert await response.json() == stations
    (forwarded,) = calls_to(both, SANDBOX_HOST)
    assert forwarded[1].path == "/v1/phone/location/stations"
    # No account can be named from the phone: the brain resolves it from the install alone.
    assert dict(forwarded[1].query) == {}
    assert hearth_headers(forwarded) == {
        "X-Hearth-Install": INSTALL_ID,
        "X-Hearth-User": hass_admin_user.id,
    }
    assert calls_to(both, HOST) == []


@pytest.mark.parametrize(("status", "error"), [(409, "no-location"), (409, "not-bound")])
async def test_the_stations_lists_refusals_pass_through(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker, status: int, error: str
) -> None:
    both.get(f"{BASE}/v1/phone/location/stations", status=status, json={"error": error})
    client = await hass_client()

    response = await client.get(
        "/api/hearth_brain/production/phone/location/stations", headers=PHONE
    )

    assert response.status == status
    assert await response.json() == {"error": error}


async def test_the_stations_list_is_read_only(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    client = await hass_client()

    for method in ("post", "put", "delete"):
        response = await call(
            client, method, "/api/hearth_brain/production/phone/location/stations", None
        )
        assert response.status == 405, method
    assert both.mock_calls == []


async def test_avoid_shared_settings_reach_the_brain_byte_for_byte(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    """Brain 0.3.9's settings keys pass through unchanged: the brain validates them."""
    body = b'{"avoidShared":true,"fullSpeedOnly":false,"includeShared":[101,102]}'
    reply = {"avoidShared": True, "fullSpeedOnly": False, "includeShared": [101, 102]}
    both.put(f"{SANDBOX_BASE}/v1/phone/settings", json=reply)
    client = await hass_client()

    response = await client.put(
        "/api/hearth_brain/sandbox/phone/settings",
        data=body,
        headers={**PHONE, "Content-Type": "application/json"},
    )

    assert response.status == 200
    assert await response.json() == reply
    forwarded = [c for c in calls_to(both, SANDBOX_HOST) if c[1].path == "/v1/phone/settings"]
    assert len(forwarded) == 1
    assert forwarded[0][2] == body


async def test_avoid_shared_refusals_pass_through(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    refusal = {"error": "avoidShared must be true or false"}
    both.put(f"{BASE}/v1/phone/settings", status=400, json=refusal)
    client = await hass_client()

    response = await call(
        client, "put", "/api/hearth_brain/production/phone/settings", {"avoidShared": 1}
    )

    assert response.status == 400
    assert await response.json() == refusal


async def test_the_stations_lists_shared_badges_pass_through(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    """Brain 0.3.9's `shared`, `autoExcluded`, `includedShared`, `sharedCheckedAt`, `sharedRead`."""
    stations = {
        "location": {"id": "loc-00000000fa4e0001", "name": "Main garage"},
        "checkedAt": "2026-12-12T09:00:00-08:00",
        "sharedCheckedAt": "2026-12-12T09:00:30-08:00",
        "sharedRead": 1,
        "stations": [
            {
                "deviceId": 101,
                "name": "SEA41 - 16 P1",
                "level": "P1",
                "ports": 2,
                "portPowerKw": [6.6, 6.6],
                "maxPowerKw": 6.6,
                "twoPort": True,
                "excluded": False,
                "shared": {
                    "source": "measured",
                    "measuredAt": "2026-12-03T10:00:00-08:00",
                    "kw": 3.3,
                },
                "autoExcluded": True,
                "includedShared": False,
            }
        ],
    }
    both.get(f"{SANDBOX_BASE}/v1/phone/location/stations", json=stations)
    client = await hass_client()

    response = await client.get("/api/hearth_brain/sandbox/phone/location/stations", headers=PHONE)

    assert response.status == 200
    assert await response.json() == stations


async def test_full_speed_unsupported_setting_passes_through(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    """Brain 0.3.9 ships "Full speed only" disabled: its 400 reaches the phone unchanged."""
    refusal = {"error": "unsupported-setting"}
    both.put(f"{SANDBOX_BASE}/v1/phone/settings", status=400, json=refusal)
    client = await hass_client()

    response = await call(
        client, "put", "/api/hearth_brain/sandbox/phone/settings", {"fullSpeedOnly": True}
    )

    assert response.status == 400
    assert await response.json() == refusal


async def test_diagnostics_take_up_to_64_kb_and_pass_through_untouched(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    """The diagnostics upload (brain 0.3.26) takes a 64 KB body, which no other route takes."""
    both.post(f"{BASE}/v1/phone/diagnostics", json={"accepted": 6, "dropped": 0})
    client = await hass_client()
    entry = b'{"kind":"app","name":"foreground","t":1796749206,"message":"' + b"m" * 150 + b'"}'
    body = b'{"entries":[' + b",".join([entry] * 200) + b"]}"
    assert 4096 < len(body) <= 64 * 1024

    response = await client.post(
        "/api/hearth_brain/production/phone/diagnostics",
        data=body,
        headers={**PHONE, "Content-Type": "application/json"},
    )
    await hass.async_block_till_done()

    assert response.status == 200
    assert await response.json() == {"accepted": 6, "dropped": 0}
    posts = [c for c in calls_to(both, HOST) if c[1].path == "/v1/phone/diagnostics"]
    assert len(posts) == 1
    assert posts[0][2] == body
    # An upload changes no entity: the brain is not polled after it.
    assert [c for c in calls_to(both, HOST) if c[1].path.endswith("/snapshot")] == []


async def test_diagnostics_over_64_kb_never_reach_the_brain(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    client = await hass_client()
    body = b'{"entries":[{"name":"' + b"a" * (64 * 1024) + b'"}]}'

    response = await client.post(
        "/api/hearth_brain/production/phone/diagnostics",
        data=body,
        headers={**PHONE, "Content-Type": "application/json"},
    )

    assert response.status == 413
    assert both.mock_calls == []


async def test_other_phone_routes_still_refuse_over_4_kb(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    client = await hass_client()

    response = await client.post(
        "/api/hearth_brain/production/phone/command",
        data=b"x" * 5000,
        headers={**PHONE, "Content-Type": "application/json"},
    )

    assert response.status == 413
    assert both.mock_calls == []


@pytest.mark.parametrize("status", [429, 400, 413])
async def test_diagnostics_refusals_pass_through(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker, status: int
) -> None:
    both.post(f"{BASE}/v1/phone/diagnostics", status=status, json={"error": "nope"})
    client = await hass_client()

    response = await client.post(
        "/api/hearth_brain/production/phone/diagnostics",
        json=wire("request-phone-diagnostics"),
        headers=PHONE,
    )

    assert response.status == status
    assert await response.json() == {"error": "nope"}
