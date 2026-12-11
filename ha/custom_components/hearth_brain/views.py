"""The allowlisted views the Hearth app and ha-dashboard call (spec §5.4, 0.3 §6).

Every view takes any Home Assistant sign-in (OAuth or a long-lived token) and passes through
only a person on the allowlist of the entry its `{instance}` names (proxy.py), then forwards
to that instance's add-on with its shared bearer:

- `/api/hearth_brain/{instance}/{snapshot,requests,command,credentials,locations,settings,push,
  push_key}` (`{instance}` is `production` or `sandbox`; anything else is a 404) call the
  brain's legacy routes, which act on the account bound first. The unprefixed
  `/api/hearth_brain/…` views are production's, for today's app and dashboard builds; they
  stay until the brain's 0.3.1 drops the legacy routes.
- `…/{instance}/phone/…` (phone_views.py) act on the account the phone's install is bound to.
- `…/{instance}/admin/…` (admin_views.py) cover the brain, its accounts and each account.

Any change the brain accepted (a 2xx to anything but a GET) refreshes that instance's
entities at once. `push` forwards the phone's push tokens and `push_key` the owner's APNs key:
both are secrets, forwarded as they are and never logged, like the ChargePoint password.

The integration only forwards: it adds no command, and the brain enforces watch-only (a
settings body naming `watchOnly` is the brain's 400). Request bodies, the bearer and the
brain's replies are never logged.
"""

from __future__ import annotations

from typing import Final

from aiohttp import web
from homeassistant.core import HomeAssistant, callback
from homeassistant.helpers.http import HomeAssistantView

from .admin_views import ADMIN_VIEWS
from .const import (
    COMMAND_PATH,
    CREDENTIALS_PATH,
    LOCATIONS_PATH,
    LOCATIONS_QUERY_KEYS,
    PUSH_KEY_PATH,
    PUSH_REGISTER_PATH,
    REQUESTS_PATH,
    REQUESTS_QUERY_KEYS,
    SETTINGS_PATH,
    SNAPSHOT_PATH,
    SNAPSHOT_QUERY_KEYS,
)
from .credentials import forget_credentials, legacy_account, save_credentials
from .instances import INSTANCE_SEGMENT
from .phone_views import PHONE_VIEWS
from .proxy import BrainView, is_allowed

__all__ = ["async_register_views", "is_allowed"]

_ROOT: Final = "/api/hearth_brain"


def _urls(route: str) -> tuple[str, list[str]]:
    """The instance's URL, and the unprefixed one that is production's."""
    return f"{_ROOT}/{INSTANCE_SEGMENT}/{route}", [f"{_ROOT}/{route}"]


@callback
def async_register_views(hass: HomeAssistant) -> None:
    """Once per Home Assistant run (views cannot be unregistered)."""
    views: tuple[HomeAssistantView, ...] = (
        SnapshotView(),
        RequestsView(),
        CommandView(),
        CredentialsView(),
        LocationsView(),
        SettingsView(),
        PushView(),
        PushKeyView(),
        *(view() for view in PHONE_VIEWS),
        *(view() for view in ADMIN_VIEWS),
    )
    for view in views:
        hass.http.register_view(view)


class SnapshotView(BrainView):
    """`GET …/snapshot?client=iphone|dashboard`: the dashboard's BrainSnapshot."""

    url, extra_urls = _urls("snapshot")
    name = "api:hearth_brain:snapshot"

    async def get(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "GET", SNAPSHOT_PATH, query_keys=SNAPSHOT_QUERY_KEYS)


class RequestsView(BrainView):
    """`GET …/requests?filter=all|failed|dropped&limit=1..500&before=<id>`."""

    url, extra_urls = _urls("requests")
    name = "api:hearth_brain:requests"

    async def get(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "GET", REQUESTS_PATH, query_keys=REQUESTS_QUERY_KEYS)


class CommandView(BrainView):
    """`POST …/command` `{"command","source","requestId"}`."""

    url, extra_urls = _urls("command")
    name = "api:hearth_brain:command"

    async def post(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "POST", COMMAND_PATH, with_body=True)


class CredentialsView(BrainView):
    """`POST` saves the ChargePoint email and password in the add-on; `DELETE` forgets them."""

    url, extra_urls = _urls("credentials")
    name = "api:hearth_brain:credentials"

    async def post(self, request: web.Request, **match: str) -> web.Response:
        return await save_credentials(self, request, CREDENTIALS_PATH, legacy_account)

    async def delete(self, request: web.Request, **match: str) -> web.Response:
        return await forget_credentials(self, request, CREDENTIALS_PATH, legacy_account)


class LocationsView(BrainView):
    """`GET …/locations?lat=&lon=`: the ChargePoint sites near a point."""

    url, extra_urls = _urls("locations")
    name = "api:hearth_brain:locations"

    async def get(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "GET", LOCATIONS_PATH, query_keys=LOCATIONS_QUERY_KEYS)


class SettingsView(BrainView):
    """`PUT …/settings` with any of `{location, acceptMode, alerts}`."""

    url, extra_urls = _urls("settings")
    name = "api:hearth_brain:settings"

    async def put(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "PUT", SETTINGS_PATH, with_body=True)


class PushView(BrainView):
    """`POST …/push`: the phone's push tokens (its whole push state)."""

    url, extra_urls = _urls("push")
    name = "api:hearth_brain:push"

    async def post(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "POST", PUSH_REGISTER_PATH, with_body=True)


class PushKeyView(BrainView):
    """`PUT` keeps the owner's APNs key in the instance's add-on; `DELETE` forgets it."""

    url, extra_urls = _urls("push_key")
    name = "api:hearth_brain:push_key"

    async def put(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "PUT", PUSH_KEY_PATH, with_body=True)

    async def delete(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "DELETE", PUSH_KEY_PATH)
