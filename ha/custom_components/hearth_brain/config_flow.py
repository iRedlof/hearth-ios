"""Set up from the add-on's Supervisor discovery; the allowlist is edited in the options.

- Discovery: `{"host": <add-on hostname>, "port": 8099, "secret": <64 hex>}`. The first one is
  confirmed by an admin, after a check that the add-on accepts the secret; the admin who confirms
  is the first allowlisted user. A later one (the add-on rotated its secret, or moved) updates
  the entry and reloads it without a new confirm.
- Options: `allowed_users`, picked from the people in Home Assistant (admins and non-admins;
  never a system-generated or inactive user).
"""

from __future__ import annotations

import re
from typing import Any, Final

import probatio
from homeassistant.auth.models import User
from homeassistant.components.http.const import KEY_HASS_USER
from homeassistant.config_entries import (
    ConfigEntry,
    ConfigFlow,
    ConfigFlowResult,
    OptionsFlow,
)
from homeassistant.core import HomeAssistant, callback
from homeassistant.helpers.http import current_request
from homeassistant.helpers.selector import (
    SelectOptionDict,
    SelectSelector,
    SelectSelectorConfig,
    SelectSelectorMode,
)
from homeassistant.helpers.service_info.hassio import HassioServiceInfo

from .api import BrainBadReply, BrainClient, BrainConnection, BrainSecretMismatch, BrainUnreachable
from .const import (
    CONF_ALLOWED_USERS,
    CONF_HOST,
    CONF_PORT,
    CONF_SECRET,
    DOMAIN,
    LOGGER,
    NAME,
    SNAPSHOT_PATH,
)
from .redact import register_secret

# One label per DNS name part; the Supervisor names add-on containers like `a0d7b954-hearth-brain`.
_HOSTNAME: Final = re.compile(
    r"^(?=.{1,253}$)[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"
    r"(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$"
)
# brain/Sources/BrainCore/Server/BrainSecret.swift: 32 random bytes as lowercase hex.
_SECRET: Final = re.compile(r"^[0-9a-f]{64}$")
_MAX_PORT: Final = 65535


def connection_from_discovery(config: dict[str, Any]) -> BrainConnection | None:
    """The discovery's connection details, or None when any of them is not valid."""
    host = config.get(CONF_HOST)
    port = config.get(CONF_PORT)
    secret = config.get(CONF_SECRET)
    if not isinstance(host, str) or not _HOSTNAME.match(host):
        return None
    if isinstance(port, bool) or not isinstance(port, int) or not 0 < port <= _MAX_PORT:
        return None
    if not isinstance(secret, str) or not _SECRET.match(secret):
        return None
    return BrainConnection(host=host, port=port, secret=secret)


def is_person(user: User) -> bool:
    """A user who may be allowlisted: active and not system-generated (admin or not)."""
    return user.is_active and not user.system_generated


def confirming_user_id() -> str | None:
    """The signed-in person whose request is submitting this flow step, if any."""
    request = current_request.get()
    user = None if request is None else request.get(KEY_HASS_USER)
    return user.id if isinstance(user, User) and is_person(user) else None


class HearthBrainConfigFlow(ConfigFlow, domain=DOMAIN):
    """Supervisor discovery only: the add-on is the one way to get the connection details."""

    VERSION = 1

    def __init__(self) -> None:
        self._connection: BrainConnection | None = None

    @staticmethod
    @callback
    def async_get_options_flow(config_entry: ConfigEntry) -> HearthBrainOptionsFlow:
        return HearthBrainOptionsFlow()

    async def async_step_hassio(self, discovery_info: HassioServiceInfo) -> ConfigFlowResult:
        connection = connection_from_discovery(discovery_info.config)
        if connection is None:
            LOGGER.warning("Ignored a Hearth Brain discovery with invalid connection details")
            return self.async_abort(reason="invalid_discovery_info")
        register_secret(connection.secret)
        # One brain per Home Assistant: a rediscovery always updates the one entry.
        await self.async_set_unique_id(DOMAIN)
        self._abort_if_unique_id_configured(
            updates={
                CONF_HOST: connection.host,
                CONF_PORT: connection.port,
                CONF_SECRET: connection.secret,
            }
        )
        self._connection = connection
        self.context["title_placeholders"] = {"name": discovery_info.name or NAME}
        return await self.async_step_hassio_confirm()

    async def async_step_hassio_confirm(
        self, user_input: dict[str, Any] | None = None
    ) -> ConfigFlowResult:
        errors: dict[str, str] = {}
        if user_input is not None and self._connection is not None:
            errors = await _check(self.hass, self._connection)
            if not errors:
                return self._create_entry(self._connection)
        self._set_confirm_only()
        return self.async_show_form(step_id="hassio_confirm", errors=errors)

    def _create_entry(self, connection: BrainConnection) -> ConfigFlowResult:
        user_id = confirming_user_id()
        if user_id is None:
            LOGGER.warning(
                "No signed-in person confirmed the Hearth Brain setup; nobody is allowed to use "
                "its views until someone is added in the integration's options"
            )
        return self.async_create_entry(
            title=NAME,
            data={
                CONF_HOST: connection.host,
                CONF_PORT: connection.port,
                CONF_SECRET: connection.secret,
            },
            options={CONF_ALLOWED_USERS: [] if user_id is None else [user_id]},
        )


async def _check(hass: HomeAssistant, connection: BrainConnection) -> dict[str, str]:
    """Errors for the confirm form: the add-on must answer the snapshot with this secret."""
    try:
        reply = await BrainClient(hass, connection).request("GET", SNAPSHOT_PATH)
        if reply.status == 200:
            reply.json_object()
            return {}
    except BrainSecretMismatch:
        return {"base": "invalid_auth"}
    except BrainUnreachable, BrainBadReply:
        return {"base": "cannot_connect"}
    return {"base": "cannot_connect"}


class HearthBrainOptionsFlow(OptionsFlow):
    """Who may use the views."""

    async def async_step_init(self, user_input: dict[str, Any] | None = None) -> ConfigFlowResult:
        people = [user for user in await self.hass.auth.async_get_users() if is_person(user)]
        errors: dict[str, str] = {}
        if user_input is not None:
            chosen = list(dict.fromkeys(user_input.get(CONF_ALLOWED_USERS, [])))
            if chosen:
                return self.async_create_entry(data={CONF_ALLOWED_USERS: chosen})
            errors[CONF_ALLOWED_USERS] = "no_users"
        known = {user.id for user in people}
        current = [
            user_id
            for user_id in self.config_entry.options.get(CONF_ALLOWED_USERS, [])
            if user_id in known
        ]
        schema = probatio.Schema(
            {
                probatio.Required(CONF_ALLOWED_USERS, default=current): SelectSelector(
                    SelectSelectorConfig(
                        options=[
                            SelectOptionDict(value=user.id, label=user.name or user.id)
                            for user in sorted(people, key=lambda u: (u.name or "").casefold())
                        ],
                        multiple=True,
                        mode=SelectSelectorMode.LIST,
                    )
                )
            }
        )
        return self.async_show_form(step_id="init", data_schema=schema, errors=errors)
