"""What every view shares: the instance's entry, the allowlist, one forwarded call, the reply.

- The `{instance}` path segment (`production` or `sandbox`; a view without one is production)
  picks the config entry. The allowlist checked is that entry's, and the call goes to that
  entry's add-on with that entry's secret: a request never reaches the other instance.
- 2xx, and the brain's 400, 409, 413, 423, 429 and 501 refusals, pass through with their JSON
  body.
- Some replies pass through only with their exact body: 502 `{"error":"chargepoint
  unavailable"}`, 503 `{"error":"brain starting"}` and 404 `{"error":"unknown-account"}`.
- On the phone and admin routes (`versioned`), any other 404 is a brain from before 0.3: 501
  `{"error":"brain-too-old"}`, so the app falls back to the legacy routes.
- A change the brain accepted (a 2xx to anything but a GET) refreshes that instance's
  entities at once.
- A timeout, a connection error, a 401 (secret mismatch) or no enabled entry is 503
  `{"error":"brain unreachable"}`; anything else is 502 `{"error":"brain error"}`.

Request bodies, headers, the bearer and the brain's replies are never logged.
"""

from __future__ import annotations

from collections.abc import Awaitable, Callable, Mapping
from dataclasses import dataclass, field
from http import HTTPStatus
from typing import Any, ClassVar, Final

from aiohttp import web
from homeassistant.auth.models import User
from homeassistant.components.http.const import KEY_HASS_USER
from homeassistant.config_entries import ConfigEntry, ConfigEntryState
from homeassistant.core import HomeAssistant, callback
from homeassistant.helpers.http import KEY_HASS, HomeAssistantView

from .api import BrainBadReply, BrainClient, BrainConnection, BrainReply, BrainUnreachable
from .const import CONF_ALLOWED_USERS, LOGGER, MAX_BODY_BYTES
from .coordinator import HearthBrainCoordinator
from .instances import Instance, entry_for

UNREACHABLE: Final = {"error": "brain unreachable"}
BRAIN_ERROR: Final = {"error": "brain error"}
BRAIN_TOO_OLD: Final = {"error": "brain-too-old"}
FORBIDDEN: Final = {"error": "forbidden"}
TOO_LARGE: Final = {"error": "The request body is too large"}
# Brain refusals the caller should see as they are (423: the account is paused; 501: a brain
# too old for the route).
PASSED_THROUGH_REFUSALS: Final = frozenset({400, 409, 413, 423, 429, 501})
# Replies the caller words differently (BrainAPIPolicy), passed through only with exactly this
# body.
PASSED_THROUGH_EXACT: Final[Mapping[int, str]] = {
    HTTPStatus.NOT_FOUND: "unknown-account",
    HTTPStatus.BAD_GATEWAY: "chargepoint unavailable",
    HTTPStatus.SERVICE_UNAVAILABLE: "brain starting",
}
_NO_STORE: Final = {"Cache-Control": "no-store"}


class BodyTooLarge(Exception):
    """The caller's body is over MAX_BODY_BYTES."""


class BrainRefused(Exception):
    """The brain answered a call made on the caller's behalf with anything but its 200.

    The view relays that reply by the module docstring's rules (a 503 `brain starting` passes
    through), and the caller's own call is not made.
    """

    def __init__(self, reply: BrainReply) -> None:
        super().__init__(f"The brain answered {reply.status}")
        self.reply = reply


def require_ok(reply: BrainReply) -> None:
    """`BrainRefused` unless 200; another 2xx is `BrainBadReply` (never relayed as success)."""
    if reply.status == HTTPStatus.OK:
        return
    if 200 <= reply.status < 300:
        raise BrainBadReply(f"The brain answered {reply.status}, not 200")
    raise BrainRefused(reply)


def is_allowed(user: User | None, entry: ConfigEntry) -> bool:
    """A real, active person on the entry's allowlist; never a system-generated user."""
    if user is None or user.system_generated or not user.is_active:
        return False
    allowed = entry.options.get(CONF_ALLOWED_USERS, [])
    return isinstance(allowed, list) and user.id in allowed


async def read_body(request: web.Request, limit: int = MAX_BODY_BYTES) -> bytes:
    """The caller's body, at most `limit` bytes, read without buffering more."""
    if request.content_length is not None and request.content_length > limit:
        raise BodyTooLarge
    chunks: list[bytes] = []
    size = 0
    async for chunk in request.content.iter_chunked(1024):
        size += len(chunk)
        if size > limit:
            raise BodyTooLarge
        chunks.append(chunk)
    return b"".join(chunks)


def json_response(view: HomeAssistantView, body: Mapping[str, Any], status: int) -> web.Response:
    return view.json(body, status, headers=_NO_STORE)


def _has_exact_body(reply: BrainReply) -> bool:
    reason = PASSED_THROUGH_EXACT.get(reply.status)
    if reason is None:
        return False
    try:
        return reply.json_object() == {"error": reason}
    except BrainBadReply:
        return False


def relay(view: HomeAssistantView, reply: BrainReply, *, versioned: bool) -> web.Response:
    """The brain's answer as the caller sees it (module docstring)."""
    if reply.status == HTTPStatus.NO_CONTENT:
        return web.Response(status=reply.status, headers=_NO_STORE)
    if 200 <= reply.status < 300 or reply.status in PASSED_THROUGH_REFUSALS:
        try:
            return json_response(view, reply.json_object(), reply.status)
        except BrainBadReply:
            LOGGER.warning("The Hearth Brain add-on answered %s without a JSON body", reply.status)
            return json_response(view, BRAIN_ERROR, HTTPStatus.BAD_GATEWAY)
    if _has_exact_body(reply):
        LOGGER.debug("The Hearth Brain add-on answered %s with its own reason", reply.status)
        return json_response(view, reply.json_object(), reply.status)
    if versioned and reply.status == HTTPStatus.NOT_FOUND:
        LOGGER.debug("The Hearth Brain add-on has no such route; it is older than 0.3")
        return json_response(view, BRAIN_TOO_OLD, HTTPStatus.NOT_IMPLEMENTED)
    LOGGER.warning("The Hearth Brain add-on answered %s", reply.status)
    return json_response(view, BRAIN_ERROR, HTTPStatus.BAD_GATEWAY)


@callback
def refresh_after_change(hass: HomeAssistant, entry: ConfigEntry) -> None:
    """Polls the entry's brain now, so its entities show an accepted change without waiting."""
    coordinator = getattr(entry, "runtime_data", None)
    if entry.state is not ConfigEntryState.LOADED or not isinstance(
        coordinator, HearthBrainCoordinator
    ):
        return
    # QA-72: a command (a join among them) opens a 60 s window of 3 s polls, so the lease it
    # sets reaches the entities within 3 s.
    coordinator.poll_fast_for()
    entry.async_create_task(
        hass, coordinator.async_request_refresh(), "hearth_brain refresh after a change"
    )


@dataclass(frozen=True, slots=True)
class Target:
    """The instance a request named, its entry, the allowlisted caller, the entry's client and
    the headers this route adds."""

    hass: HomeAssistant
    instance: Instance
    entry: ConfigEntry
    user: User
    client: BrainClient
    headers: Mapping[str, str]


@dataclass(frozen=True, slots=True)
class Upstream:
    """One call to the brain."""

    method: str
    path: str
    query: Mapping[str, str] = field(default_factory=dict)
    body: bytes | None = None

    @property
    def is_change(self) -> bool:
        """Anything but a read: an accepted one refreshes the entities at once."""
        return self.method != "GET"


# The account a credentials call acts on, from the instance's client and the route's headers.
type AccountResolver = Callable[[BrainClient, Mapping[str, str]], Awaitable[str | None]]


class BrainView(HomeAssistantView):
    """Instance, allowlist, then one forwarded call (module docstring).

    Home Assistant passes the path's parameters to each handler as keywords (`**match`); the
    handlers read them from `request.match_info`, which the route patterns already validated.
    """

    requires_auth = True
    cors_allowed = False
    # The phone and admin routes are 0.3's: a brain's other 404 there is `brain-too-old`.
    versioned: ClassVar[bool] = False
    # Ruling F-54: a route that shows every account's history (the event timeline, the daily
    # self-check) is for a Home Assistant administrator on the allowlist, not any allowlisted
    # person.
    requires_ha_admin: ClassVar[bool] = False
    # The largest body this route takes (the phone's diagnostics upload takes more).
    max_body_bytes: ClassVar[int] = MAX_BODY_BYTES
    # Whether an accepted change polls the entry's brain at once (a diagnostics upload changes no
    # entity).
    refreshes_after_change: ClassVar[bool] = True

    def target(self, request: web.Request) -> Target | web.Response:
        """The request's instance and entry, or the refusal (503 without one, 403, 400)."""
        hass = request.app[KEY_HASS]
        instance = Instance(request.match_info.get("instance", Instance.PRODUCTION))
        entry = entry_for(hass, instance)
        if entry is None:
            # Removed or disabled: there is no brain to reach (and no allowlist to check).
            return json_response(self, UNREACHABLE, HTTPStatus.SERVICE_UNAVAILABLE)
        user: User | None = request.get(KEY_HASS_USER)
        if user is None or not is_allowed(user, entry):
            LOGGER.debug("Refused %s for a user who is not allowlisted", self.url)
            return json_response(self, FORBIDDEN, HTTPStatus.FORBIDDEN)
        if self.requires_ha_admin and not user.is_admin:
            LOGGER.debug("Refused %s for an allowlisted user who is not an administrator", self.url)
            return json_response(self, FORBIDDEN, HTTPStatus.FORBIDDEN)
        headers = self.upstream_headers(request, user)
        if isinstance(headers, web.Response):
            return headers
        client = BrainClient(hass, BrainConnection.from_data(entry.data), instance=instance)
        return Target(
            hass=hass, instance=instance, entry=entry, user=user, client=client, headers=headers
        )

    def upstream_headers(
        self, request: web.Request, user: User
    ) -> Mapping[str, str] | web.Response:
        """The headers this route adds (none; the phone routes add the install's), or a 400."""
        return {}

    async def body_of(self, request: web.Request) -> bytes | web.Response:
        """The caller's body, or the 413."""
        try:
            return await read_body(request, self.max_body_bytes)
        except BodyTooLarge:
            return json_response(self, TOO_LARGE, HTTPStatus.REQUEST_ENTITY_TOO_LARGE)

    async def send(self, target: Target, upstream: Upstream) -> BrainReply | web.Response:
        """The brain's reply, or the 503 when it did not answer."""
        method = upstream.method
        try:
            reply = await target.client.request(
                method,
                upstream.path,
                query=upstream.query,
                body=upstream.body,
                headers=target.headers,
            )
        except BrainUnreachable as err:
            LOGGER.debug("%s %s: %s", method, self.url, err)
            return json_response(self, UNREACHABLE, HTTPStatus.SERVICE_UNAVAILABLE)
        LOGGER.debug("%s %s: the brain answered %s", method, self.url, reply.status)
        return reply

    def answer(self, target: Target, upstream: Upstream, reply: BrainReply) -> web.Response:
        """The relayed reply; an accepted change polls the entry's brain at once."""
        if self.refreshes_after_change and upstream.is_change and 200 <= reply.status < 300:
            refresh_after_change(target.hass, target.entry)
        return relay(self, reply, versioned=self.versioned)

    async def resolve(self, resolver: AccountResolver, target: Target) -> str | web.Response | None:
        """The account a credentials call acts on (None: no account), or the refusal."""
        try:
            return await resolver(target.client, target.headers)
        except BrainRefused as refused:
            LOGGER.debug("%s: the account lookup answered %s", self.url, refused.reply.status)
            return relay(self, refused.reply, versioned=self.versioned)
        except BrainUnreachable as err:
            LOGGER.debug("%s: the account could not be resolved: %s", self.url, err)
            return json_response(self, UNREACHABLE, HTTPStatus.SERVICE_UNAVAILABLE)
        except BrainBadReply:
            LOGGER.warning("%s: the brain's account reply is not what it promises", self.url)
            return json_response(self, BRAIN_ERROR, HTTPStatus.BAD_GATEWAY)

    async def forward(
        self,
        request: web.Request,
        method: str,
        path: str,
        *,
        query_keys: tuple[str, ...] = (),
        with_body: bool = False,
    ) -> web.Response:
        """One call to the instance's brain with only the allowlisted query keys."""
        target = self.target(request)
        if isinstance(target, web.Response):
            return target
        body = await self.body_of(request) if with_body else None
        if isinstance(body, web.Response):
            return body
        query = {key: request.query[key] for key in query_keys if key in request.query}
        upstream = Upstream(method, path, query, body)
        reply = await self.send(target, upstream)
        if isinstance(reply, web.Response):
            return reply
        return self.answer(target, upstream, reply)
