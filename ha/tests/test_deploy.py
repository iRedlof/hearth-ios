"""ha/deploy.sh: deploys only what is merged, gated and published, to the add-on share.

Before it copies anything, a full deploy refuses unless the tree is clean, HEAD is origin/main
(after a fetch), scripts/brain-promote.sh --check passes, and GHCR has the sandbox version's tag.
`--sandbox-only` copies just the sandbox add-on and needs only the published tag. Then it finds the
add-on share (`addons`, or `local_apps` on newer Home Assistant) and copies both add-ons and the
integration.

Each test runs the real script from a copy of the repository in a temporary git repository whose
`origin` is a local bare repository, with a fake `curl` standing in for GHCR.
"""

from __future__ import annotations

import re
import shutil
import subprocess
from pathlib import Path

import pytest

from .release_support import REPO, fake_env, git, init_repo, make_fake_bin

ADDON_FILES = {"config.yaml", "DOCS.md", "icon.png"}
ADDONS = ("hearth_brain", "hearth_brain_sandbox")
PRODUCTION = Path("ha/hearth_brain/config.yaml")
COPIED = [
    Path("ha/deploy.sh"),
    Path("scripts/brain-promote.sh"),
    Path("scripts/brain-e2e.sh"),
    Path("ha/releases/README.md"),
    *(Path("ha") / addon / file for addon in ADDONS for file in sorted(ADDON_FILES)),
]
COMPONENT = Path("ha/custom_components/hearth_brain")


@pytest.fixture
def repo(tmp_path: Path) -> Path:
    """A clean checkout of main, equal to its origin, with production at the pre-gate version."""
    root = tmp_path / "repo"
    for rel in COPIED:
        (root / rel).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(REPO / rel, root / rel)
    shutil.copytree(
        REPO / COMPONENT, root / COMPONENT, ignore=shutil.ignore_patterns("__pycache__")
    )
    # Pin production to the pre-gate version, whatever this repository's production runs now.
    script = (REPO / "scripts/brain-promote.sh").read_text()
    pre_gate = re.search(r'PRE_GATE_VERSION="([^"]+)"', script)
    assert pre_gate
    config = root / PRODUCTION
    pinned = f'version: "{pre_gate.group(1)}"'
    config.write_text(re.sub(r'(?m)^version: *"?[^"\n]*"?$', pinned, config.read_text()))
    # Ignored, so the tree is still clean; the deploy must not copy it.
    (root / ".gitignore").write_text("__pycache__/\n")
    (root / COMPONENT / "__pycache__").mkdir()
    (root / COMPONENT / "__pycache__" / "x.pyc").write_bytes(b"")
    init_repo(root)
    origin = tmp_path / "origin.git"
    git(tmp_path, "init", "-q", "--bare", "-b", "main", str(origin))
    git(root, "remote", "add", "origin", str(origin))
    git(root, "push", "-q", "-u", "origin", "main")
    return root


@pytest.fixture
def volumes(tmp_path: Path) -> Path:
    path = tmp_path / "volumes"
    path.mkdir()
    return path


@pytest.fixture
def fake_bin(tmp_path: Path) -> Path:
    return make_fake_bin(tmp_path / "bin")


def run_deploy(
    repo: Path, volumes: Path, fake_bin: Path, *args: str, registry: str = "ok"
) -> subprocess.CompletedProcess[str]:
    bash = shutil.which("bash")
    assert bash is not None
    env = {**fake_env(fake_bin, registry), "HA_VOLUMES": str(volumes)}
    return subprocess.run(  # noqa: S603 - a fixed script in this repository
        [bash, str(repo / "ha" / "deploy.sh"), *args],
        env=env,
        capture_output=True,
        text=True,
        check=False,
        timeout=60,
    )


def shares(volumes: Path, share: str = "addons") -> tuple[Path, Path]:
    addons, config = volumes / share, volumes / "config"
    addons.mkdir()
    config.mkdir()
    return addons, config


def assert_nothing_copied(addons: Path, config: Path) -> None:
    assert not list(addons.iterdir())
    assert not (config / "custom_components").exists()


# ---- A full deploy ------------------------------------------------------------------------------


@pytest.mark.parametrize("share", ["addons", "local_apps"])
def test_deploy_copies_to_whichever_add_on_share_exists(
    repo: Path, volumes: Path, fake_bin: Path, share: str
) -> None:
    addons, config = shares(volumes, share)

    result = run_deploy(repo, volumes, fake_bin)

    assert result.returncode == 0, result.stderr
    assert {p.name for p in addons.iterdir()} == set(ADDONS)
    for name in ADDONS:
        assert {p.name for p in (addons / name).iterdir()} == ADDON_FILES
        assert f"{share}/{name}" in result.stdout
    component = config / "custom_components" / "hearth_brain"
    assert (component / "manifest.json").is_file()
    assert (component / "translations" / "en.json").is_file()
    assert not list(component.rglob("__pycache__"))


def test_deploy_copies_both(repo: Path, volumes: Path, fake_bin: Path) -> None:
    """Each add-on folder gets its own files, and a stale copy is replaced, not merged."""
    addons, _ = shares(volumes)
    (addons / "hearth_brain_sandbox").mkdir()
    (addons / "hearth_brain_sandbox" / "stale.txt").write_text("old")

    result = run_deploy(repo, volumes, fake_bin)

    assert result.returncode == 0, result.stderr
    for name in ADDONS:
        for file in ADDON_FILES:
            copied = addons / name / file
            assert copied.read_bytes() == (repo / "ha" / name / file).read_bytes()
    assert not (addons / "hearth_brain_sandbox" / "stale.txt").exists()
    assert "slug: hearth_brain\n" in (addons / "hearth_brain" / "config.yaml").read_text()
    sandbox = (addons / "hearth_brain_sandbox" / "config.yaml").read_text()
    assert "slug: hearth_brain_sandbox\n" in sandbox


def test_deploy_runs_the_gate_and_reads_the_sandbox_tag(
    repo: Path, volumes: Path, fake_bin: Path
) -> None:
    shares(volumes)

    result = run_deploy(repo, volumes, fake_bin)

    assert result.returncode == 0, result.stderr
    assert "promotion gate" in result.stdout.lower()
    sandbox_version = (repo / "ha/hearth_brain_sandbox/config.yaml").read_text()
    assert 'version: "0.3.41"' in sandbox_version
    log = (fake_bin / "curl.log").read_text()
    assert "ghcr.io/v2/iredlof/hearth-brain-amd64/manifests/0.3.41" in log


@pytest.mark.parametrize("change", ["modified", "untracked", "staged"])
def test_deploy_refuses_a_dirty_tree(
    repo: Path, volumes: Path, fake_bin: Path, change: str
) -> None:
    addons, config = shares(volumes)
    if change == "modified":
        manifest = repo / COMPONENT / "manifest.json"
        manifest.write_text(manifest.read_text() + "\n")
    elif change == "untracked":
        (repo / COMPONENT / "scratch.py").write_text("x = 1\n")
    else:
        (repo / "ha/releases/README.md").write_text("staged\n")
        git(repo, "add", "ha/releases/README.md")

    result = run_deploy(repo, volumes, fake_bin)

    assert result.returncode != 0
    assert "not clean" in result.stderr
    assert_nothing_copied(addons, config)


def test_deploy_refuses_a_head_ahead_of_origin_main(
    repo: Path, volumes: Path, fake_bin: Path
) -> None:
    addons, config = shares(volumes)
    git(repo, "commit", "-q", "--allow-empty", "-m", "local only")

    result = run_deploy(repo, volumes, fake_bin)

    assert result.returncode != 0
    assert "origin/main" in result.stderr
    assert_nothing_copied(addons, config)


def test_deploy_fetches_before_comparing_with_origin_main(
    repo: Path, volumes: Path, fake_bin: Path
) -> None:
    """origin/main moved on after the last fetch: the stale local ref must not pass."""
    addons, config = shares(volumes)
    git(repo, "commit", "-q", "--allow-empty", "-m", "merged elsewhere")
    git(repo, "push", "-q", "origin", "main")
    git(repo, "reset", "-q", "--hard", "HEAD~1")
    git(repo, "update-ref", "refs/remotes/origin/main", "HEAD")

    result = run_deploy(repo, volumes, fake_bin)

    assert result.returncode != 0
    assert "origin/main" in result.stderr
    assert_nothing_copied(addons, config)


def test_deploy_refuses_another_branch(repo: Path, volumes: Path, fake_bin: Path) -> None:
    addons, config = shares(volumes)
    git(repo, "checkout", "-q", "-b", "feature")
    git(repo, "commit", "-q", "--allow-empty", "-m", "feature work")

    result = run_deploy(repo, volumes, fake_bin)

    assert result.returncode != 0
    assert "origin/main" in result.stderr
    assert_nothing_copied(addons, config)


def test_deploy_refuses_when_the_promotion_gate_fails(
    repo: Path, volumes: Path, fake_bin: Path
) -> None:
    """Production at an unrecorded version, merged and pushed: still not deployed."""
    addons, config = shares(volumes)
    production = repo / PRODUCTION
    production.write_text(production.read_text().replace('version: "0.2.16"', 'version: "0.3.0"'))
    git(repo, "commit", "-q", "-am", "hand edit")
    git(repo, "push", "-q", "origin", "main")

    result = run_deploy(repo, volumes, fake_bin)

    assert result.returncode != 0
    assert "no pass record" in result.stderr
    assert_nothing_copied(addons, config)


@pytest.mark.parametrize("registry", ["missing", "down"])
def test_deploy_refuses_until_the_sandbox_tag_is_published(
    repo: Path, volumes: Path, fake_bin: Path, registry: str
) -> None:
    """A deploy started before the publish job finished: the add-on would fail to install."""
    addons, config = shares(volumes)

    result = run_deploy(repo, volumes, fake_bin, registry=registry)

    assert result.returncode != 0
    assert "GHCR" in result.stderr
    assert_nothing_copied(addons, config)


def test_deploy_refuses_without_an_add_on_share(repo: Path, volumes: Path, fake_bin: Path) -> None:
    (volumes / "config").mkdir()

    result = run_deploy(repo, volumes, fake_bin)

    assert result.returncode != 0
    assert "add-on share" in result.stderr
    assert "addons" in result.stderr
    assert "local_apps" in result.stderr
    assert not (volumes / "config" / "custom_components").exists()


def test_deploy_refuses_when_both_add_on_shares_exist(
    repo: Path, volumes: Path, fake_bin: Path
) -> None:
    (volumes / "addons").mkdir()
    (volumes / "local_apps").mkdir()
    (volumes / "config").mkdir()

    result = run_deploy(repo, volumes, fake_bin)

    assert result.returncode != 0
    assert "both" in result.stderr
    assert not list((volumes / "addons").iterdir())
    assert not list((volumes / "local_apps").iterdir())


def test_deploy_refuses_without_the_config_share(repo: Path, volumes: Path, fake_bin: Path) -> None:
    (volumes / "addons").mkdir()

    result = run_deploy(repo, volumes, fake_bin)

    assert result.returncode != 0
    assert "config share" in result.stderr
    assert not list((volumes / "addons").iterdir())


@pytest.mark.parametrize("args", [["--force"], ["--sandbox-only", "extra"], ["production"]])
def test_deploy_refuses_unknown_arguments(
    repo: Path, volumes: Path, fake_bin: Path, args: list[str]
) -> None:
    addons, config = shares(volumes)

    result = run_deploy(repo, volumes, fake_bin, *args)

    assert result.returncode != 0
    assert "usage" in result.stderr.lower()
    assert_nothing_copied(addons, config)


# ---- --sandbox-only -----------------------------------------------------------------------------


def test_sandbox_only_copies_just_the_sandbox_from_any_tree(
    repo: Path, volumes: Path, fake_bin: Path
) -> None:
    """A dirty feature branch may refresh the sandbox; production and the integration stay put."""
    addons, config = shares(volumes)
    (addons / "hearth_brain").mkdir()
    (addons / "hearth_brain" / "config.yaml").write_text("the installed production config\n")
    git(repo, "checkout", "-q", "-b", "feature")
    git(repo, "commit", "-q", "--allow-empty", "-m", "feature work")
    (repo / "scratch.txt").write_text("dirty\n")
    production = repo / PRODUCTION
    production.write_text(production.read_text().replace('version: "0.2.16"', 'version: "0.3.0"'))

    result = run_deploy(repo, volumes, fake_bin, "--sandbox-only")

    assert result.returncode == 0, result.stderr
    assert {p.name for p in (addons / "hearth_brain_sandbox").iterdir()} == ADDON_FILES
    assert (addons / "hearth_brain" / "config.yaml").read_text() == (
        "the installed production config\n"
    )
    assert {p.name for p in (addons / "hearth_brain").iterdir()} == {"config.yaml"}
    assert not (config / "custom_components").exists()
    assert "sandbox only" in result.stdout.lower()


@pytest.mark.parametrize("registry", ["missing", "down"])
def test_sandbox_only_still_needs_the_published_tag(
    repo: Path, volumes: Path, fake_bin: Path, registry: str
) -> None:
    addons, config = shares(volumes)

    result = run_deploy(repo, volumes, fake_bin, "--sandbox-only", registry=registry)

    assert result.returncode != 0
    assert "GHCR" in result.stderr
    assert_nothing_copied(addons, config)


# ---- Add-on identity (both modes) ---------------------------------------------------------------

SWAPS = [
    ("hearth_brain_sandbox", "slug: hearth_brain_sandbox\n", "slug: hearth_brain\n"),
    ("hearth_brain_sandbox", "HEARTH_BRAIN_ROLE: sandbox\n", "HEARTH_BRAIN_ROLE: production\n"),
    ("hearth_brain_sandbox", "  HEARTH_BRAIN_ROLE: sandbox\n", ""),
    ("hearth_brain", "slug: hearth_brain\n", "slug: hearth_brain_sandbox\n"),
    ("hearth_brain", "HEARTH_BRAIN_ROLE: production\n", "HEARTH_BRAIN_ROLE: sandbox\n"),
    (
        "hearth_brain",
        "  HEARTH_BRAIN_ROLE: production\n",
        "  HEARTH_BRAIN_ROLE: production\n  HEARTH_BRAIN_ROLE: sandbox\n",
    ),
]


@pytest.mark.parametrize("mode", [[], ["--sandbox-only"]], ids=["full", "sandbox-only"])
@pytest.mark.parametrize(
    ("addon", "old", "new"),
    SWAPS,
    ids=[
        "sandbox-slug",
        "sandbox-role",
        "sandbox-no-role",
        "production-slug",
        "production-role",
        "production-two-roles",
    ],
)
def test_deploy_refuses_a_config_with_the_wrong_identity(
    repo: Path, volumes: Path, fake_bin: Path, mode: list[str], addon: str, old: str, new: str
) -> None:
    """A swapped slug or role would give one add-on the other's data or limits: never copy it."""
    addons, config = shares(volumes)
    path = repo / "ha" / addon / "config.yaml"
    text = path.read_text()
    assert old in text
    path.write_text(text.replace(old, new, 1))
    git(repo, "commit", "-q", "-am", "swap")
    git(repo, "push", "-q", "origin", "main")

    result = run_deploy(repo, volumes, fake_bin, *mode)

    assert result.returncode != 0
    assert f"ha/{addon}/config.yaml" in result.stderr
    assert "slug" in result.stderr or "HEARTH_BRAIN_ROLE" in result.stderr
    assert_nothing_copied(addons, config)
    assert not (fake_bin / "curl.log").exists()
