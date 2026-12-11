"""The brain's alert as a persistent notification and an optional notify call (ruling P4)."""

from __future__ import annotations

from datetime import timedelta
from typing import Any

import pytest
from aiohttp import ClientConnectionError
from freezegun.api import FrozenDateTimeFactory
from homeassistant.auth.models import User
from homeassistant.components import persistent_notification
from homeassistant.core import HomeAssistant, ServiceCall
from homeassistant.exceptions import HomeAssistantError

from custom_components.hearth_brain.alerts import alert_text, chosen_notify_service
from custom_components.hearth_brain.const import (
    ALERT_NOTIFICATION_ID,
    CONF_NOTIFY_SERVICE,
)
from custom_components.hearth_brain.instances import Instance

from .helpers import (
    EMAIL,
    FRIEND_ID,
    MAIN_ID,
    PASSWORD,
    SANDBOX_BASE,
    SECRET,
    AiohttpClientMocker,
    MockConfigEntry,
    assert_never_logged,
    async_fire_time_changed,
    async_mock_service,
    make_entry,
    mock_legacy_brain,
    mock_multi_brain,
    mock_snapshot,
    setup_entry,
    snapshot,
    wire,
)

ALERT = "Sign-in failed 3 times; the brain waits before it tries again"
OTHER_ALERT = "ChargePoint blocked the sign-in"
POLL = timedelta(seconds=15)


def notifications(hass: HomeAssistant) -> dict[str, Any]:
    return dict(persistent_notification._async_get_or_create_notifications(hass))


async def start(
    hass: HomeAssistant,
    user: User,
    mock: AiohttpClientMocker,
    *,
    notify: str | None = None,
    **overrides: Any,
) -> MockConfigEntry:
    mock_snapshot(mock, json=snapshot(**overrides))
    entry = make_entry([user.id], notify_service=notify)
    await setup_entry(hass, entry)
    return entry


async def poll(
    hass: HomeAssistant, freezer: FrozenDateTimeFactory, mock: AiohttpClientMocker, **response: Any
) -> None:
    mock.clear_requests()
    mock_snapshot(mock, **response)
    freezer.tick(POLL)
    async_fire_time_changed(hass)
    await hass.async_block_till_done()


async def test_a_new_alert_raises_one_persistent_notification(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    await start(hass, hass_admin_user, aioclient_mock)
    assert notifications(hass) == {}

    await poll(hass, freezer, aioclient_mock, json=snapshot(alert=ALERT))

    shown = notifications(hass)
    assert list(shown) == [ALERT_NOTIFICATION_ID]
    assert shown[ALERT_NOTIFICATION_ID]["message"] == ALERT
    assert shown[ALERT_NOTIFICATION_ID]["title"] == "Hearth Brain"


async def test_an_alert_already_there_at_setup_is_shown(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    await start(hass, hass_admin_user, aioclient_mock, alert=ALERT)

    assert notifications(hass)[ALERT_NOTIFICATION_ID]["message"] == ALERT


async def test_a_repeated_alert_raises_no_new_notification(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    """The owner dismissed it; the same alert on the next polls does not bring it back."""
    calls = async_mock_service(hass, "notify", "mobile_app_phone")
    await start(hass, hass_admin_user, aioclient_mock, notify="mobile_app_phone", alert=ALERT)
    persistent_notification.async_dismiss(hass, ALERT_NOTIFICATION_ID)

    for _ in range(3):
        await poll(hass, freezer, aioclient_mock, json=snapshot(alert=ALERT))

    assert notifications(hass) == {}
    assert len(calls) == 1


async def test_a_different_alert_replaces_the_notification(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    calls = async_mock_service(hass, "notify", "mobile_app_phone")
    await start(hass, hass_admin_user, aioclient_mock, notify="mobile_app_phone", alert=ALERT)

    await poll(hass, freezer, aioclient_mock, json=snapshot(alert=OTHER_ALERT))

    shown = notifications(hass)
    assert list(shown) == [ALERT_NOTIFICATION_ID]
    assert shown[ALERT_NOTIFICATION_ID]["message"] == OTHER_ALERT
    assert [call.data["message"] for call in calls] == [ALERT, OTHER_ALERT]


async def test_a_cleared_alert_dismisses_the_notification(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    await start(hass, hass_admin_user, aioclient_mock, alert=ALERT)

    await poll(hass, freezer, aioclient_mock, json=snapshot(alert=None))
    assert notifications(hass) == {}

    # And it comes back when the brain raises it again.
    await poll(hass, freezer, aioclient_mock, json=snapshot(alert=ALERT))
    assert notifications(hass)[ALERT_NOTIFICATION_ID]["message"] == ALERT


async def test_a_stale_notification_is_dismissed_by_the_first_empty_snapshot(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    """Left from before a restart or reload: the brain's first answer says there is no alert."""
    persistent_notification.async_create(
        hass, ALERT, title="Hearth Brain", notification_id=ALERT_NOTIFICATION_ID
    )

    await start(hass, hass_admin_user, aioclient_mock, alert=None)

    assert notifications(hass) == {}


async def test_a_reload_keeps_a_live_alert_and_clears_a_gone_one(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    entry = await start(hass, hass_admin_user, aioclient_mock, alert=ALERT)

    # Unloading hides nothing: the alert still stands.
    assert await hass.config_entries.async_unload(entry.entry_id)
    await hass.async_block_till_done()
    assert notifications(hass)[ALERT_NOTIFICATION_ID]["message"] == ALERT

    # Set up again after the alert cleared: the first empty snapshot dismisses it.
    aioclient_mock.clear_requests()
    mock_snapshot(aioclient_mock, json=snapshot(alert=None))
    assert await hass.config_entries.async_setup(entry.entry_id)
    await hass.async_block_till_done()
    assert notifications(hass) == {}


async def test_a_failed_poll_changes_no_notification(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    """The add-on going down is not the alert clearing, nor a new one when it is back."""
    calls = async_mock_service(hass, "notify", "mobile_app_phone")
    await start(hass, hass_admin_user, aioclient_mock, notify="mobile_app_phone", alert=ALERT)

    await poll(hass, freezer, aioclient_mock, exc=ClientConnectionError())
    assert notifications(hass)[ALERT_NOTIFICATION_ID]["message"] == ALERT

    await poll(hass, freezer, aioclient_mock, json=snapshot(alert=ALERT))
    assert len(calls) == 1


async def test_the_notify_option_sends_the_alert_text_once_and_no_secret(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
    caplog: pytest.LogCaptureFixture,
) -> None:
    calls = async_mock_service(hass, "notify", "mobile_app_phone")
    await start(hass, hass_admin_user, aioclient_mock, notify="mobile_app_phone")
    assert calls == []

    await poll(hass, freezer, aioclient_mock, json=snapshot(alert=ALERT))
    await poll(hass, freezer, aioclient_mock, json=snapshot(alert=ALERT))

    assert len(calls) == 1
    call: ServiceCall = calls[0]
    assert (call.domain, call.service) == ("notify", "mobile_app_phone")
    assert dict(call.data) == {"message": ALERT, "title": "Hearth Brain"}
    for value in (SECRET, EMAIL, PASSWORD):
        assert value not in repr(call.data)
    assert_never_logged(caplog, SECRET)


async def test_without_the_notify_option_no_service_is_called(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
) -> None:
    calls = async_mock_service(hass, "notify", "mobile_app_phone")

    await start(hass, hass_admin_user, aioclient_mock, alert=ALERT)

    assert calls == []
    assert ALERT_NOTIFICATION_ID in notifications(hass)


async def test_an_alert_quoting_a_secret_is_redacted(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    """A second line: the brain never puts a secret in an alert, but none is passed on."""
    calls = async_mock_service(hass, "notify", "mobile_app_phone")
    leaky = f"Bearer {SECRET} for {EMAIL}"

    await start(hass, hass_admin_user, aioclient_mock, notify="mobile_app_phone", alert=leaky)

    message = notifications(hass)[ALERT_NOTIFICATION_ID]["message"]
    for text in (message, calls[0].data["message"]):
        assert SECRET not in text
        assert EMAIL not in text


async def test_a_failing_notify_service_is_one_warning_and_keeps_the_notification(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    caplog: pytest.LogCaptureFixture,
) -> None:
    async def fail(call: ServiceCall) -> None:
        raise HomeAssistantError(f"could not deliver {call.data['message']}")

    hass.services.async_register("notify", "mobile_app_phone", fail)

    await start(hass, hass_admin_user, aioclient_mock, notify="mobile_app_phone", alert=ALERT)

    assert ALERT_NOTIFICATION_ID in notifications(hass)
    warnings = [r for r in caplog.records if "could not be sent" in r.getMessage()]
    assert len(warnings) == 1
    assert "notify.mobile_app_phone" in warnings[0].getMessage()
    assert ALERT not in warnings[0].getMessage()


async def test_a_notify_service_that_is_gone_is_one_warning(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    caplog: pytest.LogCaptureFixture,
) -> None:
    await start(hass, hass_admin_user, aioclient_mock, notify="mobile_app_old", alert=ALERT)

    assert ALERT_NOTIFICATION_ID in notifications(hass)
    warnings = [r for r in caplog.records if "could not be sent" in r.getMessage()]
    assert len(warnings) == 1


async def test_unload_stops_following_the_alert(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
) -> None:
    entry = await start(hass, hass_admin_user, aioclient_mock)
    coordinator = entry.runtime_data
    await hass.config_entries.async_unload(entry.entry_id)
    await hass.async_block_till_done()

    coordinator.async_set_updated_data(snapshot(alert=ALERT))

    assert notifications(hass) == {}


@pytest.mark.parametrize(
    ("value", "expected"),
    [(ALERT, ALERT), (f"  {ALERT}\n", ALERT), (None, None), ("", None), ("   ", None), (3, None)],
)
def test_alert_text(value: object, expected: str | None) -> None:
    assert alert_text(snapshot(alert=value)) == expected


@pytest.mark.parametrize(
    ("options", "expected"),
    [
        ({CONF_NOTIFY_SERVICE: "mobile_app_phone"}, "mobile_app_phone"),
        ({CONF_NOTIFY_SERVICE: ""}, None),
        ({CONF_NOTIFY_SERVICE: 3}, None),
        ({}, None),
    ],
)
def test_chosen_notify_service(options: dict[str, Any], expected: str | None) -> None:
    assert chosen_notify_service(options) == expected


# 0.3: one notification per (instance, account).

MAIN_ALERT_ID = f"hearth_brain_production_{MAIN_ID}"
FRIEND_ALERT_ID = f"hearth_brain_production_{FRIEND_ID}"


async def start_multi(
    hass: HomeAssistant,
    user: User,
    mock: AiohttpClientMocker,
    snapshots: dict[str, Any],
    *,
    instance: Instance = Instance.PRODUCTION,
    notify: str | None = None,
) -> MockConfigEntry:
    mock_multi_brain(mock, instance, snapshots=snapshots)
    entry = make_entry([user.id], notify_service=notify, instance=instance)
    await setup_entry(hass, entry)
    return entry


async def poll_multi(
    hass: HomeAssistant,
    freezer: FrozenDateTimeFactory,
    mock: AiohttpClientMocker,
    snapshots: dict[str, Any],
    accounts: Any = None,
) -> None:
    mock.clear_requests()
    mock_multi_brain(mock, snapshots=snapshots, accounts=accounts)
    freezer.tick(POLL)
    async_fire_time_changed(hass)
    await hass.async_block_till_done()


async def test_each_account_has_its_own_notification(
    hass: HomeAssistant,
    hass_admin_user: User,
    aioclient_mock: AiohttpClientMocker,
    freezer: FrozenDateTimeFactory,
) -> None:
    calls = async_mock_service(hass, "notify", "mobile_app_phone")
    await start_multi(
        hass,
        hass_admin_user,
        aioclient_mock,
        {MAIN_ID: snapshot(alert=ALERT), FRIEND_ID: snapshot()},
        notify="mobile_app_phone",
    )
    await hass.async_block_till_done()

    shown = notifications(hass)
    assert set(shown) == {MAIN_ALERT_ID}
    assert shown[MAIN_ALERT_ID]["message"] == ALERT
    assert shown[MAIN_ALERT_ID]["title"] == "Hearth Brain · Main"
    assert [c.data for c in calls] == [{"message": ALERT, "title": "Hearth Brain · Main"}]

    # Friend raises one too; Main's is unchanged, so it is not sent again.
    await poll_multi(
        hass,
        freezer,
        aioclient_mock,
        {MAIN_ID: snapshot(alert=ALERT), FRIEND_ID: snapshot(alert=OTHER_ALERT)},
    )
    shown = notifications(hass)
    assert set(shown) == {MAIN_ALERT_ID, FRIEND_ALERT_ID}
    assert shown[FRIEND_ALERT_ID]["title"] == "Hearth Brain · Friend"
    assert len(calls) == 2

    # Main's clears; a missing snapshot (Friend's) keeps Friend's notification.
    await poll_multi(hass, freezer, aioclient_mock, {MAIN_ID: snapshot()})
    assert set(notifications(hass)) == {FRIEND_ALERT_ID}

    # Friend is removed: its notification goes.
    await poll_multi(
        hass,
        freezer,
        aioclient_mock,
        {MAIN_ID: snapshot()},
        accounts={"accounts": [wire("accounts")["accounts"][0]]},
    )
    assert notifications(hass) == {}
    assert len(calls) == 2


async def test_the_first_0_3_poll_dismisses_the_0_2_notification(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    persistent_notification.async_create(hass, ALERT, notification_id=ALERT_NOTIFICATION_ID)
    persistent_notification.async_create(hass, ALERT, notification_id=MAIN_ALERT_ID)

    await start_multi(
        hass, hass_admin_user, aioclient_mock, {MAIN_ID: snapshot(), FRIEND_ID: snapshot()}
    )

    assert notifications(hass) == {}


async def test_the_sandbox_accounts_notifications_are_the_sandboxs(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    await start_multi(
        hass,
        hass_admin_user,
        aioclient_mock,
        {MAIN_ID: snapshot(alert=ALERT), FRIEND_ID: snapshot()},
        instance=Instance.SANDBOX,
    )

    shown = notifications(hass)
    assert set(shown) == {f"hearth_brain_sandbox_{MAIN_ID}"}
    assert shown[f"hearth_brain_sandbox_{MAIN_ID}"]["title"] == "Hearth Brain sandbox · Main"


async def test_a_legacy_sandbox_brain_has_its_own_notification(
    hass: HomeAssistant, hass_admin_user: User, aioclient_mock: AiohttpClientMocker
) -> None:
    mock_legacy_brain(aioclient_mock, SANDBOX_BASE)
    aioclient_mock.get(f"{SANDBOX_BASE}/v1/snapshot", json=snapshot(alert=ALERT))
    await setup_entry(hass, make_entry([hass_admin_user.id], instance=Instance.SANDBOX))

    assert set(notifications(hass)) == {"hearth_brain_alert_sandbox"}
