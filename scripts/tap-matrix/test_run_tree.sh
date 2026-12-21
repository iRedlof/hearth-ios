#!/bin/bash
# run.sh's tree rules (reviews I3 and I-2), proven against mutants. In a throwaway repo whose guard
# scripts are stubs, every refusal must exit 2 with its own words and before the guard runs; a clean
# commit must reach the guard (exit 99, the stub's marker) inside the fresh tree. The suite is then
# run against mutated copies of run.sh: each mutant must make at least one check fail.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
t="$(mktemp -d)"
# Everything it makes is its own and is removed (portable: Linux CI and macOS).
export TAPMATRIX_EVIDENCE_ROOT="$t/evidence"
tmp_real="$(cd /tmp && pwd -P)"
before="$(ls -d /tmp/tapmatrix-run-* /tmp/tapmatrix-src-* 2>/dev/null | sort || true)"
cleanup() {   # this test's own leftovers only: never another run's
  rm -rf "$t" /tmp/tapmatrix-fresh-test-*
  comm -13 <(echo "$before") <(ls -d /tmp/tapmatrix-run-* /tmp/tapmatrix-src-* 2>/dev/null | sort) | while read -r d; do
    [ -n "$d" ] && rm -rf "$d"; done
}
trap cleanup EXIT

setup() {   # setup <run.sh to test>
  rm -rf "$t/r"; mkdir -p "$t/r/scripts/tap-matrix"; cd "$t/r"; git init -q; git config user.email t@e; git config user.name t
  cp "$1" scripts/tap-matrix/run.sh
  # The guard stubs: the marker says the run got this far, and from which tree.
  printf 'import os, sys\nprint("REACHED-GUARD", os.getcwd())\nif os.environ.get("STUB_TOUCH"): open("touched.txt", "w").write("x")\nsys.exit(0 if os.environ.get("STUB_TOUCH") else 99)\n' > scripts/tap-matrix/coverage.py
  printf 'import sys\nsys.exit(0)\n' > scripts/tap-matrix/cases.py; cp scripts/tap-matrix/cases.py scripts/tap-matrix/table.py
  echo base > app.swift; git add -A; git commit -qm base
}
fails=0
check() {   # check <label> <want exit> <want words> <forbid words|-> -- cmd…
  local label="$1" want="$2" words="$3" forbid="$4"; shift 5
  out="$("$@" 2>&1)"; rc=$?
  if [ "$rc" = "$want" ] && echo "$out" | grep -q -- "$words" && { [ "$forbid" = - ] || ! echo "$out" | grep -q -- "$forbid"; }; then
    [ -n "${VERBOSE:-}" ] && echo "ok   $label"
  else
    [ -n "${VERBOSE:-}" ] && { echo "FAIL $label (exit $rc)"; echo "$out" | tail -3; }
    fails=$((fails + 1))
  fi
}
suite() {   # suite <run.sh>: the number of failed checks
  fails=0
  setup "$1"
  echo junk > untracked.txt
  check "an untracked file in the caller's tree refuses a recorded run" 2 "has changes" REACHED-GUARD -- bash scripts/tap-matrix/run.sh
  rm untracked.txt; echo more >> app.swift
  check "a tracked change in the caller's tree refuses a recorded run" 2 "has changes" REACHED-GUARD -- bash scripts/tap-matrix/run.sh
  git checkout -q app.swift
  # (--no-record: TAPMATRIX_EVIDENCE_ROOT, set above, is an override a recorded run refuses.)
  check "a clean commit reaches the guard, inside the fresh tree (not the caller's)" 99 "REACHED-GUARD $tmp_real/tapmatrix-src-" - -- \
    bash scripts/tap-matrix/run.sh --no-record
  # The outer run's own tree check happens before anything else, whatever the mode.
  check "a recorded run with an override (the evidence root) is refused" 2 "a recorded run is a clean run" REACHED-GUARD -- \
    bash scripts/tap-matrix/run.sh
  check "TAPMATRIX_FRESH set by hand is refused" 2 "can't be set by hand" REACHED-GUARD -- \
    env TAPMATRIX_FRESH=x TAPMATRIX_RUN=test-1 TAPMATRIX_SHA="$(git rev-parse HEAD)" TAPMATRIX_ORIGIN="$t/r" bash scripts/tap-matrix/run.sh --no-record
  # A genuine nonce (as the outer run writes it) but the wrong commit: the SHA check must refuse.
  src="/tmp/tapmatrix-src-x-test-$$"; git worktree add -q --detach "$src" HEAD
  echo "n0 $(cd "$src" && pwd -P)" > /tmp/tapmatrix-fresh-test-2
  check "a fresh tree not at the commit is refused" 2 "is at" REACHED-GUARD -- \
    bash -c "cd '$src' && TAPMATRIX_FRESH=n0 TAPMATRIX_RUN=test-2 TAPMATRIX_SHA=0000000000000000000000000000000000000000 TAPMATRIX_ORIGIN='$t/r' bash scripts/tap-matrix/run.sh --no-record"
  # The tree changing while the run goes (an untracked file appears) must stop it.
  check "an untracked file appearing during the run stops it" 2 "tree changed" - -- \
    bash -c "cd '$src' && STUB_TOUCH=1 TAPMATRIX_FRESH=n0 TAPMATRIX_RUN=test-2 TAPMATRIX_SHA=$(git rev-parse HEAD) TAPMATRIX_ORIGIN='$t/r' bash scripts/tap-matrix/run.sh --no-record"
  rm -f /tmp/tapmatrix-fresh-test-2; git worktree remove --force "$src" >/dev/null 2>&1
  cd "$here"; return $fails
}
VERBOSE=1 suite "$here/run.sh"; real=$?
[ "$real" = 0 ] || { echo "run tree: $real checks failed on the real run.sh"; exit 1; }
# Mutants: each must be caught.
mutant() {   # mutant <label> <python replace: old> <new>
  python3 -I - "$here/run.sh" "$t/mutant.sh" "$2" "$3" <<'PY'
import sys; src, dst, old, new = sys.argv[1:]; s = open(src).read(); assert old in s, old; open(dst, "w").write(s.replace(old, new))
PY
  suite "$t/mutant.sh" >/dev/null 2>&1; n=$?
  [ "$n" -gt 0 ] && echo "ok   mutant caught ($n checks fail): $1" || { echo "FAIL mutant NOT caught: $1"; exit 1; }
}
mutant "the evidence root not an override" 'TAPMATRIX_ONLY|TAPMATRIX_EVIDENCE_ROOT)' 'TAPMATRIX_ONLY)'
mutant "the caller's untracked files ignored" 'git status --porcelain --untracked-files=all)" ] && ! printf' 'git status --porcelain --untracked-files=no)" ] && ! printf'
mutant "no cd into the fresh tree" '(cd "$src" && TAPMATRIX_FRESH' '(TAPMATRIX_FRESH'
mutant "no SHA check" '[ "$sha" = "$TAPMATRIX_SHA" ] ||' 'true ||'
mutant "no nonce check" 'if [ "$(cat "/tmp/tapmatrix-fresh-$run_id" 2>/dev/null)" != "$TAPMATRIX_FRESH $(pwd -P)" ]; then' 'if false; then'
mutant "the run's tree check ignores untracked files" 'tree_clean() { [ "$(git rev-parse HEAD)" = "$sha" ] && [ -z "$(git status --porcelain --untracked-files=all)" ]; }' 'tree_clean() { [ "$(git rev-parse HEAD)" = "$sha" ] && [ -z "$(git status --porcelain --untracked-files=no)" ]; }'
echo "run tree: all tests passed"
