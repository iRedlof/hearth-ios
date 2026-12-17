"""The admin routes: `/api/hearth_brain/{instance}/admin/…` (spec §6), for the dashboard.

- `brain` (GET): the brain's `/v1/brain` (version, role, gate and IP hold).
- `health/daily` (GET `?date=yyyy-MM-dd`, brain 0.3.24): every account's daily self-check for
  that day, `{"date", "accounts":[{"account", "report"}]}`, read only. Only for a Home Assistant
  administrator on the allowlist (ruling F-54).
- `accounts` (GET, POST `{nickname}`) and `accounts/{id}` (PATCH `{nickname?, paused?}`,
  DELETE). A removal the brain accepted drops the account's email fingerprint (M2).
- `accounts/{id}/phones/{phoneId}` (DELETE): unlinks one phone by its opaque id (the summary's
  `phones[].id`); the brain answers 204, 404 `unknown-account` or 409 `not-bound`.
- `accounts/{id}/bindings/{installId}` (DELETE): unlinks one phone by its install id.
- `accounts/{id}/{snapshot,requests,command,credentials,locations,settings,push}`: today's
  routes, for that account.
- `accounts/{id}/location/stations` (GET, brain 0.3.6): the saved site's chargers from the
  brain's last map read; the brain makes no ChargePoint call for it.
- `accounts/{id}/events` (GET `?limit=1..100&before=<id>`, brain 0.3.22): the account's event
  timeline, newest first, read only: `{"events":[{id, at, kind, text, detail, source, tone}]}`
  (every request, ChargePoint call, state change, push and sign-in, kept 14 days). Only for a
  Home Assistant administrator on the allowlist (ruling F-54).

`{id}` must be an `AccountId` (`acc_` and 8 Crockford base32 characters), `{phoneId}` 12
Crockford base32 characters and `{installId}` a UUID: the route patterns admit nothing else (no
`/`, `.`, `%` or extra segment), so any other path is Home Assistant's 404 and never reaches a
brain. Query keys are today's allowlists. A brain without these routes (0.2.x) answers 501
`{"error":"brain-too-old"}`.
"""

from __future__ import annotations

from typing import Final

from aiohttp import web

from .const import (
    ACCOUNT_ID_PATTERN,
    ACCOUNTS_PATH,
    BRAIN_PATH,
    EVENTS_QUERY_KEYS,
    HEALTH_DAILY_QUERY_KEYS,
    LOCATIONS_QUERY_KEYS,
    PHONE_ID_PATTERN,
    REQUESTS_QUERY_KEYS,
    SNAPSHOT_QUERY_KEYS,
    UUID_PATTERN,
)
from .credentials import fixed_account, forget_credentials, save_credentials
from .fingerprints import async_get_registry
from .instances import INSTANCE_SEGMENT
from .proxy import BrainView, Upstream

_ROOT: Final = f"/api/hearth_brain/{INSTANCE_SEGMENT}/admin"
_ACCOUNT: Final = f"{_ROOT}/accounts/{{account_id:{ACCOUNT_ID_PATTERN}}}"


def _account_path(request: web.Request, route: str = "") -> str:
    """The brain's path for the request's account (the route pattern validated the id)."""
    account_id = request.match_info["account_id"]
    return f"{ACCOUNTS_PATH}/{account_id}{route}"


class AdminView(BrainView):
    versioned = True


class AdminBrainView(AdminView):
    url = f"{_ROOT}/brain"
    name = "api:hearth_brain:admin:brain"

    async def get(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "GET", BRAIN_PATH)


class AdminDailyHealthView(AdminView):
    url = f"{_ROOT}/health/daily"
    name = "api:hearth_brain:admin:health_daily"
    requires_ha_admin = True

    async def get(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(
            request, "GET", "/v1/health/daily", query_keys=HEALTH_DAILY_QUERY_KEYS
        )


class AdminAccountsView(AdminView):
    url = f"{_ROOT}/accounts"
    name = "api:hearth_brain:admin:accounts"

    async def get(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "GET", ACCOUNTS_PATH)

    async def post(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "POST", ACCOUNTS_PATH, with_body=True)


class AdminAccountView(AdminView):
    url = _ACCOUNT
    name = "api:hearth_brain:admin:account"

    async def patch(self, request: web.Request, **match: str) -> web.Response:
        return await self.forward(request, "PATCH", _account_path(request), with_body=True)

    async def delete(self, request: web.Request, **match: str) -> web.Response:
        """Removes the account; a 2xx also drops its email fingerprint.

        The lock is not held across the brain's call: account ids are never reused, so a
        fingerprint recorded for this account meanwhile is stale either way.
        """
        target = self.target(request)
        if isinstance(target, web.Response):
            return target
        upstream = Upstream("DELETE", _account_path(request))
        reply = await self.send(target, upstream)
        if isinstance(reply, web.Response):
            return reply
        if 200 <= reply.status < 300:
            registry = await async_get_registry(target.hass)
            async with registry.lock:
                await registry.async_drop(target.instance, [request.match_info["account_id"]])
        return self.answer(target, upstream, reply)


class AdminPhoneView(AdminView):
    url = f"{_ACCOUNT}/phones/{{phone_id:{PHONE_ID_PATTERN}}}"
    name = "api:hearth_brain:admin:phone"

    async def delete(self, request: web.Request, **match: str) -> web.Response:
        path = _account_path(request, f"/phones/{request.match_info['phone_id']}")
        return await self.forward(request, "DELETE", path)


class AdminBindingView(AdminView):
    url = f"{_ACCOUNT}/bindings/{{install_id:{UUID_PATTERN}}}"
    name = "api:hearth_brain:admin:binding"

    async def delete(self, request: web.Request, **match: str) -> web.Response:
        install_id = request.match_info["install_id"].lower()
        path = _account_path(request, f"/bindings/{install_id}")
        return await self.forward(request, "DELETE", path)


class AdminSnapshotView(AdminView):
    url = f"{_ACCOUNT}/snapshot"
    name = "api:hearth_brain:admin:snapshot"

    async def get(self, request: web.Request, **match: str) -> web.Response:
        path = _account_path(request, "/snapshot")
        return await self.forward(request, "GET", path, query_keys=SNAPSHOT_QUERY_KEYS)


class AdminRequestsView(AdminView):
    url = f"{_ACCOUNT}/requests"
    name = "api:hearth_brain:admin:requests"

    async def get(self, request: web.Request, **match: str) -> web.Response:
        path = _account_path(request, "/requests")
        return await self.forward(request, "GET", path, query_keys=REQUESTS_QUERY_KEYS)


class AdminCommandView(AdminView):
    url = f"{_ACCOUNT}/command"
    name = "api:hearth_brain:admin:command"

    async def post(self, request: web.Request, **match: str) -> web.Response:
        path = _account_path(request, "/command")
        return await self.forward(request, "POST", path, with_body=True)


class AdminCredentialsView(AdminView):
    url = f"{_ACCOUNT}/credentials"
    name = "api:hearth_brain:admin:credentials"

    async def post(self, request: web.Request, **match: str) -> web.Response:
        resolver = fixed_account(request.match_info["account_id"])
        path = _account_path(request, "/credentials")
        return await save_credentials(self, request, path, resolver)

    async def delete(self, request: web.Request, **match: str) -> web.Response:
        resolver = fixed_account(request.match_info["account_id"])
        path = _account_path(request, "/credentials")
        return await forget_credentials(self, request, path, resolver)


class AdminLocationsView(AdminView):
    url = f"{_ACCOUNT}/locations"
    name = "api:hearth_brain:admin:locations"

    async def get(self, request: web.Request, **match: str) -> web.Response:
        path = _account_path(request, "/locations")
        return await self.forward(request, "GET", path, query_keys=LOCATIONS_QUERY_KEYS)


class AdminLocationStationsView(AdminView):
    url = f"{_ACCOUNT}/location/stations"
    name = "api:hearth_brain:admin:location_stations"

    async def get(self, request: web.Request, **match: str) -> web.Response:
        path = _account_path(request, "/location/stations")
        return await self.forward(request, "GET", path)


class AdminEventsView(AdminView):
    url = f"{_ACCOUNT}/events"
    name = "api:hearth_brain:admin:events"
    requires_ha_admin = True

    async def get(self, request: web.Request, **match: str) -> web.Response:
        path = _account_path(request, "/events")
        return await self.forward(request, "GET", path, query_keys=EVENTS_QUERY_KEYS)


class AdminSettingsView(AdminView):
    url = f"{_ACCOUNT}/settings"
    name = "api:hearth_brain:admin:settings"

    async def put(self, request: web.Request, **match: str) -> web.Response:
        path = _account_path(request, "/settings")
        return await self.forward(request, "PUT", path, with_body=True)


class AdminPushView(AdminView):
    url = f"{_ACCOUNT}/push"
    name = "api:hearth_brain:admin:push"

    async def post(self, request: web.Request, **match: str) -> web.Response:
        path = _account_path(request, "/push/register")
        return await self.forward(request, "POST", path, with_body=True)


ADMIN_VIEWS: Final = (
    AdminBrainView,
    AdminDailyHealthView,
    AdminAccountsView,
    AdminAccountView,
    AdminPhoneView,
    AdminBindingView,
    AdminSnapshotView,
    AdminRequestsView,
    AdminCommandView,
    AdminCredentialsView,
    AdminLocationsView,
    AdminLocationStationsView,
    AdminEventsView,
    AdminSettingsView,
    AdminPushView,
)
