"""The allowlisted views the Hearth app and ha-dashboard call (spec §5.4).

`/api/hearth_brain/{snapshot,requests,command,credentials,locations,settings,push,push_key}`
take any Home Assistant sign-in (OAuth or a long-lived token) and pass through only a person on
the entry's `allowed_users`. Each forwards the request to the add-on with the shared bearer:

- 2xx, and the brain's 400, 409, 413 and 429 refusals, pass through with their JSON body;
- the brain's own outages pass through only with their exact reason: 502
  `{"error":"chargepoint unavailable"}` (a locations search) and 503
  `{"error":"brain starting"}` (a settings change before boot);
- a timeout, a connection error, a 401 (secret mismatch) or no enabled config entry is 503
  `{"error":"brain unreachable"}`;
- anything else (a 5xx, a reply that is not JSON) is 502 `{"error":"brain error"}`.

A command or settings change the brain accepted (2xx) refreshes the entities at once.

`push` forwards the phone's push tokens and `push_key` the owner's APNs key (Phase 3b): both are
secrets, forwarded as they are and never logged, like the ChargePoint password.

The integration only forwards: it adds no command, and the brain enforces watch-only (a
settings body naming `watchOnly` is the brain's 400). Request bodies, the bearer and the
brain's replies are never logged.
"""

from __future__ import annotations

from collections.abc import Mapping
from http import HTTPStatus
from typing import Any, Final

from aiohttp import web
from homeassistant.auth.models import User
from homeassistant.components.http.const import KEY_HASS_USER
from homeassistant.config_entries import ConfigEntry, ConfigEntryState
from homeassistant.core import HomeAssistant, callback
from homeassistant.helpers.http import KEY_HASS, HomeAssistantView

from .api import BrainBadReply, BrainClient, BrainConnection, BrainReply, BrainUnreachable
from .const import (
    COMMAND_PATH,
    CONF_ALLOWED_USERS,
    CREDENTIALS_PATH,
    DOMAIN,
    LOCATIONS_PATH,
    LOCATIONS_QUERY_KEYS,
    LOGGER,
    MAX_BODY_BYTES,
    PUSH_KEY_PATH,
    PUSH_REGISTER_PATH,
    REQUESTS_PATH,
    REQUESTS_QUERY_KEYS,
    SETTINGS_PATH,
    SNAPSHOT_PATH,
    SNAPSHOT_QUERY_KEYS,
)
from .coordinator import HearthBrainCoordinator

UNREACHABLE: Final = {"error": "brain unreachable"}
BRAIN_ERROR: Final = {"error": "brain error"}
FORBIDDEN: Final = {"error": "forbidden"}
TOO_LARGE: Final = {"error": "The request body is too large"}
# Brain refusals the caller should see as they are.
PASSED_THROUGH_REFUSALS: Final = frozenset({400, 409, 413, 429})
# The brain's outages the caller words differently (BrainAPIPolicy), passed through only with
# exactly this body.
PASSED_THROUGH_OUTAGES: Final[Mapping[int, str]] = {
    HTTPStatus.BAD_GATEWAY: "chargepoint unavailable",
    HTTPStatus.SERVICE_UNAVAILABLE: "brain starting",
}
_NO_STORE: Final = {"Cache-Control": "no-store"}
# Calls that change what the snapshot shows: an accepted one refreshes the entities at once.
REFRESHED_PATHS: Final = frozenset({COMMAND_PATH, SETTINGS_PATH})


class BodyTooLarge(Exception):
    """The caller's body is over MAX_BODY_BYTES."""


@callback
def async_register_views(hass: HomeAssistant) -> None:
    """Once per Home Assistant run (views cannot be unregistered)."""
    views = (
        SnapshotView(),
        RequestsView(),
        CommandView(),
        CredentialsView(),
        LocationsView(),
        SettingsView(),
        PushView(),
        PushKeyView(),
    )
    for view in views:
        hass.http.register_view(view)


def is_allowed(user: User | None, entry: ConfigEntry) -> bool:
    """A real, active person on the entry's allowlist; never a system-generated user."""
    if user is None or user.system_generated or not user.is_active:
        return False
    allowed = entry.options.get(CONF_ALLOWED_USERS, [])
    return isinstance(allowed, list) and user.id in allowed


def configured_entry(hass: HomeAssistant) -> ConfigEntry | None:
    """The integration's entry, unless it is disabled (ignored entries are not returned)."""
    entries = hass.config_entries.async_entries(
        DOMAIN, include_ignore=False, include_disabled=False
    )
    return entries[0] if entries else None


async def read_body(request: web.Request) -> bytes:
    """The caller's body, at most MAX_BODY_BYTES, read without buffering more."""
    if request.content_length is not None and request.content_length > MAX_BODY_BYTES:
        raise BodyTooLarge
    chunks: list[bytes] = []
    size = 0
    async for chunk in request.content.iter_chunked(1024):
        size += len(chunk)
        if size > MAX_BODY_BYTES:
            raise BodyTooLarge
        chunks.append(chunk)
    return b"".join(chunks)


def _json(view: HomeAssistantView, body: Mapping[str, Any], status: int) -> web.Response:
    return view.json(body, status, headers=_NO_STORE)


def _is_passed_through_outage(reply: BrainReply) -> bool:
    reason = PASSED_THROUGH_OUTAGES.get(reply.status)
    if reason is None:
        return False
    try:
        return reply.json_object() == {"error": reason}
    except BrainBadReply:
        return False


def _relay(view: HomeAssistantView, reply: BrainReply) -> web.Response:
    """The brain's answer as the caller sees it (module docstring)."""
    if reply.status == HTTPStatus.NO_CONTENT:
        return web.Response(status=reply.status, headers=_NO_STORE)
    if 200 <= reply.status < 300 or reply.status in PASSED_THROUGH_REFUSALS:
        try:
            return _json(view, reply.json_object(), reply.status)
        except BrainBadReply:
            LOGGER.warning("The Hearth Brain add-on answered %s without a JSON body", reply.status)
            return _json(view, BRAIN_ERROR, HTTPStatus.BAD_GATEWAY)
    if _is_passed_through_outage(reply):
        LOGGER.debug("The Hearth Brain add-on answered %s with its own reason", reply.status)
        return _json(view, reply.json_object(), reply.status)
    LOGGER.warning("The Hearth Brain add-on answered %s", reply.status)
    return _json(view, BRAIN_ERROR, HTTPStatus.BAD_GATEWAY)


@callback
def refresh_after_change(hass: HomeAssistant, entry: ConfigEntry) -> None:
    """Polls the snapshot now, so the entities show an accepted change without waiting 15 s."""
    coordinator = getattr(entry, "runtime_data", None)
    if entry.state is not ConfigEntryState.LOADED or not isinstance(
        coordinator, HearthBrainCoordinator
    ):
        return
    entry.async_create_task(
        hass, coordinator.async_request_refresh(), "hearth_brain refresh after a change"
    )


class BrainView(HomeAssistantView):
    """Allowlist check, then one forwarded call."""

    requires_auth = True
    cors_allowed = False

    async def forward(
        self,
        request: web.Request,
        method: str,
        path: str,
        *,
        query: Mapping[str, str] | None = None,
        with_body: bool = False,
    ) -> web.Response:
        hass = request.app[KEY_HASS]
        entry = configured_entry(hass)
        if entry is None:
            # Removed or disabled: there is no brain to reach (and no allowlist to check).
            return _json(self, UNREACHABLE, HTTPStatus.SERVICE_UNAVAILABLE)
        user: User | None = request.get(KEY_HASS_USER)
        if not is_allowed(user, entry):
            LOGGER.debug("Refused %s %s for a user who is not allowlisted", method, self.url)
            return _json(self, FORBIDDEN, HTTPStatus.FORBIDDEN)
        body: bytes | None = None
        if with_body:
            try:
                body = await read_body(request)
            except BodyTooLarge:
                return _json(self, TOO_LARGE, HTTPStatus.REQUEST_ENTITY_TOO_LARGE)
        client = BrainClient(hass, BrainConnection.from_data(entry.data))
        try:
            reply = await client.request(method, path, query=query, body=body)
        except BrainUnreachable as err:
            LOGGER.debug("%s %s: %s", method, self.url, err)
            return _json(self, UNREACHABLE, HTTPStatus.SERVICE_UNAVAILABLE)
        LOGGER.debug("%s %s: the brain answered %s", method, self.url, reply.status)
        if path in REFRESHED_PATHS and 200 <= reply.status < 300:
            refresh_after_change(hass, entry)
        return _relay(self, reply)


class SnapshotView(BrainView):
    """`GET /api/hearth_brain/snapshot?client=iphone|dashboard`: the dashboard's BrainSnapshot."""

    url = "/api/hearth_brain/snapshot"
    name = "api:hearth_brain:snapshot"

    async def get(self, request: web.Request) -> web.Response:
        query = {key: request.query[key] for key in SNAPSHOT_QUERY_KEYS if key in request.query}
        return await self.forward(request, "GET", SNAPSHOT_PATH, query=query)


class RequestsView(BrainView):
    """`GET /api/hearth_brain/requests?filter=all|failed|dropped&limit=1..500&before=<id>`."""

    url = "/api/hearth_brain/requests"
    name = "api:hearth_brain:requests"

    async def get(self, request: web.Request) -> web.Response:
        query = {key: request.query[key] for key in REQUESTS_QUERY_KEYS if key in request.query}
        return await self.forward(request, "GET", REQUESTS_PATH, query=query)


class CommandView(BrainView):
    """`POST /api/hearth_brain/command` `{"command","source","requestId"}`."""

    url = "/api/hearth_brain/command"
    name = "api:hearth_brain:command"

    async def post(self, request: web.Request) -> web.Response:
        return await self.forward(request, "POST", COMMAND_PATH, with_body=True)


class CredentialsView(BrainView):
    """`POST` saves the ChargePoint email and password in the add-on; `DELETE` forgets them."""

    url = "/api/hearth_brain/credentials"
    name = "api:hearth_brain:credentials"

    async def post(self, request: web.Request) -> web.Response:
        return await self.forward(request, "POST", CREDENTIALS_PATH, with_body=True)

    async def delete(self, request: web.Request) -> web.Response:
        return await self.forward(request, "DELETE", CREDENTIALS_PATH)


class LocationsView(BrainView):
    """`GET /api/hearth_brain/locations?lat=&lon=`: the ChargePoint sites near a point."""

    url = "/api/hearth_brain/locations"
    name = "api:hearth_brain:locations"

    async def get(self, request: web.Request) -> web.Response:
        query = {key: request.query[key] for key in LOCATIONS_QUERY_KEYS if key in request.query}
        return await self.forward(request, "GET", LOCATIONS_PATH, query=query)


class SettingsView(BrainView):
    """`PUT /api/hearth_brain/settings` with any of `{location, acceptMode, alerts}`."""

    url = "/api/hearth_brain/settings"
    name = "api:hearth_brain:settings"

    async def put(self, request: web.Request) -> web.Response:
        return await self.forward(request, "PUT", SETTINGS_PATH, with_body=True)


class PushView(BrainView):
    """`POST /api/hearth_brain/push`: the phone's push tokens (its whole push state)."""

    url = "/api/hearth_brain/push"
    name = "api:hearth_brain:push"

    async def post(self, request: web.Request) -> web.Response:
        return await self.forward(request, "POST", PUSH_REGISTER_PATH, with_body=True)


class PushKeyView(BrainView):
    """`PUT` keeps the owner's APNs key in the add-on; `DELETE` forgets it."""

    url = "/api/hearth_brain/push_key"
    name = "api:hearth_brain:push_key"

    async def put(self, request: web.Request) -> web.Response:
        return await self.forward(request, "PUT", PUSH_KEY_PATH, with_body=True)

    async def delete(self, request: web.Request) -> web.Response:
        return await self.forward(request, "DELETE", PUSH_KEY_PATH)
