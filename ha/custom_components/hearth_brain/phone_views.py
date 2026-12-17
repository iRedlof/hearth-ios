"""The phone routes: `/api/hearth_brain/{instance}/phone/…` (spec §6, ruling M1).

They act on the account the phone's install is bound to, which the brain resolves from
`X-Hearth-Install`:

- the app sends its install id (`CpPushIdentity.installId`) as `X-Hearth-Install`; exactly one,
  a UUID, or the view answers 400 without calling the brain;
- nothing from the caller's own headers is forwarded, so a caller's `X-Hearth-*` (a spoofed
  `X-Hearth-User`, say) never reaches the brain. The integration sets `X-Hearth-Install` (the
  validated id, in lowercase) and `X-Hearth-User` (the signed-in Home Assistant user) itself;
- a 404 from the brain (0.2.x has no phone routes) is 501 `{"error":"brain-too-old"}`.

`link` reads (GET), makes (POST: create an account or pick an unbound one) and drops (DELETE)
this install's binding. `location/stations` (GET, brain 0.3.6) reads the bound account's saved
site's chargers from the brain's last map read; it takes no query, so no account can be named.
`diagnostics` (POST, brain 0.3.26) uploads the phone's own record into the bound account's event
journal: a body of at most 64 KB (the other routes take 4 KB), and no entity refresh after it.
The install id and the user id are never logged.
"""

from __future__ import annotations

import re
from collections.abc import Mapping
from http import HTTPStatus
from typing import Final

from aiohttp import web
from homeassistant.auth.models import User

from .const import (
    DIAGNOSTICS_MAX_BODY_BYTES,
    INSTALL_HEADER,
    LOCATIONS_QUERY_KEYS,
    PHONE_PATH,
    REQUESTS_QUERY_KEYS,
    SNAPSHOT_QUERY_KEYS,
    USER_HEADER,
    UUID_PATTERN,
)
from .credentials import forget_credentials, phone_account, save_credentials
from .instances import INSTANCE_SEGMENT
from .proxy import BrainView, json_response

_UUID: Final = re.compile(UUID_PATTERN)
_ROOT: Final = f"/api/hearth_brain/{INSTANCE_SEGMENT}/phone"
BAD_INSTALL: Final = {"error": f"{INSTALL_HEADER} must be the app's install id (a UUID)"}


def install_headers(request: web.Request, user: User) -> dict[str, str] | None:
    """The only headers a phone route sends; None without exactly one valid install id."""
    values = request.headers.getall(INSTALL_HEADER, [])
    if len(values) != 1 or not _UUID.fullmatch(values[0]):
        return None
    return {INSTALL_HEADER: values[0].lower(), USER_HEADER: user.id}


class PhoneView(BrainView):
    """One phone route: the install's headers, then the brain's `/v1/phone/<route>`."""

    versioned = True

    def upstream_headers(
        self, request: web.Request, user: User
    ) -> Mapping[str, str] | web.Response:
        headers = install_headers(request, user)
        if headers is None:
            return json_response(self, BAD_INSTALL, HTTPStatus.BAD_REQUEST)
        return headers


class PhoneSnapshotView(PhoneView):
    url = f"{_ROOT}/snapshot"
    name = "api:hearth_brain:phone:snapshot"

    async def get(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(
            request, "GET", f"{PHONE_PATH}/snapshot", query_keys=SNAPSHOT_QUERY_KEYS
        )


class PhoneRequestsView(PhoneView):
    url = f"{_ROOT}/requests"
    name = "api:hearth_brain:phone:requests"

    async def get(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(
            request, "GET", f"{PHONE_PATH}/requests", query_keys=REQUESTS_QUERY_KEYS
        )


class PhoneCommandView(PhoneView):
    """`watchOnlyOff` here needs `"confirmed": true` (M7); the brain enforces it."""

    url = f"{_ROOT}/command"
    name = "api:hearth_brain:phone:command"

    async def post(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "POST", f"{PHONE_PATH}/command", with_body=True)


class PhoneCredentialsView(PhoneView):
    url = f"{_ROOT}/credentials"
    name = "api:hearth_brain:phone:credentials"

    async def post(self, request: web.Request, **match: str) -> web.Response:
        return await save_credentials(self, request, f"{PHONE_PATH}/credentials", phone_account)

    async def delete(self, request: web.Request, **match: str) -> web.Response:
        return await forget_credentials(self, request, f"{PHONE_PATH}/credentials", phone_account)


class PhoneLocationsView(PhoneView):
    url = f"{_ROOT}/locations"
    name = "api:hearth_brain:phone:locations"

    async def get(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(
            request, "GET", f"{PHONE_PATH}/locations", query_keys=LOCATIONS_QUERY_KEYS
        )


class PhoneLocationStationsView(PhoneView):
    url = f"{_ROOT}/location/stations"
    name = "api:hearth_brain:phone:location_stations"

    async def get(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "GET", f"{PHONE_PATH}/location/stations")


class PhoneSettingsView(PhoneView):
    url = f"{_ROOT}/settings"
    name = "api:hearth_brain:phone:settings"

    async def put(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "PUT", f"{PHONE_PATH}/settings", with_body=True)


class PhonePushView(PhoneView):
    url = f"{_ROOT}/push"
    name = "api:hearth_brain:phone:push"

    async def post(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "POST", f"{PHONE_PATH}/push/register", with_body=True)


class PhoneDiagnosticsView(PhoneView):
    url = f"{_ROOT}/diagnostics"
    name = "api:hearth_brain:phone:diagnostics"
    max_body_bytes = DIAGNOSTICS_MAX_BODY_BYTES
    refreshes_after_change = False

    async def post(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "POST", f"{PHONE_PATH}/diagnostics", with_body=True)


class PhoneLinkView(PhoneView):
    url = f"{_ROOT}/link"
    name = "api:hearth_brain:phone:link"

    async def get(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "GET", f"{PHONE_PATH}/link")

    async def post(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "POST", f"{PHONE_PATH}/link", with_body=True)

    async def delete(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "DELETE", f"{PHONE_PATH}/link")


PHONE_VIEWS: Final = (
    PhoneSnapshotView,
    PhoneRequestsView,
    PhoneCommandView,
    PhoneCredentialsView,
    PhoneLocationsView,
    PhoneLocationStationsView,
    PhoneSettingsView,
    PhonePushView,
    PhoneDiagnosticsView,
    PhoneLinkView,
)
