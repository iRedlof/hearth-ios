"""manifest.json and the translations Home Assistant reads from a custom integration."""

from __future__ import annotations

import json
import re
import struct
from pathlib import Path

import pytest

from custom_components.hearth_brain.const import (
    ADDON_SLUG,
    HEALTH_STATES,
    ISSUE_SECRET_MISMATCH,
    ISSUE_WRONG_ADDON,
    SANDBOX_ADDON_SLUG,
)
from custom_components.hearth_brain.instances import Instance

HA_DIR = Path(__file__).parent.parent
COMPONENT = HA_DIR / "custom_components" / "hearth_brain"
REPO = HA_DIR.parent
PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"


def png_size(path: Path) -> tuple[int, int]:
    """Width and height from a PNG's IHDR chunk (the first chunk, right after the signature)."""
    head = path.read_bytes()[:24]
    assert head[:8] == PNG_SIGNATURE, f"{path.name} is not a PNG"
    assert head[12:16] == b"IHDR"
    width, height = struct.unpack(">II", head[16:24])
    return width, height


def test_manifest_has_the_planned_keys() -> None:
    manifest = json.loads((COMPONENT / "manifest.json").read_text())

    assert manifest["domain"] == "hearth_brain"
    assert manifest["name"] == "Hearth Brain"
    assert manifest["version"] == "0.3.0"
    assert manifest["config_flow"] is True
    assert manifest["iot_class"] == "local_polling"
    assert manifest["integration_type"] == "service"
    assert manifest["codeowners"] == []
    assert manifest["requirements"] == []
    assert "http" in manifest["dependencies"]
    # Rediscovery must reach the flow to update the secret, which single_config_entry forbids.
    assert "single_config_entry" not in manifest


def test_translations_match_strings_json() -> None:
    """Custom integrations ship translations/en.json; strings.json is its source."""
    strings = json.loads((COMPONENT / "strings.json").read_text())
    english = json.loads((COMPONENT / "translations" / "en.json").read_text())

    assert english == strings


def test_the_add_on_slug_is_the_add_ons() -> None:
    """Discovery is accepted only from this slug (ha/hearth_brain/config.yaml)."""
    config = (HA_DIR / "hearth_brain" / "config.yaml").read_text()
    slugs = re.findall(r"^slug: *(\S+)$", config, flags=re.MULTILINE)

    assert slugs == [ADDON_SLUG]


SANDBOX_CONFIG = HA_DIR / "hearth_brain_sandbox" / "config.yaml"


@pytest.mark.skipif(not SANDBOX_CONFIG.exists(), reason="the sandbox add-on is Task 5's")
def test_the_sandbox_add_on_slug_is_the_sandboxs() -> None:
    slugs = re.findall(r"^slug: *(\S+)$", SANDBOX_CONFIG.read_text(), flags=re.MULTILINE)

    assert slugs == [SANDBOX_ADDON_SLUG]


def test_every_issue_and_error_the_integration_raises_is_translated() -> None:
    strings = json.loads((COMPONENT / "strings.json").read_text())

    for instance in Instance:
        assert instance.scoped(ISSUE_SECRET_MISMATCH) in strings["issues"]
        assert instance.scoped(ISSUE_WRONG_ADDON) in strings["issues"]
        assert instance.scoped("wrong_role") in strings["issues"]
    assert "wrong_role" in strings["config"]["error"]
    for key in ("account_status", "last_seen"):
        assert key in strings["entity"]["sensor"]
    assert set(strings["entity"]["sensor"]["account_status"]["state"]) == set(HEALTH_STATES)
    assert "paused" in strings["entity"]["binary_sensor"]


def test_health_states_are_the_brains_and_all_translated() -> None:
    source = (
        REPO / "brain" / "Sources" / "BrainCore" / "SignIn" / "SignInMachine.swift"
    ).read_text()
    match = re.search(r"enum SignInHealth: String[^{]*\{\s*case ([^\n]+)", source)
    assert match is not None
    brain_states = tuple(name.strip() for name in match.group(1).split(","))
    strings = json.loads((COMPONENT / "strings.json").read_text())
    translated = strings["entity"]["sensor"]["health"]["state"]

    assert brain_states == HEALTH_STATES
    assert set(translated) == set(HEALTH_STATES)


def test_the_confirm_step_shows_the_add_on_slug() -> None:
    """The discovered card and the confirm form name the add-on by the Supervisor's slug."""
    strings = json.loads((COMPONENT / "strings.json").read_text())
    config = strings["config"]

    assert "{slug}" in config["flow_title"]
    assert "{name}" in config["flow_title"]
    confirm = config["step"]["hassio_confirm"]
    assert "from the {name} add-on ({slug})" in confirm["description"]
    assert "{slug}" in confirm["title"]


def test_brand_icon_ships_with_the_integration() -> None:
    """Home Assistant 2026.10 serves a custom integration's brand/ folder (loader has_branding)."""
    brand = COMPONENT / "brand"

    assert png_size(brand / "icon.png") == (256, 256)
    assert png_size(brand / "icon@2x.png") == (512, 512)


def test_every_sensor_attribute_and_option_is_translated() -> None:
    from custom_components.hearth_brain.const import (  # noqa: PLC0415
        CONF_ALLOWED_USERS,
        CONF_NOTIFY_SERVICE,
    )
    from custom_components.hearth_brain.sensor import SENSORS  # noqa: PLC0415

    from .helpers import snapshot  # noqa: PLC0415

    strings = json.loads((COMPONENT / "strings.json").read_text())
    sensors = strings["entity"]["sensor"]
    for description in SENSORS:
        if description.attributes is None:
            continue
        keys = set(description.attributes(snapshot()))
        assert keys <= set(sensors[description.key]["state_attributes"]), description.key
    init = strings["options"]["step"]["init"]
    assert set(init["data"]) == {CONF_ALLOWED_USERS, CONF_NOTIFY_SERVICE}
    assert set(init["data_description"]) == set(init["data"])
