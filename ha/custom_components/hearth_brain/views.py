"""The allowlisted views the Hearth app and ha-dashboard call (spec §5.4).

`/api/hearth_brain/{snapshot,requests,command,credentials}` take any Home Assistant sign-in
(OAuth or a long-lived token) and pass through only a person on the entry's `allowed_users`.
Each forwards the request to the add-on with the shared bearer:

- 2xx, and the brain's 400, 409, 413 and 429 refusals, pass through with their JSON body;
- a timeout, a connection error, a 401 (secret mismatch) or no enabled config entry is 503
  `{"error":"brain unreachable"}`;
- anything else (a 5xx, a reply that is not JSON) is 502 `{"error":"brain error"}`.

The integration only forwards: it adds no command, and the brain enforces watch-only. Request
bodies, the bearer and the brain's replies are never logged.
"""

from __future__ import annotations

from collections.abc import Mapping
from http import HTTPStatus
from typing import Any, Final

from aiohttp import web
from homeassistant.auth.models import User
from homeassistant.components.http.const import KEY_HASS_USER
from homeassistant.config_entries import ConfigEntry
from homeassistant.core import HomeAssistant, callback
from homeassistant.helpers.http import KEY_HASS, HomeAssistantView

from .api import BrainBadReply, BrainClient, BrainConnection, BrainReply, BrainUnreachable
from .const import (
    COMMAND_PATH,
    CONF_ALLOWED_USERS,
    CREDENTIALS_PATH,
    DOMAIN,
    LOGGER,
    MAX_BODY_BYTES,
    REQUESTS_PATH,
    REQUESTS_QUERY_KEYS,
    SNAPSHOT_PATH,
)

UNREACHABLE: Final = {"error": "brain unreachable"}
BRAIN_ERROR: Final = {"error": "brain error"}
FORBIDDEN: Final = {"error": "forbidden"}
TOO_LARGE: Final = {"error": "The request body is too large"}
# Brain refusals the caller should see as they are.
PASSED_THROUGH_REFUSALS: Final = frozenset({400, 409, 413, 429})
_NO_STORE: Final = {"Cache-Control": "no-store"}


class BodyTooLarge(Exception):
    """The caller's body is over MAX_BODY_BYTES."""


@callback
def async_register_views(hass: HomeAssistant) -> None:
    """Once per Home Assistant run (views cannot be unregistered)."""
    for view in (SnapshotView(), RequestsView(), CommandView(), CredentialsView()):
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
    LOGGER.warning("The Hearth Brain add-on answered %s", reply.status)
    return _json(view, BRAIN_ERROR, HTTPStatus.BAD_GATEWAY)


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
        return _relay(self, reply)


class SnapshotView(BrainView):
    """`GET /api/hearth_brain/snapshot`: the dashboard's BrainSnapshot."""

    url = "/api/hearth_brain/snapshot"
    name = "api:hearth_brain:snapshot"

    async def get(self, request: web.Request) -> web.Response:
        return await self.forward(request, "GET", SNAPSHOT_PATH)


class RequestsView(BrainView):
    """`GET /api/hearth_brain/requests?filter=all|failed|dropped&limit=1..500`."""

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
