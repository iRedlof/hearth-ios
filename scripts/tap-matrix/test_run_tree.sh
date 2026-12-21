#!/bin/bash
# run.sh's tree rules (review I3), before anything heavy runs: a record is only ever made from a
# fresh detached worktree that is exactly the commit. A dirty or untracked caller tree, or a fresh
# tree not at the commit, refuses (exit 2) without building.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
cd "$t"; git init -q; git config user.email t@e; git config user.name t
mkdir -p scripts/tap-matrix; cp "$here/run.sh" scripts/tap-matrix/; echo base > app.swift
git add -A; git commit -qm base
want2() {
  set +e; out="$("$@" 2>&1)"; rc=$?; set -e
  [ "$rc" = 2 ] && echo "ok   $LABEL" || { echo "FAIL $LABEL (exit $rc)"; echo "$out" | tail -3; exit 1; }
}
echo junk > untracked.txt
LABEL="I3: an untracked file in the caller's tree refuses a recorded run" want2 bash scripts/tap-matrix/run.sh
rm untracked.txt; echo more >> app.swift
LABEL="I3: a tracked change in the caller's tree refuses a recorded run" want2 bash scripts/tap-matrix/run.sh
git checkout -q app.swift
LABEL="I3: a fresh tree that isn't at the commit refuses" \
  want2 env TAPMATRIX_FRESH=1 TAPMATRIX_SHA=0000000000000000000000000000000000000000 TAPMATRIX_ORIGIN="$t" bash scripts/tap-matrix/run.sh
echo junk > untracked.txt
LABEL="I3: a fresh tree with an untracked file refuses" \
  want2 env TAPMATRIX_FRESH=1 TAPMATRIX_SHA="$(git rev-parse HEAD)" TAPMATRIX_ORIGIN="$t" bash scripts/tap-matrix/run.sh
grep -q 'tree_clean || { log "the tree changed during the run' "$here/run.sh" \
  && echo "ok   I3: the tree is checked again after the build and the run (a change makes the run not clean)" \
  || { echo "FAIL I3: no re-check after the run"; exit 1; }
echo "run tree: all tests passed"
