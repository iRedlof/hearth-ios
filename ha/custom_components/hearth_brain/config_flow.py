"""Set up from the add-on's Supervisor discovery; the allowlist is edited in the options.

- Discovery: the Supervisor sets `slug` and `uuid`; the add-on posts
  `{"host", "port", "secret"}`. Any add-on may list `discovery: [hearth_brain]`, so a
  discovery is accepted only from a Hearth Brain add-on (`(<8-hex>|local)_hearth_brain`, or
  the same with `_sandbox`), and only when `host` is exactly that add-on's container hostname.
- The slug names the instance (instances.py): production and the sandbox each get one entry
  (unique id `hearth_brain`, unchanged from 0.2, and `hearth_brain_sandbox`), each with its own
  secret and allowlist.
- The first discovery of an instance is confirmed by an admin, after a check that the add-on
  accepts the secret and, from a 0.3 brain, reports the slug's role; the admin who confirms is
  the entry's first allowlisted user.
- Both instances come from one add-on repository: a discovery whose repository prefix (the
  8-hex hash, or `local`) is not the other instance's entry's aborts with `wrong_repository`.
- A later discovery from the same add-on (it rotated its secret) updates its entry and reloads
  it without a new confirm; one from a different add-on of the same instance never re-points
  the entry: it aborts with `wrong_addon`, one warning line and that instance's repair issue.
- A discovery from the same add-on while its first flow is still unconfirmed updates that flow.
- Options: `allowed_users`, picked from the people in Home Assistant (admins and non-admins;
  never a system-generated or inactive user), and an optional `notify_service` that also gets
  each brain alert (ruling P4), picked from the `notify.*` services there are now.
"""

from __future__ import annotations

import re
from collections.abc import Mapping
from dataclasses import dataclass
from typing import Any, Final, Self

import probatio
from homeassistant.auth.models import User
from homeassistant.components.http.const import KEY_HASS_USER
from homeassistant.config_entries import (
    SOURCE_IGNORE,
    ConfigEntry,
    ConfigFlow,
    ConfigFlowResult,
    OptionsFlow,
)
from homeassistant.core import HomeAssistant, callback
from homeassistant.helpers import issue_registry as ir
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
    BRAIN_PATH,
    CONF_ALLOWED_USERS,
    CONF_HOST,
    CONF_NOTIFY_SERVICE,
    CONF_PORT,
    CONF_SECRET,
    CONF_SLUG,
    CONF_UUID,
    DOMAIN,
    ISSUE_WRONG_ADDON,
    LOGGER,
    NAME,
    NOTIFY_DOMAIN,
    SNAPSHOT_PATH,
    UNOFFERED_NOTIFY_SERVICES,
)
from .instances import Instance, instance_of_slug
from .redact import register_secret

# A Supervisor discovery id (`Discovery.uuid.hex`).
_DISCOVERY_UUID: Final = re.compile(r"^[0-9a-f]{32}$")
# brain/Sources/BrainCore/Server/BrainSecret.swift: 32 random bytes as lowercase hex.
_SECRET: Final = re.compile(r"^[0-9a-f]{64}$")
_MAX_PORT: Final = 65535


def addon_hostname(slug: str) -> str:
    """The add-on's container hostname, as the Supervisor names it.

    The same rule as `homeassistant.components.hassio.hostname_from_addon_slug`, which is not
    imported because the hassio component pulls in the Supervisor client.
    """
    return slug.replace("_", "-")


@dataclass(frozen=True, slots=True)
class Discovered:
    """A discovery that passed every check."""

    connection: BrainConnection
    slug: str
    uuid: str
    instance: Instance

    def entry_data(self) -> dict[str, Any]:
        return {
            CONF_HOST: self.connection.host,
            CONF_PORT: self.connection.port,
            CONF_SECRET: self.connection.secret,
            CONF_SLUG: self.slug,
            CONF_UUID: self.uuid,
        }


def repository_of(slug: str) -> str:
    """The Supervisor slug's repository part: the 8-hex hash, or `local`."""
    return slug.split("_", 1)[0]


def discovered_from(info: HassioServiceInfo) -> Discovered | None:
    """The discovery if it is the Hearth Brain add-on's and its details are valid, else None.

    The host must be exactly the add-on's own container hostname: never an IP literal, another
    container or an outside name.
    """
    slug, uuid = info.slug, info.uuid
    instance = instance_of_slug(slug)
    if not isinstance(slug, str) or instance is None:
        return None
    if not isinstance(uuid, str) or not _DISCOVERY_UUID.match(uuid):
        return None
    host = info.config.get(CONF_HOST)
    port = info.config.get(CONF_PORT)
    secret = info.config.get(CONF_SECRET)
    if host != addon_hostname(slug):
        return None
    if isinstance(port, bool) or not isinstance(port, int) or not 0 < port <= _MAX_PORT:
        return None
    if not isinstance(secret, str) or not _SECRET.match(secret):
        return None
    return Discovered(
        connection=BrainConnection(host=host, port=port, secret=secret),
        slug=slug,
        uuid=uuid,
        instance=instance,
    )


def is_person(user: User) -> bool:
    """A user who may be allowlisted: active and not system-generated (admin or not)."""
    return user.is_active and not user.system_generated


def confirming_user_id() -> str | None:
    """The signed-in person whose request is submitting this flow step, if any."""
    request = current_request.get()
    user = None if request is None else request.get(KEY_HASS_USER)
    return user.id if isinstance(user, User) and is_person(user) else None


@callback
def report_wrong_addon(
    hass: HomeAssistant, instance: Instance, configured: str, other: str
) -> None:
    """One warning line and the instance's repair, only when it is not raised already."""
    issue_id = instance.scoped(ISSUE_WRONG_ADDON)
    if ir.async_get(hass).async_get_issue(DOMAIN, issue_id) is not None:
        return
    LOGGER.warning(
        "Ignored a %s discovery from another add-on (%s); the integration stays connected to %s",
        instance.label,
        other,
        configured,
    )
    ir.async_create_issue(
        hass,
        DOMAIN,
        issue_id,
        is_fixable=False,
        is_persistent=False,
        severity=ir.IssueSeverity.WARNING,
        translation_key=issue_id,
        translation_placeholders={"configured": configured, "other": other},
    )


class HearthBrainConfigFlow(ConfigFlow, domain=DOMAIN):
    """Supervisor discovery only: the add-on is the one way to get the connection details."""

    VERSION = 1

    def __init__(self) -> None:
        self._discovered: Discovered | None = None
        self._placeholders: dict[str, str] = {"name": NAME, "slug": ""}

    @staticmethod
    @callback
    def async_get_options_flow(config_entry: ConfigEntry) -> HearthBrainOptionsFlow:
        return HearthBrainOptionsFlow()

    async def async_step_hassio(self, discovery_info: HassioServiceInfo) -> ConfigFlowResult:
        discovered = discovered_from(discovery_info)
        if discovered is None:
            LOGGER.warning(
                "Ignored a Hearth Brain discovery that is not from the Hearth Brain add-on"
            )
            return self.async_abort(reason="invalid_discovery_info")
        register_secret(discovered.connection.secret)
        self._discovered = discovered
        # One brain per instance. Not raised on progress: a flow already waiting for its
        # confirm is updated instead (is_matching).
        instance = discovered.instance
        await self.async_set_unique_id(instance.unique_id, raise_on_progress=False)
        entry = self.hass.config_entries.async_entry_for_domain_unique_id(
            DOMAIN, instance.unique_id
        )
        if entry is not None:
            if entry.source == SOURCE_IGNORE:
                return self.async_abort(reason="already_configured")
            configured = entry.data.get(CONF_SLUG)
            if configured != discovered.slug:
                # Another add-on: never re-point the entry (the proxy carries the password).
                report_wrong_addon(
                    self.hass, instance, str(configured or "an unknown add-on"), discovered.slug
                )
                return self.async_abort(reason="wrong_addon")
            # The same add-on (a rotated secret): update, reload, abort; no confirm.
            self._abort_if_unique_id_configured(updates=discovered.entry_data())
        if not self._same_repository_as_the_other_instance(discovered):
            return self.async_abort(reason="wrong_repository")
        if self.hass.config_entries.flow.async_has_matching_flow(self):
            return self.async_abort(reason="already_in_progress")
        # The Supervisor's own name and slug for the add-on (never the payload's), so the owner
        # sees which add-on asks to connect before confirming.
        self._placeholders = {
            "name": discovery_info.name or instance.label,
            "slug": discovered.slug,
        }
        self.context["title_placeholders"] = self._placeholders
        return await self.async_step_hassio_confirm()

    def _same_repository_as_the_other_instance(self, discovered: Discovered) -> bool:
        """Whether the other instance's entry, if any, has this add-on's repository prefix.

        Production and the sandbox are one repository's two add-ons (`a0d7b954_hearth_brain`
        and `a0d7b954_hearth_brain_sandbox`, or both `local_`), so another repository's add-on
        can never become either one's partner. An other entry without a slug fails closed.
        """
        other = discovered.instance.other
        entry = self.hass.config_entries.async_entry_for_domain_unique_id(DOMAIN, other.unique_id)
        if entry is None or entry.source == SOURCE_IGNORE:
            return True
        configured = entry.data.get(CONF_SLUG)
        if isinstance(configured, str) and repository_of(configured) == repository_of(
            discovered.slug
        ):
            return True
        LOGGER.warning(
            "Ignored a %s discovery from another add-on repository (%s) than %s's (%s)",
            discovered.instance.label,
            discovered.slug,
            other.label,
            configured,
        )
        return False

    def is_matching(self, other_flow: Self) -> bool:
        """Whether `other_flow`, still unconfirmed, is for the same add-on as this discovery.

        If it is, it takes this discovery's details (a rotated secret), and this flow aborts.
        """
        mine, theirs = self._discovered, other_flow._discovered
        if mine is None or theirs is None or mine.slug != theirs.slug:
            return False
        other_flow._discovered = mine
        return True

    async def async_step_hassio_confirm(
        self, user_input: dict[str, Any] | None = None
    ) -> ConfigFlowResult:
        errors: dict[str, str] = {}
        if user_input is not None and self._discovered is not None:
            errors = await _check(self.hass, self._discovered)
            if not errors:
                return self._create_entry(self._discovered)
        self._set_confirm_only()
        return self.async_show_form(
            step_id="hassio_confirm",
            errors=errors,
            description_placeholders=self._placeholders,
        )

    def _create_entry(self, discovered: Discovered) -> ConfigFlowResult:
        user_id = confirming_user_id()
        if user_id is None:
            LOGGER.warning(
                "No signed-in person confirmed the Hearth Brain setup; nobody is allowed to use "
                "its views until someone is added in the integration's options"
            )
        return self.async_create_entry(
            title=discovered.instance.label,
            data=discovered.entry_data(),
            options={CONF_ALLOWED_USERS: [] if user_id is None else [user_id]},
        )


async def _check(hass: HomeAssistant, discovered: Discovered) -> dict[str, str]:
    """Errors for the confirm form: the add-on must answer with this secret.

    A 0.3 brain answers `/v1/brain`, whose role must be the slug's instance. Production's
    0.2.x brain has no `/v1/brain` (404) and must answer the snapshot instead; the sandbox has
    no such fallback (`brain_too_old`).
    """
    try:
        # Setup is not the runtime: a refused secret here is a form error, not a repair.
        client = BrainClient(
            hass,
            discovered.connection,
            instance=discovered.instance,
            track_secret_mismatch=False,
        )
        reply = await client.request("GET", BRAIN_PATH)
        if reply.status == 200:
            role = reply.json_object().get("role")
            return {} if role == discovered.instance.value else {"base": "wrong_role"}
        if reply.status == 404 and not discovered.instance.is_production:
            return {"base": "brain_too_old"}
        if reply.status == 404:
            reply = await client.request("GET", SNAPSHOT_PATH)
            if reply.status == 200:
                reply.json_object()
                return {}
    except BrainSecretMismatch:
        return {"base": "invalid_auth"}
    except BrainUnreachable, BrainBadReply:
        return {"base": "cannot_connect"}
    return {"base": "cannot_connect"}


def notify_services(hass: HomeAssistant) -> list[str]:
    """The `notify.<name>` services an alert can be sent with, by name."""
    services = hass.services.async_services_for_domain(NOTIFY_DOMAIN)
    return sorted(name for name in services if name not in UNOFFERED_NOTIFY_SERVICES)


class HearthBrainOptionsFlow(OptionsFlow):
    """Who may use the views, and where brain alerts are also sent."""

    async def async_step_init(self, user_input: dict[str, Any] | None = None) -> ConfigFlowResult:
        people = [user for user in await self.hass.auth.async_get_users() if is_person(user)]
        services = notify_services(self.hass)
        errors: dict[str, str] = {}
        if user_input is not None:
            chosen = list(dict.fromkeys(user_input.get(CONF_ALLOWED_USERS, [])))
            if chosen:
                return self.async_create_entry(data=_options(chosen, user_input))
            errors[CONF_ALLOWED_USERS] = "no_users"
        return self.async_show_form(
            step_id="init", data_schema=self._schema(people, services), errors=errors
        )

    def _schema(self, people: list[User], services: list[str]) -> probatio.Schema:
        options = self.config_entry.options
        known = {user.id for user in people}
        current = [user_id for user_id in options.get(CONF_ALLOWED_USERS, []) if user_id in known]
        # Suggested, not a default, so the owner can clear it; a service gone since is dropped.
        notify = options.get(CONF_NOTIFY_SERVICE)
        suggested = {"suggested_value": notify} if notify in services else None
        return probatio.Schema(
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
                ),
                probatio.Optional(CONF_NOTIFY_SERVICE, description=suggested): SelectSelector(
                    SelectSelectorConfig(
                        options=[
                            SelectOptionDict(value=name, label=f"{NOTIFY_DOMAIN}.{name}")
                            for name in services
                        ],
                        mode=SelectSelectorMode.DROPDOWN,
                    )
                ),
            }
        )


def _options(allowed: list[str], user_input: Mapping[str, Any]) -> dict[str, Any]:
    """The entry's options; `notify_service` only when one is chosen."""
    notify = user_input.get(CONF_NOTIFY_SERVICE)
    if isinstance(notify, str) and notify:
        return {CONF_ALLOWED_USERS: allowed, CONF_NOTIFY_SERVICE: notify}
    return {CONF_ALLOWED_USERS: allowed}
