"""The brain's account summaries (`GET /v1/accounts`, wire-0.3/accounts.json), read defensively.

A summary is external data: one without a valid `acc_` id is skipped, and every other value is
read through snapshot.py's typed readers when it is shown. No summary carries an email, a
password or an install id (the brain's contract); nothing here adds one.
"""

from __future__ import annotations

import re
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from datetime import datetime
from typing import Any, Final

from .api import BrainBadReply
from .const import ACCOUNT_ID_PATTERN
from .snapshot import text_at, time_at

ACCOUNT_ID: Final = re.compile(rf"^{ACCOUNT_ID_PATTERN}$")
# Longer nicknames are cut in device names (the brain allows 1-40 characters).
_MAX_NICKNAME: Final = 40


def is_account_id(value: object) -> bool:
    return isinstance(value, str) and ACCOUNT_ID.fullmatch(value) is not None


@dataclass(frozen=True, slots=True)
class Account:
    """One account summary."""

    id: str
    summary: Mapping[str, Any]

    @property
    def nickname(self) -> str:
        nickname = (text_at(self.summary, "nickname") or "").strip()
        return nickname[:_MAX_NICKNAME] or self.id

    @property
    def first_bound_at(self) -> datetime | None:
        """When its first phone was bound; None while no phone is."""
        phones = self.summary.get("phones")
        if not isinstance(phones, Sequence) or isinstance(phones, str):
            return None
        times = [
            bound
            for phone in phones
            if isinstance(phone, Mapping) and (bound := time_at(phone, "boundAt")) is not None
        ]
        return min(times, default=None)


@dataclass(frozen=True, slots=True)
class ParsedAccounts:
    """The summaries with a valid id, in the brain's order, and whether that was all of them.

    `complete` is False when any listed summary was unreadable: such a list never removes an
    account (its device or its email fingerprint), since the unreadable one may be it.
    """

    accounts: tuple[Account, ...]
    complete: bool


def parse_accounts(body: Mapping[str, Any]) -> ParsedAccounts:
    """`GET /v1/accounts`; `BrainBadReply` unless `accounts` is a list (it fails closed)."""
    listed = body.get("accounts")
    if not isinstance(listed, list):
        raise BrainBadReply("The brain's accounts reply has no accounts list")
    accounts: dict[str, Account] = {}
    for summary in listed:
        if isinstance(summary, Mapping) and is_account_id(summary.get("id")):
            account_id = str(summary["id"])
            accounts.setdefault(account_id, Account(id=account_id, summary=summary))
    return ParsedAccounts(accounts=tuple(accounts.values()), complete=len(accounts) == len(listed))


def first_bound(accounts: Sequence[Account]) -> Account | None:
    """The account bound first (the oldest `boundAt`), which the legacy routes act on.

    Two accounts bound at the same instant: the one the brain lists first (`min` keeps the
    first of equal keys), so the choice is the brain's own order, never arbitrary.
    """
    bound = [(at, account) for account in accounts if (at := account.first_bound_at) is not None]
    if not bound:
        return None
    return min(bound, key=lambda pair: pair[0])[1]
