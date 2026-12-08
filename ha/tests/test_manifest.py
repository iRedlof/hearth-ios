"""manifest.json and the translations Home Assistant reads from a custom integration."""

from __future__ import annotations

import json
from pathlib import Path

COMPONENT = Path(__file__).parent.parent / "custom_components" / "hearth_brain"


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
