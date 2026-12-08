"""ha/deploy.sh: finds the add-on share (`addons`, or `local_apps` on newer Home Assistant)."""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

import pytest

HA_DIR = Path(__file__).parent.parent
DEPLOY = HA_DIR / "deploy.sh"
ADDON_FILES = {"config.yaml", "DOCS.md", "icon.png"}


def run_deploy(volumes: Path) -> subprocess.CompletedProcess[str]:
    bash = shutil.which("bash")
    assert bash is not None
    env = {**os.environ, "HA_VOLUMES": str(volumes)}
    return subprocess.run(  # noqa: S603 - a fixed script in this repository
        [bash, str(DEPLOY)], env=env, capture_output=True, text=True, check=False, timeout=60
    )


@pytest.mark.parametrize("share", ["addons", "local_apps"])
def test_deploy_copies_to_whichever_add_on_share_exists(tmp_path: Path, share: str) -> None:
    (tmp_path / share).mkdir()
    (tmp_path / "config").mkdir()

    result = run_deploy(tmp_path)

    assert result.returncode == 0, result.stderr
    addon = tmp_path / share / "hearth_brain"
    assert {p.name for p in addon.iterdir()} == ADDON_FILES
    component = tmp_path / "config" / "custom_components" / "hearth_brain"
    assert (component / "manifest.json").is_file()
    assert (component / "translations" / "en.json").is_file()
    assert not list(component.rglob("__pycache__"))
    assert f"{share}/hearth_brain" in result.stdout


def test_deploy_refuses_without_an_add_on_share(tmp_path: Path) -> None:
    (tmp_path / "config").mkdir()

    result = run_deploy(tmp_path)

    assert result.returncode != 0
    assert "add-on share" in result.stderr
    assert "addons" in result.stderr
    assert "local_apps" in result.stderr
    assert not (tmp_path / "config" / "custom_components").exists()


def test_deploy_refuses_when_both_add_on_shares_exist(tmp_path: Path) -> None:
    (tmp_path / "addons").mkdir()
    (tmp_path / "local_apps").mkdir()
    (tmp_path / "config").mkdir()

    result = run_deploy(tmp_path)

    assert result.returncode != 0
    assert "both" in result.stderr
    assert not list((tmp_path / "addons").iterdir())
    assert not list((tmp_path / "local_apps").iterdir())


def test_deploy_refuses_without_the_config_share(tmp_path: Path) -> None:
    (tmp_path / "addons").mkdir()

    result = run_deploy(tmp_path)

    assert result.returncode != 0
    assert "config share" in result.stderr
    assert not list((tmp_path / "addons").iterdir())
