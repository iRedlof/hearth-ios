"""M2: no ChargePoint account in both brain instances (spec §3).

- Every credentials save, on any route (legacy, phone or account), names its email. Its
  fingerprint is `HMAC-SHA256(key, lowercased trimmed email)`; the save is refused with 409
  `account-in-other-instance`, and nothing is forwarded, when the other instance holds it.
- Fingerprints are kept by INSTANCE (`production` or `sandbox`), not by config entry: a removed
  entry's brain still holds its accounts, so its fingerprints stay and a re-added entry for
  that instance adopts them.
- A save the brain accepted (2xx) records the fingerprint against `(instance, account)`. A
  forget (credentials DELETE), an account removal and a poll that no longer lists the account
  drop it.
- The key is 32 random bytes made on first use. It and the fingerprints live only in
  `.storage/hearth_brain.accounts`: never logged (the key is a redaction secret too), never sent
  to a brain. The brain never sees a fingerprint.
- The lock is held only for the in-memory check and the write, never across a brain call. A
  save reserves its fingerprint for its instance while its call is in flight (`reserve`), so a
  save of the same email to the other instance at the same time is refused, never both passed.
  Each save holds its own reservation (a token): one save ending never frees another's.
- Each record carries a revision (memory only), so a forget drops only the very record it saw
  before its call, never one a re-save of the same email made meanwhile.

The body is never logged and is forwarded byte for byte; it is parsed only for its email.
"""

from __future__ import annotations

import asyncio
import hashlib
import hmac
import itertools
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
from .instances import Instance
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
    """The stored fingerprints by instance, keeping only well-formed ones (external data).

    Keys that are not an instance's name (a config entry id from before the final review) are
    dropped: an unreleased layout, never migrated.
    """
    if not isinstance(raw, Mapping):
        return {}
    entries: dict[str, dict[str, str]] = {}
    for instance in Instance:
        accounts = raw.get(instance.value)
        if not isinstance(accounts, Mapping):
            continue
        entries[instance.value] = {
            account: fingerprint
            for account, fingerprint in accounts.items()
            if isinstance(account, str)
            and _ACCOUNT_KEY.match(account)
            and isinstance(fingerprint, str)
            and _HEX_64.match(fingerprint)
        }
    return entries


class FingerprintRegistry:
    """The key and each instance's `{account: fingerprint}`, saved on each change."""

    def __init__(self, hass: HomeAssistant) -> None:
        self._store: Store[dict[str, Any]] = Store(
            hass, FINGERPRINT_STORAGE_VERSION, FINGERPRINT_STORAGE_KEY, private=True
        )
        self._key = b""
        self._entries: dict[str, dict[str, str]] = {}
        # Saves in flight, by token: `(instance, fingerprint)`. Memory only (module docstring).
        self._reserved: Mapping[int, tuple[str, str]] = {}
        # Each record's revision, `(instance, account)`: bumped by every record. Memory only.
        self._revisions: Mapping[tuple[str, str], int] = {}
        self._tokens = itertools.count(1)
        self._loaded = False
        self._load_lock = asyncio.Lock()
        # Held for a check, a reservation or a write; never across a brain call.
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

    def held_elsewhere(self, instance: Instance, fingerprint: str) -> bool:
        """Whether the other instance holds `fingerprint`, or has a save of it in flight."""
        other = instance.other.value
        held = any(
            hmac.compare_digest(value, fingerprint)
            for value in self._entries.get(other, {}).values()
        )
        return held or any(
            reserved == other and hmac.compare_digest(value, fingerprint)
            for reserved, value in self._reserved.values()
        )

    def reserve(self, instance: Instance, fingerprint: str) -> int:
        """Marks one save of `fingerprint` to `instance` in flight (call under `lock`).

        The token is this save's alone: `release` frees only it, never a concurrent save's.
        """
        token = next(self._tokens)
        self._reserved = {**self._reserved, token: (instance.value, fingerprint)}
        return token

    def release(self, token: int) -> None:
        self._reserved = {k: v for k, v in self._reserved.items() if k != token}

    def accounts_of(self, instance: Instance) -> frozenset[str]:
        return frozenset(self._entries.get(instance.value, {}))

    def record_of(self, instance: Instance, account: str) -> tuple[str, int] | None:
        """The account's fingerprint and its record's revision, or None."""
        fingerprint = self._entries.get(instance.value, {}).get(account)
        if fingerprint is None:
            return None
        return fingerprint, self._revisions.get((instance.value, account), 0)

    async def async_record(self, instance: Instance, account: str, fingerprint: str) -> None:
        accounts = {**self._entries.get(instance.value, {}), account: fingerprint}
        self._entries = {**self._entries, instance.value: accounts}
        key = (instance.value, account)
        self._revisions = {**self._revisions, key: self._revisions.get(key, 0) + 1}
        await self._save()

    async def async_drop(self, instance: Instance, accounts: Iterable[str]) -> None:
        """Drops the instance's fingerprints of `accounts` (nothing is saved when none is held)."""
        gone = frozenset(accounts) & self.accounts_of(instance)
        if not gone:
            return
        kept = {k: v for k, v in self._entries[instance.value].items() if k not in gone}
        self._entries = {**self._entries, instance.value: kept}
        await self._save()

    async def async_drop_if(self, instance: Instance, account: str, seen: tuple[str, int]) -> None:
        """Drops the account's record only if it is still the one a forget saw (`record_of`)."""
        if self.record_of(instance, account) == seen:
            await self.async_drop(instance, [account])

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
