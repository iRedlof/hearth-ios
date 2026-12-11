"""The brain's alerts as Home Assistant notifications (ruling P4, until Phase 3's pushes).

One notification per account: `hearth_brain_<instance>_<accountId>` from a 0.3 brain, and the
one `hearth_brain_alert` (production) or `hearth_brain_alert_sandbox` from a 0.2.x brain. On
each successful poll, an account's snapshot `alert`:
- becomes a text (or changes to another): one persistent notification (replacing any earlier
  one of that account), and one call to the notify service chosen in the options, if any;
- stays the same: nothing new, even if the owner dismissed the notification;
- clears: the notification is dismissed. The first successful poll after setup (a restart or a
  reload) with no alert dismisses it too, so one left from before does not stay. Unloading
  dismisses nothing: a reload must not hide a live alert.

An account the brain no longer lists has its notification dismissed; one whose snapshot did not
come this poll keeps its notification as it is. The first poll of a 0.3 brain also dismisses
the 0.2.x notification. A failed poll changes nothing. The notify call carries the alert text
and the instance's and account's names only, all through the redacting filter's rules.
"""

from __future__ import annotations

from collections.abc import Mapping
from typing import Any

from homeassistant.components import persistent_notification
from homeassistant.core import HomeAssistant, callback
from homeassistant.exceptions import HomeAssistantError

from .const import (
    ACCOUNT_ALERT_PREFIX,
    ALERT_NOTIFICATION_ID,
    CONF_NOTIFY_SERVICE,
    LOGGER,
    NOTIFY_DOMAIN,
)
from .coordinator import BrainData, HearthBrainConfigEntry, HearthBrainCoordinator
from .instances import Instance
from .redact import redact
from .snapshot import text_at


def alert_text(snapshot: Mapping[str, Any]) -> str | None:
    """The snapshot's alert, redacted; None when there is none (or it is blank)."""
    alert = text_at(snapshot, "alert")
    if alert is None or not alert.strip():
        return None
    return redact(alert.strip())


def chosen_notify_service(options: Mapping[str, Any]) -> str | None:
    """The `notify.<name>` service's name from the options, or None."""
    service = options.get(CONF_NOTIFY_SERVICE)
    return service if isinstance(service, str) and service else None


def account_notification_id(instance: Instance, account_id: str) -> str:
    return f"{ACCOUNT_ALERT_PREFIX}_{instance.value}_{account_id}"


def legacy_notification_id(instance: Instance) -> str:
    return instance.scoped(ALERT_NOTIFICATION_ID)


def wanted_alerts(
    data: BrainData, instance: Instance
) -> tuple[dict[str, tuple[str, str | None]], frozenset[str]]:
    """`{notification id: (title, alert)}` this poll knows, and the ids of every listed account.

    An account listed without a snapshot is in the second only: its notification stays as is.
    """
    if not data.multi_account:
        alert = alert_text(data.primary or {})
        return {legacy_notification_id(instance): (instance.label, alert)}, frozenset()
    wanted = {
        account_notification_id(instance, account.id): (
            redact(f"{instance.label} · {account.nickname}"),
            alert_text(snapshot),
        )
        for account in data.accounts
        if (snapshot := data.snapshots.get(account.id)) is not None
    }
    listed = frozenset(account_notification_id(instance, a.id) for a in data.accounts)
    return wanted, listed


class AlertNotifier:
    """Follows the coordinator and raises, repeats nothing and dismisses the notifications."""

    def __init__(
        self,
        hass: HomeAssistant,
        entry: HearthBrainConfigEntry,
        coordinator: HearthBrainCoordinator,
    ) -> None:
        self._hass = hass
        self._entry = entry
        self._coordinator = coordinator
        # The alert each notification shows (None: dismissed), as of the last applied poll.
        self._shown: Mapping[str, str | None] = {}
        # False until a successful poll has been followed: the first one always applies.
        self._synced = False

    @callback
    def async_start(self) -> None:
        """Reads the poll already made, then follows every later poll until unload."""
        self._entry.async_on_unload(self._coordinator.async_add_listener(self.async_update))
        self.async_update()

    @callback
    def async_update(self) -> None:
        if not self._coordinator.last_update_success:
            return
        instance = self._coordinator.instance
        wanted, listed = wanted_alerts(self._coordinator.data, instance)
        # The first poll also clears a notification left from before (a 0.2.x one, say).
        candidates = set(self._shown) | (
            set() if self._synced else {legacy_notification_id(instance)}
        )
        stale = candidates - wanted.keys() - listed
        for notification_id in stale:
            self._apply(notification_id, "", None)
        shown = {k: v for k, v in self._shown.items() if k not in stale}
        for notification_id, (title, alert) in wanted.items():
            if self._synced and notification_id in shown and shown[notification_id] == alert:
                continue
            shown[notification_id] = alert
            self._apply(notification_id, title, alert)
        self._synced = True
        self._shown = shown

    @callback
    def _apply(self, notification_id: str, title: str, alert: str | None) -> None:
        if alert is None:
            LOGGER.debug("A brain alert cleared; its notification is dismissed")
            persistent_notification.async_dismiss(self._hass, notification_id)
            return
        LOGGER.debug("The brain raised an alert; it is shown as a notification")
        persistent_notification.async_create(
            self._hass, alert, title=title, notification_id=notification_id
        )
        service = chosen_notify_service(self._entry.options)
        if service is not None:
            self._entry.async_create_task(
                self._hass, self._send(service, title, alert), f"{title} alert to notify.{service}"
            )

    async def _send(self, service: str, title: str, alert: str) -> None:
        try:
            await self._hass.services.async_call(
                NOTIFY_DOMAIN, service, {"message": alert, "title": title}, blocking=True
            )
        except HomeAssistantError as err:
            # The error's text is not logged: a notify integration may quote the message.
            LOGGER.warning(
                "The Hearth Brain alert could not be sent with notify.%s (%s)",
                service,
                type(err).__name__,
            )
