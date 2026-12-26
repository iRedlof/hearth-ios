"""scripts/brain-promote.sh: the promotion gate (`--check`) and the promote commit.

Each test runs the real script from a copy of the repository layout in a temporary git repository,
with a fake `curl` first on PATH standing in for GHCR, so no test touches the network.
"""

from __future__ import annotations

import json
import re
import shutil
import subprocess
from pathlib import Path
from typing import Any, cast

import pytest

from .release_support import (
    DIGEST,
    E2E_SCRIPT,
    REPO,
    e2e_check_names,
    fake_env,
    git,
    init_repo,
    make_fake_bin,
)

PRODUCTION = Path("ha/hearth_brain/config.yaml")
SANDBOX = Path("ha/hearth_brain_sandbox/config.yaml")
RELEASES = Path("ha/releases")
PRE_GATE = "0.2.16"
# The version before it: excused once, it now needs a pass record like any other.
FORMER_PRE_GATE = "0.2.15"
OTHER_DIGEST = "sha256:" + "b" * 64
# The live E2E's checks, read from scripts/brain-e2e.sh as the gate reads them.
E2E_CHECKS = e2e_check_names()


def set_version(path: Path, version: str) -> None:
    lines = path.read_text().splitlines(keepends=True)
    out = [f'version: "{version}"\n' if line.startswith("version: ") else line for line in lines]
    path.write_text("".join(out))


def version_of(path: Path) -> str:
    for line in path.read_text().splitlines():
        if line.startswith("version: "):
            return line.removeprefix("version: ").strip('"')
    raise AssertionError(f"{path} has no version")


def record(record_version: str, **overrides: Any) -> dict[str, Any]:
    body: dict[str, Any] = {
        "version": record_version,
        "imageDigest": DIGEST,
        "sandboxE2E": "passed",
        "runAt": "2026-12-11T09:30:00Z",
        "runner": "brain-e2e.sh",
        "checks": [{"name": name, "result": "passed"} for name in E2E_CHECKS],
    }
    body.update(overrides)
    return body


def write_record(repo: Path, version: str, body: dict[str, Any]) -> None:
    (repo / RELEASES / f"{version}.json").write_text(json.dumps(body, indent=2) + "\n")


@pytest.fixture
def repo(tmp_path: Path) -> Path:
    """A git repository on a feature branch, with the script, both configs and no records."""
    root = tmp_path / "repo"
    for rel in (Path("scripts/brain-promote.sh"), E2E_SCRIPT, PRODUCTION, SANDBOX):
        (root / rel).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(REPO / rel, root / rel)
    (root / RELEASES).mkdir(parents=True)
    (root / RELEASES / "README.md").write_text("records\n")
    set_version(root / PRODUCTION, PRE_GATE)
    init_repo(root)
    git(root, "checkout", "-q", "-b", "release/promote")
    return root


@pytest.fixture
def fake_bin(tmp_path: Path) -> Path:
    return make_fake_bin(tmp_path / "bin")


def run(
    repo: Path, fake_bin: Path, *args: str, registry: str = "ok", digest: str = DIGEST
) -> subprocess.CompletedProcess[str]:
    bash = shutil.which("bash")
    assert bash is not None
    env = fake_env(fake_bin, registry, digest)
    return subprocess.run(  # noqa: S603 - a fixed script in this repository
        [bash, str(repo / "scripts" / "brain-promote.sh"), *args],
        cwd=repo,
        env=env,
        capture_output=True,
        text=True,
        check=False,
        timeout=60,
    )


def commit_record(repo: Path, version: str, body: dict[str, Any]) -> None:
    write_record(repo, version, body)
    git(repo, "add", str(RELEASES / f"{version}.json"))
    git(repo, "commit", "-q", "-m", f"record {version}")


def commit_production(repo: Path, version: str) -> None:
    """Edit production's version by hand and commit it, as a careless promote would."""
    set_version(repo / PRODUCTION, version)
    git(repo, "commit", "-q", "--allow-empty", "-am", f"hand edit to {version}")


# ---- The gate (`--check`, the CI job promotion-gate) ------------------------------------------


def test_promotion_gate_refuses_untested(repo: Path, fake_bin: Path) -> None:
    commit_production(repo, "0.3.0")

    result = run(repo, fake_bin, "--check")

    assert result.returncode != 0
    assert "no pass record" in result.stderr
    assert "ha/releases/0.3.0.json" in result.stderr


def test_promotion_gate_refuses_digest_mismatch(repo: Path, fake_bin: Path) -> None:
    commit_production(repo, "0.3.0")
    write_record(repo, "0.3.0", record("0.3.0"))

    result = run(repo, fake_bin, "--check", digest=OTHER_DIGEST)

    assert result.returncode != 0
    assert "digest" in result.stderr
    assert DIGEST in result.stderr
    assert OTHER_DIGEST in result.stderr


def test_promotion_gate_passes_a_recorded_published_version(repo: Path, fake_bin: Path) -> None:
    commit_production(repo, "0.3.0")
    write_record(repo, "0.3.0", record("0.3.0"))

    result = run(repo, fake_bin, "--check")

    assert result.returncode == 0, result.stderr
    assert "0.3.0" in result.stdout
    log = (fake_bin / "curl.log").read_text()
    assert "ghcr.io/v2/iredlof/hearth-brain-amd64/manifests/0.3.0" in log
    calls = log.splitlines()
    assert len(calls) == 2
    for call in calls:
        assert "--retry 3" in call
        assert "--retry-connrefused" in call


@pytest.mark.parametrize("production_version", [PRE_GATE, "0.3.0"])
def test_promotion_gate_refuses_when_the_sandbox_runs_another_image(
    repo: Path, fake_bin: Path, production_version: str
) -> None:
    """Production's version is vouched for by a sandbox run, so both must pull one image."""
    commit_production(repo, production_version)
    write_record(repo, "0.3.0", record("0.3.0"))
    sandbox = repo / SANDBOX
    sandbox.write_text(
        sandbox.read_text().replace(
            'image: "ghcr.io/iredlof/hearth-brain-{arch}"', 'image: "ghcr.io/other/brain-{arch}"'
        )
    )

    result = run(repo, fake_bin, "--check")

    assert result.returncode != 0
    assert "image" in result.stderr
    assert "ghcr.io/other/brain-{arch}" in result.stderr


def test_promotion_gate_allows_only_the_pre_gate_version_without_a_record(
    repo: Path, fake_bin: Path
) -> None:
    result = run(repo, fake_bin, "--check", registry="down")

    assert result.returncode == 0, result.stderr
    assert PRE_GATE in result.stdout
    assert not (fake_bin / "curl.log").exists()


@pytest.mark.parametrize("version", [FORMER_PRE_GATE, "0.3.0"])
def test_promotion_gate_refuses_any_other_version_without_a_record(
    repo: Path, fake_bin: Path, version: str
) -> None:
    """Only 0.2.16 is excused: 0.2.15 and 0.3.0 both need a sandbox pass record."""
    commit_production(repo, version)

    result = run(repo, fake_bin, "--check")

    assert result.returncode != 0
    assert "no pass record" in result.stderr
    assert f"ha/releases/{version}.json" in result.stderr


def test_the_checked_in_production_version_is_allowed() -> None:
    """Production runs the excused pre-gate version, or a version with a committed pass record."""
    root = Path(__file__).resolve().parents[2]
    assert f'PRE_GATE_VERSION="{PRE_GATE}"' in (root / "scripts" / "brain-promote.sh").read_text()
    version = version_of(root / PRODUCTION)
    assert version == PRE_GATE or (root / "ha" / "releases" / f"{version}.json").is_file()


@pytest.mark.parametrize(
    ("overrides", "reason"),
    [
        ({"sandboxE2E": "failed"}, "sandboxE2E"),
        ({"version": "0.2.99"}, "version"),
        ({"imageDigest": "sha256:abc"}, "imageDigest"),
        ({"runner": "by-hand"}, "runner"),
        ({"runAt": "yesterday"}, "runAt"),
        ({"checks": []}, "checks"),
        ({"checks": [{"name": "join", "result": "failed"}]}, "checks"),
        ({"checks": [{"name": "", "result": "passed"}]}, "checks"),
    ],
)
def test_promotion_gate_refuses_a_record_that_does_not_show_a_pass(
    repo: Path, fake_bin: Path, overrides: dict[str, Any], reason: str
) -> None:
    commit_production(repo, "0.3.0")
    write_record(repo, "0.3.0", record("0.3.0", **overrides))

    result = run(repo, fake_bin, "--check")

    assert result.returncode != 0
    assert reason in result.stderr


def test_the_e2e_has_eleven_checks() -> None:
    """The gate's list comes from scripts/brain-e2e.sh; this pins that it is the 11 of the spec."""
    text = (REPO / E2E_SCRIPT).read_text()
    assert len(E2E_CHECKS) == 11
    assert len(set(E2E_CHECKS)) == 11
    assert "readonly CHECK_COUNT=11" in text
    assert E2E_CHECKS[0] == "health-version"
    assert E2E_CHECKS[-1] == "production-untouched"


def passed(names: list[str]) -> list[dict[str, str]]:
    return [{"name": name, "result": "passed"} for name in names]


@pytest.mark.parametrize(
    "checks",
    [
        passed(list(reversed(E2E_CHECKS))),
        passed(E2E_CHECKS[:-1]),
        passed(E2E_CHECKS[1:]),
        passed([*E2E_CHECKS, "extra"]),
        passed([*E2E_CHECKS[:-1], E2E_CHECKS[0]]),
        passed(["health", *E2E_CHECKS[1:]]),
        [*passed(E2E_CHECKS[:-1]), {"name": E2E_CHECKS[-1], "result": "skipped"}],
    ],
    ids=["reordered", "last-missing", "first-missing", "extra", "duplicate", "renamed", "skipped"],
)
def test_promotion_gate_requires_exactly_the_e2e_checks_in_order(
    repo: Path, fake_bin: Path, checks: list[dict[str, str]]
) -> None:
    commit_production(repo, "0.3.0")
    write_record(repo, "0.3.0", record("0.3.0", checks=checks))

    result = run(repo, fake_bin, "--check")

    assert result.returncode != 0
    assert "checks" in result.stderr
    assert "brain-e2e.sh" in result.stderr


def test_promotion_gate_follows_the_e2e_script_s_checks(repo: Path, fake_bin: Path) -> None:
    """The list is read from the script, not copied: a 12th check needs a 12-check record."""
    script = repo / E2E_SCRIPT
    text = script.read_text()
    script.write_text(
        text.replace(
            'production-untouched:check_production_untouched"',
            'production-untouched:check_production_untouched new-check:check_new"',
        ).replace("readonly CHECK_COUNT=11", "readonly CHECK_COUNT=12")
    )
    commit_production(repo, "0.3.0")
    write_record(repo, "0.3.0", record("0.3.0"))

    assert run(repo, fake_bin, "--check").returncode != 0

    write_record(repo, "0.3.0", record("0.3.0", checks=passed([*E2E_CHECKS, "new-check"])))
    result = run(repo, fake_bin, "--check")
    assert result.returncode == 0, result.stderr


@pytest.mark.parametrize("damage", ["missing", "count-mismatch", "no-checks"])
def test_promotion_gate_fails_closed_without_a_readable_e2e_check_list(
    repo: Path, fake_bin: Path, damage: str
) -> None:
    script = repo / E2E_SCRIPT
    if damage == "missing":
        script.unlink()
    elif damage == "count-mismatch":
        script.write_text(script.read_text().replace("CHECK_COUNT=11", "CHECK_COUNT=10"))
    else:
        text = script.read_text()
        script.write_text(text.replace("readonly CHECKS=", "readonly OTHER="))
    commit_production(repo, "0.3.0")
    write_record(repo, "0.3.0", record("0.3.0"))

    result = run(repo, fake_bin, "--check")

    assert result.returncode != 0
    assert "brain-e2e.sh" in result.stderr


# ---- The sandbox tag (`--sandbox-published`, used by ha/deploy.sh) ----------------------------


def test_sandbox_published_reads_the_sandbox_version_tag(repo: Path, fake_bin: Path) -> None:
    sandbox_version = version_of(repo / SANDBOX)

    result = run(repo, fake_bin, "--sandbox-published", registry="ok")

    assert result.returncode == 0, result.stderr
    assert f"hearth-brain-amd64:{sandbox_version}" in result.stdout
    log = (fake_bin / "curl.log").read_text()
    assert f"ghcr.io/v2/iredlof/hearth-brain-amd64/manifests/{sandbox_version}" in log


@pytest.mark.parametrize("registry", ["missing", "down"])
def test_sandbox_published_fails_closed(repo: Path, fake_bin: Path, registry: str) -> None:
    result = run(repo, fake_bin, "--sandbox-published", registry=registry)

    assert result.returncode != 0
    assert "GHCR" in result.stderr


def test_sandbox_published_refuses_when_the_images_differ(repo: Path, fake_bin: Path) -> None:
    sandbox = repo / SANDBOX
    sandbox.write_text(
        sandbox.read_text().replace(
            'image: "ghcr.io/iredlof/hearth-brain-{arch}"', 'image: "ghcr.io/other/brain-{arch}"'
        )
    )

    result = run(repo, fake_bin, "--sandbox-published")

    assert result.returncode != 0
    assert "image" in result.stderr


# ---- The version guard (`--guard-version <base>`, the brain workflow on pull requests) ---------
# A PR that changes what goes into the brain image must ship under a version GHCR doesn't have yet:
# the publish job only pushes a tag that is absent, so code merged under a published version would
# never be built (2026-12-11: 0.3.2 was published from #146; #147's brain half never shipped).


def change(repo: Path, rel: str, text: str = "change\n") -> None:
    path = repo / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", f"change {rel}")


@pytest.mark.parametrize(
    "rel",
    [
        "brain/Sources/BrainCore/Runtime/AccountRuntime.swift",
        "brain/Package.swift",
        "brain/Package.resolved",
        "ha/hearth_brain/Dockerfile",
        "ha/hearth_brain/Dockerfile.dockerignore",
        "ha/hearth_brain/rootfs/usr/local/bin/hearth-brain-start",
        # The brain compiles HearthCore in (CpLiveContent, the phone view's mapping): an app PR
        # that changes it changes the brain too.
        "HearthCore/Sources/HearthCore/CpLiveActivityContent.swift",
        "HearthCore/Package.swift",
        "HearthCore/Package.resolved",
    ],
)
def test_guard_fails_an_image_change_under_a_published_version(
    repo: Path, fake_bin: Path, rel: str
) -> None:
    change(repo, rel)

    result = run(repo, fake_bin, "--guard-version", "main", registry="ok")

    assert result.returncode != 0
    sandbox_version = version_of(repo / SANDBOX)
    assert f"{sandbox_version} is already published" in result.stderr
    assert rel in result.stderr, "names what changed"


def test_guard_passes_an_image_change_under_a_new_version(repo: Path, fake_bin: Path) -> None:
    set_version(repo / SANDBOX, "9.9.9")
    change(repo, "brain/Sources/BrainCore/BrainVersion.swift")

    result = run(repo, fake_bin, "--guard-version", "main", registry="missing")

    assert result.returncode == 0, result.stderr
    assert "9.9.9 is not published yet" in result.stdout
    log = (fake_bin / "curl.log").read_text()
    assert "ghcr.io/v2/iredlof/hearth-brain-amd64/manifests/9.9.9" in log


@pytest.mark.parametrize(
    "rel",
    [
        "brain/Tests/BrainCoreTests/SomeTests.swift",
        "HearthCore/Tests/HearthCoreTests/SomeTests.swift",
        "ha/hearth_brain/config.yaml",
        "ha/hearth_brain/DOCS.md",
        "ha/hearth_brain_sandbox/DOCS.md",
        "ha/releases/9.9.9.json",
        "Hearth/HearthApp.swift",
    ],
)
def test_guard_ignores_what_is_not_in_the_image(repo: Path, fake_bin: Path, rel: str) -> None:
    change(repo, rel)

    result = run(repo, fake_bin, "--guard-version", "main", registry="ok")

    assert result.returncode == 0, result.stderr
    assert "nothing that goes into the brain image changed" in result.stdout
    assert not (fake_bin / "curl.log").exists(), "GHCR is not asked"


@pytest.mark.parametrize("registry", ["error", "down"])
def test_guard_fails_closed_when_ghcr_cannot_tell(
    repo: Path, fake_bin: Path, registry: str
) -> None:
    change(repo, "brain/Sources/BrainCore/BrainVersion.swift")

    result = run(repo, fake_bin, "--guard-version", "main", registry=registry)

    assert result.returncode != 0
    assert "GHCR" in result.stderr


def test_guard_needs_a_base_it_can_compare_with(repo: Path, fake_bin: Path) -> None:
    result = run(repo, fake_bin, "--guard-version", "no-such-branch")

    assert result.returncode != 0
    assert "no-such-branch" in result.stderr


def test_promotion_gate_refuses_a_record_that_is_not_json(repo: Path, fake_bin: Path) -> None:
    commit_production(repo, "0.3.0")
    (repo / RELEASES / "0.3.0.json").write_text("{not json")

    result = run(repo, fake_bin, "--check")

    assert result.returncode != 0
    assert "0.3.0.json" in result.stderr


@pytest.mark.parametrize("registry", ["missing", "down"])
def test_promotion_gate_fails_closed_without_the_registry_digest(
    repo: Path, fake_bin: Path, registry: str
) -> None:
    commit_production(repo, "0.3.0")
    write_record(repo, "0.3.0", record("0.3.0"))

    result = run(repo, fake_bin, "--check", registry=registry)

    assert result.returncode != 0
    assert "GHCR" in result.stderr


def test_promotion_gate_refuses_a_malformed_production_version(repo: Path, fake_bin: Path) -> None:
    commit_production(repo, "0.3")

    result = run(repo, fake_bin, "--check")

    assert result.returncode != 0
    assert "x.y.z" in result.stderr


# ---- The promote commit ------------------------------------------------------------------------


def test_promote_edits_only_production_version_and_commits(repo: Path, fake_bin: Path) -> None:
    commit_record(repo, "0.3.0", record("0.3.0"))
    sandbox_before = (repo / SANDBOX).read_text()

    result = run(repo, fake_bin, "0.3.0")

    assert result.returncode == 0, result.stderr
    assert version_of(repo / PRODUCTION) == "0.3.0"
    assert (repo / SANDBOX).read_text() == sandbox_before
    subject = git(repo, "log", "-1", "--format=%s").strip()
    assert subject == "chore(brain): promote 0.3.0 to production"
    assert git(repo, "show", "--name-only", "--format=", "HEAD").split() == [str(PRODUCTION)]
    numstat = git(repo, "show", "--numstat", "--format=", "HEAD").split()
    assert numstat[:2] == ["1", "1"]
    assert git(repo, "status", "--porcelain").strip() == ""
    assert "backup" in result.stdout.lower()
    assert "0.2.16" in result.stdout
    assert "ha/releases/README.md" in result.stdout
    # The promoted tree passes the gate.
    assert run(repo, fake_bin, "--check").returncode == 0


def test_promote_commits_only_the_production_config(repo: Path, fake_bin: Path) -> None:
    commit_record(repo, "0.3.0", record("0.3.0"))
    (repo / RELEASES / "README.md").write_text("staged, not part of the promote\n")
    git(repo, "add", str(RELEASES / "README.md"))

    result = run(repo, fake_bin, "0.3.0")

    assert result.returncode == 0, result.stderr
    assert git(repo, "show", "--name-only", "--format=", "HEAD").split() == [str(PRODUCTION)]
    assert git(repo, "diff", "--cached", "--name-only").split() == [str(RELEASES / "README.md")]


def test_promote_refuses_untested(repo: Path, fake_bin: Path) -> None:
    result = run(repo, fake_bin, "0.3.0")

    assert result.returncode != 0
    assert "no pass record" in result.stderr
    assert version_of(repo / PRODUCTION) == PRE_GATE
    assert git(repo, "log", "-1", "--format=%s").strip() == "base"


def test_promote_refuses_digest_mismatch(repo: Path, fake_bin: Path) -> None:
    commit_record(repo, "0.3.0", record("0.3.0"))

    result = run(repo, fake_bin, "0.3.0", digest=OTHER_DIGEST)

    assert result.returncode != 0
    assert "digest" in result.stderr
    assert version_of(repo / PRODUCTION) == PRE_GATE
    assert git(repo, "log", "-1", "--format=%s").strip() == "record 0.3.0"


def test_promote_refuses_an_uncommitted_record(repo: Path, fake_bin: Path) -> None:
    """The promote commit must sit on top of the record it relied on, never beside it."""
    write_record(repo, "0.3.0", record("0.3.0"))

    result = run(repo, fake_bin, "0.3.0")

    assert result.returncode != 0
    assert "not committed" in result.stderr
    assert version_of(repo / PRODUCTION) == PRE_GATE
    assert git(repo, "log", "-1", "--format=%s").strip() == "base"


def test_promote_refuses_a_staged_but_uncommitted_record(repo: Path, fake_bin: Path) -> None:
    write_record(repo, "0.3.0", record("0.3.0"))
    git(repo, "add", str(RELEASES / "0.3.0.json"))

    result = run(repo, fake_bin, "0.3.0")

    assert result.returncode != 0
    assert "not committed" in result.stderr
    assert version_of(repo / PRODUCTION) == PRE_GATE


def test_promote_refuses_a_record_edited_after_its_commit(repo: Path, fake_bin: Path) -> None:
    commit_record(repo, "0.3.0", record("0.3.0", sandboxE2E="failed"))
    write_record(repo, "0.3.0", record("0.3.0"))

    result = run(repo, fake_bin, "0.3.0")

    assert result.returncode != 0
    assert "uncommitted changes" in result.stderr
    assert version_of(repo / PRODUCTION) == PRE_GATE


def test_promote_refuses_when_the_sandbox_runs_another_image(repo: Path, fake_bin: Path) -> None:
    commit_record(repo, "0.3.0", record("0.3.0"))
    sandbox = repo / SANDBOX
    sandbox.write_text(
        sandbox.read_text().replace(
            'image: "ghcr.io/iredlof/hearth-brain-{arch}"', 'image: "ghcr.io/other/brain-{arch}"'
        )
    )
    git(repo, "commit", "-q", "-am", "sandbox image")

    result = run(repo, fake_bin, "0.3.0")

    assert result.returncode != 0
    assert "image" in result.stderr
    assert version_of(repo / PRODUCTION) == PRE_GATE


@pytest.mark.parametrize("version", [PRE_GATE, "0.2.9", "0.1.0"])
def test_promote_refuses_the_same_or_an_older_version(
    repo: Path, fake_bin: Path, version: str
) -> None:
    write_record(repo, version, record(version))

    result = run(repo, fake_bin, version)

    assert result.returncode != 0
    assert "newer" in result.stderr
    assert version_of(repo / PRODUCTION) == PRE_GATE


def test_promote_refuses_on_main(repo: Path, fake_bin: Path) -> None:
    write_record(repo, "0.3.0", record("0.3.0"))
    git(repo, "checkout", "-q", "main")

    result = run(repo, fake_bin, "0.3.0")

    assert result.returncode != 0
    assert "main" in result.stderr
    assert version_of(repo / PRODUCTION) == PRE_GATE


def test_promote_refuses_uncommitted_production_changes(repo: Path, fake_bin: Path) -> None:
    write_record(repo, "0.3.0", record("0.3.0"))
    production = repo / PRODUCTION
    production.write_text(production.read_text() + "# local edit\n")

    result = run(repo, fake_bin, "0.3.0")

    assert result.returncode != 0
    assert "uncommitted" in result.stderr
    assert version_of(production) == PRE_GATE


@pytest.mark.parametrize("args", [[], ["0.3"], ["v0.3.0"], ["0.3.0", "extra"], ["--force"]])
def test_promote_refuses_bad_arguments(repo: Path, fake_bin: Path, args: list[str]) -> None:
    result = run(repo, fake_bin, *args)

    assert result.returncode != 0
    assert "usage" in result.stderr.lower() or "x.y.z" in result.stderr
    assert version_of(repo / PRODUCTION) == PRE_GATE


# ---- ha/releases/README.md --------------------------------------------------------------------


def readme_example() -> dict[str, Any]:
    text = (REPO / RELEASES / "README.md").read_text()
    block = text.split("```json\n", 1)[1].split("```", 1)[0]
    example = json.loads(block)
    assert isinstance(example, dict)
    return example


def test_readme_example_is_a_record_the_gate_accepts(repo: Path, fake_bin: Path) -> None:
    example = readme_example()
    assert set(example) == set(record("0.3.0"))
    assert [check["name"] for check in example["checks"]] == E2E_CHECKS
    commit_production(repo, example["version"])
    write_record(repo, example["version"], {**example, "imageDigest": DIGEST})

    result = run(repo, fake_bin, "--check")

    assert result.returncode == 0, result.stderr


def test_release_docs_name_the_integration_s_credentials_route() -> None:
    """The runbook's forget step must be a route the integration really serves (production's)."""
    from custom_components.hearth_brain.views import CredentialsView  # noqa: PLC0415

    route = f"DELETE {CredentialsView.extra_urls[0]}"
    assert route == "DELETE /api/hearth_brain/credentials"
    assert route in (REPO / RELEASES / "README.md").read_text()


# ---- A trial in two parts (scripts/brain-e2e.sh --part a, then --part b) -----------------------

PART_A = e2e_check_names(part="PART_A_")
PART_B = e2e_check_names(part="PART_B_")
PARTS_LIB = Path("scripts/brain-e2e/lib/parts.sh")
OTHER_COMMIT = "d" * 40


def head(repo: Path) -> str:
    return git(repo, "rev-parse", "HEAD").strip()


def two_parts(version: str, commit: str, **overrides: Any) -> dict[str, Any]:
    """A record as part B writes it: the joins at 22:15 and 22:50 UTC."""

    def part(name: str, joined: str, ended: str, names: list[str]) -> dict[str, Any]:
        return {
            "part": name,
            "version": version,
            "imageDigest": DIGEST,
            "scriptCommit": commit,
            "joinSentAt": joined,
            "runAt": ended,
            "dataSha256": "e" * 64,
            "checks": passed(names),
        }

    body: dict[str, Any] = {
        "version": version,
        "imageDigest": DIGEST,
        "sandboxE2E": "passed",
        "runAt": "2026-12-23T22:51:00Z",
        "runner": "brain-e2e.sh",
        "scriptCommit": commit,
        "parts": [
            part("a", "2026-12-23T22:15:00Z", "2026-12-23T22:16:00Z", PART_A),
            part("b", "2026-12-23T22:50:00Z", "2026-12-23T22:51:00Z", PART_B),
        ],
    }
    body.update(overrides)
    return body


def change_part(body: dict[str, Any], index: int, **fields: Any) -> dict[str, Any]:
    parts = cast("list[dict[str, Any]]", body["parts"])
    changed = [{**part, **fields} if at == index else part for at, part in enumerate(parts)]
    return {**body, "parts": changed}


def test_promotion_gate_accepts_a_trial_in_two_parts(repo: Path, fake_bin: Path) -> None:
    commit_record(repo, "0.3.0", two_parts("0.3.0", head(repo)))
    commit_production(repo, "0.3.0")

    result = run(repo, fake_bin, "--check")

    assert result.returncode == 0, result.stderr


def joined(body: dict[str, Any], first: str, second: str, ended: str) -> dict[str, Any]:
    """The joins at these times; part A ends in the second it joined, part B at `ended`."""
    first_ended = f"{first[:19]}Z"
    changed = change_part(body, 0, joinSentAt=first, runAt=first_ended)
    return {**change_part(changed, 1, joinSentAt=second, runAt=ended), "runAt": ended}


# The joins of a trial are timed to the millisecond (QA-419). A record from before that has whole
# seconds: its first join may have been almost a second later, so it counts as 999 ms later.
RIGHT_JOINS = {
    "32-minutes-exactly": ("2026-12-23T22:15:00.000Z", "2026-12-23T22:47:00.000Z"),
    "32-minutes-late-in-the-second": ("2026-12-23T22:15:00.999Z", "2026-12-23T22:47:00.999Z"),
    "32-minutes-over-the-second": ("2026-12-23T22:15:00.999Z", "2026-12-23T22:47:01.000Z"),
    "leading-zeros": ("2026-12-23T22:15:00.008Z", "2026-12-23T22:47:00.009Z"),
    "24-hours-exactly": ("2026-12-23T22:15:00.250Z", "2026-12-24T22:15:00.250Z"),
    "whole-seconds": ("2026-12-23T22:15:00Z", "2026-12-23T22:47:01Z"),
    "the-record-of-0.3.42": ("2026-12-23T21:35:51Z", "2026-12-23T22:08:29Z"),
}
WRONG_JOINS = {
    "one-millisecond-short": (
        ("2026-12-23T22:15:00.500Z", "2026-12-23T22:47:00.499Z"),
        "less than",
    ),
    "short-but-32-minutes-in-whole-seconds": (
        ("2026-12-23T22:15:00.999Z", "2026-12-23T22:47:00.000Z"),
        "less than",
    ),
    "whole-seconds-that-may-be-short": (
        ("2026-12-23T22:15:00Z", "2026-12-23T22:47:00Z"),
        "less than",
    ),
    "one-millisecond-over-24-hours": (
        ("2026-12-23T22:15:00.250Z", "2026-12-24T22:15:00.251Z"),
        "more than",
    ),
    "a-fraction-of-another-length": (
        ("2026-12-23T22:15:00.5Z", "2026-12-23T22:50:00.000Z"),
        "UTC",
    ),
}


@pytest.mark.parametrize("case", RIGHT_JOINS)
def test_joins_far_enough_apart_are_accepted(repo: Path, fake_bin: Path, case: str) -> None:
    first, second = RIGHT_JOINS[case]
    body = joined(two_parts("0.3.0", head(repo)), first, second, "2026-12-24T23:00:00Z")
    commit_record(repo, "0.3.0", body)
    commit_production(repo, "0.3.0")

    result = run(repo, fake_bin, "--check")

    assert result.returncode == 0, result.stderr


@pytest.mark.parametrize("case", WRONG_JOINS)
def test_joins_too_close_or_too_far_apart_are_refused(
    repo: Path, fake_bin: Path, case: str
) -> None:
    (first, second), reason = WRONG_JOINS[case]
    body = joined(two_parts("0.3.0", head(repo)), first, second, "2026-12-24T23:00:00Z")
    commit_record(repo, "0.3.0", body)
    commit_production(repo, "0.3.0")

    result = run(repo, fake_bin, "--check")

    assert result.returncode != 0
    assert reason in result.stderr


def refused_two_parts() -> dict[str, tuple[Any, str]]:
    """What the gate must refuse: a change to a good record, and a word of the reason."""

    def parts(*picked: int) -> Any:
        return lambda body: {**body, "parts": [body["parts"][index] for index in picked]}

    def times(joined: str, ended: str) -> Any:
        return lambda body: {
            **change_part(body, 1, joinSentAt=joined, runAt=ended),
            "runAt": ended,
        }

    def checks(index: int, listed: list[dict[str, str]]) -> Any:
        return lambda body: change_part(body, index, checks=listed)

    not_tested = {"name": "named-leave-and-clean", "result": "not-tested"}
    return {
        "a-twice": (parts(0, 0), "exactly a then b"),
        "b-twice": (parts(1, 1), "exactly a then b"),
        "b-before-a": (parts(1, 0), "exactly a then b"),
        "a-alone": (parts(0), "exactly a then b"),
        "b-alone": (parts(1), "exactly a then b"),
        "a-third-part": (parts(0, 1, 1), "exactly a then b"),
        "no-parts": (lambda body: {**body, "parts": []}, "exactly a then b"),
        "parts-not-a-list": (lambda body: {**body, "parts": "a, b"}, ""),
        "31-minutes": (times("2026-12-23T22:46:00Z", "2026-12-23T22:47:00Z"), "less than"),
        "one-second-short": (times("2026-12-23T22:46:59Z", "2026-12-23T22:48:00Z"), "less than"),
        "over-24-hours": (times("2026-12-24T22:15:01Z", "2026-12-24T22:16:00Z"), "more than"),
        "b-joined-first": (times("2026-12-23T20:00:00Z", "2026-12-23T20:01:00Z"), "out of order"),
        "a-local-time": (times("2026-12-23T14:50:00-08:00", "2026-12-23T22:51:00Z"), "UTC"),
        "two-digests": (lambda body: change_part(body, 0, imageDigest=OTHER_DIGEST), "differ"),
        "two-versions": (lambda body: change_part(body, 1, version="0.2.99"), "differ"),
        "two-commits": (lambda body: change_part(body, 0, scriptCommit=OTHER_COMMIT), "differ"),
        "short-commit": (lambda body: {**body, "scriptCommit": "d" * 8}, "full commit"),
        "not-tested": (checks(1, [*passed(PART_B[:-1]), not_tested]), "part b"),
        "a-check-missing": (checks(0, passed(PART_A[:-1])), "part a"),
        "an-extra-check": (checks(1, passed([*PART_B, "extra"])), "part b"),
        "a-with-the-full-run-s-checks": (checks(0, passed(E2E_CHECKS)), "part a"),
        "no-data-hash": (lambda body: change_part(body, 1, dataSha256=""), "dataSha256"),
        "extra-field": (lambda body: {**body, "note": "x"}, "exactly the fields"),
        "extra-part-field": (lambda body: change_part(body, 0, note="x"), "extra field"),
        "one-run-s-checks-too": (
            lambda body: {**body, "checks": passed(E2E_CHECKS)},
            "exactly the fields",
        ),
        "other-end": (lambda body: {**body, "runAt": "2026-12-23T22:52:00Z"}, "end of part b"),
        "not-passed": (lambda body: {**body, "sandboxE2E": "failed"}, "sandboxE2E"),
        "by-hand": (lambda body: {**body, "runner": "by-hand"}, "runner"),
    }


@pytest.mark.parametrize("case", refused_two_parts())
def test_promotion_gate_refuses_any_other_two_parts(repo: Path, fake_bin: Path, case: str) -> None:
    change, reason = refused_two_parts()[case]
    commit_record(repo, "0.3.0", change(two_parts("0.3.0", head(repo))))
    commit_production(repo, "0.3.0")

    result = run(repo, fake_bin, "--check")

    assert result.returncode != 0
    assert "ha/releases/0.3.0.json" in result.stderr
    assert reason in result.stderr


def test_a_two_part_record_needs_the_image_ghcr_serves(repo: Path, fake_bin: Path) -> None:
    commit_record(repo, "0.3.0", two_parts("0.3.0", head(repo)))
    commit_production(repo, "0.3.0")

    result = run(repo, fake_bin, "--check", digest=OTHER_DIGEST)

    assert result.returncode != 0
    assert "digest" in result.stderr


def test_a_two_part_record_needs_its_script_commit_in_the_history(
    repo: Path, fake_bin: Path, tmp_path: Path
) -> None:
    """A commit nobody knows, one on another branch only, and a clone that lacks it."""
    commit_record(repo, "0.3.0", two_parts("0.3.0", OTHER_COMMIT))
    commit_production(repo, "0.3.0")
    assert "history" in run(repo, fake_bin, "--check").stderr

    git(repo, "checkout", "-q", "-b", "elsewhere")
    git(repo, "commit", "-q", "--allow-empty", "-m", "elsewhere")
    elsewhere = head(repo)
    git(repo, "checkout", "-q", "release/promote")
    write_record(repo, "0.3.0", two_parts("0.3.0", elsewhere))
    result = run(repo, fake_bin, "--check")
    assert result.returncode != 0
    assert "history" in result.stderr

    commit_record(repo, "0.3.0", two_parts("0.3.0", head(repo)))
    git(repo, "commit", "-q", "--allow-empty", "-m", "later")
    assert run(repo, fake_bin, "--check").returncode == 0
    shallow = tmp_path / "shallow"
    git(repo, "clone", "-q", "--depth", "1", f"file://{repo}", str(shallow))
    result = run(shallow, fake_bin, "--check")
    assert result.returncode != 0
    assert "shallow" in result.stderr


@pytest.mark.parametrize("changed", [str(E2E_SCRIPT), str(PARTS_LIB), None])
def test_promoting_needs_the_script_the_two_parts_ran(
    repo: Path, fake_bin: Path, changed: str | None
) -> None:
    """Promoting, not --check: once promoted, the script may change."""
    (repo / PARTS_LIB).parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(REPO / PARTS_LIB, repo / PARTS_LIB)
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", "scripts")
    commit_record(repo, "0.3.0", two_parts("0.3.0", head(repo)))
    if changed is not None:
        path = repo / changed
        path.write_text(path.read_text() + "# changed\n")
        git(repo, "commit", "-q", "-am", "script changed")

    result = run(repo, fake_bin, "0.3.0")

    if changed is None:
        assert result.returncode == 0, result.stderr
        return
    assert result.returncode != 0
    assert "changed since the trial" in result.stderr
    assert version_of(repo / PRODUCTION) == PRE_GATE
    commit_production(repo, "0.3.0")
    assert run(repo, fake_bin, "--check").returncode == 0


@pytest.mark.parametrize("part", ["PART_A_", "PART_B_"])
def test_a_two_part_record_needs_both_readable_lists(repo: Path, fake_bin: Path, part: str) -> None:
    commit_record(repo, "0.3.0", two_parts("0.3.0", head(repo)))
    commit_production(repo, "0.3.0")
    script = repo / E2E_SCRIPT
    text, count = re.subn(rf"^readonly {part}CHECK_COUNT=\d+$", "", script.read_text(), flags=re.M)
    assert count == 1
    script.write_text(text)

    result = run(repo, fake_bin, "--check")

    assert result.returncode != 0
    assert f"{part}CHECK_COUNT" in result.stderr


def test_the_two_parts_cover_the_full_run() -> None:
    """Only the leave has another name, so neither part passes for the other or for a full run."""
    assert [name.replace("plain-leave", "leave") for name in PART_A] == E2E_CHECKS
    assert "named-leave-and-clean" in PART_B
    assert "named-leave-and-clean" not in [*PART_A, *E2E_CHECKS]
    assert "plain-leave-and-clean" not in [*PART_B, *E2E_CHECKS]


def test_the_gate_and_the_script_agree_on_the_times() -> None:
    gate = (REPO / "scripts/brain-promote.sh").read_text()
    script = (REPO / PARTS_LIB).read_text()
    for name in ("PART_GAP_SECONDS", "PART_SPAN_SECONDS"):
        found = re.search(rf"^{name}=(\d+)$", gate, re.M)
        assert found is not None
        assert re.search(rf"^readonly {name}={found.group(1)}\b", script, re.M)


def test_the_gate_and_the_script_read_a_join_s_time_alike() -> None:
    texts = [(REPO / path).read_text() for path in ("scripts/brain-promote.sh", PARTS_LIB)]
    found = [re.findall(r"^ *(def join_ms\(.*;)$", text, re.M) for text in texts]
    assert all(found)
    assert len({*found[0], *found[1]}) == 1
