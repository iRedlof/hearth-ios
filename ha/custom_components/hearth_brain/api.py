"""The add-on's internal API, as the coordinator and the views call it.

- Every call carries `Authorization: Bearer <secret>`, never follows a redirect and times out
  after 10 s.
- A timeout or connection error is `BrainUnreachable`.
- A 401 (the shared secret no longer matches) is `BrainSecretMismatch`, a `BrainUnreachable`
  too: it is reported once per instance (one log line and that instance's repair issue,
  `report_secret_mismatch`) and cleared by the instance's next authorized answer
  (`clear_secret_mismatch`).
- The only headers sent are the bearer, `Accept`, `Content-Type` with a body, and the extra
  headers the caller names (the phone routes' `X-Hearth-Install` and `X-Hearth-User`): nothing
  from the caller's own request is ever copied.
- Any other answer is returned as it is; the caller decides what it means.

No request body, header or reply body is ever logged.
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass
from typing import Any, Final

import aiohttp
from homeassistant.core import HomeAssistant, callback
from homeassistant.helpers import issue_registry as ir
from homeassistant.helpers.aiohttp_client import async_get_clientsession
from homeassistant.util.json import json_loads
from yarl import URL

from .const import (
    CONF_HOST,
    CONF_PORT,
    CONF_SECRET,
    DOMAIN,
    ISSUE_SECRET_MISMATCH,
    LOGGER,
    REQUEST_TIMEOUT_SECONDS,
)
from .instances import Instance
from .redact import register_secret

_TIMEOUT: Final = aiohttp.ClientTimeout(total=REQUEST_TIMEOUT_SECONDS)
_JSON: Final = "application/json"


class BrainUnreachable(Exception):
    """The add-on did not answer (stopped, restarting, timed out) or refused the secret."""


class BrainSecretMismatch(BrainUnreachable):
    """The add-on answered 401: the secret in the config entry is not the add-on's."""


class BrainBadReply(Exception):
    """The add-on answered something that is not the JSON it promises."""


@dataclass(frozen=True, slots=True)
class BrainReply:
    """One answer from the add-on."""

    status: int
    body: bytes

    def json_object(self) -> dict[str, Any]:
        """The body as a JSON object, or `BrainBadReply`."""
        try:
            value = json_loads(self.body)
        except ValueError as err:
            raise BrainBadReply("The brain's reply is not JSON") from err
        if not isinstance(value, dict):
            raise BrainBadReply("The brain's reply is not a JSON object")
        return value


@dataclass(frozen=True, slots=True)
class BrainConnection:
    """Where the add-on is and its shared secret (from the Supervisor discovery)."""

    host: str
    port: int
    secret: str

    @classmethod
    def from_data(cls, data: Mapping[str, Any]) -> BrainConnection:
        return cls(
            host=str(data[CONF_HOST]), port=int(data[CONF_PORT]), secret=str(data[CONF_SECRET])
        )

    def url(self, path: str, query: Mapping[str, str] | None = None) -> URL:
        return URL.build(scheme="http", host=self.host, port=self.port, path=path, query=query)


class BrainClient:
    """Calls the add-on with the shared session."""

    def __init__(
        self,
        hass: HomeAssistant,
        connection: BrainConnection,
        *,
        instance: Instance,
        track_secret_mismatch: bool = True,
    ) -> None:
        """`track_secret_mismatch=False` (the setup check) leaves the repair issue alone."""
        self._hass = hass
        self._connection = connection
        self._instance = instance
        self._track_secret_mismatch = track_secret_mismatch
        self._session = async_get_clientsession(hass)
        register_secret(connection.secret)

    @property
    def instance(self) -> Instance:
        """The instance this client calls."""
        return self._instance

    async def request(
        self,
        method: str,
        path: str,
        *,
        query: Mapping[str, str] | None = None,
        body: bytes | None = None,
        headers: Mapping[str, str] | None = None,
    ) -> BrainReply:
        """One call; `BrainUnreachable` (or `BrainSecretMismatch`) when there is no usable reply."""
        headers = {
            **(headers or {}),
            "Authorization": f"Bearer {self._connection.secret}",
            "Accept": _JSON,
        }
        if body is not None:
            headers["Content-Type"] = _JSON
        try:
            async with self._session.request(
                method,
                self._connection.url(path, query),
                headers=headers,
                data=body,
                timeout=_TIMEOUT,
                allow_redirects=False,
            ) as response:
                reply = BrainReply(status=response.status, body=await response.read())
        except (TimeoutError, aiohttp.ClientError) as err:
            # The exception's text is not logged: it can quote the URL or the request.
            raise BrainUnreachable(f"The brain did not answer ({type(err).__name__})") from None
        if reply.status == 401:
            if self._track_secret_mismatch:
                report_secret_mismatch(self._hass, self._instance)
            raise BrainSecretMismatch("The brain refused the shared secret")
        if self._track_secret_mismatch:
            clear_secret_mismatch(self._hass, self._instance)
        return reply


@callback
def report_secret_mismatch(hass: HomeAssistant, instance: Instance) -> None:
    """One log line and the instance's repair issue, only when it is not already raised."""
    issue_id = instance.scoped(ISSUE_SECRET_MISMATCH)
    issues = ir.async_get(hass)
    if issues.async_get_issue(DOMAIN, issue_id) is not None:
        return
    LOGGER.error(
        "The %s add-on refused the shared secret; restart the add-on so it publishes its "
        "discovery again",
        instance.label,
    )
    ir.async_create_issue(
        hass,
        DOMAIN,
        issue_id,
        is_fixable=False,
        is_persistent=False,
        severity=ir.IssueSeverity.ERROR,
        translation_key=issue_id,
    )


@callback
def clear_secret_mismatch(hass: HomeAssistant, instance: Instance) -> None:
    """The instance's add-on accepted the secret again."""
    issue_id = instance.scoped(ISSUE_SECRET_MISMATCH)
    issues = ir.async_get(hass)
    if issues.async_get_issue(DOMAIN, issue_id) is None:
        return
    LOGGER.info("The %s add-on accepts the shared secret again", instance.label)
    ir.async_delete_issue(hass, DOMAIN, issue_id)
