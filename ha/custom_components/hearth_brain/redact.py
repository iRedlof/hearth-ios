"""A logging filter that keeps secrets out of the integration's log lines (carry item 10).

It masks, in the message, its arguments, exception text and stack text:
- every registered shared secret (the add-on's bearer), wherever it appears;
- any `Bearer <token>`;
- the value after any `password` key (JSON, `key=value` or `key: value`);
- anything shaped like an email address;
- anything shaped like a UUID (a phone's install id selects an account: spec §6).

Nothing in this integration logs a request body or a header; the filter is the second line.
"""

from __future__ import annotations

import logging
import re
from typing import Final

from .const import LOGGER, UUID_PATTERN

REDACTED: Final = "[redacted]"
# Shorter values would mask ordinary words; the add-on's secret is 64 hex characters.
_MIN_SECRET_LENGTH: Final = 8

_BEARER: Final = re.compile(r"(?i)\b(bearer)\s+[^\s\"',;]+")
_PASSWORD: Final = re.compile(
    r"""(?ix)
    (["']?password["']?\s*[:=]\s*)   # the key and its separator
    (?:"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|[^\s,;}&]+)
    """
)
_EMAIL: Final = re.compile(r"[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+")
_UUID: Final = re.compile(rf"(?<![0-9A-Za-z]){UUID_PATTERN}(?![0-9A-Za-z])")


class _SecretRegistry:
    """The shared secrets seen so far (old ones stay masked after a rotation)."""

    def __init__(self) -> None:
        self._secrets: frozenset[str] = frozenset()

    def add(self, secret: str) -> None:
        if len(secret) >= _MIN_SECRET_LENGTH and secret not in self._secrets:
            self._secrets = self._secrets | {secret}

    @property
    def secrets(self) -> frozenset[str]:
        return self._secrets


_REGISTRY: Final = _SecretRegistry()


def register_secret(secret: str) -> None:
    """Masks `secret` in every later log line of the integration."""
    _REGISTRY.add(secret)


def redact(text: str) -> str:
    """`text` with secrets, bearers, passwords, emails and UUIDs masked."""
    for secret in sorted(_REGISTRY.secrets, key=len, reverse=True):
        text = text.replace(secret, REDACTED)
    text = _BEARER.sub(rf"\1 {REDACTED}", text)
    text = _PASSWORD.sub(rf"\1{REDACTED}", text)
    text = _EMAIL.sub(REDACTED, text)
    return _UUID.sub(REDACTED, text)


class RedactingFilter(logging.Filter):
    """Rewrites each record in place before any handler sees it (the record is never dropped)."""

    def filter(self, record: logging.LogRecord) -> bool:
        try:
            message = record.getMessage()
        except TypeError, ValueError:
            message = f"{record.msg} {record.args!r}"
        record.msg = redact(message)
        record.args = None
        if record.exc_info and not record.exc_text:
            record.exc_text = logging.Formatter().formatException(record.exc_info)
        if record.exc_text:
            record.exc_text = redact(record.exc_text)
            # Dropped so that no handler renders the original, unmasked traceback again.
            record.exc_info = None
        if record.stack_info:
            record.stack_info = redact(record.stack_info)
        return True


_FILTER: Final = RedactingFilter()


def install() -> None:
    """Puts the filter on the integration's logger (idempotent).

    A logger's filters see only records logged on that logger, not on its children, so every
    module logs through `LOGGER` itself (tests/test_redaction.py enforces it).
    """
    if _FILTER not in LOGGER.filters:
        LOGGER.addFilter(_FILTER)


install()
