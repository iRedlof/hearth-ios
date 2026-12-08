"""manifest.json and the translations Home Assistant reads from a custom integration."""

from __future__ import annotations

import json
import re
import struct
from pathlib import Path

from custom_components.hearth_brain.const import ADDON_SLUG, HEALTH_STATES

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
    assert manifest["version"] == "0.1.0"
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
