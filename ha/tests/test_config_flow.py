"""Config flow: Supervisor discovery, rediscovery and the allowlist options flow."""

from __future__ import annotations

from typing import Any

import pytest
from aiohttp import ClientConnectionError
from homeassistant.auth.models import User
from homeassistant.config_entries import SOURCE_HASSIO, ConfigEntryState
from homeassistant.core import HomeAssistant
from homeassistant.data_entry_flow import FlowResultType, InvalidData
from homeassistant.helpers.service_info.hassio import HassioServiceInfo
from homeassistant.setup import async_setup_component

from custom_components.hearth_brain.const import CONF_ALLOWED_USERS, DOMAIN

from .helpers import (
    HOST,
    NEW_SECRET,
    PORT,
    SECRET,
    SNAPSHOT_URL,
    AiohttpClientMocker,
    assert_never_logged,
    bearer_of,
    make_entry,
    setup_entry,
    snapshot,
)


def discovery(**config: Any) -> HassioServiceInfo:
    """The Supervisor's discovery message for the add-on."""
    return HassioServiceInfo(
        config={"host": HOST, "port": PORT, "secret": SECRET, **config},
        name="Hearth Brain",
        slug="a0d7b954_hearth_brain",
        uuid="5b3c1d1e2f3a4b5c6d7e8f9a0b1c2d3e",
    )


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
    aioclient_mock.get(SNAPSHOT_URL, json=snapshot())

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
    assert entry.data == {"host": HOST, "port": PORT, "secret": SECRET}
    assert entry.options == {CONF_ALLOWED_USERS: [hass_admin_user.id]}
    assert entry.state is ConfigEntryState.LOADED
    # The confirm step checked the brain with the bearer before creating the entry.
    assert aioclient_mock.mock_calls
    assert all(bearer_of(call) == f"Bearer {SECRET}" for call in aioclient_mock.mock_calls)


async def test_confirm_without_a_signed_in_user_allowlists_nobody(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    """A confirm that does not come from a signed-in user's request fails closed."""
    aioclient_mock.get(SNAPSHOT_URL, json=snapshot())
    result = await start_discovery(hass, discovery())

    result = dict(await hass.config_entries.flow.async_configure(result["flow_id"], {}))

    assert result["type"] is FlowResultType.CREATE_ENTRY
    assert result["options"] == {CONF_ALLOWED_USERS: []}


async def test_confirm_shows_cannot_connect_and_recovers(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    aioclient_mock.get(SNAPSHOT_URL, exc=ClientConnectionError())
    result = await start_discovery(hass, discovery())

    result = dict(await hass.config_entries.flow.async_configure(result["flow_id"], {}))
    assert result["type"] is FlowResultType.FORM
    assert result["errors"] == {"base": "cannot_connect"}

    aioclient_mock.clear_requests()
    aioclient_mock.get(SNAPSHOT_URL, json=snapshot())
    result = dict(await hass.config_entries.flow.async_configure(result["flow_id"], {}))
    assert result["type"] is FlowResultType.CREATE_ENTRY


async def test_confirm_shows_invalid_auth_on_secret_mismatch(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    aioclient_mock.get(SNAPSHOT_URL, status=401)
    result = await start_discovery(hass, discovery())

    result = dict(await hass.config_entries.flow.async_configure(result["flow_id"], {}))

    assert result["type"] is FlowResultType.FORM
    assert result["errors"] == {"base": "invalid_auth"}


async def test_confirm_shows_cannot_connect_on_a_brain_error(
    hass: HomeAssistant, aioclient_mock: AiohttpClientMocker
) -> None:
    aioclient_mock.get(SNAPSHOT_URL, status=500, json={"error": "boom"})
    result = await start_discovery(hass, discovery())

    result = dict(await hass.config_entries.flow.async_configure(result["flow_id"], {}))

    assert result["type"] is FlowResultType.FORM
    assert result["errors"] == {"base": "cannot_connect"}


@pytest.mark.parametrize(
    "config",
    [
        {"host": ""},
        {"host": "bad host/../x"},
        {"host": None},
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
    aioclient_mock.get(SNAPSHOT_URL, json=snapshot())
    entry = make_entry([hass_admin_user.id])
    await setup_entry(hass, entry)
    assert entry.state is ConfigEntryState.LOADED
    aioclient_mock.clear_requests()
    aioclient_mock.get("http://b1e8c065-hearth-brain:8099/v1/snapshot", json=snapshot())

    result = await start_discovery(hass, discovery(host="b1e8c065-hearth-brain", secret=NEW_SECRET))
    await hass.async_block_till_done()

    assert result["type"] is FlowResultType.ABORT
    assert result["reason"] == "already_configured"
    assert entry.data == {"host": "b1e8c065-hearth-brain", "port": PORT, "secret": NEW_SECRET}
    assert entry.options == {CONF_ALLOWED_USERS: [hass_admin_user.id]}
    assert entry.state is ConfigEntryState.LOADED
    # The reload fetched from the new address with the new secret.
    assert aioclient_mock.call_count >= 1
    call = aioclient_mock.mock_calls[-1]
    assert str(call[1]) == "http://b1e8c065-hearth-brain:8099/v1/snapshot"
    assert bearer_of(call) == f"Bearer {NEW_SECRET}"
    assert hass.config_entries.flow.async_progress() == []
    assert_never_logged(caplog, SECRET, NEW_SECRET)


async def test_rediscovery_reloads_an_entry_waiting_to_retry(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    """The add-on was down at setup; its discovery brings the entry up."""
    aioclient_mock.get(SNAPSHOT_URL, exc=ClientConnectionError())
    entry = make_entry([hass_admin_user.id])
    await setup_entry(hass, entry)
    assert entry.state is ConfigEntryState.SETUP_RETRY

    aioclient_mock.clear_requests()
    aioclient_mock.get(SNAPSHOT_URL, json=snapshot())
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
    aioclient_mock.get(SNAPSHOT_URL, json=snapshot())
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
    aioclient_mock.get(SNAPSHOT_URL, json=snapshot())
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


def _offered_user_ids(result: dict[str, Any]) -> set[str]:
    schema = result["data_schema"].schema
    selector = next(value for key, value in schema.items() if key == CONF_ALLOWED_USERS)
    return {option["value"] for option in selector.config["options"]}
