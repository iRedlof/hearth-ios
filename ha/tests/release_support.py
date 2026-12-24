"""Shared by the release-script tests (scripts/brain-promote.sh, ha/deploy.sh).

The scripts run from a copy of the repository layout in a temporary git repository, with a fake
`curl` first on PATH standing in for GHCR, so no test touches the network or the real checkout.
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
E2E_SCRIPT = Path("scripts/brain-e2e.sh")
DIGEST = "sha256:" + "a" * 64

# GHCR stand-in: a token for /token, the digest header for /manifests/<tag>. FAKE_REGISTRY picks
# the reply: `ok` (FAKE_DIGEST for every tag), `missing` (404), `error` (500) or `down` (no
# connection). A status read (`-w %{http_code}`, no `-f`) prints the status code alone.
FAKE_CURL = """#!/usr/bin/env bash
printf '%s\\n' "$*" >>"$FAKE_CURL_LOG"
url="${*: -1}"
if [[ "$*" == *"%{http_code}"* && "$url" != */token* ]]; then
    case "$FAKE_REGISTRY" in
        down) echo "curl: (7) Failed to connect" >&2; exit 7 ;;
        missing) printf '404' ;;
        error) printf '500' ;;
        *) printf '200' ;;
    esac
    exit 0
fi
case "$FAKE_REGISTRY" in
    error) [[ "$url" == */token* ]] || { echo "curl: (22) 500" >&2; exit 22; } ;;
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


def init_repo(root: Path, branch: str = "main") -> None:
    git(root, "init", "-q", "-b", branch)
    git(root, "config", "user.email", "test@example.invalid")
    git(root, "config", "user.name", "Test")
    git(root, "config", "commit.gpgsign", "false")
    git(root, "add", "-A")
    git(root, "commit", "-q", "-m", "base")


def make_fake_bin(bin_dir: Path) -> Path:
    bin_dir.mkdir()
    curl = bin_dir / "curl"
    curl.write_text(FAKE_CURL)
    curl.chmod(0o755)
    return bin_dir


def fake_env(fake_bin: Path, registry: str = "ok", digest: str = DIGEST) -> dict[str, str]:
    return {
        **os.environ,
        "PATH": f"{fake_bin}{os.pathsep}{os.environ['PATH']}",
        "FAKE_REGISTRY": registry,
        "FAKE_DIGEST": digest,
        "FAKE_CURL_LOG": str(fake_bin / "curl.log"),
    }


def e2e_check_names(root: Path = REPO, part: str = "") -> list[str]:
    """The `name` half of each `name:function` in scripts/brain-e2e.sh's CHECKS, in run order.

    `part` "PART_A_" or "PART_B_" reads that part's list.
    """
    text = (root / E2E_SCRIPT).read_text()
    match = re.search(rf'^readonly {part}CHECKS="([^"]*)"', text, re.MULTILINE)
    assert match is not None, "scripts/brain-e2e.sh has no CHECKS"
    return [entry.split(":", 1)[0] for entry in match.group(1).split()]
