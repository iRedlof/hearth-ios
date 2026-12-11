"""Config flow: Supervisor discovery, rediscovery and the allowlist options flow."""

from __future__ import annotations

from typing import Any

import pytest
from aiohttp import ClientConnectionError
from homeassistant.auth.models import User
from homeassistant.components.http.const import KEY_HASS_USER
from homeassistant.config_entries import SOURCE_HASSIO, SOURCE_IGNORE, ConfigEntryState
from homeassistant.core import HomeAssistant
from homeassistant.data_entry_flow import FlowResultType, InvalidData
from homeassistant.helpers import issue_registry as ir
from homeassistant.helpers.http import current_request
from homeassistant.helpers.service_info.hassio import HassioServiceInfo
from homeassistant.setup import async_setup_component

from custom_components.hearth_brain.config_flow import confirming_user_id
from custom_components.hearth_brain.const import (
    CONF_ALLOWED_USERS,
    CONF_NOTIFY_SERVICE,
    DOMAIN,
    ISSUE_SECRET_MISMATCH,
    ISSUE_WRONG_ADDON,
)
from custom_components.hearth_brain.instances import Instance, entry_for

from .helpers import (
    BRAIN_URL,
    DISCOVERY_UUID,
    HOST,
    NEW_SECRET,
    PORT,
    SANDBOX_BASE,
    SANDBOX_HOST,
    SANDBOX_SECRET,
    SANDBOX_SLUG,
    SANDBOX_UUID,
    SECRET,
    SLUG,
    SNAPSHOT_URL,
    AiohttpClientMocker,
    MockConfigEntry,
    assert_never_logged,
    async_mock_service,
    base_of,
    bearer_of,
    brain_info,
    make_entry,
    mock_multi_brain,
    mock_snapshot,
    setup_entry,
    snapshot,
)

FOREIGN_SLUG = "b1e8c065_hearth_brain"
FOREIGN_HOST = "b1e8c065-hearth-brain"
FOREIGN_URL = f"http://{FOREIGN_HOST}:{PORT}/v1/snapshot"


def discovery(slug: str = SLUG, uuid: str = DISCOVERY_UUID, **config: Any) -> HassioServiceInfo:
    """The Supervisor's discovery message: `slug` and `uuid` are the Supervisor's own, the
    config is whatever the add-on posted."""
    host = slug.replace("_", "-")
    return HassioServiceInfo(
        config={"host": host, "port": PORT, "secret": SECRET, "addon": "Hearth Brain", **config},
        name="Hearth Brain",
        slug=slug,
        uuid=uuid,
    )


def entry_data(secret: str = SECRET) -> dict[str, Any]:
    return {"host": HOST, "port": PORT, "secret": secret, "slug": SLUG, "uuid": DISCOVERY_UUID}


async def start_discovery(hass: HomeAssistant, info: HassioServiceInfo) -> dict[str, Any]:
    result = await hass.config_entries.flow.async_init(
        DOMAIN, context={"source": SOURCE_HASSIO}, data=info
    )
    return dict(result)


async def test_hassio_discovery_creates_entry(
    hass: HomeAssistant,
    hass_client: Any,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
) -> None:
    """The admin who confirms the discovery is the only allowlisted user."""
    assert await async_setup_component(hass, "config", {})
    # Home Assistant keeps its router open for views added at runtime (http/server.py); the
    # test client freezes it, so the integration's views are registered before it starts.
    assert await async_setup_component(hass, DOMAIN, {})
    mock_snapshot(aioclient_mock, json=snapshot())

    result = await start_discovery(hass, discovery())
    assert result["type"] is FlowResultType.FORM
    assert result["step_id"] == "hassio_confirm"

    # Confirm the way the frontend does: through the REST flow API, as the signed-in admin.
    client = await hass_client()
    response = await client.post(f"/api/config/config_entries/flow/{result['flow_id']}", json={})
    assert response.status == 200
    assert (await response.json())["type"] == "create_entry"
    await hass.async_block_till_done()

    entries = hass.config_entries.async_entries(DOMAIN)
    assert len(entries) == 1
    entry = entries[0]
    assert entry.title == "Hearth Brain"
    assert entry.unique_id == DOMAIN
    assert entry.data == entry_data()
    assert entry.options == {CONF_ALLOWED_USERS: [hass_admin_user.id]}
    assert entry.state is ConfigEntryState.LOADED
    # The confirm step checked the brain with the bearer before creating the entry.
    assert aioclient_mock.mock_calls
    assert all(bearer_of(call) == f"Bearer {SECRET}" for call in aioclient_mock.mock_calls)


async def test_confirm_without_a_signed_in_user_allowlists_nobody(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    """A confirm that does not come from a signed-in user's request fails closed."""
    mock_snapshot(aioclient_mock, json=snapshot())
    result = await start_discovery(hass, discovery())

    result = dict(await hass.config_entries.flow.async_configure(result["flow_id"], {}))

    assert result["type"] is FlowResultType.CREATE_ENTRY
    assert result["options"] == {CONF_ALLOWED_USERS: []}


async def test_confirm_shows_cannot_connect_and_recovers(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    mock_snapshot(aioclient_mock, exc=ClientConnectionError())
    result = await start_discovery(hass, discovery())

    result = dict(await hass.config_entries.flow.async_configure(result["flow_id"], {}))
    assert result["type"] is FlowResultType.FORM
    assert result["errors"] == {"base": "cannot_connect"}

    aioclient_mock.clear_requests()
    mock_snapshot(aioclient_mock, json=snapshot())
    result = dict(await hass.config_entries.flow.async_configure(result["flow_id"], {}))
    assert result["type"] is FlowResultType.CREATE_ENTRY


async def test_confirm_shows_invalid_auth_on_secret_mismatch(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    mock_snapshot(aioclient_mock, status=401)
    result = await start_discovery(hass, discovery())

    result = dict(await hass.config_entries.flow.async_configure(result["flow_id"], {}))

    assert result["type"] is FlowResultType.FORM
    assert result["errors"] == {"base": "invalid_auth"}
    # The repair is for a configured brain that stops accepting its secret, not for setup.
    assert ir.async_get(hass).async_get_issue(DOMAIN, ISSUE_SECRET_MISMATCH) is None


async def test_confirm_shows_cannot_connect_on_a_brain_error(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    mock_snapshot(aioclient_mock, status=500, json={"error": "boom"})
    result = await start_discovery(hass, discovery())

    result = dict(await hass.config_entries.flow.async_configure(result["flow_id"], {}))

    assert result["type"] is FlowResultType.FORM
    assert result["errors"] == {"base": "cannot_connect"}


async def test_hassio_discovery_rejects_an_add_on_that_is_not_hearth_brain(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    """Any add-on may list `discovery: [hearth_brain]`; only the Hearth Brain add-on counts."""
    for slug in (
        "a0d7b954_other_addon",
        "core_hearth_brain",
        "a0d7b95_hearth_brain",
        "hearth_brain",
    ):
        result = await start_discovery(hass, discovery(slug=slug))
        assert result["type"] is FlowResultType.ABORT, slug
        assert result["reason"] == "invalid_discovery_info", slug
    assert aioclient_mock.call_count == 0


async def test_hassio_discovery_rejects_a_malformed_discovery_id(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    result = await start_discovery(hass, discovery(uuid="not-a-uuid"))

    assert result["reason"] == "invalid_discovery_info"


async def test_a_discovery_the_owner_ignored_stays_ignored(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    ignored = MockConfigEntry(domain=DOMAIN, source=SOURCE_IGNORE, unique_id=DOMAIN, data={})
    ignored.add_to_hass(hass)

    result = await start_discovery(hass, discovery())

    assert result["type"] is FlowResultType.ABORT
    assert result["reason"] == "already_configured"
    assert ignored.data == {}
    assert ir.async_get(hass).async_get_issue(DOMAIN, ISSUE_WRONG_ADDON) is None
    assert aioclient_mock.call_count == 0


async def test_hassio_discovery_accepts_a_local_add_on(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    result = await start_discovery(hass, discovery(slug="local_hearth_brain"))

    assert result["type"] is FlowResultType.FORM
    assert result["description_placeholders"] == {
        "name": "Hearth Brain",
        "slug": "local_hearth_brain",
    }


async def test_confirm_names_the_supervisor_slug_of_the_add_on(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    """The owner sees which add-on (the Supervisor's slug, never the payload) asks to connect."""
    result = await start_discovery(hass, discovery(addon="Not Hearth Brain"))

    assert result["step_id"] == "hassio_confirm"
    assert result["description_placeholders"] == {"name": "Hearth Brain", "slug": SLUG}
    [progress] = hass.config_entries.flow.async_progress_by_handler(DOMAIN)
    assert progress["context"]["title_placeholders"] == {"name": "Hearth Brain", "slug": SLUG}


@pytest.mark.parametrize(
    "config",
    [
        {"host": ""},
        {"host": "bad host/../x"},
        {"host": None},
        {"host": "192.168.1.20"},
        {"host": "10.0.0.5"},
        {"host": "::1"},
        {"host": "[::1]"},
        {"host": "brain.example.com"},
        {"host": "a0d7b954-hearth-brain.example.com"},
        {"host": FOREIGN_HOST},
        {"host": "A0D7B954-HEARTH-BRAIN"},
        {"port": 0},
        {"port": 70000},
        {"port": "8099"},
        {"port": True},
        {"secret": ""},
        {"secret": "ABCDEF" * 10},
        {"secret": "0" * 63},
        {"secret": None},
    ],
)
async def test_hassio_discovery_rejects_an_invalid_payload(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker, config: dict[str, Any]
) -> None:
    result = await start_discovery(hass, discovery(**config))

    assert result["type"] is FlowResultType.ABORT
    assert result["reason"] == "invalid_discovery_info"
    assert aioclient_mock.call_count == 0


async def test_rediscovery_updates_the_entry_and_reloads_without_a_confirm(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    caplog: pytest.LogCaptureFixture,
) -> None:
    """A rotated secret (the add-on lost /data/secret) is taken from the new discovery."""
    mock_snapshot(aioclient_mock, json=snapshot())
    entry = make_entry([hass_admin_user.id])
    await setup_entry(hass, entry)
    assert entry.state is ConfigEntryState.LOADED
    aioclient_mock.clear_requests()
    mock_snapshot(aioclient_mock, json=snapshot())

    result = await start_discovery(
        hass, discovery(uuid="0f0e0d0c0b0a09080706050403020100", secret=NEW_SECRET)
    )
    await hass.async_block_till_done()

    assert result["type"] is FlowResultType.ABORT
    assert result["reason"] == "already_configured"
    assert entry.data == {
        **entry_data(NEW_SECRET),
        "uuid": "0f0e0d0c0b0a09080706050403020100",
    }
    assert entry.options == {CONF_ALLOWED_USERS: [hass_admin_user.id]}
    assert entry.state is ConfigEntryState.LOADED
    # The reload fetched with the new secret.
    assert aioclient_mock.call_count >= 1
    call = aioclient_mock.mock_calls[-1]
    assert str(call[1]) == SNAPSHOT_URL
    assert bearer_of(call) == f"Bearer {NEW_SECRET}"
    assert hass.config_entries.flow.async_progress() == []
    assert_never_logged(caplog, SECRET, NEW_SECRET)


async def test_rediscovery_from_another_add_on_never_repoints_the_entry(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    caplog: pytest.LogCaptureFixture,
) -> None:
    """Another add-on (another repository's hearth_brain) cannot take over the proxy."""
    mock_snapshot(aioclient_mock, json=snapshot())
    entry = make_entry([hass_admin_user.id])
    await setup_entry(hass, entry)
    aioclient_mock.clear_requests()
    aioclient_mock.get(FOREIGN_URL, json=snapshot())
    caplog.clear()

    for _ in range(2):
        result = await start_discovery(hass, discovery(slug=FOREIGN_SLUG, secret=NEW_SECRET))
        await hass.async_block_till_done()
        assert result["type"] is FlowResultType.ABORT
        assert result["reason"] == "wrong_addon"

    assert entry.data == entry_data()
    assert entry.state is ConfigEntryState.LOADED
    assert not [call for call in aioclient_mock.mock_calls if str(call[1]) == FOREIGN_URL]
    issue = ir.async_get(hass).async_get_issue(DOMAIN, ISSUE_WRONG_ADDON)
    assert issue is not None
    assert issue.translation_placeholders == {"configured": SLUG, "other": FOREIGN_SLUG}
    warnings = [r for r in caplog.records if "another add-on" in r.getMessage()]
    assert len(warnings) == 1
    assert warnings[0].levelname == "WARNING"
    assert_never_logged(caplog, NEW_SECRET)


async def test_rediscovery_for_an_entry_without_a_slug_fails_closed(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    mock_snapshot(aioclient_mock, json=snapshot())
    entry = make_entry([hass_admin_user.id])
    entry.add_to_hass(hass)
    data = {key: value for key, value in entry.data.items() if key != "slug"}
    hass.config_entries.async_update_entry(entry, data=data)

    result = await start_discovery(hass, discovery(secret=NEW_SECRET))

    assert result["reason"] == "wrong_addon"
    assert entry.data == data


async def test_a_second_discovery_updates_the_unconfirmed_flow(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    """The add-on rotated its secret before anyone confirmed: confirm uses the new one."""
    mock_snapshot(aioclient_mock, json=snapshot())
    first = await start_discovery(hass, discovery())
    assert first["type"] is FlowResultType.FORM

    second = await start_discovery(hass, discovery(secret=NEW_SECRET, port=8100))
    assert second["type"] is FlowResultType.ABORT
    assert second["reason"] == "already_in_progress"
    assert len(hass.config_entries.flow.async_progress()) == 1

    aioclient_mock.clear_requests()
    aioclient_mock.get(f"http://{HOST}:8100/v1/brain", json=brain_info(Instance.PRODUCTION))
    result = dict(await hass.config_entries.flow.async_configure(first["flow_id"], {}))

    assert result["type"] is FlowResultType.CREATE_ENTRY
    assert result["data"]["secret"] == NEW_SECRET
    assert result["data"]["port"] == 8100
    assert bearer_of(aioclient_mock.mock_calls[0]) == f"Bearer {NEW_SECRET}"


async def test_a_discovery_from_another_add_on_does_not_touch_the_unconfirmed_flow(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    """Both stay visible (by add-on name); the owner picks one, and the other is aborted."""
    mock_snapshot(aioclient_mock, json=snapshot())
    first = await start_discovery(hass, discovery())
    second = await start_discovery(hass, discovery(slug=FOREIGN_SLUG, secret=NEW_SECRET))
    assert second["type"] is FlowResultType.FORM
    assert len(hass.config_entries.flow.async_progress()) == 2

    result = dict(await hass.config_entries.flow.async_configure(first["flow_id"], {}))

    assert result["type"] is FlowResultType.CREATE_ENTRY
    assert result["data"] == entry_data()
    assert hass.config_entries.flow.async_progress() == []


class _Request(dict[str, Any]):
    """Stands in for the aiohttp request that carries the signed-in user."""


@pytest.mark.parametrize(
    ("kind", "expected"),
    [("none", False), ("person", True), ("system", False), ("inactive", False)],
)
async def test_confirming_user_id(
    hass: HomeAssistant, hass_admin_user: User, kind: str, expected: bool
) -> None:
    inactive = await hass.auth.async_create_user("Former")
    await hass.auth.async_deactivate_user(inactive)
    users = {
        "person": hass_admin_user,
        "system": await hass.auth.async_create_system_user("Supervisor"),
        "inactive": inactive,
    }
    token = current_request.set(None if kind == "none" else _Request({KEY_HASS_USER: users[kind]}))
    try:
        user_id = confirming_user_id()
    finally:
        current_request.reset(token)

    assert user_id == (users[kind].id if expected else None)


async def test_a_system_user_confirming_allowlists_nobody(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    mock_snapshot(aioclient_mock, json=snapshot())
    system = await hass.auth.async_create_system_user("Supervisor")
    result = await start_discovery(hass, discovery())

    token = current_request.set(_Request({KEY_HASS_USER: system}))
    try:
        result = dict(await hass.config_entries.flow.async_configure(result["flow_id"], {}))
    finally:
        current_request.reset(token)

    assert result["type"] is FlowResultType.CREATE_ENTRY
    assert result["options"] == {CONF_ALLOWED_USERS: []}


async def test_rediscovery_reloads_an_entry_waiting_to_retry(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    """The add-on was down at setup; its discovery brings the entry up."""
    mock_snapshot(aioclient_mock, exc=ClientConnectionError())
    entry = make_entry([hass_admin_user.id])
    await setup_entry(hass, entry)
    assert entry.state is ConfigEntryState.SETUP_RETRY

    aioclient_mock.clear_requests()
    mock_snapshot(aioclient_mock, json=snapshot())
    result = await start_discovery(hass, discovery(secret=NEW_SECRET))
    await hass.async_block_till_done()

    assert result["reason"] == "already_configured"
    assert entry.state is ConfigEntryState.LOADED
    assert entry.data["secret"] == NEW_SECRET


async def make_user(hass: HomeAssistant, name: str, *, admin: bool = False) -> User:
    groups = ["system-admin"] if admin else ["system-users"]
    return await hass.auth.async_create_user(name, group_ids=groups)


async def test_options_flow_offers_every_person_and_saves_the_allowlist(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    """Admins and non-admins are offered; system-generated and inactive users are not."""
    mock_snapshot(aioclient_mock, json=snapshot())
    entry = make_entry([hass_admin_user.id])
    await setup_entry(hass, entry)
    partner = await make_user(hass, "Partner")
    second_admin = await make_user(hass, "Second admin", admin=True)
    system = await hass.auth.async_create_system_user("Hearth Brain service")
    inactive = await make_user(hass, "Former")
    await hass.auth.async_deactivate_user(inactive)

    result = dict(await hass.config_entries.options.async_init(entry.entry_id))
    assert result["type"] is FlowResultType.FORM
    assert result["step_id"] == "init"
    offered = _offered_user_ids(result)
    assert {hass_admin_user.id, partner.id, second_admin.id} <= offered
    assert system.id not in offered
    assert inactive.id not in offered

    result = dict(
        await hass.config_entries.options.async_configure(
            result["flow_id"], {CONF_ALLOWED_USERS: [hass_admin_user.id, partner.id]}
        )
    )
    assert result["type"] is FlowResultType.CREATE_ENTRY
    assert entry.options == {CONF_ALLOWED_USERS: [hass_admin_user.id, partner.id]}
    # The allowlist is read on every request; no reload is needed.
    assert entry.state is ConfigEntryState.LOADED


async def test_options_flow_refuses_a_system_user_and_an_empty_list(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    mock_snapshot(aioclient_mock, json=snapshot())
    entry = make_entry([hass_admin_user.id])
    await setup_entry(hass, entry)
    system = await hass.auth.async_create_system_user("Hearth Brain service")

    result = dict(await hass.config_entries.options.async_init(entry.entry_id))
    with pytest.raises(InvalidData):
        await hass.config_entries.options.async_configure(
            result["flow_id"], {CONF_ALLOWED_USERS: [system.id]}
        )

    result = dict(
        await hass.config_entries.options.async_configure(
            result["flow_id"], {CONF_ALLOWED_USERS: []}
        )
    )
    assert result["type"] is FlowResultType.FORM
    assert result["errors"] == {CONF_ALLOWED_USERS: "no_users"}
    assert entry.options == {CONF_ALLOWED_USERS: [hass_admin_user.id]}


def _notify_selector(result: dict[str, Any]) -> tuple[Any, Any]:
    schema = result["data_schema"].schema
    return next((key, value) for key, value in schema.items() if key == CONF_NOTIFY_SERVICE)


async def test_options_flow_offers_the_notify_services_and_saves_one(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    """Ruling P4: one notify.* service may also get each alert; it stays optional."""
    for service in ("mobile_app_phone", "family", "send_message", "persistent_notification"):
        async_mock_service(hass, "notify", service)
    mock_snapshot(aioclient_mock, json=snapshot())
    entry = make_entry([hass_admin_user.id])
    await setup_entry(hass, entry)

    result = dict(await hass.config_entries.options.async_init(entry.entry_id))
    key, selector = _notify_selector(result)
    offered = [option["value"] for option in selector.config["options"]]
    assert offered == ["family", "mobile_app_phone"]
    assert [option["label"] for option in selector.config["options"]] == [
        "notify.family",
        "notify.mobile_app_phone",
    ]
    assert (key.description or {}).get("suggested_value") is None

    result = dict(
        await hass.config_entries.options.async_configure(
            result["flow_id"],
            {CONF_ALLOWED_USERS: [hass_admin_user.id], CONF_NOTIFY_SERVICE: "mobile_app_phone"},
        )
    )
    assert result["type"] is FlowResultType.CREATE_ENTRY
    assert entry.options == {
        CONF_ALLOWED_USERS: [hass_admin_user.id],
        CONF_NOTIFY_SERVICE: "mobile_app_phone",
    }

    # Next time it is suggested, and leaving it out clears it.
    result = dict(await hass.config_entries.options.async_init(entry.entry_id))
    key, _ = _notify_selector(result)
    assert key.description == {"suggested_value": "mobile_app_phone"}
    result = dict(
        await hass.config_entries.options.async_configure(
            result["flow_id"], {CONF_ALLOWED_USERS: [hass_admin_user.id]}
        )
    )
    assert entry.options == {CONF_ALLOWED_USERS: [hass_admin_user.id]}


async def test_options_flow_refuses_an_unoffered_notify_service(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    async_mock_service(hass, "notify", "send_message")
    mock_snapshot(aioclient_mock, json=snapshot())
    entry = make_entry([hass_admin_user.id], notify_service="mobile_app_gone")
    await setup_entry(hass, entry)

    result = dict(await hass.config_entries.options.async_init(entry.entry_id))
    # A saved service that is gone is not suggested.
    key, _ = _notify_selector(result)
    assert key.description is None
    for service in ("send_message", "mobile_app_gone"):
        with pytest.raises(InvalidData):
            await hass.config_entries.options.async_configure(
                result["flow_id"],
                {CONF_ALLOWED_USERS: [hass_admin_user.id], CONF_NOTIFY_SERVICE: service},
            )


def _offered_user_ids(result: dict[str, Any]) -> set[str]:
    schema = result["data_schema"].schema
    selector = next(value for key, value in schema.items() if key == CONF_ALLOWED_USERS)
    return {option["value"] for option in selector.config["options"]}


@pytest.mark.parametrize("slug", [SLUG, "local_hearth_brain"])
def test_the_hostname_rule_is_the_supervisors(slug: str) -> None:
    """Pinned to Home Assistant's own rule where the hassio component can be imported."""
    pytest.importorskip("aiohasupervisor", reason="pytest-homeassistant ships hassio without it")
    from homeassistant.components.hassio import hostname_from_addon_slug  # noqa: PLC0415

    from custom_components.hearth_brain.config_flow import addon_hostname  # noqa: PLC0415

    assert addon_hostname(slug) == hostname_from_addon_slug(slug)


# The sandbox add-on (Task 4): a second instance, a second entry.


def sandbox_discovery(**config: Any) -> HassioServiceInfo:
    return HassioServiceInfo(
        config={
            "host": SANDBOX_HOST,
            "port": PORT,
            "secret": SANDBOX_SECRET,
            "addon": "Hearth Brain sandbox",
            **config,
        },
        name="Hearth Brain sandbox",
        slug=SANDBOX_SLUG,
        uuid=SANDBOX_UUID,
    )


async def test_sandbox_discovery_makes_a_second_entry(
    hass: HomeAssistant,
    hass_client: Any,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
) -> None:
    """sandboxDiscoveryMakesSecondEntry: production stays, the sandbox gets its own entry."""
    assert await async_setup_component(hass, "config", {})
    assert await async_setup_component(hass, DOMAIN, {})
    friend = await make_user(hass, "Friend")
    mock_snapshot(aioclient_mock, json=snapshot())
    production = make_entry([friend.id])
    await setup_entry(hass, production)
    mock_multi_brain(aioclient_mock, Instance.SANDBOX, accounts={"accounts": []})

    result = await start_discovery(hass, sandbox_discovery())
    assert result["type"] is FlowResultType.FORM
    assert result["description_placeholders"] == {
        "name": "Hearth Brain sandbox",
        "slug": SANDBOX_SLUG,
    }
    client = await hass_client()
    response = await client.post(f"/api/config/config_entries/flow/{result['flow_id']}", json={})
    assert (await response.json())["type"] == "create_entry"
    await hass.async_block_till_done()

    sandbox = entry_for(hass, Instance.SANDBOX)
    assert sandbox is not None
    assert sandbox.unique_id == "hearth_brain_sandbox"
    assert sandbox.title == "Hearth Brain sandbox"
    assert sandbox.data == {
        "host": SANDBOX_HOST,
        "port": PORT,
        "secret": SANDBOX_SECRET,
        "slug": SANDBOX_SLUG,
        "uuid": SANDBOX_UUID,
    }
    # Its own allowlist: the admin who confirmed it, not production's.
    assert sandbox.options == {CONF_ALLOWED_USERS: [hass_admin_user.id]}
    assert sandbox.state is ConfigEntryState.LOADED
    assert entry_for(hass, Instance.PRODUCTION) is production
    assert production.data == entry_data()
    assert production.options == {CONF_ALLOWED_USERS: [friend.id]}
    # The confirm checked the sandbox brain (and its role) with the sandbox's secret.
    sandbox_calls = [c for c in aioclient_mock.mock_calls if c[1].host == SANDBOX_HOST]
    assert str(sandbox_calls[0][1]) == f"{SANDBOX_BASE}/v1/brain"
    assert all(bearer_of(c) == f"Bearer {SANDBOX_SECRET}" for c in sandbox_calls)


async def test_a_sandbox_rediscovery_updates_only_the_sandbox_entry(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    mock_snapshot(aioclient_mock, json=snapshot())
    mock_multi_brain(aioclient_mock, Instance.SANDBOX, accounts={"accounts": []})
    production = make_entry([hass_admin_user.id])
    await setup_entry(hass, production)
    sandbox = make_entry([hass_admin_user.id], instance=Instance.SANDBOX)
    await setup_entry(hass, sandbox)

    result = await start_discovery(hass, sandbox_discovery(secret=NEW_SECRET))
    await hass.async_block_till_done()

    assert result["reason"] == "already_configured"
    assert sandbox.data["secret"] == NEW_SECRET
    assert production.data == entry_data()


async def test_wrong_addon_is_refused_within_the_sandbox(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    """Another repository's sandbox never re-points the sandbox entry; production is untouched."""
    mock_snapshot(aioclient_mock, json=snapshot())
    mock_multi_brain(aioclient_mock, Instance.SANDBOX, accounts={"accounts": []})
    production = make_entry([hass_admin_user.id])
    await setup_entry(hass, production)
    sandbox = make_entry([hass_admin_user.id], instance=Instance.SANDBOX)
    await setup_entry(hass, sandbox)
    foreign = "b1e8c065_hearth_brain_sandbox"

    result = await start_discovery(
        hass,
        HassioServiceInfo(
            config={"host": "b1e8c065-hearth-brain-sandbox", "port": PORT, "secret": NEW_SECRET},
            name="Hearth Brain sandbox",
            slug=foreign,
            uuid=SANDBOX_UUID,
        ),
    )

    assert result["reason"] == "wrong_addon"
    assert sandbox.data["slug"] == SANDBOX_SLUG
    assert production.data == entry_data()
    issues = ir.async_get(hass)
    issue = issues.async_get_issue(DOMAIN, "wrong_addon_sandbox")
    assert issue is not None
    assert issue.translation_key == "wrong_addon_sandbox"
    assert issue.translation_placeholders == {"configured": SANDBOX_SLUG, "other": foreign}
    # Production's own repair is not raised by the sandbox.
    assert issues.async_get_issue(DOMAIN, ISSUE_WRONG_ADDON) is None


async def test_a_sandbox_discovery_never_touches_the_production_entry(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    """The sandbox's slug is never production's 'wrong add-on': it is the other instance."""
    mock_snapshot(aioclient_mock, json=snapshot())
    production = make_entry([hass_admin_user.id])
    await setup_entry(hass, production)
    mock_multi_brain(aioclient_mock, Instance.SANDBOX, accounts={"accounts": []})

    result = await start_discovery(hass, sandbox_discovery())

    assert result["type"] is FlowResultType.FORM
    assert ir.async_get(hass).async_get_issue(DOMAIN, ISSUE_WRONG_ADDON) is None
    assert production.data == entry_data()


@pytest.mark.parametrize(
    ("instance", "role"),
    [(Instance.SANDBOX, "production"), (Instance.PRODUCTION, "sandbox"), (Instance.SANDBOX, 7)],
)
async def test_confirm_refuses_a_brain_of_the_other_role(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker, instance: Instance, role: object
) -> None:
    """The add-on's own role must be the slug's instance: a sandbox never answers as production."""
    info = brain_info(instance)
    info["role"] = role
    aioclient_mock.get(f"{base_of(instance)}/v1/brain", json=info)
    start = sandbox_discovery() if instance is Instance.SANDBOX else discovery()
    result = await start_discovery(hass, start)

    result = dict(await hass.config_entries.flow.async_configure(result["flow_id"], {}))

    assert result["type"] is FlowResultType.FORM
    assert result["errors"] == {"base": "wrong_role"}
    assert hass.config_entries.async_entries(DOMAIN) == []


async def test_confirm_accepts_a_multi_account_production_brain(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    """A 0.3 brain is checked on `/v1/brain`; its legacy snapshot is never needed."""
    mock_multi_brain(aioclient_mock, accounts={"accounts": []})
    result = await start_discovery(hass, discovery())

    result = dict(await hass.config_entries.flow.async_configure(result["flow_id"], {}))
    await hass.async_block_till_done()

    assert result["type"] is FlowResultType.CREATE_ENTRY
    assert not [c for c in aioclient_mock.mock_calls if str(c[1]) == SNAPSHOT_URL]


async def test_confirm_shows_cannot_connect_when_the_brain_answers_oddly(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    aioclient_mock.get(BRAIN_URL, status=500, json={"error": "boom"})
    result = await start_discovery(hass, discovery())

    result = dict(await hass.config_entries.flow.async_configure(result["flow_id"], {}))

    assert result["errors"] == {"base": "cannot_connect"}


async def test_a_sandbox_from_another_repository_is_refused(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    caplog: pytest.LogCaptureFixture,
) -> None:
    """The sandbox must come from production's own add-on repository (the same hash prefix)."""
    mock_snapshot(aioclient_mock, json=snapshot())
    await setup_entry(hass, make_entry([hass_admin_user.id]))
    caplog.clear()

    result = await start_discovery(
        hass,
        HassioServiceInfo(
            config={"host": "local-hearth-brain-sandbox", "port": PORT, "secret": SANDBOX_SECRET},
            name="Hearth Brain sandbox",
            slug="local_hearth_brain_sandbox",
            uuid=SANDBOX_UUID,
        ),
    )

    assert result["type"] is FlowResultType.ABORT
    assert result["reason"] == "wrong_repository"
    assert entry_for(hass, Instance.SANDBOX) is None
    assert hass.config_entries.flow.async_progress() == []
    warnings = [r for r in caplog.records if "another add-on repository" in r.getMessage()]
    assert len(warnings) == 1
    assert_never_logged(caplog, SANDBOX_SECRET)


async def test_production_from_another_repository_than_the_sandbox_is_refused(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    mock_multi_brain(aioclient_mock, Instance.SANDBOX, accounts={"accounts": []})
    await setup_entry(hass, make_entry([hass_admin_user.id], instance=Instance.SANDBOX))

    result = await start_discovery(hass, discovery(slug="local_hearth_brain"))

    assert result["reason"] == "wrong_repository"
    assert entry_for(hass, Instance.PRODUCTION) is None


async def test_a_local_sandbox_beside_a_local_production_is_accepted(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    aioclient_mock.get("http://local-hearth-brain:8099/v1/brain", status=404, text="")
    aioclient_mock.get("http://local-hearth-brain:8099/v1/accounts", status=404, text="")
    aioclient_mock.get("http://local-hearth-brain:8099/v1/snapshot", json=snapshot())
    local = make_entry([hass_admin_user.id])
    local.add_to_hass(hass)
    hass.config_entries.async_update_entry(
        local, data={**local.data, "slug": "local_hearth_brain", "host": "local-hearth-brain"}
    )

    result = await start_discovery(
        hass,
        HassioServiceInfo(
            config={"host": "local-hearth-brain-sandbox", "port": PORT, "secret": SANDBOX_SECRET},
            name="Hearth Brain sandbox",
            slug="local_hearth_brain_sandbox",
            uuid=SANDBOX_UUID,
        ),
    )

    assert result["type"] is FlowResultType.FORM


async def test_a_sandbox_without_production_may_come_from_any_repository(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    result = await start_discovery(
        hass,
        HassioServiceInfo(
            config={
                "host": "b1e8c065-hearth-brain-sandbox",
                "port": PORT,
                "secret": SANDBOX_SECRET,
            },
            name="Hearth Brain sandbox",
            slug="b1e8c065_hearth_brain_sandbox",
            uuid=SANDBOX_UUID,
        ),
    )

    assert result["type"] is FlowResultType.FORM


@pytest.mark.parametrize(
    "reply",
    [
        {"status": 404, "text": ""},
        {"status": 404, "json": {"error": "Not Found"}},
    ],
)
async def test_the_sandbox_confirm_needs_a_0_3_brain(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker, reply: dict[str, Any]
) -> None:
    """No 0.2 snapshot fallback for the sandbox: it must report role `sandbox`."""
    aioclient_mock.get(f"{SANDBOX_BASE}/v1/brain", **reply)
    aioclient_mock.get(f"{SANDBOX_BASE}/v1/snapshot", json=snapshot())
    result = await start_discovery(hass, sandbox_discovery())

    result = dict(await hass.config_entries.flow.async_configure(result["flow_id"], {}))

    assert result["errors"] == {"base": "brain_too_old"}
    assert not [c for c in aioclient_mock.mock_calls if c[1].path == "/v1/snapshot"]
