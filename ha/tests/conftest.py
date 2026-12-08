"""Fixtures for the hearth_brain tests."""

from __future__ import annotations

import logging

import pytest

from custom_components.hearth_brain.const import LOGGER


@pytest.fixture(autouse=True)
def auto_enable_custom_integrations(enable_custom_integrations: None) -> None:
    """Load custom_components/hearth_brain (the 2026.10 test package needs this)."""


@pytest.fixture(autouse=True)
def debug_logging(caplog: pytest.LogCaptureFixture) -> None:
    """Capture everything, debug included, so the redaction tests see every line."""
    caplog.set_level(logging.DEBUG)
    caplog.set_level(logging.DEBUG, logger=LOGGER.name)
