"""Sensors: the waitlist, the session age, the day's counters and the brain's health.

Each account (0.3) also has a status sensor (its sign-in health, with its line, run and
counts) and a last-seen sensor (when its phone last called).
"""

from __future__ import annotations

from collections.abc import Callable, Mapping
from dataclasses import dataclass
from datetime import datetime
from typing import Any

from homeassistant.components.sensor import (
    SensorDeviceClass,
    SensorEntity,
    SensorEntityDescription,
    SensorStateClass,
)
from homeassistant.const import UnitOfTime
from homeassistant.core import HomeAssistant
from homeassistant.helpers.entity_platform import AddConfigEntryEntitiesCallback
from homeassistant.helpers.typing import StateType

from .accounts import Account
from .const import HEALTH_STATES
from .coordinator import HearthBrainConfigEntry, HearthBrainCoordinator
from .entity import HearthBrainAccountEntity, HearthBrainEntity, track_accounts
from .snapshot import (
    count_at,
    flag_at,
    session_age_minutes,
    text_at,
    time_at,
    value_at,
    waitlist_text,
)

# The coordinator does the polling; entities never update on their own.
PARALLEL_UPDATES = 0


@dataclass(frozen=True, kw_only=True)
class HearthBrainSensorDescription(SensorEntityDescription):
    """A sensor and how it reads its state from the snapshot."""

    value: Callable[[Mapping[str, Any]], StateType]
    attributes: Callable[[Mapping[str, Any]], dict[str, StateType]] | None = None
    # Attributes from the first-bound account's summary (0.3 only), beside the snapshot's.
    account_attributes: Callable[[Mapping[str, Any]], dict[str, StateType]] | None = None


def _counter(key: str, *path: str) -> HearthBrainSensorDescription:
    """A count for today; it falls back to 0 at local midnight (in the add-on's time zone)."""
    return HearthBrainSensorDescription(
        key=key,
        translation_key=key,
        state_class=SensorStateClass.TOTAL_INCREASING,
        value=lambda snapshot: count_at(snapshot, *path),
    )


def _run_attributes(snapshot: Mapping[str, Any]) -> dict[str, StateType]:
    """The run's scalars, only from a brain whose snapshot has `run` (Phase 2 and later)."""
    if not isinstance(value_at(snapshot, "run"), Mapping):
        return {}
    return {
        "run_active": flag_at(snapshot, "run", "active"),
        "run_state": text_at(snapshot, "run", "state"),
        "run_deadline": text_at(snapshot, "run", "deadline"),
        "run_source": text_at(snapshot, "run", "source"),
        "run_auto": flag_at(snapshot, "run", "auto"),
    }


def _auto_lease_attributes(summary: Mapping[str, Any]) -> dict[str, StateType]:
    """F-83 (QA-32): whether the brain owns Auto on the account now, until when, and the account's
    pseudonymous key, for Android to defer to. None from a brain before 0.3.35."""
    return {
        "auto_owner": flag_at(summary, "status", "autoOwner"),
        "auto_lease_until": text_at(summary, "status", "autoLeaseUntil"),
        "cp_account_key": text_at(summary, "status", "cpAccountKey"),
    }


def _waitlist_attributes(snapshot: Mapping[str, Any]) -> dict[str, StateType]:
    return {
        "position": count_at(snapshot, "spot", "position"),
        "building": text_at(snapshot, "spot", "building"),
        "chargers": count_at(snapshot, "spot", "chargers"),
        "joined_at": text_at(snapshot, "spot", "joinedAt"),
        **_run_attributes(snapshot),
    }


def _health(snapshot: Mapping[str, Any]) -> str | None:
    health = text_at(snapshot, "health")
    return health if health in HEALTH_STATES else None


def _health_attributes(snapshot: Mapping[str, Any]) -> dict[str, StateType]:
    return {
        "alert": text_at(snapshot, "alert"),
        "clock_synced": flag_at(snapshot, "clockSynced"),
        "next_sign_in_at": text_at(snapshot, "nextSignInAt"),
        "sign_in_held_until": text_at(snapshot, "signInHeldUntil"),
        "store_problem": text_at(snapshot, "storeProblem"),
    }


SENSORS: tuple[HearthBrainSensorDescription, ...] = (
    HearthBrainSensorDescription(
        key="waitlist",
        translation_key="waitlist",
        value=waitlist_text,
        attributes=_waitlist_attributes,
        account_attributes=_auto_lease_attributes,
    ),
    HearthBrainSensorDescription(
        key="session_age",
        translation_key="session_age",
        device_class=SensorDeviceClass.DURATION,
        native_unit_of_measurement=UnitOfTime.MINUTES,
        state_class=SensorStateClass.MEASUREMENT,
        value=session_age_minutes,
    ),
    _counter("logins_today", "signIn", "loginsToday"),
    _counter("failed_logins_today", "signIn", "failedLoginsToday"),
    _counter("logouts_today", "signIn", "logoutsToday"),
    _counter("requests_today", "totals", "today", "requests"),
    _counter("finished_today", "totals", "today", "finished"),
    _counter("failed_today", "totals", "today", "failed"),
    _counter("dropped_today", "totals", "today", "dropped"),
    _counter("calls_today", "calls", "calls"),
    _counter("refused_today", "calls", "refusedSignedOut"),
    _counter("blocked_today", "calls", "blocked"),
    _counter("errors_today", "calls", "errors"),
    HearthBrainSensorDescription(
        key="health",
        translation_key="health",
        device_class=SensorDeviceClass.ENUM,
        options=list(HEALTH_STATES),
        # The brain's sign-in health; None (not booted yet, or a value this version does not
        # know) reads "unknown".
        value=_health,
        attributes=_health_attributes,
    ),
)


def _account_health(summary: Mapping[str, Any]) -> str | None:
    health = text_at(summary, "status", "health")
    return health if health in HEALTH_STATES else None


def _account_attributes(summary: Mapping[str, Any]) -> dict[str, StateType]:
    phones = value_at(summary, "phones")
    return {
        "state": text_at(summary, "state"),
        "test": flag_at(summary, "test"),
        "in_line": flag_at(summary, "status", "inLine"),
        "charging": flag_at(summary, "status", "charging"),
        "auto_on": flag_at(summary, "status", "autoOn"),
        "watch_only": flag_at(summary, "status", "watchOnly"),
        # No phone call for 7 days and no run: the account makes no ChargePoint calls (§4).
        "dormant": flag_at(summary, "status", "dormant"),
        "phones": len(phones) if isinstance(phones, list) else None,
        "requests_today": count_at(summary, "counts", "today", "requests"),
        "failed_today": count_at(summary, "counts", "today", "failed"),
        "dropped_today": count_at(summary, "counts", "today", "dropped"),
        "sign_ins_today": count_at(summary, "counts", "today", "signIns"),
        **_auto_lease_attributes(summary),
    }


@dataclass(frozen=True, kw_only=True)
class HearthBrainAccountSensorDescription(SensorEntityDescription):
    """An account sensor and how it reads its state from the account's summary."""

    value: Callable[[Mapping[str, Any]], StateType | datetime]
    attributes: Callable[[Mapping[str, Any]], dict[str, StateType]] | None = None


ACCOUNT_SENSORS: tuple[HearthBrainAccountSensorDescription, ...] = (
    HearthBrainAccountSensorDescription(
        key="account_status",
        translation_key="account_status",
        device_class=SensorDeviceClass.ENUM,
        options=list(HEALTH_STATES),
        value=_account_health,
        attributes=_account_attributes,
    ),
    HearthBrainAccountSensorDescription(
        key="last_seen",
        translation_key="last_seen",
        device_class=SensorDeviceClass.TIMESTAMP,
        value=lambda summary: time_at(summary, "lastSeenAt"),
    ),
)


async def async_setup_entry(
    hass: HomeAssistant,
    entry: HearthBrainConfigEntry,
    async_add_entities: AddConfigEntryEntitiesCallback,
) -> None:
    coordinator = entry.runtime_data
    async_add_entities(HearthBrainSensor(coordinator, description) for description in SENSORS)
    track_accounts(entry, _account_sensors, async_add_entities)


def _account_sensors(coordinator: HearthBrainCoordinator, account: Account) -> list[SensorEntity]:
    return [
        HearthBrainAccountSensor(coordinator, account, description)
        for description in ACCOUNT_SENSORS
    ]


class HearthBrainSensor(HearthBrainEntity, SensorEntity):
    """One value of the snapshot."""

    entity_description: HearthBrainSensorDescription
    # QA-72 (F-90): the lease time moves on every renewal; the recorder keeps none of it.
    _unrecorded_attributes = frozenset({"auto_lease_until"})

    def __init__(
        self, coordinator: HearthBrainCoordinator, description: HearthBrainSensorDescription
    ) -> None:
        super().__init__(coordinator, description.key)
        self.entity_description = description

    @property
    def native_value(self) -> StateType:
        return self.entity_description.value(self.snapshot)

    @property
    def extra_state_attributes(self) -> dict[str, StateType] | None:
        description = self.entity_description
        if description.attributes is None:
            return None
        attributes = description.attributes(self.snapshot)
        summary = self.primary_summary
        if description.account_attributes is not None and summary is not None:
            attributes = {**attributes, **description.account_attributes(summary)}
        return attributes


class HearthBrainAccountSensor(HearthBrainAccountEntity, SensorEntity):
    """One value of one account's summary."""

    entity_description: HearthBrainAccountSensorDescription
    # QA-72 (F-90): the lease time moves on every renewal; the recorder keeps none of it.
    _unrecorded_attributes = frozenset({"auto_lease_until"})

    def __init__(
        self,
        coordinator: HearthBrainCoordinator,
        account: Account,
        description: HearthBrainAccountSensorDescription,
    ) -> None:
        super().__init__(coordinator, account, description.key)
        self.entity_description = description

    @property
    def native_value(self) -> StateType | datetime:
        return self.entity_description.value(self.summary)

    @property
    def extra_state_attributes(self) -> dict[str, StateType] | None:
        attributes = self.entity_description.attributes
        return None if attributes is None else attributes(self.summary)
