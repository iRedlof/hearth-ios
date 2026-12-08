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

# The add-on's API (brain/Sources/BrainCore/API/BrainAPI.swift).
SNAPSHOT_PATH: Final = "/v1/snapshot"
REQUESTS_PATH: Final = "/v1/requests"
COMMAND_PATH: Final = "/v1/command"
CREDENTIALS_PATH: Final = "/v1/credentials"
# Query parameters `GET /v1/requests` understands; nothing else is forwarded.
REQUESTS_QUERY_KEYS: Final = ("filter", "limit")
# The add-on refuses larger bodies with 413; the views refuse them before forwarding.
MAX_BODY_BYTES: Final = 4096
# Every call to the add-on; the credentials POST answers 204 at once (sign-in runs later).
REQUEST_TIMEOUT_SECONDS: Final = 10.0

UPDATE_INTERVAL: Final = timedelta(seconds=15)

# The repair raised when the add-on answers 401 (the shared secret no longer matches).
ISSUE_SECRET_MISMATCH: Final = "secret_mismatch"  # noqa: S105 (an issue id)
