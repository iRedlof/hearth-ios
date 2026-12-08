"""The logging filter on the integration's logger (carry item 10)."""

from __future__ import annotations

from pathlib import Path

import pytest

from custom_components.hearth_brain.const import LOGGER
from custom_components.hearth_brain.redact import REDACTED, register_secret

from .helpers import EMAIL, PASSWORD, SECRET, assert_never_logged


def test_the_filter_masks_a_registered_secret_in_message_and_arguments(
    caplog: pytest.LogCaptureFixture,
) -> None:
    register_secret(SECRET)

    LOGGER.warning("secret %s inline " + SECRET, SECRET)

    assert caplog.records[-1].getMessage() == f"secret {REDACTED} inline {REDACTED}"
    assert_never_logged(caplog, SECRET)


@pytest.mark.parametrize(
    "text",
    [
        f'{{"email": "{EMAIL}", "password": "{PASSWORD}"}}',
        f"password={PASSWORD} next",
        f"Password: {PASSWORD}",
        f"'password': '{PASSWORD}'",
        f"Authorization: Bearer {PASSWORD}",
        f"bearer {PASSWORD}",
    ],
)
def test_the_filter_masks_passwords_bearers_and_emails(
    caplog: pytest.LogCaptureFixture, text: str
) -> None:
    LOGGER.error("upstream said %s", text)

    assert_never_logged(caplog, PASSWORD, EMAIL)


def test_the_filter_masks_exception_text(caplog: pytest.LogCaptureFixture) -> None:
    register_secret(SECRET)

    def fail() -> None:
        raise RuntimeError(f"failed for {EMAIL} with {SECRET} password={PASSWORD}")

    try:
        fail()
    except RuntimeError:
        LOGGER.exception("The brain call failed")

    record = caplog.records[-1]
    assert record.exc_text is not None
    assert "RuntimeError" in record.exc_text
    assert_never_logged(caplog, SECRET, EMAIL, PASSWORD)


def test_every_module_logs_through_the_filtered_logger() -> None:
    """A logger's filter does not see its children's records, so no module may make its own."""
    package = Path(__file__).parent.parent / "custom_components" / "hearth_brain"
    for source in package.glob("*.py"):
        text = source.read_text()
        if source.name == "const.py":
            assert text.count("getLogger(") == 1
            continue
        assert "getLogger(" not in text, source.name
        assert "_LOGGER" not in text, source.name


def test_a_short_or_empty_secret_is_not_registered(caplog: pytest.LogCaptureFixture) -> None:
    register_secret("")
    register_secret("ab")

    LOGGER.info("a b ab abc")

    assert caplog.records[-1].getMessage() == "a b ab abc"


def test_the_filter_survives_malformed_arguments(caplog: pytest.LogCaptureFixture) -> None:
    register_secret(SECRET)

    LOGGER.warning("%d calls for %s", "many", SECRET)

    assert REDACTED in caplog.records[-1].getMessage()
    assert_never_logged(caplog, SECRET)


def test_the_filter_masks_stack_text(caplog: pytest.LogCaptureFixture) -> None:
    """Stack text quotes source lines; this one carries an email address."""
    LOGGER.warning("with stack", stack_info=True)  # owner.person@example.com

    stack = caplog.records[-1].stack_info
    assert stack is not None
    assert "test_the_filter_masks_stack_text" in stack
    assert_never_logged(caplog, EMAIL)
