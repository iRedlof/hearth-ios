"""The two add-on configs: production (ha/hearth_brain) and the sandbox (ha/hearth_brain_sandbox).

They run one image, the role is pinned by each config.yaml and no user option can change it, and
every account secret stays out of backups. The Supervisor matches backup_exclude globs with
`PurePath.match` against the file's full path (right-anchored), so these tests do the same.
"""

from __future__ import annotations

from pathlib import Path, PurePosixPath
from typing import Any

import pytest
import yaml

HA_DIR = Path(__file__).parent.parent
PRODUCTION = HA_DIR / "hearth_brain" / "config.yaml"
SANDBOX = HA_DIR / "hearth_brain_sandbox" / "config.yaml"
ROLE_KEY = "HEARTH_BRAIN_ROLE"
READ_RATE_OPTIONS = {"active_read_seconds", "deadline_read_seconds"}
DATA = PurePosixPath("/data")
ACCOUNT = "accounts/acc_7K3M9Q2D"

# The brain's atomic writes go through `<name>.tmp-<UUID>` (OwnerOnlyFile.temporaryMarker).
TEMPORARY = ".tmp-3F2504E0-4F89-41D3-9A0C-0305E82C3301"
# 0.3 /data (spec §5) per account: SealedCredentialStore's credentials.sealed and dek.wrapped, the
# session, the push tokens and the event database (with SQLite's -wal and -shm).
ACCOUNT_SECRETS = [
    "credentials.sealed",
    "dek.wrapped",
    "session.json",
    "push-tokens.json",
    "brain.sqlite",
    "brain.sqlite-wal",
    "brain.sqlite-shm",
]
# At the root: MasterKey (master.key), the shared secret, the APNs key and the 0.2 files.
ROOT_SECRETS = [
    "master.key",
    "secret",
    "apns-key.json",
    "credentials.json",
    "session.json",
    "brain.sqlite",
    "push-tokens.json",
]
SECRETS = [
    path + suffix
    for path in [*(f"{ACCOUNT}/{name}" for name in ACCOUNT_SECRETS), *ROOT_SECRETS]
    for suffix in ("", TEMPORARY)
]
# Kept in backups: no secret, and a restore must not reset the sign-in guard or the device id.
KEPT = [
    "accounts.json",
    "gate.json",
    f"{ACCOUNT}/signin.json",
    f"{ACCOUNT}/device.json",
    f"{ACCOUNT}/settings.json",
    f"{ACCOUNT}/run.json",
    "legacy-0.2/signin.json",
    "legacy-0.2/device.json",
    "legacy-0.2/settings.json",
]


def load(path: Path) -> dict[str, Any]:
    config = yaml.safe_load(path.read_text())
    assert isinstance(config, dict)
    return config


def excluded(config: dict[str, Any], relative: str) -> bool:
    full_path = DATA / relative
    return any(full_path.match(pattern) for pattern in config["backup_exclude"])


CONFIGS = {"production": PRODUCTION, "sandbox": SANDBOX}


def test_both_configs_share_image() -> None:
    production, sandbox = load(PRODUCTION), load(SANDBOX)

    assert sandbox["image"] == production["image"]
    assert sandbox["arch"] == production["arch"]
    assert sandbox["discovery"] == production["discovery"]
    assert production["slug"] == "hearth_brain"
    assert sandbox["slug"] == "hearth_brain_sandbox"
    assert sandbox["name"] == "Hearth Brain (sandbox)"


@pytest.mark.parametrize(("role", "path"), CONFIGS.items())
def test_role_env_pinned(role: str, path: Path) -> None:
    config = load(path)

    assert config["environment"] == {ROLE_KEY: role}
    # `legacy` would pass top-level options into the container's environment.
    assert config.get("legacy", False) is False
    assert ROLE_KEY not in config["options"]
    assert ROLE_KEY not in config["schema"]
    assert not any("role" in key.lower() for key in config["options"])


def test_sandbox_has_no_read_rate_options() -> None:
    sandbox, production = load(SANDBOX), load(PRODUCTION)

    assert not READ_RATE_OPTIONS & set(sandbox["options"])
    assert not READ_RATE_OPTIONS & set(sandbox["schema"])
    assert set(sandbox["options"]) == set(sandbox["schema"])
    assert set(sandbox["options"]) == set(production["options"]) - READ_RATE_OPTIONS


@pytest.mark.parametrize("path", CONFIGS.values(), ids=CONFIGS.keys())
@pytest.mark.parametrize("secret", SECRETS)
def test_excludes_cover_account_secrets(path: Path, secret: str) -> None:
    assert excluded(load(path), secret), f"{secret} would be backed up"


# No secret: restored, the heartbeat would read as an outage since the backup was made (QA-127).
@pytest.mark.parametrize("path", CONFIGS.values(), ids=CONFIGS.keys())
@pytest.mark.parametrize("heartbeat", ["uptime.json", f"{ACCOUNT}/outage.json"])
@pytest.mark.parametrize("suffix", ["", TEMPORARY])
def test_backups_leave_out_the_heartbeat(path: Path, heartbeat: str, suffix: str) -> None:
    assert excluded(load(path), heartbeat + suffix), f"{heartbeat + suffix} would be backed up"


@pytest.mark.parametrize("path", CONFIGS.values(), ids=CONFIGS.keys())
@pytest.mark.parametrize("kept", KEPT)
def test_excludes_keep_the_files_without_a_secret(path: Path, kept: str) -> None:
    assert not excluded(load(path), kept), f"{kept} would be left out of backups"


def test_both_configs_exclude_the_same_files() -> None:
    assert load(SANDBOX)["backup_exclude"] == load(PRODUCTION)["backup_exclude"]


def png_size(path: Path) -> tuple[int, int]:
    data = path.read_bytes()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", f"{path} is not a PNG"
    assert data[12:16] == b"IHDR"
    return int.from_bytes(data[16:20]), int.from_bytes(data[20:24])


@pytest.mark.parametrize("path", CONFIGS.values(), ids=CONFIGS.keys())
def test_add_on_folder_is_complete(path: Path) -> None:
    folder = path.parent

    assert (folder / "DOCS.md").is_file()
    assert png_size(folder / "icon.png") == (256, 256)


def test_sandbox_icon_differs_from_production() -> None:
    """The add-ons sit side by side in Home Assistant: the sandbox must not look like production."""
    production = (PRODUCTION.parent / "icon.png").read_bytes()
    sandbox = (SANDBOX.parent / "icon.png").read_bytes()

    assert sandbox != production


@pytest.mark.parametrize(
    "image_file",
    [
        HA_DIR / "hearth_brain" / "Dockerfile",
        HA_DIR / "hearth_brain" / "rootfs" / "usr" / "local" / "bin" / "hearth-brain-start",
    ],
    ids=["Dockerfile", "hearth-brain-start"],
)
def test_image_never_sets_the_role(image_file: Path) -> None:
    """One image runs both add-ons: only each config.yaml's `environment` may set the role.

    A role baked into the image (ENV, ARG or an export in the entrypoint) would give the sandbox
    production's role, or override the Supervisor's value.
    """
    assert ROLE_KEY not in image_file.read_text()


def test_sandbox_may_fire_the_lease_event() -> None:
    """QA-72 (F-90): `hearth_brain_lease_changed` goes through the Supervisor's HA API proxy."""
    assert load(SANDBOX)["homeassistant_api"] is True


def test_production_may_fire_the_lease_event() -> None:
    """QA-72 (F-90): production gained `homeassistant_api: true` in the 0.3.37 promote PR."""
    assert load(PRODUCTION)["homeassistant_api"] is True
