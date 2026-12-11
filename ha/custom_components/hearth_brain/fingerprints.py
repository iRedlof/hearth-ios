"""M2: no ChargePoint account in both brain instances (spec §3).

- Every credentials save, on any route (legacy, phone or account), names its email. Its
  fingerprint is `HMAC-SHA256(key, lowercased trimmed email)`; the save is refused with 409
  `account-in-other-instance`, and nothing is forwarded, when another entry holds it.
- A save the brain accepted (2xx) records the fingerprint against `(entry, account)`. A forget
  (credentials DELETE), an account removal, a poll that no longer lists the account, and the
  entry's removal drop it.
- The key is 32 random bytes made on first use. It and the fingerprints live only in
  `.storage/hearth_brain.accounts`: never logged (the key is a redaction secret too), never sent
  to a brain. The brain never sees a fingerprint.
- One lock covers check, forward and record across both instances, so two saves of the same
  email to the two instances cannot both pass.

The body is never logged and is forwarded byte for byte; it is parsed only for its email.
"""

from __future__ import annotations

import asyncio
import hashlib
import hmac
import json
import re
import secrets
from collections.abc import Iterable, Mapping
from typing import Any, Final

from homeassistant.core import HomeAssistant
from homeassistant.helpers.storage import Store
from homeassistant.util.hass_dict import HassKey

from .const import (
    ACCOUNT_ID_PATTERN,
    DOMAIN,
    FINGERPRINT_STORAGE_KEY,
    FINGERPRINT_STORAGE_VERSION,
    LEGACY_ACCOUNT,
    LOGGER,
)
from .redact import register_secret

_KEY_BYTES: Final = 32
_HEX_64: Final = re.compile(r"^[0-9a-f]{64}$")
_ACCOUNT_KEY: Final = re.compile(rf"^(?:{ACCOUNT_ID_PATTERN}|{LEGACY_ACCOUNT})$")
DATA_FINGERPRINTS: Final[HassKey[FingerprintRegistry]] = HassKey(f"{DOMAIN}_fingerprints")


class InvalidCredentialsBody(Exception):
    """The body is not one JSON object with a string `email` (and no repeated key)."""


def _no_repeated_keys(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    """A parser hook: a repeated key could mean one email here and another in the brain."""
    keys = [key for key, _ in pairs]
    if len(set(keys)) != len(keys):
        raise InvalidCredentialsBody
    return dict(pairs)


def email_from_body(body: bytes) -> str:
    """The body's email, or `InvalidCredentialsBody` (it fails closed: nothing is forwarded)."""
    try:
        value = json.loads(body.decode("utf-8"), object_pairs_hook=_no_repeated_keys)
    except (UnicodeDecodeError, ValueError, RecursionError) as err:
        raise InvalidCredentialsBody from err
    email = value.get("email") if isinstance(value, dict) else None
    if not isinstance(email, str) or not email.strip():
        raise InvalidCredentialsBody
    return email


def _valid_entries(raw: object) -> dict[str, dict[str, str]]:
    """The stored fingerprints, keeping only well-formed ones (the file is external data)."""
    if not isinstance(raw, Mapping):
        return {}
    entries: dict[str, dict[str, str]] = {}
    for entry_id, accounts in raw.items():
        if not isinstance(entry_id, str) or not isinstance(accounts, Mapping):
            continue
        entries[entry_id] = {
            account: fingerprint
            for account, fingerprint in accounts.items()
            if isinstance(account, str)
            and _ACCOUNT_KEY.match(account)
            and isinstance(fingerprint, str)
            and _HEX_64.match(fingerprint)
        }
    return entries


class FingerprintRegistry:
    """The key and every entry's `{account: fingerprint}`, saved on each change."""

    def __init__(self, hass: HomeAssistant) -> None:
        self._store: Store[dict[str, Any]] = Store(
            hass, FINGERPRINT_STORAGE_VERSION, FINGERPRINT_STORAGE_KEY, private=True
        )
        self._key = b""
        self._entries: dict[str, dict[str, str]] = {}
        self._loaded = False
        self._load_lock = asyncio.Lock()
        # Held by a credentials save or forget from its check to its record (module docstring).
        self.lock = asyncio.Lock()

    async def async_ensure_loaded(self) -> None:
        async with self._load_lock:
            if not self._loaded:
                await self._load()
                self._loaded = True

    async def _load(self) -> None:
        stored = await self._store.async_load()
        key = stored.get("key") if isinstance(stored, dict) else None
        if isinstance(stored, dict) and isinstance(key, str) and _HEX_64.match(key):
            self._key = bytes.fromhex(key)
            self._entries = _valid_entries(stored.get("fingerprints"))
            register_secret(key)
            return
        if stored is not None:
            # Without its key a fingerprint can never match again: start over.
            LOGGER.warning("The Hearth Brain account fingerprints were unreadable; starting over")
        self._key = secrets.token_bytes(_KEY_BYTES)
        self._entries = {}
        register_secret(self._key.hex())
        await self._save()

    def fingerprint(self, email: str) -> str:
        normalized = email.strip().lower().encode("utf-8")
        return hmac.new(self._key, normalized, hashlib.sha256).hexdigest()

    def held_elsewhere(self, entry_id: str, fingerprint: str) -> bool:
        """Whether an entry other than `entry_id` holds `fingerprint`."""
        return any(
            hmac.compare_digest(held, fingerprint)
            for other_id, accounts in self._entries.items()
            if other_id != entry_id
            for held in accounts.values()
        )

    def accounts_of(self, entry_id: str) -> frozenset[str]:
        return frozenset(self._entries.get(entry_id, {}))

    async def async_record(self, entry_id: str, account: str, fingerprint: str) -> None:
        accounts = {**self._entries.get(entry_id, {}), account: fingerprint}
        self._entries = {**self._entries, entry_id: accounts}
        await self._save()

    async def async_drop(self, entry_id: str, accounts: Iterable[str]) -> None:
        """Drops the entry's fingerprints of `accounts` (nothing is saved when none is held)."""
        gone = frozenset(accounts) & self.accounts_of(entry_id)
        if not gone:
            return
        kept = {k: v for k, v in self._entries[entry_id].items() if k not in gone}
        self._entries = {**self._entries, entry_id: kept}
        await self._save()

    async def async_drop_entry(self, entry_id: str) -> None:
        if entry_id not in self._entries:
            return
        self._entries = {k: v for k, v in self._entries.items() if k != entry_id}
        await self._save()

    async def _save(self) -> None:
        await self._store.async_save({"key": self._key.hex(), "fingerprints": self._entries})


async def async_get_registry(hass: HomeAssistant) -> FingerprintRegistry:
    """The one registry, loaded once."""
    registry = hass.data.get(DATA_FINGERPRINTS)
    if registry is None:
        registry = FingerprintRegistry(hass)
        hass.data[DATA_FINGERPRINTS] = registry
    await registry.async_ensure_loaded()
    return registry
