"""M3: the home IP's DataDome hold, relayed between the instances on every 15 s poll."""

from __future__ import annotations

import asyncio
import copy
import json
from datetime import timedelta
from typing import Any

import pytest
from aiohttp import ClientConnectionError
from freezegun.api import FrozenDateTimeFactory
from homeassistant.auth.models import User
from homeassistant.config_entries import ConfigEntryState
from homeassistant.core import HomeAssistant
from homeassistant.helpers import issue_registry as ir

from custom_components.hearth_brain.const import DOMAIN
from custom_components.hearth_brain.fingerprints import async_get_registry
from custom_components.hearth_brain.instances import Instance
from custom_components.hearth_brain.relay import hold_to_relay

from .helpers import (
    BASE,
    HOST,
    NO_ACCOUNTS,
    SANDBOX_BASE,
    SANDBOX_HOST,
    SANDBOX_SECRET,
    SECRET,
    AiohttpClientMocker,
    AiohttpClientMockResponse,
    assert_never_logged,
    async_fire_time_changed,
    bearer_of,
    brain_info,
    calls_to,
    make_entry,
    mock_multi_brain,
    setup_entry,
    wire,
)

POLL = timedelta(seconds=15)


def holds_sent(mock: AiohttpClientMocker, host: str) -> list[Any]:
    return [
        json.loads(c[2])
        for c in calls_to(mock, host)
        if c[0] == "PUT" and c[1].path == "/v1/ip-hold"
    ]


async def poll(hass: HomeAssistant, freezer: FrozenDateTimeFactory) -> None:
    freezer.tick(POLL)
    async_fire_time_changed(hass)
    # The relay runs as a background task of the polled entry.
    await hass.async_block_till_done(wait_background_tasks=True)


async def set_up(
    hass: HomeAssistant,
    user: User,
    mock: AiohttpClientMocker,
    *,
    production: Any,
    sandbox: Any,
    sandbox_entry: bool = True,
) -> None:
    mock_multi_brain(mock, Instance.PRODUCTION, brain=production, accounts=NO_ACCOUNTS)
    mock_multi_brain(mock, Instance.SANDBOX, brain=sandbox, accounts=NO_ACCOUNTS)
    mock.put(f"{BASE}/v1/ip-hold", status=204)
    mock.put(f"{SANDBOX_BASE}/v1/ip-hold", status=204)
    await setup_entry(hass, make_entry([user.id]))
    if sandbox_entry:
        await setup_entry(hass, make_entry([user.id], instance=Instance.SANDBOX))
    mock.mock_calls.clear()


async def test_a_hold_relays_to_the_other_instance(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    """holdRelaysToOtherInstance: production's DataDome hold reaches the sandbox within a poll,
    with the sandbox's secret, and again on every poll while it lasts."""
    await set_up(
        hass,
        hass_admin_user,
        aioclient_mock,
        production=wire("brain"),
        sandbox=brain_info(Instance.SANDBOX),
    )

    await poll(hass, freezer)

    assert holds_sent(aioclient_mock, SANDBOX_HOST) == [wire("request-ip-hold")]
    put = next(c for c in calls_to(aioclient_mock, SANDBOX_HOST) if c[0] == "PUT")
    assert bearer_of(put) == f"Bearer {SANDBOX_SECRET}"
    # The sandbox holds nothing of its own, so production gets nothing back.
    assert holds_sent(aioclient_mock, HOST) == []

    await poll(hass, freezer)

    assert len(holds_sent(aioclient_mock, SANDBOX_HOST)) == 2


async def test_the_sandboxs_hold_relays_to_production(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    await set_up(
        hass,
        hass_admin_user,
        aioclient_mock,
        production=brain_info(Instance.PRODUCTION),
        sandbox=brain_info(Instance.SANDBOX, held=True, source="sandbox"),
    )

    await poll(hass, freezer)

    assert holds_sent(aioclient_mock, HOST) == [
        {"until": wire("request-ip-hold")["until"], "source": "sandbox"}
    ]
    put = next(c for c in calls_to(aioclient_mock, HOST) if c[0] == "PUT")
    assert bearer_of(put) == f"Bearer {SECRET}"
    assert holds_sent(aioclient_mock, SANDBOX_HOST) == []


async def test_a_relayed_hold_is_never_sent_back(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    """The sandbox reports the hold it got from production (source production): no ping-pong."""
    await set_up(
        hass,
        hass_admin_user,
        aioclient_mock,
        production=wire("brain"),
        sandbox=brain_info(Instance.SANDBOX, held=True, source="production"),
    )

    await poll(hass, freezer)

    assert holds_sent(aioclient_mock, HOST) == []
    assert len(holds_sent(aioclient_mock, SANDBOX_HOST)) == 1


async def test_no_hold_relays_nothing(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    await set_up(
        hass,
        hass_admin_user,
        aioclient_mock,
        production=brain_info(Instance.PRODUCTION),
        sandbox=brain_info(Instance.SANDBOX),
    )

    await poll(hass, freezer)

    assert holds_sent(aioclient_mock, HOST) == []
    assert holds_sent(aioclient_mock, SANDBOX_HOST) == []


@pytest.mark.parametrize(
    "reply",
    [
        {"exc": ClientConnectionError()},
        {"exc": TimeoutError()},
        {"status": 404, "text": ""},
        {"status": 400, "json": {"error": "until must be a date"}},
    ],
)
async def test_a_relay_that_fails_never_fails_the_poll(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
    caplog: pytest.LogCaptureFixture,
    reply: dict[str, Any],
) -> None:
    """The sandbox is down or too old (0.2.x has no `/v1/ip-hold`): production's poll stands."""
    mock_multi_brain(aioclient_mock, Instance.PRODUCTION, brain=wire("brain"), accounts=NO_ACCOUNTS)
    aioclient_mock.put(f"{SANDBOX_BASE}/v1/ip-hold", **reply)
    aioclient_mock.get(f"{SANDBOX_BASE}/v1/brain", exc=ClientConnectionError())
    production = make_entry([hass_admin_user.id])
    await setup_entry(hass, production)
    sandbox = make_entry([hass_admin_user.id], instance=Instance.SANDBOX)
    await setup_entry(hass, sandbox)

    await poll(hass, freezer)

    assert production.state is ConfigEntryState.LOADED
    assert production.runtime_data.last_update_success
    assert sandbox.state is ConfigEntryState.SETUP_RETRY
    assert len(holds_sent(aioclient_mock, SANDBOX_HOST)) >= 1
    assert_never_logged(caplog, SECRET, SANDBOX_SECRET)


async def test_without_the_other_instance_nothing_is_relayed(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    await set_up(
        hass,
        hass_admin_user,
        aioclient_mock,
        production=wire("brain"),
        sandbox=brain_info(Instance.SANDBOX),
        sandbox_entry=False,
    )

    await poll(hass, freezer)

    assert aioclient_mock.mock_calls
    assert [c for c in aioclient_mock.mock_calls if c[0] == "PUT"] == []


@pytest.mark.parametrize(
    ("hold", "expected"),
    [
        (wire("brain")["ipHold"], wire("request-ip-hold")),
        ({**wire("brain")["ipHold"], "held": False}, None),
        ({**wire("brain")["ipHold"], "held": "true"}, None),
        ({**wire("brain")["ipHold"], "source": "sandbox"}, None),
        ({**wire("brain")["ipHold"], "source": None}, None),
        ({**wire("brain")["ipHold"], "until": None}, None),
        ({**wire("brain")["ipHold"], "until": "soon"}, None),
        # A time without an offset is not the brain's format.
        ({**wire("brain")["ipHold"], "until": "2026-12-08T09:10:00"}, None),
        ("held", None),
        (None, None),
    ],
)
def test_hold_to_relay(hold: Any, expected: dict[str, str] | None) -> None:
    assert hold_to_relay({"ipHold": hold}, Instance.PRODUCTION) == expected


async def test_a_slow_relay_never_holds_up_the_poll(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    await set_up(
        hass,
        hass_admin_user,
        aioclient_mock,
        production=wire("brain"),
        sandbox=brain_info(Instance.SANDBOX),
    )
    await hass.async_block_till_done(wait_background_tasks=True)
    started = asyncio.Event()
    release = asyncio.Event()

    async def slow_put(method: str, url: Any, data: Any) -> Any:
        started.set()
        await release.wait()
        return AiohttpClientMockResponse(method, url, status=204)

    aioclient_mock.clear_requests()
    mock_multi_brain(aioclient_mock, Instance.PRODUCTION, brain=wire("brain"), accounts=NO_ACCOUNTS)
    mock_multi_brain(aioclient_mock, Instance.SANDBOX, accounts=NO_ACCOUNTS)
    aioclient_mock.put(f"{SANDBOX_BASE}/v1/ip-hold", side_effect=slow_put)
    production = hass.config_entries.async_entries("hearth_brain")[0]
    polled_before = production.runtime_data.data
    freezer.tick(POLL)
    async_fire_time_changed(hass)
    await started.wait()
    await hass.async_block_till_done()

    # The poll finished while the relay still waits for the sandbox.
    assert production.runtime_data.data is not polled_before
    assert not release.is_set()
    release.set()
    await hass.async_block_till_done(wait_background_tasks=True)


async def test_both_blocked_each_instance_relays_its_own_hold(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    """Both instances' own breakers hold. Production exports its own hold even though the
    sandbox's (relayed to it) ends later; each is sent to the other, neither is sent back."""
    production_until = "2026-12-08T09:10:00-08:00"
    sandbox_until = "2026-12-08T10:30:00-08:00"
    production = brain_info(Instance.PRODUCTION, held=True, source="production")
    production["ipHold"]["until"] = production_until
    sandbox = brain_info(Instance.SANDBOX, held=True, source="sandbox")
    sandbox["ipHold"]["until"] = sandbox_until
    await set_up(hass, hass_admin_user, aioclient_mock, production=production, sandbox=sandbox)

    await poll(hass, freezer)

    assert holds_sent(aioclient_mock, SANDBOX_HOST) == [
        {"until": production_until, "source": "production"}
    ]
    assert holds_sent(aioclient_mock, HOST) == [{"until": sandbox_until, "source": "sandbox"}]


@pytest.mark.parametrize(
    ("instance", "reported"),
    [(Instance.PRODUCTION, "sandbox"), (Instance.SANDBOX, "production")],
)
async def test_a_brain_of_the_other_role_raises_a_repair_and_relays_nothing(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
    caplog: pytest.LogCaptureFixture,
    instance: Instance,
    reported: str,
) -> None:
    """The add-on's role changed under its entry: one warning, a repair, no relay, no prune."""
    good = {
        Instance.PRODUCTION: wire("brain"),
        Instance.SANDBOX: brain_info(Instance.SANDBOX, held=True, source="sandbox"),
    }
    await set_up(
        hass,
        hass_admin_user,
        aioclient_mock,
        production=good[Instance.PRODUCTION],
        sandbox=good[Instance.SANDBOX],
    )
    registry = await async_get_registry(hass)
    await registry.async_record(instance, "legacy", "ab" * 32)
    other_host = SANDBOX_HOST if instance is Instance.PRODUCTION else HOST
    wrong = copy.deepcopy(good[instance])
    wrong["role"] = reported
    caplog.clear()

    for _ in range(2):
        aioclient_mock.clear_requests()
        aioclient_mock.put(f"{BASE}/v1/ip-hold", status=204)
        aioclient_mock.put(f"{SANDBOX_BASE}/v1/ip-hold", status=204)
        mock_multi_brain(aioclient_mock, instance, brain=wrong, accounts=NO_ACCOUNTS)
        mock_multi_brain(
            aioclient_mock, instance.other, brain=brain_info(instance.other), accounts=NO_ACCOUNTS
        )
        await poll(hass, freezer)
        assert holds_sent(aioclient_mock, other_host) == []

    issue_id = instance.scoped("wrong_role")
    issue = ir.async_get(hass).async_get_issue(DOMAIN, issue_id)
    assert issue is not None
    assert issue.translation_key == issue_id
    assert issue.translation_placeholders == {"expected": instance.value, "reported": reported}
    warnings = [r for r in caplog.records if "reports the role" in r.getMessage()]
    assert len(warnings) == 1
    assert warnings[0].levelname == "WARNING"
    # A list from a brain of the wrong role never drops this instance's fingerprints.
    assert registry.accounts_of(instance) == {"legacy"}
    assert_never_logged(caplog, SECRET, SANDBOX_SECRET)

    # The role is right again: the repair clears and the relay resumes.
    aioclient_mock.clear_requests()
    aioclient_mock.put(f"{BASE}/v1/ip-hold", status=204)
    aioclient_mock.put(f"{SANDBOX_BASE}/v1/ip-hold", status=204)
    mock_multi_brain(aioclient_mock, instance, brain=good[instance], accounts=NO_ACCOUNTS)
    mock_multi_brain(
        aioclient_mock, instance.other, brain=brain_info(instance.other), accounts=NO_ACCOUNTS
    )
    await poll(hass, freezer)
    assert ir.async_get(hass).async_get_issue(DOMAIN, issue_id) is None
    assert len(holds_sent(aioclient_mock, other_host)) == 1


async def test_an_unknown_role_is_reported_as_unknown(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    caplog: pytest.LogCaptureFixture,
) -> None:
    info = brain_info(Instance.PRODUCTION)
    info["role"] = f"Bearer {SECRET}"
    mock_multi_brain(aioclient_mock, brain=info, accounts=NO_ACCOUNTS)
    await setup_entry(hass, make_entry([hass_admin_user.id]))

    issue = ir.async_get(hass).async_get_issue(DOMAIN, "wrong_role")
    assert issue is not None
    assert issue.translation_placeholders == {"expected": "production", "reported": "unknown"}
    assert_never_logged(caplog, SECRET)


async def test_the_relay_runs_even_when_the_accounts_fail(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    await set_up(
        hass,
        hass_admin_user,
        aioclient_mock,
        production=wire("brain"),
        sandbox=brain_info(Instance.SANDBOX),
    )
    aioclient_mock.clear_requests()
    aioclient_mock.put(f"{SANDBOX_BASE}/v1/ip-hold", status=204)
    aioclient_mock.get(f"{BASE}/v1/accounts", status=500, json={"error": "boom"})
    mock_multi_brain(aioclient_mock, Instance.PRODUCTION, brain=wire("brain"), accounts=NO_ACCOUNTS)
    mock_multi_brain(aioclient_mock, Instance.SANDBOX, accounts=NO_ACCOUNTS)

    await poll(hass, freezer)

    production = hass.config_entries.async_entries(DOMAIN)[0]
    assert not production.runtime_data.last_update_success
    assert holds_sent(aioclient_mock, SANDBOX_HOST) == [wire("request-ip-hold")]


async def test_relay_failures_warn_once_an_hour_per_instance(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
    caplog: pytest.LogCaptureFixture,
) -> None:
    await set_up(
        hass,
        hass_admin_user,
        aioclient_mock,
        production=wire("brain"),
        sandbox=brain_info(Instance.SANDBOX, held=True, source="sandbox"),
    )
    caplog.clear()

    def failing() -> None:
        aioclient_mock.clear_requests()
        aioclient_mock.put(f"{SANDBOX_BASE}/v1/ip-hold", exc=ClientConnectionError())
        aioclient_mock.put(f"{BASE}/v1/ip-hold", status=400, json={"error": "until"})
        mock_multi_brain(
            aioclient_mock, Instance.PRODUCTION, brain=wire("brain"), accounts=NO_ACCOUNTS
        )
        mock_multi_brain(
            aioclient_mock,
            Instance.SANDBOX,
            brain=brain_info(Instance.SANDBOX, held=True, source="sandbox"),
            accounts=NO_ACCOUNTS,
        )

    def warnings() -> list[str]:
        return [
            r.getMessage()
            for r in caplog.records
            if r.levelname == "WARNING" and "IP hold" in r.getMessage()
        ]

    for _ in range(4):
        failing()
        await poll(hass, freezer)
    # One for each direction (the sandbox did not answer; production refused), not one a poll.
    assert len(warnings()) == 2

    freezer.tick(timedelta(hours=1))
    failing()
    await poll(hass, freezer)
    assert len(warnings()) == 4
    assert_never_logged(caplog, SECRET, SANDBOX_SECRET)
