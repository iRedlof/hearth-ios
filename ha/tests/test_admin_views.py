"""The admin routes: `/api/hearth_brain/{instance}/admin/…`, for the dashboard."""

from __future__ import annotations

import re
from typing import Any

import pytest
from freezegun.api import FrozenDateTimeFactory
from homeassistant.auth.models import User
from homeassistant.core import HomeAssistant

from .helpers import (
    BASE,
    FRIEND_ID,
    HOST,
    INSTALL_ID,
    MAIN_ID,
    SANDBOX_BASE,
    SANDBOX_HOST,
    SANDBOX_SECRET,
    SECRET,
    AiohttpClientMocker,
    bearer_of,
    calls_to,
    setup_both,
    wire,
    wire_bytes,
)

ADMIN = "/api/hearth_brain/{instance}/admin"
# wire-0.3/accounts.json: Main's first phone (its opaque id, never the install id).
PHONE_ID = wire("accounts")["accounts"][0]["phones"][0]["id"]
# (method, admin route, brain path, body)
ADMIN_ROUTES: list[tuple[str, str, str, Any]] = [
    ("get", "brain", "/v1/brain", None),
    ("get", "health/daily", "/v1/health/daily", None),
    ("get", "accounts", "/v1/accounts", None),
    ("post", "accounts", "/v1/accounts", wire("request-account-create")),
    ("patch", f"accounts/{MAIN_ID}", f"/v1/accounts/{MAIN_ID}", wire("request-account-patch")),
    ("delete", f"accounts/{MAIN_ID}", f"/v1/accounts/{MAIN_ID}", None),
    (
        "delete",
        f"accounts/{MAIN_ID}/bindings/{INSTALL_ID}",
        f"/v1/accounts/{MAIN_ID}/bindings/{INSTALL_ID}",
        None,
    ),
    (
        "delete",
        f"accounts/{MAIN_ID}/phones/{PHONE_ID}",
        f"/v1/accounts/{MAIN_ID}/phones/{PHONE_ID}",
        None,
    ),
    ("get", f"accounts/{MAIN_ID}/snapshot", f"/v1/accounts/{MAIN_ID}/snapshot", None),
    ("get", f"accounts/{MAIN_ID}/requests", f"/v1/accounts/{MAIN_ID}/requests", None),
    (
        "post",
        f"accounts/{MAIN_ID}/command",
        f"/v1/accounts/{MAIN_ID}/command",
        {"command": "signIn", "source": "dashboard", "requestId": INSTALL_ID},
    ),
    (
        "post",
        f"accounts/{MAIN_ID}/credentials",
        f"/v1/accounts/{MAIN_ID}/credentials",
        wire("request-credentials"),
    ),
    ("delete", f"accounts/{MAIN_ID}/credentials", f"/v1/accounts/{MAIN_ID}/credentials", None),
    ("get", f"accounts/{MAIN_ID}/locations", f"/v1/accounts/{MAIN_ID}/locations", None),
    ("get", f"accounts/{MAIN_ID}/events", f"/v1/accounts/{MAIN_ID}/events", None),
    (
        "get",
        f"accounts/{MAIN_ID}/location/stations",
        f"/v1/accounts/{MAIN_ID}/location/stations",
        None,
    ),
    (
        "put",
        f"accounts/{MAIN_ID}/settings",
        f"/v1/accounts/{MAIN_ID}/settings",
        wire("request-phone-settings"),
    ),
    ("post", f"accounts/{MAIN_ID}/push", f"/v1/accounts/{MAIN_ID}/push/register", {"x": 1}),
]


def mock_admin_routes(mock: AiohttpClientMocker, base: str, status: int = 200) -> None:
    for method, _, brain_path, _ in ADMIN_ROUTES:
        mock.request(method, f"{base}{brain_path}", status=status, json={})


async def call(client: Any, method: str, path: str, body: Any) -> Any:
    if body is None:
        return await getattr(client, method)(path)
    return await getattr(client, method)(path, json=body)


@pytest.fixture
async def both(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> AiohttpClientMocker:
    # Time stands still (`freezer`): an accepted change's refresh, its 1 s debounce and its 3 s
    # window (QA-72) never poll mid-test on a slow machine, so each route's calls are its own.
    await setup_both(hass, aioclient_mock, [hass_admin_user.id], [hass_admin_user.id])
    return aioclient_mock


async def test_every_admin_route_reaches_its_own_instance(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    mock_admin_routes(both, BASE)
    mock_admin_routes(both, SANDBOX_BASE)
    client = await hass_client()

    for instance, host, secret, other in (
        ("production", HOST, SECRET, SANDBOX_HOST),
        ("sandbox", SANDBOX_HOST, SANDBOX_SECRET, HOST),
    ):
        for method, route, brain_path, body in ADMIN_ROUTES:
            both.mock_calls.clear()
            path = f"{ADMIN.format(instance=instance)}/{route}"
            response = await call(client, method, path, body)
            await hass.async_block_till_done()
            assert response.status == 200, (instance, method, route)
            mine = calls_to(both, host)
            forwarded = [c for c in mine if c[1].path == brain_path and c[0].lower() == method]
            assert len(forwarded) == 1, (instance, method, route)
            assert all(bearer_of(c) == f"Bearer {secret}" for c in mine)
            # No phone headers on an admin route.
            assert not [h for h in forwarded[0][3] if h.lower().startswith("x-hearth-")]
            assert calls_to(both, other) == []


async def test_the_brain_and_accounts_replies_pass_through(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    both.clear_requests()
    both.get(f"{SANDBOX_BASE}/v1/brain", json=wire("brain"))
    both.get(f"{SANDBOX_BASE}/v1/accounts", json=wire("accounts"))
    both.post(f"{SANDBOX_BASE}/v1/accounts", status=201, json=wire("accounts")["accounts"][1])
    client = await hass_client()

    brain = await client.get("/api/hearth_brain/sandbox/admin/brain")
    accounts = await client.get("/api/hearth_brain/sandbox/admin/accounts")
    created = await client.post(
        "/api/hearth_brain/sandbox/admin/accounts",
        data=wire_bytes("request-account-create"),
        headers={"Content-Type": "application/json"},
    )

    assert await brain.json() == wire("brain")
    assert await accounts.json() == wire("accounts")
    assert created.status == 201
    assert await created.json() == wire("accounts")["accounts"][1]
    posted = [c for c in both.mock_calls if c[0] == "POST"]
    assert posted[0][2] == wire_bytes("request-account-create")


@pytest.mark.parametrize(
    "path",
    [
        "accounts/acc_fake0001",  # lowercase
        "accounts/acc_FAKE000I",  # I is not Crockford base32
        "accounts/acc_FAKE000",  # too short
        "accounts/acc_FAKE00011",  # too long
        "accounts/ACC_FAKE0001",
        "accounts/..",
        "accounts/%2e%2e",
        f"accounts/{MAIN_ID}%2F..%2F{FRIEND_ID}/snapshot",
        # Dot segments are resolved before routing: this is `admin/ip-hold`, which is no route.
        f"accounts/{MAIN_ID}/../../ip-hold",
        f"accounts/{MAIN_ID}/snapshot/extra",
        f"accounts/{MAIN_ID}/credentials/x",
        f"accounts/{MAIN_ID}/unknown",
        f"accounts/{MAIN_ID}/push/register",
        f"accounts/{MAIN_ID}/bindings",
        f"accounts/{MAIN_ID}/bindings/not-a-uuid",
        f"accounts/{MAIN_ID}/bindings/{INSTALL_ID}/x",
        f"accounts/{MAIN_ID}/bindings/{INSTALL_ID.replace('-', '')}",
        # A phone id is 12 Crockford base32 characters, in uppercase.
        f"accounts/{MAIN_ID}/phones",
        f"accounts/{MAIN_ID}/phones/{PHONE_ID.lower()}",
        f"accounts/{MAIN_ID}/phones/{PHONE_ID[:-1]}",
        f"accounts/{MAIN_ID}/phones/{PHONE_ID}0",
        f"accounts/{MAIN_ID}/phones/FAKEPH00000I",
        f"accounts/{MAIN_ID}/phones/FAKEPH00000U",
        f"accounts/{MAIN_ID}/phones/{INSTALL_ID}",
        f"accounts/{MAIN_ID}/phones/{PHONE_ID}/x",
        f"accounts/{MAIN_ID}/phones/..%2F{PHONE_ID}",
        "ip-hold",
        "accounts/",
    ],
)
async def test_a_bad_path_never_reaches_a_brain(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker, path: str
) -> None:
    """Path parameters are only an AccountId and a UUID: no `..`, no extra segment."""
    mock_admin_routes(both, BASE)
    client = await hass_client()

    for method in ("get", "post", "put", "patch", "delete"):
        response = await getattr(client, method)(f"/api/hearth_brain/production/admin/{path}")
        # Home Assistant's security filter answers 400 to an encoded slash.
        assert response.status in (400, 404, 405), (method, path)
    assert both.mock_calls == []


async def test_an_uppercase_install_id_is_unlinked_in_lowercase(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    both.delete(f"{BASE}/v1/accounts/{MAIN_ID}/bindings/{INSTALL_ID}", status=204)
    client = await hass_client()

    response = await client.delete(
        f"/api/hearth_brain/production/admin/accounts/{MAIN_ID}/bindings/{INSTALL_ID.upper()}"
    )

    assert response.status == 204
    deletes = [c for c in both.mock_calls if c[0] == "DELETE"]
    assert deletes[0][1].path == f"/v1/accounts/{MAIN_ID}/bindings/{INSTALL_ID}"


async def test_the_query_keys_are_todays_allowlists(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    mock_admin_routes(both, BASE)
    client = await hass_client()

    for route, query, kept in (
        ("snapshot", {"client": "dashboard", "x": "y"}, {"client": "dashboard"}),
        (
            "requests",
            {"filter": "all", "before": INSTALL_ID, "id": FRIEND_ID},
            {"filter": "all", "before": INSTALL_ID},
        ),
        ("locations", {"lat": "1", "lon": "2", "account": FRIEND_ID}, {"lat": "1", "lon": "2"}),
        (
            "events",
            {"limit": "50", "before": INSTALL_ID, "since": "2026-12-16T17:30:00Z", "id": FRIEND_ID},
            {"limit": "50", "before": INSTALL_ID},
        ),
    ):
        both.mock_calls.clear()
        response = await client.get(
            f"/api/hearth_brain/production/admin/accounts/{MAIN_ID}/{route}", params=query
        )
        assert response.status == 200
        assert dict(both.mock_calls[0][1].query) == kept
    both.mock_calls.clear()
    await client.get(
        "/api/hearth_brain/production/admin/health/daily",
        params={"date": "2026-12-15", "account": MAIN_ID},
    )
    assert dict(both.mock_calls[0][1].query) == {"date": "2026-12-15"}
    for route in ("brain", "accounts"):
        both.mock_calls.clear()
        await client.get(f"/api/hearth_brain/production/admin/{route}", params={"id": MAIN_ID})
        assert dict(both.mock_calls[0][1].query) == {}


@pytest.mark.parametrize(
    ("status", "body", "expected_status", "expected"),
    [
        (404, {"error": "unknown-account"}, 404, {"error": "unknown-account"}),
        (404, {"error": "Not Found"}, 501, {"error": "brain-too-old"}),
        (404, None, 501, {"error": "brain-too-old"}),
        (423, {"error": "paused"}, 423, {"error": "paused"}),
        (409, {"error": "accounts-full"}, 409, {"error": "accounts-full"}),
        (500, {"error": "boom"}, 502, {"error": "brain error"}),
    ],
)
async def test_admin_replies(
    hass: HomeAssistant,
    hass_client: Any,
    both: AiohttpClientMocker,
    status: int,
    body: dict[str, str] | None,
    expected_status: int,
    expected: dict[str, str],
) -> None:
    both.clear_requests()
    both.get(f"{BASE}/v1/accounts/{MAIN_ID}/snapshot", status=status, json=body)
    client = await hass_client()

    response = await client.get(f"/api/hearth_brain/production/admin/accounts/{MAIN_ID}/snapshot")

    assert response.status == expected_status
    assert await response.json() == expected


async def test_not_allowlisted_is_403_per_entry(
    hass: HomeAssistant,
    hass_client: Any,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
) -> None:
    await setup_both(hass, aioclient_mock, ["someone-else"], [hass_admin_user.id])
    client = await hass_client()

    for method, route, _, body in ADMIN_ROUTES:
        path = f"{ADMIN.format(instance='production')}/{route}"
        response = await call(client, method, path, body)
        assert response.status == 403, (method, route)
    assert aioclient_mock.mock_calls == []


async def test_an_admin_change_refreshes_that_instance_only(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    both.patch(f"{SANDBOX_BASE}/v1/accounts/{MAIN_ID}", json={})
    client = await hass_client()

    response = await client.patch(
        f"/api/hearth_brain/sandbox/admin/accounts/{MAIN_ID}", json={"paused": True}
    )
    await hass.async_block_till_done()

    assert response.status == 200
    assert [c for c in calls_to(both, SANDBOX_HOST) if c[1].path == "/v1/brain"]
    assert calls_to(both, HOST) == []


async def test_a_brain_sourced_request_row_passes_through(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    """The sandbox's auto-off rows carry source `brain` (Task 3); nothing here filters sources."""
    rows = {"requests": [{"id": INSTALL_ID, "source": "brain", "command": "autoOff"}]}
    both.get(f"{SANDBOX_BASE}/v1/accounts/{MAIN_ID}/requests", json=rows)
    client = await hass_client()

    response = await client.get(f"/api/hearth_brain/sandbox/admin/accounts/{MAIN_ID}/requests")

    assert response.status == 200
    assert await response.json() == rows


# The timeline contract ha-dashboard PR #14 reads: newest first, each row exactly these keys.
TIMELINE_KEYS = {"id", "at", "kind", "text", "detail", "source", "tone"}
TIMELINE_SOURCES = {"iphone", "dashboard", "auto", "brain", None}
TIMELINE_TONES = {"plain", "ok", "warn", "fail"}
TIMELINE_PAGE = {
    "events": [
        {
            "id": "0f0e5a52-7c1b-4f1e-9d3a-2b6c8e4d1a90",
            "at": "2026-12-16T09:30:31-08:00",
            "kind": "cpCall",
            "text": "ChargePoint 401 · user status · 140 ms",
            "detail": {"http": 401, "ms": 140, "gateWaitMs": 0, "call": "userStatus"},
            "source": "brain",
            "tone": "warn",
        },
        {
            "id": "5b1d2c3e-4f5a-4b6c-8d7e-9f0a1b2c3d4e",
            "at": "2026-12-16T09:30:30-08:00",
            "kind": "requestDone",
            "text": "Join finished · 1.1 s",
            "detail": {"ms": 1100},
            "source": "iphone",
            "tone": "ok",
        },
        {
            "id": "9c8b7a6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d",
            "at": "2026-12-16T09:30:29-08:00",
            "kind": "state",
            "text": "In line #3",
            "detail": None,
            "source": None,
            "tone": "plain",
        },
    ]
}


def assert_timeline_shape(body: Any) -> None:
    assert set(body) == {"events"}
    for event in body["events"]:
        assert set(event) == TIMELINE_KEYS
        assert isinstance(event["id"], str)
        assert event["id"]
        assert isinstance(event["at"], str)
        assert re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d\d:\d\d", event["at"])
        assert isinstance(event["kind"], str)
        assert isinstance(event["text"], str)
        assert event["detail"] is None or isinstance(event["detail"], dict)
        assert event["source"] in TIMELINE_SOURCES
        assert event["tone"] in TIMELINE_TONES
    times = [event["at"] for event in body["events"]]
    assert times == sorted(times, reverse=True), "newest first"


async def test_the_event_timeline_contract(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    """`admin/accounts/{id}/events?limit=1..100&before=<id>` → the brain's `…/events`."""
    assert_timeline_shape(TIMELINE_PAGE)
    both.clear_requests()
    both.get(f"{SANDBOX_BASE}/v1/accounts/{MAIN_ID}/events", json=TIMELINE_PAGE)
    client = await hass_client()
    path = f"/api/hearth_brain/sandbox/admin/accounts/{MAIN_ID}/events"
    cursor = TIMELINE_PAGE["events"][-1]["id"]

    response = await client.get(path, params={"limit": "100", "before": cursor})

    assert response.status == 200
    body = await response.json()
    assert body == TIMELINE_PAGE
    assert_timeline_shape(body)
    forwarded = calls_to(both, SANDBOX_HOST)
    assert len(forwarded) == 1
    assert forwarded[0][1].path == f"/v1/accounts/{MAIN_ID}/events"
    assert dict(forwarded[0][1].query) == {"limit": "100", "before": cursor}
    assert calls_to(both, HOST) == []
    for method in ("post", "put", "patch", "delete"):
        refused = await getattr(client, method)(path)
        assert refused.status == 405, method
    assert len(calls_to(both, SANDBOX_HOST)) == 1, "read only: nothing else reaches the brain"


async def test_the_daily_self_check_passes_through_read_only(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    daily = {
        "date": "2026-12-15",
        "accounts": [
            {
                "account": MAIN_ID,
                "report": {
                    "day": "2026-12-15",
                    "status": "p0",
                    "partial": False,
                    "findings": [
                        {
                            "severity": "p0",
                            "check": "offersWithoutAlert",
                            "count": 2,
                            "text": "2 of 2 offers had no alert within 60 s",
                        }
                    ],
                },
            },
            {"account": FRIEND_ID, "report": None},
        ],
    }
    both.clear_requests()
    both.get(f"{SANDBOX_BASE}/v1/health/daily", json=daily)
    client = await hass_client()
    path = "/api/hearth_brain/sandbox/admin/health/daily"

    response = await client.get(path, params={"date": "2026-12-15"})

    assert response.status == 200
    assert await response.json() == daily
    for method in ("post", "put", "patch", "delete"):
        assert (await getattr(client, method)(path)).status == 405, method
    assert len(calls_to(both, SANDBOX_HOST)) == 1
    assert calls_to(both, HOST) == []


async def test_an_old_brain_has_no_daily_self_check(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    both.clear_requests()
    both.get(f"{BASE}/v1/health/daily", status=404, json={"error": "Not Found"})
    client = await hass_client()

    response = await client.get("/api/hearth_brain/production/admin/health/daily")

    assert response.status == 501
    assert await response.json() == {"error": "brain-too-old"}


@pytest.mark.parametrize(
    ("status", "body", "expected_status", "expected"),
    [
        (404, {"error": "unknown-account"}, 404, {"error": "unknown-account"}),
        (404, {"error": "Not Found"}, 501, {"error": "brain-too-old"}),
        (404, None, 501, {"error": "brain-too-old"}),
    ],
)
async def test_the_event_timeline_errors_the_dashboard_hides(
    hass: HomeAssistant,
    hass_client: Any,
    both: AiohttpClientMocker,
    status: int,
    body: dict[str, str] | None,
    expected_status: int,
    expected: dict[str, str],
) -> None:
    both.clear_requests()
    both.get(f"{BASE}/v1/accounts/{MAIN_ID}/events", status=status, json=body)
    client = await hass_client()

    response = await client.get(f"/api/hearth_brain/production/admin/accounts/{MAIN_ID}/events")

    assert response.status == expected_status
    assert await response.json() == expected


@pytest.mark.parametrize(
    ("status", "body"),
    [
        (204, None),
        (404, {"error": "unknown-account"}),
        (409, {"error": "not-bound"}),
    ],
)
async def test_unlinking_a_phone_by_its_id(
    hass: HomeAssistant,
    hass_client: Any,
    both: AiohttpClientMocker,
    status: int,
    body: dict[str, str] | None,
) -> None:
    """`DELETE …/phones/{phoneId}` reaches only its own instance; the brain's reply passes."""
    url = f"{SANDBOX_BASE}/v1/accounts/{MAIN_ID}/phones/{PHONE_ID}"
    both.delete(url, status=status, json=body)
    client = await hass_client()

    response = await client.delete(
        f"/api/hearth_brain/sandbox/admin/accounts/{MAIN_ID}/phones/{PHONE_ID}"
    )
    await hass.async_block_till_done()

    assert response.status == status
    if body is not None:
        assert await response.json() == body
    deletes = [c for c in both.mock_calls if c[0] == "DELETE"]
    assert [(c[1].host, c[1].path) for c in deletes] == [
        (SANDBOX_HOST, f"/v1/accounts/{MAIN_ID}/phones/{PHONE_ID}")
    ]


async def test_a_phone_unlink_on_a_brain_without_the_route_is_brain_too_old(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    both.delete(f"{BASE}/v1/accounts/{MAIN_ID}/phones/{PHONE_ID}", status=404, text="")
    client = await hass_client()

    response = await client.delete(
        f"/api/hearth_brain/production/admin/accounts/{MAIN_ID}/phones/{PHONE_ID}"
    )

    assert response.status == 501
    assert await response.json() == wire("error-brain-too-old")


async def test_an_accounts_snapshot_account_block_passes_through(
    hass: HomeAssistant, hass_client: Any, both: AiohttpClientMocker
) -> None:
    """The 0.3 snapshot's `account` (`{hint, paused, idle}`) reaches the dashboard as it is."""
    body = {"health": "signedIn", "account": wire("snapshot-account")}
    both.get(f"{BASE}/v1/accounts/{MAIN_ID}/snapshot", json=body)
    client = await hass_client()

    response = await client.get(f"/api/hearth_brain/production/admin/accounts/{MAIN_ID}/snapshot")

    assert await response.json() == body


@pytest.mark.parametrize("route", [f"accounts/{MAIN_ID}/events", "health/daily"])
@pytest.mark.parametrize(
    ("allow_admin", "allow_reader", "as_admin", "expected"),
    [
        (True, False, True, 200),  # an HA administrator on the allowlist
        (False, True, False, 403),  # allowlisted, but not an HA administrator
        (False, False, True, 403),  # an HA administrator not on the allowlist
    ],
)
async def test_the_event_timeline_is_for_allowlisted_ha_admins_only(
    hass: HomeAssistant,
    hass_client: Any,
    hass_admin_user: User,
    hass_read_only_user: User,
    hass_read_only_access_token: str,
    aioclient_mock: AiohttpClientMocker,
    allow_admin: bool,
    allow_reader: bool,
    as_admin: bool,
    expected: int,
    route: str,
) -> None:
    """Ruling F-54: every account's timeline and daily check are an administrator's view."""
    allowed = [
        u.id
        for u, on in ((hass_admin_user, allow_admin), (hass_read_only_user, allow_reader))
        if on
    ]
    await setup_both(hass, aioclient_mock, allowed, allowed)
    aioclient_mock.get(f"{BASE}/v1/accounts/{MAIN_ID}/events", json={"events": []})
    aioclient_mock.get(f"{BASE}/v1/health/daily", json={"date": "2026-12-15", "accounts": []})
    aioclient_mock.get(f"{BASE}/v1/accounts/{MAIN_ID}/snapshot", json={})
    client = await (hass_client() if as_admin else hass_client(hass_read_only_access_token))

    response = await client.get(f"/api/hearth_brain/production/admin/{route}")

    assert response.status == expected
    brain_path = "/v1/health/daily" if route == "health/daily" else f"/v1/accounts/{MAIN_ID}/events"
    forwarded = [c for c in aioclient_mock.mock_calls if c[1].path == brain_path]
    assert len(forwarded) == (1 if expected == 200 else 0)
    if allow_reader:
        # The other admin views are unchanged: an allowlisted non-administrator still reads them.
        snapshot = await client.get(
            f"/api/hearth_brain/production/admin/accounts/{MAIN_ID}/snapshot"
        )
        assert snapshot.status == 200
