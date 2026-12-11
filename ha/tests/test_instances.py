"""The two brain instances and the config entry each one maps to."""

from __future__ import annotations

import pytest
from homeassistant.config_entries import SOURCE_IGNORE, ConfigEntryDisabler
from homeassistant.core import HomeAssistant

from custom_components.hearth_brain.const import DOMAIN
from custom_components.hearth_brain.instances import (
    Instance,
    entry_for,
    instance_of_entry,
    instance_of_slug,
)

from .helpers import MockConfigEntry, make_entry


@pytest.mark.parametrize(
    ("slug", "expected"),
    [
        ("a0d7b954_hearth_brain", Instance.PRODUCTION),
        ("local_hearth_brain", Instance.PRODUCTION),
        ("a0d7b954_hearth_brain_sandbox", Instance.SANDBOX),
        ("local_hearth_brain_sandbox", Instance.SANDBOX),
        ("core_hearth_brain", None),
        ("local_hearth_brain_sandbox2", None),
        ("local_hearth_brain_", None),
        ("local_hearth_brain_staging", None),
        ("A0D7B954_hearth_brain", None),
        ("a0d7b95_hearth_brain", None),
        ("local_hearth_brain\n", None),
        ("", None),
        (None, None),
        (42, None),
    ],
)
def test_the_slug_names_the_instance(slug: object, expected: Instance | None) -> None:
    assert instance_of_slug(slug) is expected


def test_each_instance_has_its_own_ids() -> None:
    production, sandbox = Instance.PRODUCTION, Instance.SANDBOX

    # Production keeps 0.2's unique id, so the existing entry stays.
    assert production.unique_id == DOMAIN
    assert sandbox.unique_id == "hearth_brain_sandbox"
    assert production.other is sandbox
    assert sandbox.other is production
    assert production.addon_slug == "hearth_brain"
    assert sandbox.addon_slug == "hearth_brain_sandbox"
    assert production.label == "Hearth Brain"
    assert sandbox.label == "Hearth Brain sandbox"
    assert production.scoped("wrong_addon") == "wrong_addon"
    assert sandbox.scoped("wrong_addon") == "wrong_addon_sandbox"


async def test_entry_for_returns_only_the_instances_own_entry(hass: HomeAssistant) -> None:
    assert entry_for(hass, Instance.PRODUCTION) is None
    assert entry_for(hass, Instance.SANDBOX) is None

    production = make_entry([])
    production.add_to_hass(hass)

    # No fallback: the sandbox never gets production's entry.
    assert entry_for(hass, Instance.PRODUCTION) is production
    assert entry_for(hass, Instance.SANDBOX) is None

    sandbox = make_entry([], instance=Instance.SANDBOX)
    sandbox.add_to_hass(hass)

    assert entry_for(hass, Instance.PRODUCTION) is production
    assert entry_for(hass, Instance.SANDBOX) is sandbox
    assert instance_of_entry(production) is Instance.PRODUCTION
    assert instance_of_entry(sandbox) is Instance.SANDBOX


async def test_entry_for_skips_ignored_and_disabled_entries(hass: HomeAssistant) -> None:
    ignored = MockConfigEntry(
        domain=DOMAIN, unique_id=Instance.SANDBOX.unique_id, source=SOURCE_IGNORE
    )
    ignored.add_to_hass(hass)
    disabled = make_entry([])
    disabled.add_to_hass(hass)
    await hass.config_entries.async_set_disabled_by(disabled.entry_id, ConfigEntryDisabler.USER)

    assert entry_for(hass, Instance.SANDBOX) is None
    assert entry_for(hass, Instance.PRODUCTION) is None
