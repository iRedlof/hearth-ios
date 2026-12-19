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
# 0.3 (multi-account): the brain's state, the relayed IP hold, the accounts and the phone routes.
BRAIN_PATH: Final = "/v1/brain"
IP_HOLD_PATH: Final = "/v1/ip-hold"
ACCOUNTS_PATH: Final = "/v1/accounts"
PHONE_PATH: Final = "/v1/phone"
# The phone's install id (the app's `CpPushIdentity.installId`) and the Home Assistant user, on
# the phone routes only. Every caller header with this prefix is dropped; only these are set.
INSTALL_HEADER: Final = "X-Hearth-Install"
USER_HEADER: Final = "X-Hearth-User"
# brain/Sources/BrainCore/Accounts/AccountTypes.swift `AccountId` (Crockford base32).
ACCOUNT_ID_PATTERN: Final = r"acc_[0-9A-HJKMNP-TV-Z]{8}"
# brain/Sources/BrainCore/Runtime/PhoneIds.swift: a bound phone's opaque id (`phones[].id`), the
# first 12 Crockford base32 characters of a keyed hash of its install id.
PHONE_ID_PATTERN: Final = r"[0-9A-HJKMNP-TV-Z]{12}"
UUID_PATTERN: Final = r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"
# Query parameters `GET /v1/requests` and `GET /v1/locations` understand; nothing else is
# forwarded.
REQUESTS_QUERY_KEYS: Final = ("filter", "limit", "before")
# The snapshot's reader names itself (iphone | dashboard); the add-on shows when each last read.
SNAPSHOT_QUERY_KEYS: Final = ("client",)
LOCATIONS_QUERY_KEYS: Final = ("lat", "lon")
# The account's event timeline (brain 0.3.22): newest first, `limit` 1-100, paged by `before`
# (an event id).
EVENTS_QUERY_KEYS: Final = ("limit", "before")
# The daily self-check of every account (brain 0.3.24): one local day, `yyyy-MM-dd`.
HEALTH_DAILY_QUERY_KEYS: Final = ("date",)
# The add-on refuses larger bodies with 413; the views refuse them before forwarding.
MAX_BODY_BYTES: Final = 4096
# The phone's diagnostics upload (brain 0.3.26, `POST /v1/phone/diagnostics`): at most 200 small
# entries, 64 KB (HearthCore `CpPhoneDiagnosticPolicy.maxBytesPerRequest`).
DIAGNOSTICS_MAX_BODY_BYTES: Final = 64 * 1024
# Every call to the add-on; the credentials POST answers 204 at once (sign-in runs later).
REQUEST_TIMEOUT_SECONDS: Final = 10.0

UPDATE_INTERVAL: Final = timedelta(seconds=15)
# QA-72 (F-90): while any account has Auto on, is the Auto owner or holds a lease still ahead,
# and for FAST_WINDOW after a command passed through the integration (how a phone's join starts),
# the poll runs every FAST_UPDATE_INTERVAL, so a lease set or cleared reaches HA within 3 s.
FAST_UPDATE_INTERVAL: Final = timedelta(seconds=3)
FAST_WINDOW: Final = timedelta(seconds=60)
# A failed poll, or a brain before 0.3, steps back to UPDATE_INTERVAL, then this: never 3 s.
BACKOFF_UPDATE_INTERVAL: Final = timedelta(seconds=60)
# ...or this while the last good poll showed an Auto owner, so the owner a restarted brain
# publishes again reaches HA within it even with no event.
OWNER_BACKOFF_UPDATE_INTERVAL: Final = timedelta(seconds=30)
# The brain fires this on each change of an account's Auto owner ({instance, account_id}): that
# instance refreshes at once (unless backed off).
EVENT_LEASE_CHANGED: Final = "hearth_brain_lease_changed"
# Every requested refresh (a command's, a lease event's) goes through the coordinator's one
# debouncer: the first at once, then at most one per REQUEST_REFRESH_COOLDOWN, never alongside
# the timer's poll.
REQUEST_REFRESH_COOLDOWN: Final = timedelta(seconds=1)

# M2: one fingerprint per (config entry, account) of the ChargePoint email, keyed by a random HMAC
# key that never leaves this file (`.storage/hearth_brain.accounts`).
FINGERPRINT_STORAGE_KEY: Final = "hearth_brain.accounts"
FINGERPRINT_STORAGE_VERSION: Final = 1
# The fingerprint's account on a 0.2.x brain, which has a single unnamed account.
LEGACY_ACCOUNT: Final = "legacy"

# Brain alerts (ruling P4, until Phase 3's pushes): one persistent notification with this id, and
# optionally one call to the chosen notify service. `send_message` (it needs an entity) and
# `persistent_notification` (the notification is made anyway) are never offered.
ALERT_NOTIFICATION_ID: Final = "hearth_brain_alert"
# 0.3: one notification per account, `hearth_brain_<instance>_<accountId>`.
ACCOUNT_ALERT_PREFIX: Final = "hearth_brain"
NOTIFY_DOMAIN: Final = "notify"
UNOFFERED_NOTIFY_SERVICES: Final = frozenset({"send_message", "persistent_notification"})

# The repair raised when the add-on answers 401 (the shared secret no longer matches).
ISSUE_SECRET_MISMATCH: Final = "secret_mismatch"  # noqa: S105 (an issue id)
# The repair raised when a different add-on publishes a hearth_brain discovery.
ISSUE_WRONG_ADDON: Final = "wrong_addon"
# The repair raised when a poll's `/v1/brain` role is not the entry's instance.
ISSUE_WRONG_ROLE: Final = "wrong_role"

# The add-on's slug (ha/hearth_brain/config.yaml). The Supervisor gives it a full slug of
# `<8-hex repository hash>_hearth_brain` (or `local_hearth_brain`) and the container hostname
# of that slug with "-" for "_" (homeassistant.components.hassio.hostname_from_addon_slug).
ADDON_SLUG: Final = "hearth_brain"
# The sandbox add-on (ha/hearth_brain_sandbox/config.yaml): the same image, the test account only.
SANDBOX_ADDON_SLUG: Final = "hearth_brain_sandbox"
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
