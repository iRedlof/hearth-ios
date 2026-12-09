"""Constants for the hearth_brain integration."""

from __future__ import annotations

import logging
from datetime import timedelta
from typing import Final

DOMAIN: Final = "hearth_brain"
NAME: Final = "Hearth Brain"

# Every module logs through this one logger, which carries the redacting filter (redact.py).
LOGGER: Final = logging.getLogger(__package__)

# Config entry data (from the Supervisor discovery) and options.
CONF_HOST: Final = "host"
CONF_PORT: Final = "port"
CONF_SECRET: Final = "secret"  # noqa: S105 (a config key, not a secret)
CONF_ALLOWED_USERS: Final = "allowed_users"
# The notify service (`notify.<name>`, stored as `<name>`) that also gets each brain alert.
CONF_NOTIFY_SERVICE: Final = "notify_service"

# The add-on's API (brain/Sources/BrainCore/API/BrainAPI.swift).
SNAPSHOT_PATH: Final = "/v1/snapshot"
REQUESTS_PATH: Final = "/v1/requests"
COMMAND_PATH: Final = "/v1/command"
CREDENTIALS_PATH: Final = "/v1/credentials"
LOCATIONS_PATH: Final = "/v1/locations"
SETTINGS_PATH: Final = "/v1/settings"
# Phase 3b: the phone's push tokens, and the owner's APNs key (set once; DOCS.md).
PUSH_REGISTER_PATH: Final = "/v1/push/register"
PUSH_KEY_PATH: Final = "/v1/push/key"
# Query parameters `GET /v1/requests` and `GET /v1/locations` understand; nothing else is
# forwarded.
REQUESTS_QUERY_KEYS: Final = ("filter", "limit", "before")
# The snapshot's reader names itself (iphone | dashboard); the add-on shows when each last read.
SNAPSHOT_QUERY_KEYS: Final = ("client",)
LOCATIONS_QUERY_KEYS: Final = ("lat", "lon")
# The add-on refuses larger bodies with 413; the views refuse them before forwarding.
MAX_BODY_BYTES: Final = 4096
# Every call to the add-on; the credentials POST answers 204 at once (sign-in runs later).
REQUEST_TIMEOUT_SECONDS: Final = 10.0

UPDATE_INTERVAL: Final = timedelta(seconds=15)

# Brain alerts (ruling P4, until Phase 3's pushes): one persistent notification with this id, and
# optionally one call to the chosen notify service. `send_message` (it needs an entity) and
# `persistent_notification` (the notification is made anyway) are never offered.
ALERT_NOTIFICATION_ID: Final = "hearth_brain_alert"
NOTIFY_DOMAIN: Final = "notify"
UNOFFERED_NOTIFY_SERVICES: Final = frozenset({"send_message", "persistent_notification"})

# The repair raised when the add-on answers 401 (the shared secret no longer matches).
ISSUE_SECRET_MISMATCH: Final = "secret_mismatch"  # noqa: S105 (an issue id)
# The repair raised when a different add-on publishes a hearth_brain discovery.
ISSUE_WRONG_ADDON: Final = "wrong_addon"

# The add-on's slug (ha/hearth_brain/config.yaml). The Supervisor gives it a full slug of
# `<8-hex repository hash>_hearth_brain` (or `local_hearth_brain`) and the container hostname
# of that slug with "-" for "_" (homeassistant.components.hassio.hostname_from_addon_slug).
ADDON_SLUG: Final = "hearth_brain"
CONF_SLUG: Final = "slug"
CONF_UUID: Final = "uuid"

# The brain's sign-in health (brain/Sources/BrainCore/SignIn/SignInMachine.swift SignInHealth).
HEALTH_STATES: Final = (
    "signedIn",
    "signingIn",
    "retrying",
    "rejected",
    "blocked",
    "capped",
    "noCredentials",
)
