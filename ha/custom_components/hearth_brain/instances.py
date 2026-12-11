"""The two brain instances (production and sandbox) and the config entry each one maps to.

- An instance is fixed by its add-on's slug: `<8-hex>_hearth_brain` or `local_hearth_brain` is
  production, the same with `_sandbox` is the sandbox. Nothing a caller sends picks an entry
  except the `{instance}` path segment, which is one of these two names or a 404.
- Each instance has one config entry, found by its unique id (`hearth_brain` for production, so
  the entry from 0.2 stays, and `hearth_brain_sandbox`), with its own allowlist and secret.
- An entry never answers for the other instance: `entry_for` returns that instance's entry or
  None, never a fallback.
"""

from __future__ import annotations

import re
from enum import StrEnum
from typing import Final

from homeassistant.config_entries import ConfigEntry
from homeassistant.core import HomeAssistant

from .const import ADDON_SLUG, DOMAIN, NAME, SANDBOX_ADDON_SLUG


class Instance(StrEnum):
    """One brain add-on; the value is its `{instance}` path segment."""

    PRODUCTION = "production"
    SANDBOX = "sandbox"

    @property
    def is_production(self) -> bool:
        return self is Instance.PRODUCTION

    @property
    def other(self) -> Instance:
        return Instance.SANDBOX if self.is_production else Instance.PRODUCTION

    @property
    def unique_id(self) -> str:
        """The config entry's unique id (production keeps 0.2's)."""
        return DOMAIN if self.is_production else f"{DOMAIN}_{self.value}"

    @property
    def addon_slug(self) -> str:
        return ADDON_SLUG if self.is_production else SANDBOX_ADDON_SLUG

    @property
    def label(self) -> str:
        """The entry's and its service device's name."""
        return NAME if self.is_production else f"{NAME} {self.value}"

    def scoped(self, name: str) -> str:
        """`name` for production (0.2's ids stay), `name_sandbox` for the sandbox."""
        return name if self.is_production else f"{name}_{self.value}"


# The aiohttp route segment: any other value never matches a view, so it is Home Assistant's 404.
INSTANCE_SEGMENT: Final = "{instance:production|sandbox}"

# The Supervisor's slug for these add-ons: `<repository hash>_hearth_brain` for an add-on from a
# repository, `local_hearth_brain` for a local one, and the same with `_sandbox` for the sandbox
# (SANDBOX_ADDON_SLUG). Core add-ons (`core_*`) are not ours.
ADDON_FULL_SLUG: Final = re.compile(
    rf"^(?:[0-9a-f]{{8}}|local)_{ADDON_SLUG}(?P<sandbox>_sandbox)?$"
)


def instance_of_slug(slug: object) -> Instance | None:
    """The instance whose add-on has the Supervisor slug `slug`, else None."""
    if not isinstance(slug, str):
        return None
    match = ADDON_FULL_SLUG.fullmatch(slug)
    if match is None:
        return None
    return Instance.PRODUCTION if match["sandbox"] is None else Instance.SANDBOX


def instance_of_entry(entry: ConfigEntry) -> Instance:
    """The instance an entry serves, from its unique id (anything but the sandbox's is production).

    Only this integration's flow creates entries, with one of the two unique ids.
    """
    if entry.unique_id == Instance.SANDBOX.unique_id:
        return Instance.SANDBOX
    return Instance.PRODUCTION


def entry_for(hass: HomeAssistant, instance: Instance) -> ConfigEntry | None:
    """The instance's entry, unless it is missing, ignored or disabled."""
    for entry in hass.config_entries.async_entries(
        DOMAIN, include_ignore=False, include_disabled=False
    ):
        if entry.unique_id == instance.unique_id:
            return entry
    return None
