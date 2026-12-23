#!/bin/bash
# Hands the Mac's part of a split run to GitHub, for the joining run (tap-matrix-sim.yml with `join`):
#
#   scripts/tap-matrix/publish_part.sh <run id> [--dry-run]
#
# Commits every attempt of every part (part.json, results.jsonl, methods.jsonl, a repeat's reasons, and what each
# method wrote as it went, runner-<method>.jsonl; no log, no picture) to a branch of its
# own, tap-matrix-part/<run id>, with no parent and nothing else in it but mac-history.json (this Mac's other runs of
# the commit, by result: ci_runs.py), and prints the commit the joining run reads.
# Results name rows, labels of the demo house and times. Anything that looks like this Mac's own paths is refused:
# the repository is public. The branch is never overwritten.
set -euo pipefail
run="${1:?usage: publish_part.sh <run id> [--dry-run]}"; dry="${2:-}"
[[ "$run" =~ ^[0-9]+$ ]] || { echo "publish_part: the run id is a number"; exit 2; }
repo="$(git rev-parse --show-toplevel)"; cd "$repo"; sha="$(git rev-parse HEAD)"
root="${TAPMATRIX_PARTS_ROOT:-/Volumes/xHome/Github/hearth-task-artifacts/tap-matrix/runs}/${sha:0:10}/part-$run"
[ -d "$root" ] || { echo "publish_part: no part of run $run for ${sha:0:10} ($root)"; exit 1; }
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
export GIT_INDEX_FILE="$t/index"
for d in "$root"/mac-*/attempt-*; do
  n="${d##*/attempt-}"; k="${d%/attempt-*}"; k="${k##*/}"
  for f in part.json results.jsonl methods.jsonl repeat.json $(cd "$d" && ls logs/runner-*.jsonl 2>/dev/null); do
    [ -f "$d/$f" ] || continue   # one that is missing is the joining run's to say
    if grep -qE '/Users/|/Volumes/|/private/' "$d/$f"; then echo "publish_part: $d/$f names a path of this Mac: not published"; exit 1; fi
    git update-index --add --cacheinfo "100644,$(git hash-object -w "$d/$f"),$k-a$n/${f#logs/}"
  done
done
# What else this Mac ran at this commit, by name and result: GitHub can't list that.
python3 -I scripts/tap-matrix/ci_runs.py history --root "${root%/*}" --run "$run" --out "$t/mac-history.json" | sed 's/^/publish_part: also run here: /'
if grep -qE '/Users/|/Volumes/|/private/' "$t/mac-history.json"; then echo "publish_part: the Mac's history names a path of this Mac: not published"; exit 1; fi
git update-index --add --cacheinfo "100644,$(git hash-object -w "$t/mac-history.json"),mac-history.json"
tree="$(git write-tree)"
commit="$(git commit-tree "$tree" -m "tap matrix: the Mac's part of run $run at $sha")"
echo "publish_part: $(git ls-tree -r --name-only "$commit" | wc -l | tr -d ' ') files from $(ls -d "$root"/mac-*/attempt-* | wc -l | tr -d ' ') attempt(s)"
[ "$dry" = --dry-run ] || git push -q origin "$commit:refs/heads/tap-matrix-part/$run"
echo "$commit"
