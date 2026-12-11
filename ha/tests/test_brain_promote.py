"""scripts/brain-promote.sh: the promotion gate (`--check`) and the promote commit.

Each test runs the real script from a copy of the repository layout in a temporary git repository,
with a fake `curl` first on PATH standing in for GHCR, so no test touches the network.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
from pathlib import Path
from typing import Any

import pytest

REPO = Path(__file__).parent.parent.parent
SCRIPT = REPO / "scripts" / "brain-promote.sh"
PRODUCTION = Path("ha/hearth_brain/config.yaml")
SANDBOX = Path("ha/hearth_brain_sandbox/config.yaml")
RELEASES = Path("ha/releases")
PRE_GATE = "0.2.16"
# The version before it: excused once, it now needs a pass record like any other.
FORMER_PRE_GATE = "0.2.15"
DIGEST = "sha256:" + "a" * 64
OTHER_DIGEST = "sha256:" + "b" * 64

# GHCR stand-in: a token for /token, the digest header for /manifests/<tag>. FAKE_REGISTRY picks
# the reply: `ok` (FAKE_DIGEST for every tag), `missing` (404) or `down` (no connection).
FAKE_CURL = """#!/usr/bin/env bash
printf '%s\\n' "$*" >>"$FAKE_CURL_LOG"
url="${*: -1}"
case "$FAKE_REGISTRY" in
    down) echo "curl: (7) Failed to connect" >&2; exit 7 ;;
    missing) [[ "$url" == */token* ]] || { echo "curl: (22) 404" >&2; exit 22; } ;;
esac
if [[ "$url" == */token* ]]; then
    echo '{"token":"fake-token"}'
else
    printf 'HTTP/2 200\\r\\ncontent-type: application/vnd.oci.image.manifest.v1+json\\r\\n'
    printf 'docker-content-digest: %s\\r\\n\\r\\n' "$FAKE_DIGEST"
fi
"""


def git(repo: Path, *args: str) -> str:
    git_bin = shutil.which("git")
    assert git_bin is not None
    result = subprocess.run(  # noqa: S603 - git with fixed arguments
        [git_bin, "-C", str(repo), *args], capture_output=True, text=True, check=True, timeout=30
    )
    return result.stdout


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
        "checks": [{"name": "health", "result": "passed"}, {"name": "join", "result": "passed"}],
    }
    body.update(overrides)
    return body


def write_record(repo: Path, version: str, body: dict[str, Any]) -> None:
    (repo / RELEASES / f"{version}.json").write_text(json.dumps(body, indent=2) + "\n")


@pytest.fixture
def repo(tmp_path: Path) -> Path:
    """A git repository on a feature branch, with the script, both configs and no records."""
    root = tmp_path / "repo"
    for rel in (Path("scripts/brain-promote.sh"), PRODUCTION, SANDBOX):
        (root / rel).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(REPO / rel, root / rel)
    (root / RELEASES).mkdir(parents=True)
    (root / RELEASES / "README.md").write_text("records\n")
    set_version(root / PRODUCTION, PRE_GATE)
    git(root, "init", "-q", "-b", "main")
    git(root, "config", "user.email", "test@example.invalid")
    git(root, "config", "user.name", "Test")
    git(root, "config", "commit.gpgsign", "false")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "base")
    git(root, "checkout", "-q", "-b", "release/promote")
    return root


@pytest.fixture
def fake_bin(tmp_path: Path) -> Path:
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    curl = bin_dir / "curl"
    curl.write_text(FAKE_CURL)
    curl.chmod(0o755)
    return bin_dir


def run(
    repo: Path, fake_bin: Path, *args: str, registry: str = "ok", digest: str = DIGEST
) -> subprocess.CompletedProcess[str]:
    bash = shutil.which("bash")
    assert bash is not None
    env = {
        **os.environ,
        "PATH": f"{fake_bin}{os.pathsep}{os.environ['PATH']}",
        "FAKE_REGISTRY": registry,
        "FAKE_DIGEST": digest,
        "FAKE_CURL_LOG": str(fake_bin / "curl.log"),
    }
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


def test_the_checked_in_production_version_is_the_pre_gate_one() -> None:
    """This repository's production add-on runs the excused version until a promote commit."""
    root = Path(__file__).resolve().parents[2]
    assert version_of(root / PRODUCTION) == PRE_GATE
    assert f'PRE_GATE_VERSION="{PRE_GATE}"' in (root / "scripts" / "brain-promote.sh").read_text()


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
