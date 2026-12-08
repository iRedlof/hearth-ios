"""The brain's alert as a Home Assistant notification (ruling P4, until Phase 3's pushes).

On each successful poll, the snapshot's `alert`:
- becomes a text (or changes to another): one persistent notification (`hearth_brain_alert`,
  replacing any earlier one), and one call to the notify service chosen in the options, if any;
- stays the same: nothing new, even if the owner dismissed the notification;
- clears: the notification is dismissed. The first successful poll after setup (a restart or a
  reload) with no alert dismisses it too, so one left from before does not stay. Unloading
  dismisses nothing: a reload must not hide a live alert.

A failed poll changes nothing. The notify call carries the alert text and the integration's
name only, both through the redacting filter's rules.
"""

from __future__ import annotations

from collections.abc import Mapping
from typing import Any

from homeassistant.components import persistent_notification
from homeassistant.core import HomeAssistant, callback
from homeassistant.exceptions import HomeAssistantError

from .const import ALERT_NOTIFICATION_ID, CONF_NOTIFY_SERVICE, LOGGER, NAME, NOTIFY_DOMAIN
from .coordinator import HearthBrainConfigEntry, HearthBrainCoordinator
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


class AlertNotifier:
    """Follows the coordinator and raises, repeats nothing and dismisses the notification."""

    def __init__(
        self,
        hass: HomeAssistant,
        entry: HearthBrainConfigEntry,
        coordinator: HearthBrainCoordinator,
    ) -> None:
        self._hass = hass
        self._entry = entry
        self._coordinator = coordinator
        self._shown: str | None = None
        # False until a successful poll has been followed: the first one always applies.
        self._synced = False

    @callback
    def async_start(self) -> None:
        """Reads the snapshot already polled, then follows every later poll until unload."""
        self._entry.async_on_unload(self._coordinator.async_add_listener(self.async_update))
        self.async_update()

    @callback
    def async_update(self) -> None:
        if not self._coordinator.last_update_success:
            return
        alert = alert_text(self._coordinator.data)
        if self._synced and alert == self._shown:
            return
        self._synced = True
        self._shown = alert
        if alert is None:
            LOGGER.debug("The brain's alert cleared; its notification is dismissed")
            persistent_notification.async_dismiss(self._hass, ALERT_NOTIFICATION_ID)
            return
        LOGGER.debug("The brain raised an alert; it is shown as a notification")
        persistent_notification.async_create(
            self._hass, alert, title=NAME, notification_id=ALERT_NOTIFICATION_ID
        )
        service = chosen_notify_service(self._entry.options)
        if service is not None:
            self._entry.async_create_task(
                self._hass, self._send(service, alert), f"{NAME} alert to notify.{service}"
            )

    async def _send(self, service: str, alert: str) -> None:
        try:
            await self._hass.services.async_call(
                NOTIFY_DOMAIN, service, {"message": alert, "title": NAME}, blocking=True
            )
        except HomeAssistantError as err:
            # The error's text is not logged: a notify integration may quote the message.
            LOGGER.warning(
                "The Hearth Brain alert could not be sent with notify.%s (%s)",
                service,
                type(err).__name__,
            )
