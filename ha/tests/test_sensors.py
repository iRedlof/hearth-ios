"""Entities from the snapshot coordinator, and what happens when the add-on goes away."""

from __future__ import annotations

import json
import re
from pathlib import Path
from typing import Any

import pytest
from aiohttp import ClientConnectionError
from freezegun.api import FrozenDateTimeFactory
from homeassistant.auth.models import User
from homeassistant.config_entries import ConfigEntryState
from homeassistant.const import STATE_OFF, STATE_ON, STATE_UNAVAILABLE, STATE_UNKNOWN
from homeassistant.core import HomeAssistant
from homeassistant.helpers import entity_registry as er
from homeassistant.helpers import issue_registry as ir

from custom_components.hearth_brain.const import (
    BACKOFF_UPDATE_INTERVAL,
    DOMAIN,
    HEALTH_STATES,
    ISSUE_SECRET_MISMATCH,
)
from custom_components.hearth_brain.snapshot import LINE_HEADLINES, RUN_PHASE_TEXT

from .helpers import (
    BRAIN_URL,
    EMAIL,
    PASSWORD,
    SECRET,
    AiohttpClientMocker,
    MockConfigEntry,
    assert_never_logged,
    async_fire_time_changed,
    make_entry,
    mock_snapshot,
    setup_entry,
    snapshot,
)

EXPECTED_STATES = {
    "binary_sensor.hearth_brain_signed_in": STATE_ON,
    "sensor.hearth_brain_waitlist": "#2 in line",
    "sensor.hearth_brain_session_age": "30",
    "sensor.hearth_brain_logins_today": "2",
    "sensor.hearth_brain_failed_logins_today": "1",
    "sensor.hearth_brain_logouts_today": "1",
    "sensor.hearth_brain_requests_today": "5",
    "sensor.hearth_brain_finished_today": "3",
    "sensor.hearth_brain_failed_today": "1",
    "sensor.hearth_brain_dropped_today": "1",
    "sensor.hearth_brain_calls_today": "40",
    "sensor.hearth_brain_refused_today": "2",
    "sensor.hearth_brain_blocked_today": "0",
    "sensor.hearth_brain_errors_today": "3",
    "sensor.hearth_brain_health": "signedIn",
}
VIEWS = [
    ("get", "/api/hearth_brain/snapshot"),
    ("get", "/api/hearth_brain/requests"),
    ("post", "/api/hearth_brain/command"),
    ("post", "/api/hearth_brain/credentials"),
    ("delete", "/api/hearth_brain/credentials"),
    ("get", "/api/hearth_brain/locations"),
    ("put", "/api/hearth_brain/settings"),
]
# The next poll of these 0.2.x brains (a 404 on `/v1/brain`): at most the 60 s backoff away
# (QA-72, F-90), whether the last one chose 15 s or 60 s. One tick, one poll.
POLL = BACKOFF_UPDATE_INTERVAL


async def set_up(
    hass: HomeAssistant, user: User, mock: AiohttpClientMocker, **overrides: Any
) -> MockConfigEntry:
    mock_snapshot(mock, json=snapshot(**overrides))
    entry = make_entry([user.id])
    await setup_entry(hass, entry)
    return entry


async def poll(
    hass: HomeAssistant, freezer: FrozenDateTimeFactory, mock: AiohttpClientMocker, **response: Any
) -> None:
    """The next 15 s poll answers `response`."""
    mock.clear_requests()
    mock_snapshot(mock, **response)
    freezer.tick(POLL)
    async_fire_time_changed(hass)
    await hass.async_block_till_done()


async def test_entities_have_the_planned_ids_names_and_states(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    entity_registry: er.EntityRegistry,
) -> None:
    entry = await set_up(hass, hass_admin_user, aioclient_mock)

    for entity_id, state in EXPECTED_STATES.items():
        current = hass.states.get(entity_id)
        assert current is not None, entity_id
        assert current.state == state, entity_id
        assert str(current.attributes["friendly_name"]).startswith("Hearth Brain "), entity_id
        registered = entity_registry.async_get(entity_id)
        assert registered is not None
        assert registered.unique_id.startswith(f"{entry.entry_id}_")
        assert registered.config_entry_id == entry.entry_id
    entries = er.async_entries_for_config_entry(entity_registry, entry.entry_id)
    assert len(entries) == len(EXPECTED_STATES)
    assert len({e.unique_id for e in entries}) == len(EXPECTED_STATES)

    age = hass.states.get("sensor.hearth_brain_session_age")
    assert age is not None
    assert age.attributes["unit_of_measurement"] == "min"


async def test_attributes_stay_small(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    """No request log, sessions or marks in any attribute (the recorder would bloat)."""
    await set_up(hass, hass_admin_user, aioclient_mock, alert="Sign-in rejected")

    for entity_id in EXPECTED_STATES:
        state = hass.states.get(entity_id)
        assert state is not None
        for key, value in state.attributes.items():
            # `options` is the ENUM capability Home Assistant adds and never records.
            if key == "options":
                continue
            assert not isinstance(value, list | dict), (entity_id, value)
    health = hass.states.get("sensor.hearth_brain_health")
    assert health is not None
    assert health.attributes["alert"] == "Sign-in rejected"


@pytest.mark.parametrize(
    ("spot", "expected"),
    [
        (None, "Not in line"),
        ({"position": 1, "building": "MG", "chargers": 2, "joinedAt": "x"}, "#1 in line"),
        ({"position": None, "building": "MG", "chargers": 2, "joinedAt": "x"}, "In line"),
    ],
)
async def test_waitlist_state(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    spot: dict[str, Any] | None,
    expected: str,
) -> None:
    await set_up(hass, hass_admin_user, aioclient_mock, spot=spot)

    state = hass.states.get("sensor.hearth_brain_waitlist")
    assert state is not None
    assert state.state == expected


_SPOT_2 = {"position": 2, "building": "MG", "chargers": 2, "joinedAt": "x"}


def _run(state: Any, *, active: Any = True) -> dict[str, Any]:
    return {
        "active": active,
        "startedAt": "2026-12-08T09:00:00-08:00",
        "source": "iphone",
        "state": state,
        "deadline": None,
        "auto": True,
    }


@pytest.mark.parametrize(
    ("run", "spot", "expected"),
    [
        # QA-77, the 12-18 run: the state said "#2 in line" during the offer, "In line" while held
        # and while charging. The run's phase reads in the app's own words.
        (_run("ACCEPT_PENDING"), _SPOT_2, "You're up"),
        (_run("PENDING_PLUG_IN"), {**_SPOT_2, "position": None}, "On hold"),
        (_run("DIB_PENDING_PLUG_IN"), None, "On hold"),
        (_run("CHARGING"), {**_SPOT_2, "position": None}, "Charging"),
        (_run("CHARGING"), None, "Charging"),
        (_run("PASS"), _SPOT_2, "Snoozed"),
        (_run("CHARGING_FAULT"), None, "Not charging"),
        (_run("DIB_PLUG_OUT"), None, "Unplugged"),
        (_run("PENDING_PLUG_OUT"), None, "Complete"),
        (_run("OVER_STAYED"), None, "Overdue"),
        # In line, or a state with no words of its own: the place in line, as before.
        (_run("WAITING"), _SPOT_2, "#2 in line"),
        (_run("IN_QUEUE"), {**_SPOT_2, "position": None}, "In line"),
        (_run(None), _SPOT_2, "#2 in line"),
        (_run("PENDING"), _SPOT_2, "#2 in line"),
        # A run kept with no place: ChargePoint's own NOT_QUEUED (no words of its own), no spot.
        (_run("NOT_QUEUED"), None, "Not in line"),
        # No run, or a malformed one: the line alone.
        (_run("CHARGING", active=False), _SPOT_2, "#2 in line"),
        (_run(3), _SPOT_2, "#2 in line"),
        (_run("CHARGING", active="yes"), None, "Not in line"),
    ],
)
async def test_waitlist_state_follows_the_runs_phase(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    run: dict[str, Any],
    spot: dict[str, Any] | None,
    expected: str,
) -> None:
    await set_up(hass, hass_admin_user, aioclient_mock, run=run, spot=spot)

    state = hass.states.get("sensor.hearth_brain_waitlist")
    assert state is not None
    assert state.state == expected


_PHONE_FIXTURES = (
    Path(__file__).parents[2] / "brain" / "Tests" / "BrainCoreTests" / "Fixtures" / "phone"
)
_HEARTHCORE = Path(__file__).parents[2] / "HearthCore" / "Sources" / "HearthCore"


async def test_charging_with_no_waitlist_entry_reads_charging(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    """The brain keeps the run with no waitlist state and no spot while a session is live; the
    card says "Charging" (HearthCore cpLiveContent), so the sensor does too."""
    phone = json.loads((_PHONE_FIXTURES / "charging.json").read_text())
    phone["display"].pop("railHeadline", None)
    phone["state"]["waitlist"] = {"kind": "notQueued"}
    await set_up(hass, hass_admin_user, aioclient_mock, run=_run(None), spot=None, phone=phone)

    state = hass.states.get("sensor.hearth_brain_waitlist")
    assert state is not None
    assert state.state == "Charging"


async def test_charging_with_no_phone_view_still_reads_the_line(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    await set_up(hass, hass_admin_user, aioclient_mock, run=_run(None), spot=None, phone=None)

    state = hass.states.get("sensor.hearth_brain_waitlist")
    assert state is not None
    assert state.state == "Not in line"


async def test_an_excluded_offer_reads_as_the_card_does(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    """An offer on an excluded charger, which Auto lets lapse: "Excluded charger", as the card."""
    phone = {
        **json.loads((_PHONE_FIXTURES / "accept-pending.json").read_text()),
        "offerExcluded": True,
    }
    await set_up(
        hass, hass_admin_user, aioclient_mock, run=_run("ACCEPT_PENDING"), spot=_SPOT_2, phone=phone
    )

    state = hass.states.get("sensor.hearth_brain_waitlist")
    assert state is not None
    assert state.state == "Excluded charger"


@pytest.mark.parametrize(
    ("fixture", "spot", "expected"),
    [
        ("accept-pending", _SPOT_2, "You're up"),
        ("pending-plug-in", None, "On hold"),
        ("charging-fault", None, "Not charging"),
        ("pass", _SPOT_2, "Snoozed"),
        ("charging", None, "Charging"),
        # The card's untimed in-line words ("In line") keep the sensor's place in line.
        ("waiting-3", {**_SPOT_2, "position": 3}, "#3 in line"),
    ],
)
async def test_the_phone_views_headline_comes_first(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    fixture: str,
    spot: dict[str, Any] | None,
    expected: str,
) -> None:
    """The brain's own phone views (its fixtures): the rail's headline, even with no run state."""
    phone = json.loads((_PHONE_FIXTURES / f"{fixture}.json").read_text())
    await set_up(hass, hass_admin_user, aioclient_mock, run=_run(None), spot=spot, phone=phone)

    state = hass.states.get("sensor.hearth_brain_waitlist")
    assert state is not None
    assert state.state == expected


def _swift_table(source: str, name: str) -> dict[str, str]:
    """`"STATUS": .kind` pairs of one HearthCore dictionary literal."""
    block = re.search(rf"let {name}: \[String: \w+\] = \[(.*?)\]", source, re.S)
    assert block is not None, name
    return dict(re.findall(r'"([A-Z_]+)":\s*\.(\w+)', block.group(1)))


def _all_literal_returns(body: str) -> set[str]:
    """The words a headline function returns. Each `return` must be one plain literal or nil: a
    constant, a ternary or an interpolation would slip past these guards unread (QA-108)."""
    code = re.sub(r"//.*", "", body)
    values = [value.strip() for value in re.findall(r"\breturn\b([^\n;}]*)", code)]
    unread = [value for value in values if not re.fullmatch(r'nil|"[^"\\]+"', value)]
    assert not unread, f"this guard can't read these headlines: {unread}"
    # A word with no `return` (an implicit one, or a constant's) is not read either.
    words = {value.strip('"') for value in values if value != "nil"}
    returned = [value for value in values if value != "nil"]
    labels = re.findall(r'(?:case|==|,)\s*"[^"]*"', code)
    assert len(re.findall(r'"[^"]*"', code)) == len(returned) + len(labels)
    return words


@pytest.mark.parametrize(
    "line",
    [
        "return CP_HEADLINE_WORD",
        'return place == nil ? "In line" : "Next"',
        'return "#\\(place) in line"',
        'return\n        "Held"',
        '"Held"',
        'let word = "Held"\n    return nil',
    ],
)
def test_the_drift_guards_refuse_a_headline_they_cannot_read(line: str) -> None:
    """QA-108: a new headline in another form fails the guards instead of passing unseen."""
    read = 'if status == "PENDING" { return "Pending" } // return other\n    return nil\n'
    assert _all_literal_returns(read) == {"Pending"}
    with pytest.raises(AssertionError):
        _all_literal_returns(read + "    " + line + "\n")


def test_every_hearthcore_phase_word_is_the_sensors() -> None:
    """Drift guard: every status HearthCore's rail headline names (its hold and done tables and
    its own cases) reads the same words here, so a new hold can't silently miss Home Assistant."""
    content = (_HEARTHCORE / "CpLiveActivityContent.swift").read_text()
    mapping = (_HEARTHCORE / "CpSnapshotMapping.swift").read_text()
    body = re.search(
        r"func cpRailHeadline\(_ status: String\) -> String\? \{(.*?)\n\}", mapping, re.S
    )
    assert body is not None
    _all_literal_returns(body.group(1))
    kind_words = dict(re.findall(r'case \.(\w+): return "([^"]+)"', body.group(1)))
    expected = dict(re.findall(r'case "([A-Z_]+)": return "([^"]+)"', body.group(1)))
    assert len(kind_words) + len(expected) == len(re.findall(r"^\s*case ", body.group(1), re.M))
    for table in ("cpLiveHoldStatuses", "cpLiveDoneStatuses"):
        for status, kind in _swift_table(content, table).items():
            expected[status] = kind_words[kind]
    assert len(expected) >= 8
    expected["CHARGING"] = "Charging"
    assert {status: RUN_PHASE_TEXT.get(status) for status in expected} == expected


def test_the_untimed_in_line_headlines_are_hearthcores() -> None:
    """Drift guard: LINE_HEADLINES is every word HearthCore's cpUntimedHeadline gives a card in line
    (all but "Charging", a phase of its own), so a new in-line word keeps the place in line."""
    mapping = (_HEARTHCORE / "CpSnapshotMapping.swift").read_text()
    body = re.search(r"func cpUntimedHeadline\(.*?\) -> String\? \{(.*?)\n\}", mapping, re.S)
    assert body is not None
    words = _all_literal_returns(body.group(1))
    assert "Charging" in words
    assert len(words) >= 4
    assert words - {RUN_PHASE_TEXT["CHARGING"]} == LINE_HEADLINES


async def test_waitlist_attribute_names_are_unchanged_by_the_phase(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    """QA-77: only the state follows the run; every attribute keeps its name and value."""
    await set_up(hass, hass_admin_user, aioclient_mock, run=_run("CHARGING"), spot=_SPOT_2)

    state = hass.states.get("sensor.hearth_brain_waitlist")
    assert state is not None
    assert state.state == "Charging"
    assert {
        key: state.attributes[key]
        for key in (
            "position",
            "building",
            "chargers",
            "joined_at",
            "run_active",
            "run_state",
            "run_deadline",
            "run_source",
            "run_auto",
        )
    } == {
        "position": 2,
        "building": "MG",
        "chargers": 2,
        "joined_at": "x",
        "run_active": True,
        "run_state": "CHARGING",
        "run_deadline": None,
        "run_source": "iphone",
        "run_auto": True,
    }


async def test_signed_out_brain(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    await set_up(
        hass,
        hass_admin_user,
        aioclient_mock,
        health="rejected",
        sessionStart=None,
        alert="Sign-in rejected — update the password",
    )

    signed_in = hass.states.get("binary_sensor.hearth_brain_signed_in")
    age = hass.states.get("sensor.hearth_brain_session_age")
    health = hass.states.get("sensor.hearth_brain_health")
    assert signed_in is not None
    assert age is not None
    assert health is not None
    assert signed_in.state == STATE_OFF
    assert age.state == STATE_UNKNOWN
    assert health.state == "rejected"
    assert health.attributes["alert"] == "Sign-in rejected — update the password"


async def test_health_is_unknown_before_the_brain_has_booted(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    await set_up(hass, hass_admin_user, aioclient_mock, health=None, clockSynced=False)

    health = hass.states.get("sensor.hearth_brain_health")
    signed_in = hass.states.get("binary_sensor.hearth_brain_signed_in")
    assert health is not None
    assert signed_in is not None
    assert health.state == STATE_UNKNOWN
    assert health.attributes["clock_synced"] is False
    assert signed_in.state == STATE_UNKNOWN


async def test_a_malformed_figure_is_unknown_not_a_crash(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    await set_up(hass, hass_admin_user, aioclient_mock, calls={"calls": "many"}, totals=None)

    calls = hass.states.get("sensor.hearth_brain_calls_today")
    requests = hass.states.get("sensor.hearth_brain_requests_today")
    assert calls is not None
    assert requests is not None
    assert calls.state == STATE_UNKNOWN
    assert requests.state == STATE_UNKNOWN


async def test_addon_down_makes_entities_unavailable(
    hass: HomeAssistant,
    hass_admin_user: User,
    hass_client: Any,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
    caplog: pytest.LogCaptureFixture,
) -> None:
    """Review focus 5: never a stale "Signed in"; every view answers 503."""
    await set_up(hass, hass_admin_user, aioclient_mock)
    assert hass.states.get("binary_sensor.hearth_brain_signed_in").state == STATE_ON  # type: ignore[union-attr]

    await poll(hass, freezer, aioclient_mock, exc=ClientConnectionError())
    for method, path in VIEWS:
        aioclient_mock.request(
            method,
            f"http://a0d7b954-hearth-brain:8099/v1/{path.split('/')[-1]}",
            exc=ClientConnectionError(),
        )

    for entity_id in EXPECTED_STATES:
        state = hass.states.get(entity_id)
        assert state is not None
        assert state.state == STATE_UNAVAILABLE, entity_id

    client = await hass_client()
    for method, path in VIEWS:
        body = {"command": "signIn", "email": EMAIL, "password": PASSWORD}
        response = await getattr(client, method)(path, json=body)
        assert response.status == 503, path
        assert await response.json() == {"error": "brain unreachable"}

    # Back up: the entities recover on the next poll.
    await poll(hass, freezer, aioclient_mock, json=snapshot())
    for entity_id, expected in EXPECTED_STATES.items():
        state = hass.states.get(entity_id)
        assert state is not None
        assert state.state == expected, entity_id
    assert_never_logged(caplog, SECRET, EMAIL, PASSWORD)


@pytest.mark.parametrize(
    "response",
    [
        {"exc": TimeoutError()},
        {"status": 500, "json": {"error": "boom"}},
        {"status": 200, "text": "not json"},
        {"status": 200, "json": ["not", "an", "object"]},
    ],
)
async def test_any_failed_poll_makes_entities_unavailable(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
    response: dict[str, Any],
) -> None:
    await set_up(hass, hass_admin_user, aioclient_mock)

    await poll(hass, freezer, aioclient_mock, **response)

    state = hass.states.get("sensor.hearth_brain_health")
    assert state is not None
    assert state.state == STATE_UNAVAILABLE


async def test_coordinator_401_raises_a_repair_and_recovers(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
    caplog: pytest.LogCaptureFixture,
) -> None:
    await set_up(hass, hass_admin_user, aioclient_mock)
    issues = ir.async_get(hass)

    for _ in range(2):
        # A brain that refuses the secret refuses it on every route.
        aioclient_mock.clear_requests()
        aioclient_mock.get(BRAIN_URL, status=401)
        freezer.tick(POLL)
        async_fire_time_changed(hass)
        await hass.async_block_till_done()

    assert hass.states.get("sensor.hearth_brain_health").state == STATE_UNAVAILABLE  # type: ignore[union-attr]
    issue = issues.async_get_issue(DOMAIN, ISSUE_SECRET_MISMATCH)
    assert issue is not None
    assert issue.severity is ir.IssueSeverity.ERROR
    assert (
        len([r for r in caplog.records if "add-on refused the shared secret" in r.getMessage()])
        == 1
    )

    await poll(hass, freezer, aioclient_mock, json=snapshot())
    assert hass.states.get("sensor.hearth_brain_health").state == "signedIn"  # type: ignore[union-attr]
    assert issues.async_get_issue(DOMAIN, ISSUE_SECRET_MISMATCH) is None
    assert_never_logged(caplog, SECRET)


async def test_setup_retries_while_the_addon_is_down(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    caplog: pytest.LogCaptureFixture,
) -> None:
    mock_snapshot(aioclient_mock, exc=ClientConnectionError())
    entry = make_entry([hass_admin_user.id])

    await setup_entry(hass, entry)

    assert entry.state is ConfigEntryState.SETUP_RETRY
    assert_never_logged(caplog, SECRET)


async def test_unload_and_reload(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    entry = await set_up(hass, hass_admin_user, aioclient_mock)

    assert await hass.config_entries.async_unload(entry.entry_id)
    await hass.async_block_till_done()
    assert entry.state is ConfigEntryState.NOT_LOADED
    state = hass.states.get("sensor.hearth_brain_health")
    assert state is not None
    assert state.state == STATE_UNAVAILABLE

    assert await hass.config_entries.async_setup(entry.entry_id)
    await hass.async_block_till_done()
    assert entry.state is ConfigEntryState.LOADED
    assert hass.states.get("sensor.hearth_brain_health").state == "signedIn"  # type: ignore[union-attr]


async def test_health_is_an_enum_of_the_brain_states(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    await set_up(hass, hass_admin_user, aioclient_mock)

    health = hass.states.get("sensor.hearth_brain_health")
    assert health is not None
    assert health.attributes["device_class"] == "enum"
    assert health.attributes["options"] == list(HEALTH_STATES)


async def test_an_unknown_health_value_reads_unknown(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    """A brain newer than the integration must not break the sensor."""
    await set_up(hass, hass_admin_user, aioclient_mock, health="napping")

    health = hass.states.get("sensor.hearth_brain_health")
    assert health is not None
    assert health.state == STATE_UNKNOWN


async def test_waitlist_carries_the_run(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    run = {
        "active": True,
        "startedAt": "2026-12-08T09:00:00-08:00",
        "source": "dashboard",
        "state": "ACCEPT_PENDING",
        "deadline": "2026-12-08T09:35:00-08:00",
        "auto": True,
    }
    await set_up(hass, hass_admin_user, aioclient_mock, run=run)

    state = hass.states.get("sensor.hearth_brain_waitlist")
    assert state is not None
    assert state.attributes["run_active"] is True
    assert state.attributes["run_state"] == "ACCEPT_PENDING"
    assert state.attributes["run_deadline"] == "2026-12-08T09:35:00-08:00"
    assert state.attributes["run_source"] == "dashboard"
    assert state.attributes["run_auto"] is True
    assert "startedAt" not in state.attributes


async def test_waitlist_shows_no_run_attributes_without_a_run_in_the_snapshot(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    """A Phase 1 brain has no `run`."""
    mock_snapshot(aioclient_mock, json={k: v for k, v in snapshot().items() if k != "run"})
    await setup_entry(hass, make_entry([hass_admin_user.id]))

    state = hass.states.get("sensor.hearth_brain_waitlist")
    assert state is not None
    assert not any(key.startswith("run_") for key in state.attributes)


async def test_a_malformed_run_reads_unknown(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    run = {"active": "yes", "state": 3, "deadline": None, "source": None, "auto": 1}
    await set_up(hass, hass_admin_user, aioclient_mock, run=run)

    state = hass.states.get("sensor.hearth_brain_waitlist")
    assert state is not None
    assert state.attributes["run_active"] is None
    assert state.attributes["run_state"] is None
    assert state.attributes["run_auto"] is None


async def test_a_single_account_brain_has_no_auto_lease_attributes(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    """A 0.2.x brain lists no accounts: the waitlist carries no F-83 attributes."""
    await set_up(hass, hass_admin_user, aioclient_mock)

    state = hass.states.get("sensor.hearth_brain_waitlist")
    assert state is not None
    assert not any(
        key in state.attributes for key in ("auto_owner", "auto_lease_until", "cp_account_key")
    )
