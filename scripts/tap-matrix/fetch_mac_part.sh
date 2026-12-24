#!/bin/bash
# The Mac's part of a split run, for the joining run (tap-matrix-sim.yml): fetch_mac_part.sh <run id> <commit> <dir>
# The commit must be the head of the branch publish_part.sh makes for that run, in this repository: GitHub gives out
# any commit it has by its id, one from a fork's pull request too. It must hold a part's files and nothing else.
set -euo pipefail
run="$1"; commit="$2"; dir="$3"; branch="refs/heads/tap-matrix-part/$run"
head="$(git ls-remote origin "$branch" | cut -f1)"
[ -n "$commit" ] && [ "$head" = "$commit" ] || { echo "::error::$commit isn't the head of $branch (${head:-there is no such branch})"; exit 1; }
git fetch -q --depth 1 origin "$commit"
if git ls-tree -r --name-only "$commit" | grep -vE '^(mac-history\.json|mac-[0-9]+-a[0-9]+/(part\.json|repeat\.json|results\.jsonl|methods\.jsonl|runner-[A-Za-z0-9]+\.jsonl))$'; then
  echo "::error::$commit holds more than a part"; exit 1
fi
git archive "$commit" | tar -C "$dir" -xf -
