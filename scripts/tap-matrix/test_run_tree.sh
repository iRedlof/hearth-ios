#!/bin/bash
# run.sh's tree rules (reviews I3 and I-2), proven against mutants. In a throwaway repo whose guard
# scripts are stubs, every refusal must exit 2 with its own words and before the guard runs; a clean
# commit must reach the guard (exit 99, the stub's marker) inside the fresh tree. The suite is then
# run against mutated copies of run.sh: each mutant must make at least one check fail.
# The second half runs all of run.sh with stub tools (no Xcode, no Simulator, its own locks): the
# toolchain changing at any point voids the run, and a simctl that hangs stops it before the build.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
t="$(mktemp -d)"
# Everything it makes is its own and is removed (portable: Linux CI and macOS).
export TAPMATRIX_EVIDENCE_ROOT="$t/evidence"
tmp_real="$(cd /tmp && pwd -P)"
made="$t.made"; : > "$made"   # every dir a run here made, by its exact name (run.sh prints TAPMATRIX-DIR)
cleanup() {
  [ -f "$made" ] && while read -r d; do case "$d" in /tmp/tapmatrix-*) rm -rf "$d" ;; esac; done < "$made"
  rm -rf "$t" "$made"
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
  echo "$out" | sed -n 's/^TAPMATRIX-DIR //p' >> "$made"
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
  # The practice switch (practice_cases.py): neither a record nor a part of one starts with it, by its own name.
  check "a recorded run with the practice switch is refused" 2 "a recorded run is a clean run.*TAPMATRIX_ONLY_CASES" REACHED-GUARD -- \
    env -u TAPMATRIX_EVIDENCE_ROOT TAPMATRIX_ONLY_CASES="cpw:04-offer#0" bash scripts/tap-matrix/run.sh
  check "... and a part of a run" 2 "a part of a run is clean.*TAPMATRIX_ONLY_CASES" REACHED-GUARD -- \
    env -u TAPMATRIX_EVIDENCE_ROOT TAPMATRIX_ONLY_CASES="cpw:04-offer#0" bash scripts/tap-matrix/run.sh --part 77:1
  check "... and a recorded run with it empty" 2 "a recorded run is a clean run.*TAPMATRIX_ONLY_CASES" REACHED-GUARD -- \
    env -u TAPMATRIX_EVIDENCE_ROOT TAPMATRIX_ONLY_CASES= bash scripts/tap-matrix/run.sh
  # The trial switch (a faster way of tapping empty points) likewise; and a try with it names its methods and a way there is.
  check "a recorded run with the trial switch is refused" 2 "a recorded run is a clean run.*TAPMATRIX_TRIAL" REACHED-GUARD -- \
    env -u TAPMATRIX_EVIDENCE_ROOT TAPMATRIX_TRIAL=press bash scripts/tap-matrix/run.sh
  check "... and a part of a run" 2 "a part of a run is clean.*TAPMATRIX_TRIAL" REACHED-GUARD -- \
    env -u TAPMATRIX_EVIDENCE_ROOT TAPMATRIX_TRIAL=press bash scripts/tap-matrix/run.sh --part 77:1
  check "... and a recorded run with it empty" 2 "a recorded run is a clean run.*TAPMATRIX_TRIAL" REACHED-GUARD -- \
    env -u TAPMATRIX_EVIDENCE_ROOT TAPMATRIX_TRIAL= bash scripts/tap-matrix/run.sh
  for way in "" fast planted press,planted; do
    check "a try with the trial '$way' is refused" 2 "TAPMATRIX_TRIAL is press" REACHED-GUARD -- env TAPMATRIX_TRIAL="$way" bash scripts/tap-matrix/run.sh --no-record --only testCpWidget00A
  done
  check "a try that names no method is refused" 2 "TAPMATRIX_TRIAL goes with --only" REACHED-GUARD -- env TAPMATRIX_TRIAL=press,groups bash scripts/tap-matrix/run.sh --no-record
  check "TAPMATRIX_FRESH set by hand is refused" 2 "can't be set by hand" REACHED-GUARD -- \
    env TAPMATRIX_FRESH=x TAPMATRIX_RUN=test-1 TAPMATRIX_SHA="$(git rev-parse HEAD)" TAPMATRIX_ORIGIN="$t/r" bash scripts/tap-matrix/run.sh --no-record
  # A genuine nonce (as the outer run writes it) but the wrong commit: the SHA check must refuse.
  src="/tmp/tapmatrix-src-x-test-$$"; git worktree add -q --detach "$src" HEAD; echo "$src" >> "$made"
  echo "n0 $(cd "$src" && pwd -P)" > /tmp/tapmatrix-fresh-test-2; echo /tmp/tapmatrix-fresh-test-2 >> "$made"
  check "a fresh tree not at the commit is refused" 2 "is at" REACHED-GUARD -- \
    bash -c "cd '$src' && TAPMATRIX_FRESH=n0 TAPMATRIX_RUN=test-2 TAPMATRIX_SHA=0000000000000000000000000000000000000000 TAPMATRIX_ORIGIN='$t/r' bash scripts/tap-matrix/run.sh --no-record"
  # The tree changing while the run goes (an untracked file appears) must stop it.
  check "an untracked file appearing during the run stops it" 2 "tree changed" - -- \
    bash -c "cd '$src' && STUB_TOUCH=1 TAPMATRIX_FRESH=n0 TAPMATRIX_RUN=test-2 TAPMATRIX_SHA=$(git rev-parse HEAD) TAPMATRIX_ORIGIN='$t/r' bash scripts/tap-matrix/run.sh --no-record"
  git worktree remove --force "$src" >/dev/null 2>&1
  cd "$here"; return $fails
}
VERBOSE=1 suite "$here/run.sh"; real=$?
[ "$real" = 0 ] || { echo "run tree: $real checks failed on the real run.sh"; exit 1; }
# Mutants: each must be caught.
mutant() {   # mutant <label> <python replace: old> <new>
  python3 -I - "$here/run.sh" "$t/mutant.sh" "$2" "$3" <<'PY'
import sys; src, dst, old, new = sys.argv[1:]; s = open(src).read(); assert old in s, old; open(dst, "w").write(s.replace(old, new))
PY
  [ $? = 0 ] || { echo "FAIL mutant's rule not found in run.sh: $1"; exit 1; }   # else the mutant before it would answer
  suite "$t/mutant.sh" >/dev/null 2>&1; n=$?
  [ "$n" -gt 0 ] && echo "ok   mutant caught ($n checks fail): $1" || { echo "FAIL mutant NOT caught: $1"; exit 1; }
}
mutant "the evidence root not an override" 'TAPMATRIX_TRIAL|TAPMATRIX_EVIDENCE_ROOT)' 'TAPMATRIX_TRIAL)'
mutant "the trial switch not an override" 'TAPMATRIX_ONLY|TAPMATRIX_TRIAL|' 'TAPMATRIX_ONLY|'
mutant "the practice switch not an override" 'STUB_DELAY|TAPMATRIX_ONLY|' 'STUB_DELAY|'
mutant "the caller's untracked files ignored" 'git status --porcelain --untracked-files=all)" ] && ! printf' 'git status --porcelain --untracked-files=no)" ] && ! printf'
mutant "no cd into the fresh tree" '{ cd "$src" && TAPMATRIX_FRESH' '{ TAPMATRIX_FRESH'
mutant "no SHA check" '[ "$sha" = "$TAPMATRIX_SHA" ] ||' 'true ||'
mutant "no nonce check" 'if [ "$(cat "/tmp/tapmatrix-fresh-$run_id" 2>/dev/null)" != "$TAPMATRIX_FRESH $(pwd -P)" ]; then' 'if false; then'
mutant "the run's tree check ignores untracked files" 'tree_clean() { [ "$(git rev-parse HEAD)" = "$sha" ] && [ -z "$(git status --porcelain --untracked-files=all)" ]; }' 'tree_clean() { [ "$(git rev-parse HEAD)" = "$sha" ] && [ -z "$(git status --porcelain --untracked-files=no)" ]; }'

# --- The toolchain (toolchain.py, 2026-12-22) ---
bin="$t/bin"; locks="$t/locks"; mkdir -p "$bin" "$locks" "$t/X.app/Contents/Developer"
plists() {   # plists <xcode build> <CoreSimulator version>
  python3 -I - "$t" "$1" "$2" <<'PY'
import plistlib, sys; t, build, sim = sys.argv[1:]
plistlib.dump({"CFBundleShortVersionString": "27.0", "ProductBuildVersion": build}, open(t + "/X.app/Contents/version.plist", "wb"))
plistlib.dump({"CFBundleVersion": sim}, open(t + "/coresim.plist", "wb"))
PY
}
stub() { printf '#!/bin/bash\n%s\n' "$2" > "$bin/$1"; chmod +x "$bin/$1"; }
stub xcodegen 'exit 0'
stub taskpolicy 'shift; exec "$@"'
# The build step's own note is overwritten by the next step's, so the lock stub keeps the first.
stub_lock() { stub lockf 'while :; do case "$1" in -k) shift ;; -t) shift 2 ;; *) break ;; esac; done; shift; "$@"; rc=$?
[ -f "$T/build.who" ] || cp "$T/locks/xcodebuild.who" "$T/build.who"; exit $rc'; }
stub_lock
# For the stops the lock is the real one, on this test's own lock files (review of 49298319): the Mac's lockf, or on CI's
# Linux a flock that behaves the same (it holds the lock itself, never its child).
real_lock() {
  if [ -x /usr/bin/lockf ]; then stub lockf 'exec /usr/bin/lockf "$@"'
  else stub lockf 'n=""; while :; do case "$1" in -k) shift ;; -t) n="-n"; shift 2 ;; *) break ;; esac; done; exec flock -o -E 75 $n "$@"'; fi
}
lock_free() { if [ -x /usr/bin/lockf ]; then /usr/bin/lockf -k -t 0 "$1" true 2>/dev/null; else flock -n "$1" true; fi; }
# SIMCTL=devices: the Simulators in $T/devices, one "udid name" a line.
stub xcrun '[ "${SIMCTL:-}" = devices ] && { case "$2" in
  list) exec python3 -I -c "import json,sys; print(json.dumps({\"runtimes\": [], \"devices\": {\"r\": [dict(zip((\"udid\", \"name\"), l.split())) for l in open(sys.argv[1])]}}))" "$T/devices" ;;
  delete) grep -v "^$3 " "$T/devices" > "$T/devices.new"; mv "$T/devices.new" "$T/devices" ;; esac; exit 0; }
[ "${SIMCTL:-}" = hang ] && { sleep 30 & wait; }; [ "${SIMCTL:-}" = fail ] && { echo no simctl; exit 72; }; echo "{\"runtimes\":[]}"'
stub df 'gb=100; [ "$2" = "${LOW:-}" ] && gb="$LOW_GB"; printf "Filesystem 1024-blocks Used Available Capacity Mounted\n/dev/x 1 1 %s 1%% /\n" $((gb * 1048576))'
stub swap 'case "$1" in xcode) cp "$T/new.plist" "$T/X.app/Contents/version.plist" ;; sim) cp "$T/new-sim.plist" "$T/coresim.plist" ;; gone) rm "$T/X.app/Contents/version.plist" ;; esac'
stub xcodebuild 'echo BUILD >> "$T/calls"; [ "${HANG_AT:-}" = build ] && { hang & hang; }; while [ "$1" != -derivedDataPath ]; do shift; done
mkdir -p "$2/Build/Products/Debug-iphonesimulator/Hearth.app"; touch "$2/Build/Products/HearthTapMatrix_x.xctestrun"; [ -z "${LINKED:-}" ] || ln -s "$T/X.app" "$2/Build/Products/elsewhere"; [ "${SWAP_AT:-}" = build ] && swap "$SWAP"
[ -n "${BUILD_FAILS:-}" ] && { echo "error: missing SDK file"; exit 65; }; echo "** TEST BUILD SUCCEEDED **"'
# BADCOPY: the build's copy isn't the build.
stub cp '/bin/cp "$@"; rc=$?; [ -z "${BADCOPY:-}" ] || case "$*" in *Build/Products*) touch "${@: -1}/stray" ;; esac; exit $rc'
# A step that never ends: it ignores TERM when asked to, as a stuck xcodebuild may.
stub hang '[ -z "${DEAF:-}" ] || trap "" TERM; echo $$ >> "$T/hangs"; while :; do sleep 0.2; done'
plists NEW 2; cp "$t/X.app/Contents/version.plist" "$t/new.plist"; cp "$t/coresim.plist" "$t/new-sim.plist"

full_setup() {   # full_setup <run.sh>: the throwaway repo again, now with every later step stubbed
  setup "$1"; plists OLD 1; mkdir -p "$t/cache"; rm -rf "$t/calls" "$t/hangs" "$t/build.who" "$t/dd" "$locks"/* "$t/evidence"; : > "$t/calls"; mkdir -p docs/tap-matrix
  cp scripts/tap-matrix/cases.py scripts/tap-matrix/coverage.py; cp scripts/tap-matrix/cases.py scripts/tap-matrix/build_identity.py
  printf 'import os\ndef known_allowed(entry, scope): return False\nif __name__ == "__main__": open(os.environ["T"] + "/calls", "a").write("RECORD\\n")\n' > scripts/tap-matrix/record.py
  cp "$here/scope_rows.py" "$here/symptoms.py" "$here/release_xcode.py" "$here/ci_part.py" scripts/tap-matrix/
  mkdir -p .github/workflows; cp "$here/../../docs/tap-matrix/release-xcode.json" docs/tap-matrix/; cp "$here/../../.github/workflows/ios-release.yml" .github/workflows/
  printf 'echo "$*" >> "$T/calls"; echo "ROWS=$TAPMATRIX_SCOPE_ROWS" >> "$T/calls"\n[ "$*" = setup ] && { echo "$TAPMATRIX_WORK/products" > "$T/products"; [ -d "$TAPMATRIX_APP" ] && [ -f "$TAPMATRIX_XCTESTRUN" ] && case "$TAPMATRIX_APP $TAPMATRIX_XCTESTRUN" in "$TAPMATRIX_WORK/products/"*" $TAPMATRIX_WORK/products/"*) echo INTERNAL >> "$T/calls" ;; esac; }\n[ "${HANG_AT:-}" = "$*" ] && { hang & hang; }\n[ "${SWAP_AT:-}" = "$*" ] && swap "$SWAP"\n[ "$*" = teardown ] && { for p in $(cat "$T/hangs" 2>/dev/null); do ! kill -0 "$p" 2>/dev/null || echo "the Simulator was deleted while the step still ran" >> "$T/early"; done; sleep 1; echo TEARDOWN-DONE >> "$T/calls"; }\n[ "${WRONG_AT:-}" = "$*" ] && { echo "$2: x" > "$TAPMATRIX_EVIDENCE/STOPPED"; exit 86; }\n[ "${FAIL_AT:-}" != "$*" ]\n' > scripts/tap-matrix/sim_session.sh
  echo '{"groups":[{"id":"g","surface":"s","method":"testLast"}]}' > docs/tap-matrix/cases.json; echo '{"rows":[{"id":"R-IN"},{"id":"R-OUT"}]}' > docs/tap-matrix/intent-table.json; echo '{"rows":{}}' > docs/tap-matrix/known-failing.json
  echo '{"s":{"rows":["R-IN"],"surfaces":["s"],"approval":{"id":"T","text":"ok"}},"none":{"rows":["X-*"],"surfaces":["s"],"approval":{"id":"T","text":"ok"}}}' > docs/tap-matrix/scopes.json
  # Only paths and the time limit differ from the real files: never the Mac's own locks or DerivedData.
  python3 -I - "$t" "$here/toolchain.py" <<'PY'
import sys; t, tool = sys.argv[1:]
def put(src, dst, *subs):
    s = open(src).read()
    for a, b in subs: assert a in s, a; s = s.replace(a, b)
    open(dst, "w").write(s)
put("scripts/tap-matrix/run.sh", "scripts/tap-matrix/run.sh", ("hold_poll=5; hold_late=30", "hold_poll=0.2; hold_late=1"), ("/tmp/hearth-locks", t + "/locks"), ("/Volumes/xHome/Github/hearth-task-artifacts/tap-matrix/runs", t + "/evidence"), ("/Volumes/xHome/DevCache/tapmatrix-dd/$short", t + "/dd"), ("/Volumes/xHome/DevCache", t + "/cache"), ("--within 60", "--within 2"), ("minutes * 60", "minutes * 10"), ("$(seq 1 40)", "$(seq 1 6)"))
put(tool, "scripts/tap-matrix/toolchain.py", ("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/Info.plist", t + "/coresim.plist"),
    ('os.environ.get("DEVELOPER_DIR")', repr(t + "/X.app/Contents/Developer")))   # not the env: git and python3 are Xcode shims on a Mac
PY
  git add -A; git commit -qm full
}
full() { env T="$t" PATH="$bin:$PATH" "$@" bash scripts/tap-matrix/run.sh --no-record --keep ${SCOPE:+--scope "$SCOPE"}; }
# (No evidence root in its environment: that's an override, which a recorded run refuses before anything else.)
recorded() { env -u TAPMATRIX_EVIDENCE_ROOT T="$t" PATH="$bin:$PATH" "$@" bash scripts/tap-matrix/run.sh; }
expect() {   # expect <label> <command…>: a check on what the last run left
  local label="$1"; shift
  if "$@"; then [ -n "${VERBOSE:-}" ] && echo "ok   $label"; else [ -n "${VERBOSE:-}" ] && echo "FAIL $label"; fails=$((fails + 1)); fi
}
no_copy() { local w; w="$(sed -n 's/^TAPMATRIX-DIR //p' <<< "$out" | tail -1)"; [ -n "$w" ] && [ -d "$w" ] && [ ! -e "$w/products" ]; }   # what the last check's run left in its own folder, the last it names
called() { grep -qx -- "$1" "$t/calls"; }
not() { ! "$@"; }
voided() { [ -n "$(find "$t/evidence" -name VOID.txt)" ] && [ -z "$(find "$t/evidence" -name results.jsonl -not -path '*/local-*')" ] && [ ! -d "$t/dd" ] && ! called RECORD; }
toolchain_suite() {   # toolchain_suite <run.sh>: the number of failed checks
  local total=0   # a mutant's suite stops at its first failure (caught): each is a whole run
  caught() { [ -z "${VERBOSE:-}" ] && [ $((total + fails)) -gt 0 ] && cd "$here"; }
  full_setup "$1"; fails=0
  check "an unchanged toolchain: the run finishes and writes its record" 0 "toolchain: Xcode 27.0 Build version OLD, CoreSimulator 1" "RUN VOID" -- full
  expect "... it recorded" called RECORD
  expect "... the Simulator was given the app and the tests from the run's own folder on the internal disk" called INTERNAL
  expect "... that copy is gone afterwards, the build is kept (--keep)" bash -c '[ -s "$1/products" ] && [ ! -e "$(cat "$1/products")" ] && [ -d "$1/dd/Build/Products" ]' _ "$t"
  expect "... what it found is kept in a folder of its own, for a later split run to name" bash -c "grep -q '\"part\": \"local\"' '$t/evidence'/*/local-*/part.json"
  expect "the lock notes hold a time, not a literal \$(date)" bash -c "grep -Eq 'released [0-9:]{8}' '$t/build.who' && ! grep -q 'date +' '$t/build.who' '$locks'/*.who"
  total=$fails; fails=0; caught && return 1
  caught && return 1
  full_setup "$1"
  check "a run by another Xcode than the release's says at the start that it can't count" 0 "THIS RUN CAN'T COUNT FOR A RELEASE: built with Xcode OLD" - -- full
  full_setup "$1"
  check "... and a recorded one isn't started" 2 "a recorded run would be refused by the gate" - -- recorded
  expect "... nothing was built" not called BUILD
  expect "... and nothing recorded" not called RECORD
  caught && return 1
  full_setup "$1"
  check "a part whose build can't be fetched stops" 1 "run 77's build can't be used" - -- env -u TAPMATRIX_EVIDENCE_ROOT T="$t" PATH="$bin:$PATH" bash scripts/tap-matrix/run.sh --part 77:2
  expect "... and is no attempt: nothing was tapped" bash -c "[ -d '$t/evidence' ] && [ -z \"\$(find '$t/evidence' -name 'attempt-*')\" ]"
  check "a part without its number isn't started" 2 "the number of the Mac's part" - -- env -u TAPMATRIX_EVIDENCE_ROOT T="$t" PATH="$bin:$PATH" bash scripts/tap-matrix/run.sh --part 77
  caught && return 1
  # (Only on the real file: a whole run.) The stub record.py writes no file, so only how far it got is checked.
  [ -z "${VERBOSE:-}" ] || { full_setup "$1"; plists 27A266a 1; recorded > "$t/out" 2>&1; sed -n 's/^TAPMATRIX-DIR //p' "$t/out" >> "$made"
    expect "a recorded run by the release's Xcode is started, built and recorded" bash -c "grep -qx BUILD '$t/calls' && grep -qx RECORD '$t/calls' && ! grep -q \"CAN'T COUNT\" '$t/out'"; }
  full_setup "$1"
  check "a full run started with a scope list in its environment finishes" 0 "done (session" - -- full TAPMATRIX_SCOPE_ROWS=/tmp/x.json
  expect "... and taps everything: no list reaches the tests" bash -c "grep -qx 'ROWS=' '$t/calls' && ! grep -q 'ROWS=.' '$t/calls'"
  full_setup "$1"; SCOPE=s; check "a scoped run finishes" 0 "1 rows gated, 1 out of scope" - -- full
  expect "... with its own list" bash -c "grep -q 'ROWS=/tmp/tapmatrix-run-.*/scope-rows.json' '$t/calls'"
  full_setup "$1"; SCOPE=none; check "a scope that gates no row stops the run" 2 "names no row" - -- full; SCOPE=""
  expect "... before any Simulator" not called setup
  expect "... and the build's copy is gone, though no Simulator was ever made" no_copy
  full_setup "$1"; check "a copy that isn't the build stops the run" 1 "copy on the internal disk isn't the build" - -- full BADCOPY=1
  expect "... before any Simulator, and the copy is gone" bash -c '[ "$1" = 0 ] && ! grep -qx setup "$2"' _ "$(no_copy; echo $?)" "$t/calls"
  full_setup "$1"; check "a build with a link to a fixed path stops the run" 1 "has a link to a fixed path" - -- full LINKED=1
  expect "... before any Simulator, too" not called setup
  total=$((total + fails)); fails=0
  local at what
  for at in "build xcode" "build sim" "build gone" "method testSelfResolver xcode" "method testLast xcode" "method testLast sim"; do
    what="${at##* }"; full_setup "$1"; fails=0
    check "$what changed at '${at% *}': void, exit 4" 4 "RUN VOID" - -- full SWAP_AT="${at% *}" SWAP="$what"
    expect "... no record, results set aside, DerivedData deleted" voided
    # A run that had begun is still kept for a later split run to name, as void; one that stopped at its build never tapped.
    case "$at" in method*) expect "... and its kept findings say void" bash -c "grep -q '\"void\": true' '$t/evidence'/*/local-*/part.json" ;; esac
    # The next run of the commit, once Xcode is steady again: it would take the void run's results for its own.
    case "$at" in "method testLast xcode")
      check "... the next run doesn't start beside a void run's results" 2 "holds a void run's results. Keep them" "TEST BUILD" -- full
      expect "... which are still there" bash -c "[ -n \"\$(find '$t/evidence' -name VOID.txt)\" ] && [ -n \"\$(find '$t/evidence' -name results.void.jsonl -not -path '*/local-*')\" ]" ;;
    esac
    case "$at" in
      build*) expect "... and no Simulator was made" not called setup ;;
      *testSelfResolver*) expect "... and no later method ran" not called "method testLast"; expect "... torn down" called teardown ;;
      *) expect "... torn down" called teardown ;;
    esac
    total=$((total + fails)); fails=0; caught && return 1
  done
  full_setup "$1"; fails=0
  check "a build that failed because Xcode changed is void, not a build failure" 4 "RUN VOID" "build failed" -- full SWAP_AT=build SWAP=xcode BUILD_FAILS=1
  caught && return 1
  full_setup "$1"
  check "a build failure on the same toolchain is a build failure" 1 "build failed" "RUN VOID" -- full BUILD_FAILS=1
  caught && return 1
  full_setup "$1"
  check "a setup that failed because Xcode changed is void" 4 "RUN VOID" "setup failed" -- full SWAP_AT=setup SWAP=xcode FAIL_AT=setup
  caught && return 1
  full_setup "$1"; local began=$SECONDS
  check "a simctl that hangs stops the run, with what to do" 1 "didn't answer within 2 s.*runFirstLaunch" "TEST BUILD" -- full SIMCTL=hang
  expect "... within its limit" [ $((SECONDS - began)) -lt 15 ]
  expect "... before the build" not called BUILD
  caught && return 1
  full_setup "$1"
  check "a simctl that fails stops the run" 1 "simctl failed (exit 72)" "RUN VOID" -- full SIMCTL=fail
  expect "... before the build" not called BUILD
  caught && return 1
  local low
  for low in "/tmp 9 10" "$t/cache 29 30"; do
    full_setup "$1"; set -- "$1" $low
    check "too little free space ($2: $3 GB) stops the run, saying how much it needs" 1 "$2 has $3 GB free, this run needs $4 GB" "TEST BUILD" -- full LOW="$2" LOW_GB="$3"
    expect "... before the build" not called BUILD
    # (Only on the real file: a whole run each.)
    [ -z "${VERBOSE:-}" ] || { full_setup "$1"; check "exactly enough ($2: $4 GB) runs" 0 "done (session" "not started" -- full LOW="$2" LOW_GB="$4"; }
    caught && return 1
  done
  full_setup "$1"; rm -rf "$t/cache"
  check "the build disk not mounted stops the run" 1 "isn't there" "TEST BUILD" -- full
  caught && return 1
  full_setup "$1"; rm "$t/X.app/Contents/version.plist"
  check "an unreadable Xcode version stops the run" 1 "can't tell which Xcode" - -- full
  fails=$((total + fails)); cd "$here"; return $fails
}
# --- A stop ends the running step AND the script (2026-12-22: it ended only the outer script) ---
none_left() { local p; [ "$(cat "$t/hangs" 2>/dev/null | wc -l)" -ge 2 ] || return 1; for p in $(cat "$t/hangs"); do ! kill -0 "$p" 2>/dev/null || return 1; done; }
# A run's processes by their saved ids, never by a name: other lanes run this test and the matrix on the same Mac.
tree_of() { local c; echo "$1"; for c in $(pgrep -P "$1" 2>/dev/null); do tree_of "$c"; done; }
left_of() { local q; for q in $(cat "$t/pids" "$t/hangs" 2>/dev/null); do ! kill -0 "$q" 2>/dev/null || echo "$q"; done; }
tidy() { [ -z "$(git worktree list --porcelain | grep "worktree .*tapmatrix-src")" ] && [ -s "$t/pids" ] && [ -z "$(left_of)" ]; }
let_go() { grep -q "^free" "$locks/xcodebuild.who" && { [ "$1" = build ] || grep -q "^free" "$locks/sim-03.who"; }; }
stop_when_running() {   # stop_when_running <signal> <env…>: a whole run, sent the signal once its step hangs
  local sig="$1" p i; shift
  # (A script's background job ignores INT and can't take it back: perl gives it the terminal's own.)
  perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' env T="$t" PATH="$bin:$PATH" "$@" bash scripts/tap-matrix/run.sh --no-record --keep > "$t/out" 2>&1 & p=$!
  for i in $(seq 1 240); do [ "$(cat "$t/hangs" 2>/dev/null | wc -l)" -ge 2 ] && break; sleep 0.25; done
  tree_of "$p" > "$t/pids"; kill "-$sig" "$p"
  # At the first moment each lock is free, the step must be gone and the Simulator deleted.
  local l both="xcodebuild sim-03"; case " $* " in *" HANG_AT=build "*) both=xcodebuild ;; esac   # the build never holds the Simulator's
  for l in $both; do ( for i in $(seq 1 300); do lock_free "$locks/$l.lock" && break; sleep 0.05; done
    for i in $(cat "$t/hangs"); do ! kill -0 "$i" 2>/dev/null || echo "$l was free while the step still ran" >> "$t/early"; done
    ! grep -q "^setup$" "$t/calls" || grep -q "TEARDOWN-DONE" "$t/calls" || echo "$l was free before the Simulator was deleted" >> "$t/early" ) & done
  for i in $(seq 1 60); do kill -0 "$p" 2>/dev/null || break; sleep 0.25; done
  ! kill -0 "$p" 2>/dev/null || { echo "STILL RUNNING"; kill -KILL "$p"; }
  wait "$p"; echo "EXIT $?" >> "$t/out"; wait; cat "$t/out"
}
both_free() { lock_free "$locks/xcodebuild.lock" && lock_free "$locks/sim-03.lock"; }
stop_suite() {   # stop_suite <run.sh>: the number of failed checks
  local total=0 case where
  for case in "TERM|method testSelfEvidence|" "INT|method testSelfEvidence|" "TERM|method testSelfEvidence|1" "TERM|setup|" "TERM|build|" "limit|method testSelfEvidence|"; do
    [ -z "${STOP_CASE:-}" ] || [ "$case" = "$STOP_CASE" ] || continue
    IFS='|' read -r sig where deaf <<< "$case"; full_setup "$1"; real_lock; rm -f "$t/early" "$t/pids"; fails=0
    if [ "$sig" = limit ]; then
      check "at the time limit the step and the script end" 143 "limit: 1 minutes" "STILL RUNNING" -- full_limited HANG_AT="$where"
    else
      check "a $sig during '$where'${deaf:+ (deaf to TERM)}: stopped" 0 "nothing of this run is left running" "STILL RUNNING" -- stop_when_running "$sig" HANG_AT="$where" DEAF="$deaf"
    fi
    expect "... its processes are gone" none_left
    expect "... in order: the step gone, the Simulator deleted, then the locks free" [ ! -s "$t/early" ]
    [ -z "${VERBOSE:-}" ] || [ ! -s "$t/early" ] || sed 's/^/     /' "$t/early"   # which of them was early
    expect "... and both are free now" both_free
    expect "... no later step ran" not called "method testSelfLockJudge"
    expect "... no record" not called RECORD
    expect "... the fresh tree and the scripts are gone" tidy
    expect "... the locks' notes say free" let_go "$where"
    [ "$where" = build ] || expect "... torn down" called teardown
    for p in $(left_of); do kill -KILL "$p" 2>/dev/null; done
    total=$((total + fails)); [ -z "${VERBOSE:-}" ] && [ "$total" -gt 0 ] && break
  done
  fails=$total; cd "$here"; return $fails
}
full_limited() {   # its own cap, for a limit that does nothing
  # (Into a file: what a broken limit leaves running would hold a pipe open, and this test with it.)
  env T="$t" PATH="$bin:$PATH" "$@" bash scripts/tap-matrix/run.sh --no-record --keep --minutes 1 > "$t/out" 2>&1 & local p=$! i rc
  for i in $(seq 1 120); do
    [ -s "$t/pids" ] || [ "$(cat "$t/hangs" 2>/dev/null | wc -l)" -lt 2 ] || tree_of "$p" > "$t/pids"
    kill -0 "$p" 2>/dev/null || break; sleep 0.25
  done
  ! kill -0 "$p" 2>/dev/null || { echo "STILL RUNNING"; kill -KILL "$p"; }
  wait "$p"; rc=$?; cat "$t/out"; return $rc
}
# A killed step is waited for until it is gone (2026-12-22: under load the Simulator's deletion began before it was). Here
# the killed process stays 2 s, until its parent collects it. stop_pids is run.sh's own, only its 20 s of asking cut to 1.
waits_for_the_killed() {   # waits_for_the_killed <run.sh>
sed -n '/^stop_pids() {/,/^}/p' "$1" | sed 's/seq 1 40/seq 1 2/' > "$t/stop_pids"; grep -q "KILL" "$t/stop_pids" || return 1
  python3 -I - "$t/stop_pids" <<'PY'
import signal, subprocess, sys, time
step = subprocess.Popen(["bash", "-c", "trap '' TERM; echo up; while :; do sleep 0.2; done"], stdout=subprocess.PIPE)
step.stdout.readline()
stop = subprocess.Popen(["bash", "-c", '. "$1"; stop_pids "$2"', "_", sys.argv[1], str(step.pid)])
time.sleep(3.5)   # asked for 1 s, then killed: dead by now, but not collected
early = stop.poll() is not None
killed = step.wait(5) == -signal.SIGKILL
stop.wait(15)
sys.exit(0 if killed and not early else 1)
PY
}
waits_for_the_killed "$here/run.sh" || { echo "FAIL a killed step is waited for until it is gone"; exit 1; }
echo "ok   a killed step is waited for until it is gone"
sed 's/seq 1 100/seq 1 0/' "$here/run.sh" > "$t/no-wait.sh"; ! cmp -s "$here/run.sh" "$t/no-wait.sh" || { echo "FAIL the mutant changed nothing"; exit 1; }
! waits_for_the_killed "$t/no-wait.sh" || { echo "FAIL mutant not caught: a killed step isn't waited for"; exit 1; }
echo "ok   mutant caught: a killed step isn't waited for"
VERBOSE=1 stop_suite "$here/run.sh"; real=$?
[ "$real" = 0 ] || { echo "run tree: $real stop checks failed on the real run.sh"; exit 1; }
suite() { stop_suite "$1"; }   # each mutant answers to the one stop it breaks (each is a whole run)
STOP_CASE="TERM|method testSelfEvidence|"
mutant "a stop isn't passed to the nested run" 'kill -TERM "$child" 2>/dev/null'"'"' TERM INT' ':'"'"' TERM INT'
mutant "a stop leaves the running step" '[ -z "$child" ] || end_step "$child"' ':'
STOP_CASE="TERM|method testSelfEvidence|1"
mutant "the locks go with the step" '|| end_step "$child"' '|| stop_tree "$child"'
mutant "the locks go before the Simulator" '  finish || log "stopped: the clean-up failed"
  rm -f "$stopping"' '  rm -f "$stopping"; sleep 1; finish || log "stopped: the clean-up failed"'
mutant "a deaf step isn't killed" 'for p in $left; do kill -KILL "$p" 2>/dev/null || true; done' ':'
STOP_CASE="TERM|method testSelfEvidence|"
mutant "a stop doesn't tear down" '  finish || log "stopped: the clean-up failed"' ':'
STOP_CASE="limit|method testSelfEvidence|"
mutant "the time limit does nothing" 'sleep $((minutes * 60)); kill -TERM $$' 'sleep $((minutes * 60)); :'
# --- A second run beside the first (--side b): its own locks, and neither its end nor its stop touches the first run ---
side_suite() {   # side_suite <run.sh>: the number of failed checks
  local a b i notes; fails=0; full_setup "$1"; real_lock; mkdir -p "$t/dd/Build/Products/Debug-iphonesimulator/Hearth.app" "$t/evidence-b"
  second() { env T="$t" PATH="$bin:$PATH" TAPMATRIX_EVIDENCE_ROOT="$t/evidence-b" "$@"; }
  notes() { cat "$locks/xcodebuild.who" "$locks/sim-03.who"; }
  hung() { for i in $(seq 1 120); do [ "$(cat "$t/hangs" 2>/dev/null | wc -l)" -ge "$1" ] && return 0; sleep 0.25; done; return 1; }
  untouched() { [ "$(notes)" = "$notes" ] && kill -0 "$a" 2>/dev/null && ! lock_free "$locks/xcodebuild.lock" && ! lock_free "$locks/sim-03.lock"; }
  local with="--no-record --no-build --keep --minutes 4 --side b"
  env T="$t" PATH="$bin:$PATH" HANG_AT="method testSelfEvidence" bash scripts/tap-matrix/run.sh --no-record --keep > "$t/out" 2>&1 & a=$!
  hung 2; notes="$(notes)"; tree_of "$a" > "$t/pids"
  check "a second run beside a running one finishes" 0 "done (session" "stopped" -- second bash scripts/tap-matrix/run.sh $with --only testLast
  expect "... it had its own locks, and let them go" bash -c "grep -q '^free' '$locks/xcodebuild-b.who' && grep -q '^free' '$locks/sim-04.who'"
  expect "... what it found lies in its own folder" bash -c "[ -n \"\$(find '$t/evidence-b' -name results.jsonl)\" ]"
  expect "... and the first run goes on, its locks its own" untouched
  # (Started here, not through a function: the signal has to reach run.sh itself.)
  env T="$t" PATH="$bin:$PATH" TAPMATRIX_EVIDENCE_ROOT="$t/evidence-b" HANG_AT="method testSelfEvidence" bash scripts/tap-matrix/run.sh $with --only testLast > "$t/out-b" 2>&1 & b=$!
  hung 4; kill -TERM "$b"; wait "$b"; expect "a stop of the second run ends it" [ $? = 143 ]
  expect "... its locks are free" bash -c "grep -q '^free' '$locks/xcodebuild-b.who'"
  expect "... and the first run goes on, its locks its own (2)" untouched
  kill -TERM "$a"; wait "$a"; for i in $(cat "$t/hangs"); do kill -KILL "$i" 2>/dev/null; done
  sed -n 's/^TAPMATRIX-DIR //p' "$t/out" "$t/out-b" >> "$made"
  echo '{"groups":[{"id":"g","surface":"s","method":"testLast","alone":true}]}' > docs/tap-matrix/cases.json; git commit -qam gate
  check "a Gate isn't started beside another run" 2 "testLast runs with no other run beside it" REACHED-GUARD -- second bash scripts/tap-matrix/run.sh $with --only testLast
  check "... nor a near-key method" 2 "testNearX runs with no other run beside it" REACHED-GUARD -- second bash scripts/tap-matrix/run.sh $with --only testNearX
  check "... nor anything but practice" 2 "is practice" REACHED-GUARD -- second bash scripts/tap-matrix/run.sh --no-record --keep --side b --only testLast
  check "... nor without a folder of its own" 2 "is practice" REACHED-GUARD -- env -u TAPMATRIX_EVIDENCE_ROOT T="$t" PATH="$bin:$PATH" bash scripts/tap-matrix/run.sh $with --only testLast
  check "... and there is no third place" 2 "takes b" REACHED-GUARD -- second bash scripts/tap-matrix/run.sh --no-record --side c --only testLast
  cd "$here"; return $fails
}
VERBOSE=1 side_suite "$here/run.sh"; real=$?
[ "$real" = 0 ] || { echo "run tree: $real checks of the second place failed on the real run.sh"; exit 1; }
suite() { side_suite "$1"; }
mutant "the second run takes the first one's locks" '  build_lock=xcodebuild-b; sim_lock=sim-04' '  :'
mutant "a stop of the second run writes in the first one's notes" 'for who in "$build_lock" "$sim_lock"; do' 'for who in xcodebuild sim-03; do'
mutant "a near-key method beside another run" ' or m.startswith("testNear")' ''
# A step that can't be ended: run.sh's KILL does nothing here, as with a process the system can't end. It says so and ends as
# failed; the Simulator stays, and the locks stay taken until the step is gone.
stuck_suite() {   # stuck_suite <run.sh>: the number of failed checks
  local p rc i; fails=0
  sed 's/for p in \$left; do kill -KILL "\$p" 2>\/dev\/null || true; done/:/' "$1" > "$t/unkillable.sh"; ! cmp -s "$1" "$t/unkillable.sh" || return 99
  full_setup "$t/unkillable.sh"; real_lock
  env T="$t" PATH="$bin:$PATH" DEAF=1 HANG_AT="method testSelfEvidence" bash scripts/tap-matrix/run.sh --no-record --keep > "$t/out" 2>&1 & p=$!
  for i in $(seq 1 240); do [ "$(cat "$t/hangs" 2>/dev/null | wc -l)" -ge 2 ] && break; sleep 0.25; done
  kill -TERM "$p"; wait "$p"; rc=$?
  expect "a step that can't be ended: the run ends as failed" [ "$rc" = 1 ]
  expect "... and says so" grep -q "STOP FAILED: still there" "$t/out"
  expect "... never that nothing is left" not grep -q "nothing of this run is left running" "$t/out"
  expect "... the Simulator is left in place" not called teardown
  expect "... and the build's copy it may still read" bash -c '[ -d "$(cat "$1/products")" ]' _ "$t"
  expect "... no later step ran" not called "method testSelfLockJudge"
  sleep 1
  expect "... the build lock stays taken" not lock_free "$locks/xcodebuild.lock"
  expect "... the Simulator's too" not lock_free "$locks/sim-03.lock"
  expect "... and their notes say why" bash -c "grep -q 'be ended' '$locks/xcodebuild.who' && grep -q 'be ended' '$locks/sim-03.who'"
  for p in $(cat "$t/hangs"); do kill -KILL "$p" 2>/dev/null; done
  for i in $(seq 1 100); do both_free && let_go method && break; sleep 0.1; done
  expect "... once the step is gone both are free, and say so" bash -c "grep -q '^free' '$locks/xcodebuild.who' && grep -q '^free' '$locks/sim-03.who'"
  expect "... really free" both_free
  sed -n 's/^TAPMATRIX-DIR //p' "$t/out" >> "$made"; cd "$here"; return $fails
}
VERBOSE=1 stuck_suite "$here/run.sh"; real=$?
[ "$real" = 0 ] || { echo "run tree: $real checks of a step that can't be ended failed on the real run.sh"; exit 1; }
suite() { stuck_suite "$1"; }
mutant "the Simulator is deleted under a step that can't be ended" '|| stuck="$left"' '|| true'
mutant "the build's copy goes under a step that can't be ended" '[ -s "$stopping" ] || rm -rf "$work/products"' 'rm -rf "$work/products"'
mutant "the locks go though the step is still there" 'echo "$stuck" > "$stopping"' ':'
# A stop while it only waits for the lock: it leaves at once, and the lock stays with who has it.
STOP_CASE=""; full_setup "$here/run.sh"; real_lock; VERBOSE=1; fails=0
"$bin/lockf" -k "$locks/xcodebuild.lock" sleep 60 & holder=$!
env T="$t" PATH="$bin:$PATH" bash scripts/tap-matrix/run.sh --no-record --keep > "$t/out" 2>&1 & p=$!
for i in $(seq 1 80); do grep -q "waiting for the build lock" "$t/out" && break; sleep 0.25; done
sleep 1; kill -TERM "$p"; for i in $(seq 1 32); do kill -0 "$p" 2>/dev/null || break; sleep 0.25; done
expect "a stop while waiting for the lock ends it" not kill -0 "$p" 2>/dev/null
expect "... the lock is still the other's" not lock_free "$locks/xcodebuild.lock"
expect "... and nothing was built" not called BUILD
for q in $(tree_of "$p") $(tree_of "$holder"); do kill -KILL "$q" 2>/dev/null; done; wait 2>/dev/null
sed -n 's/^TAPMATRIX-DIR //p' "$t/out" >> "$made"; cd "$here"
[ "$fails" = 0 ] || { echo "run tree: the stop while waiting failed"; exit 1; }
stub_lock
# A tap that sent a command no case declares (stop_rule.py; main, 2026-12-24): the run stops by itself after that method.
wrong_suite() {   # wrong_suite <run.sh>: the number of failed checks
  full_setup "$1"; fails=0
  check "a command no case declares stops the run: exit 86, saying where" 86 "STOPPED after testSelfEvidence.*/STOPPED says which" - -- full WRONG_AT="method testSelfEvidence"
  expect "... the method before it ran" called "method testSelfResolver"
  expect "... no later method ran" not called "method testSelfLockJudge"
  expect "... torn down" called teardown
  expect "... the reasons are kept" bash -c "[ -n \"\$(find '$t/evidence' -name STOPPED)\" ]"
  : > "$t/calls"
  check "... and no run starts beside it" 2 "STOPPED: a tap sent a command no case declares. The reviewer first" "TEST BUILD" -- full
  expect "... nothing was tapped" not called setup
  full_setup "$1"
  check "a command that came after the last method: exit 86" 86 "STOPPED after the last method" - -- full WRONG_AT=late
  expect "... every method had run" called "method testLast"
  full_setup "$1"
  check "a stop stays 86 when Xcode changes with it" 86 "STOPPED after testLast" "RUN VOID" -- full WRONG_AT="method testLast" SWAP_AT="method testLast" SWAP=xcode
  full_setup "$1"; real_lock
  check "a method cut short after such a command: 86, not 143" 0 "STOPPED: testLast was cut short.*/STOPPED says which" - -- stop_when_running TERM HANG_AT="method testLast" WRONG_AT="cut testLast"
  expect "... it was judged after its step had ended and before the Simulator went" bash -c "[ \"\$(grep -v '^ROWS' '$t/calls' | tail -3 | tr '\\n' ' ')\" = 'cut testLast teardown TEARDOWN-DONE ' ]"
  expect "... that is its exit" grep -q "^EXIT 86$" "$t/out"
  stub_lock; : > "$t/calls"
  check "... and no run starts after it" 2 "STOPPED: a tap sent a command no case declares. The reviewer first" "TEST BUILD" -- full
  full_setup "$1"; real_lock
  check "a method cut short with a clean log may be tapped again" 0 "nothing of this run is left running" "STOPPED" -- stop_when_running TERM HANG_AT="method testLast"
  expect "... its exit stays 143" grep -q "^EXIT 143$" "$t/out"
  expect "... and nothing refuses the next run" bash -c "[ -z \"\$(find '$t/evidence' -name STOPPED)\" ]"
  stub_lock
  full_setup "$1"
  check "a method that only failed doesn't stop the run" 1 "done (session exit 1)" "STOPPED" -- full FAIL_AT="method testSelfEvidence"
  expect "... every later one ran" called "method testLast"
  cd "$here"; return $fails
}
VERBOSE=1 wrong_suite "$here/run.sh"; real=$?
[ "$real" = 0 ] || { echo "run tree: $real checks of an undeclared command failed on the real run.sh"; exit 1; }
suite() { wrong_suite "$1"; }
mutant "a run goes on after an undeclared command" 'if [ $method_rc = 86 ]; then' 'if false; then'
mutant "its exit says only that something failed" 'session_rc=86; log' 'log'
mutant "a run starts beside a stop" 'if [ -e "$evidence/STOPPED" ]; then' 'if false; then'
mutant "nobody looks after the last method" 'sim_session.sh late || {' 'sim_session.sh late; false && {'
mutant "a changed Xcode hides the stop" '[ $session_rc = 86 ] || same_toolchain "at the end"' 'same_toolchain "at the end"'
mutant "a method cut short is judged by nobody" 'if [ -n "${running:-}" ] && !' 'if false && !'
mutant "its stop is an ordinary one" 'end=86; log' 'log'
mutant "every failure stops the run" 'if [ $method_rc = 86 ]; then' 'if [ $method_rc != 0 ]; then'
# --hold: a planned break between two methods, and a stop that waits for the word to go on (main, 2026-12-25).
hold_setup() {   # hold_setup <run.sh>: the fake session also leaves what a real one does, and BREAK_AT asks for a break during that step
  full_setup "$1"; { echo 'touch "$TAPMATRIX_WORK/methods.jsonl"; echo "{}" >> "$TAPMATRIX_EVIDENCE/stub-log.jsonl"; [ "${BREAK_AT:-}" != "$*" ] || touch "$TAPMATRIX_EVIDENCE/PAUSE"; [ "${LEFT_AT:-}" != "$*" ] || echo "Simulator U-1 is LEFT"'
    cat scripts/tap-matrix/sim_session.sh; } > "$t/session"; cp "$t/session" scripts/tap-matrix/sim_session.sh; git commit -qam hold
  ev="$t/evidence/$(git rev-parse HEAD | cut -c1-10)"; mkdir -p "$ev"; rm -f "$t/out"
}
held() { env T="$t" PATH="$bin:$PATH" "$@" bash scripts/tap-matrix/run.sh --no-record --keep --hold > "$t/out" 2>&1 & p=$!; }
says() { local i; for i in $(seq 1 160); do grep -q -- "$1" "$t/out" 2>/dev/null && return 0; kill -0 "$p" 2>/dev/null || break; sleep 0.25; done; grep -q -- "$1" "$t/out"; }
ends() {   # ends <exit>: the run ends by itself, with that
  local i rc; for i in $(seq 1 160); do kill -0 "$p" 2>/dev/null || break; sleep 0.25; done
  ! kill -0 "$p" 2>/dev/null || { for i in $(tree_of "$p"); do kill -KILL "$i" 2>/dev/null; done; }
  wait "$p"; rc=$?; sed -n 's/^TAPMATRIX-DIR //p' "$t/out" >> "$made"; [ "$rc" = "$1" ]
}
waits_on() { sleep 1.5; kill -0 "$p" 2>/dev/null && not called "$1"; }   # it still waits, and that method hasn't run
steps() { grep -v '^ROWS\|^RECORD\|^BUILD\|^INTERNAL' "$t/calls" | tr '\n' ' '; }
noted() { grep -q "\"wait\": \"$1\", \"event\": \"began\", \"after\": \"$2\"" "$ev/waits.jsonl" && grep -q "\"wait\": \"$1\", \"event\": \"ended\", \"after\": \"$2\"" "$ev/waits.jsonl"; }
hold_suite() {   # hold_suite <run.sh>: the number of failed checks; HOLD_CASE: only that one
  local word="go on after testSelfEvidence (stop 1)" total=0 case; fails=0
  for case in stop left term break inbreak termbreak both off; do
    [ -z "${HOLD_CASE:-}" ] || [ "$case" = "$HOLD_CASE" ] || continue
    hold_setup "$1"
    case "$case" in
    stop)
      echo "$word" > "$ev/GO-ON"; held WRONG_AT="method testSelfEvidence"
      expect "a stop with --hold: the run waits" says "WAITING after the stop"
      expect "... a word written before the stop doesn't count" bash -c '[ -e "$1/stop-1/GO-ON.too-early" ] && [ ! -e "$1/GO-ON" ]' _ "$ev"
      expect "... no later method runs" waits_on "method testSelfLockJudge"
      expect "... the Simulator is gone first, then the log is read once more" bash -c 'case "$1" in *"method testSelfEvidence teardown TEARDOWN-DONE late ") ;; *) exit 1 ;; esac' _ "$(steps)"
      expect "... its evidence is kept apart" bash -c 'for f in STOPPED results.jsonl methods.jsonl stub-log.jsonl; do [ -e "$1/stop-1/$f" ] || exit 1; done' _ "$ev"
      echo "go on after testSelfResolver (stop 1)" > "$ev/GO-ON"
      expect "... another method's word is refused" says "was refused"
      expect "... and the run still waits" waits_on "method testSelfLockJudge"
      echo "$word" > "$ev/GO-ON"
      expect "... with the exact word it goes on to its end, and stays 86" ends 86
      expect "... on a new Simulator" [ "$(grep -cx setup "$t/calls") $(grep -cx stub "$t/calls") $(grep -cx teardown "$t/calls")" = "2 2 2" ]
      expect "... to the last method" called "method testLast"
      expect "... and no method ran twice" [ -z "$(grep '^method ' "$t/calls" | sort | uniq -d)" ]
      expect "... the stop is still there, and noted as a stop" bash -c '[ -s "$1/STOPPED" ] && ! grep -q "\"break\"" "$1/waits.jsonl"' _ "$ev"
      expect "... with its two times" noted stop testSelfEvidence ;;
    left)
      held WRONG_AT="method testSelfEvidence" LEFT_AT=teardown
      expect "a Simulator that can't be deleted: the stop ends the run, with 86" ends 86
      expect "... no new one is made beside it" [ "$(grep -cx setup "$t/calls")" = 1 ]
      expect "... and the evidence is kept" [ -s "$ev/stop-1/STOPPED" ] ;;
    term)
      held WRONG_AT="method testSelfEvidence"; says "WAITING after the stop"; kill -TERM "$p"
      expect "TERM while it waits after a stop ends it, with 86" ends 86
      expect "... and no later method ran" not called "method testSelfLockJudge" ;;
    break)
      held BREAK_AT="method testSelfEvidence"
      expect "a planned break: the next method waits" says "BREAK after testSelfEvidence"
      expect "... while PAUSE is there" waits_on "method testSelfLockJudge"
      rm "$ev/PAUSE"
      expect "... then the run goes on and is as good as without one" ends 0
      expect "... on the same Simulator, the log read before the next method" bash -c 'case "$1" in *"method testSelfEvidence late method testSelfLockJudge"*) ;; *) exit 1 ;; esac' _ "$(steps)"
      expect "... noted as a break, and nothing as a stop" bash -c '[ ! -e "$1/STOPPED" ] && ! grep -q "\"stop\"" "$1/waits.jsonl"' _ "$ev"
      expect "... with its two times" noted break testSelfEvidence ;;
    inbreak)
      held BREAK_AT="method testSelfEvidence" WRONG_AT=late; says "BREAK after testSelfEvidence"; rm -f "$ev/PAUSE"
      expect "a command that came in the break is a stop" says "WAITING after the stop"
      expect "... no later method runs" waits_on "method testSelfLockJudge"
      echo "$word" > "$ev/GO-ON"
      expect "... and the run ends with 86" ends 86 ;;
    termbreak)
      held BREAK_AT="method testSelfEvidence" WRONG_AT=late; says "BREAK after testSelfEvidence"; kill -TERM "$p"
      expect "a run ended in a break: what came in it is still read, and is a stop" ends 86
      expect "... noted, before the Simulator goes" bash -c '[ -s "$1/STOPPED" ] && case "$2" in *"method testSelfEvidence late teardown "*) ;; *) exit 1 ;; esac' _ "$ev" "$(steps)"
      hold_setup "$1"; held BREAK_AT="method testSelfEvidence"; says "BREAK after testSelfEvidence"; kill -TERM "$p"
      expect "... with nothing in it, the end is an ordinary one" ends 143 ;;
    both)
      held BREAK_AT="method testSelfEvidence" WRONG_AT="method testSelfEvidence"; says "WAITING after the stop"; rm -f "$ev/PAUSE"
      expect "the end of a break clears no stop" waits_on "method testSelfLockJudge"
      kill -TERM "$p"; expect "... it ends with 86" ends 86 ;;
    off)
      held() { env T="$t" PATH="$bin:$PATH" "$@" bash scripts/tap-matrix/run.sh --no-record --keep > "$t/out" 2>&1 & p=$!; }
      held BREAK_AT="method testSelfEvidence"
      expect "without --hold no file makes a run wait" ends 0
      held() { env T="$t" PATH="$bin:$PATH" "$@" bash scripts/tap-matrix/run.sh --no-record --keep --hold > "$t/out" 2>&1 & p=$!; } ;;
    esac
    total=$((total + fails)); fails=0; [ -z "${VERBOSE:-}" ] && [ "$total" -gt 0 ] && break
  done
  fails=$total; cd "$here"; return $fails
}
VERBOSE=1 hold_suite "$here/run.sh"; real=$?
[ "$real" = 0 ] || { echo "run tree: $real checks of the waiting failed on the real run.sh"; exit 1; }
suite() { hold_suite "$1"; }
HOLD_CASE=stop
mutant "any word will do" 'if [ "$(cat "$go")" = "$word" ]; then' 'if true; then'
mutant "a word from before the stop counts" '[ ! -e "$go" ] || mv "$go" "$kept/GO-ON.too-early"' ':'
mutant "it goes on with the old Simulator" 'session=1; start_session' 'session=1'
mutant "the run forgets the stop" 'session=1; start_session' 'session=1; session_rc=0; start_session'
mutant "a later method's exit hides the stop" '[ $method_rc = 0 ] || [ $session_rc = 86 ] || session_rc=1' 'session_rc=$method_rc'
mutant "what came late isn't read" '  bash scripts/tap-matrix/sim_session.sh late || true' '  true'
HOLD_CASE=left;    mutant "a new Simulator beside one that is left" '! grep -q "is LEFT" <<< "$gone" ||' 'true ||'
HOLD_CASE=term;    mutant "TERM in the wait looks like an ordinary end" '[ "${session_rc:-0}" != 86 ] && [ ! -s "$evidence/STOPPED" ] || end=86' ':'
HOLD_CASE=break;   mutant "PAUSE isn't looked at" '[ -e "$pause_file" ] || return 0' 'false || return 0'
HOLD_CASE=inbreak; mutant "nobody looks at what came in the break" 'sim_session.sh late || { resting=""; return 86; }' 'sim_session.sh late || true'
HOLD_CASE=termbreak; mutant "a run ended in a break leaves what came in it unread" 'if [ -n "${resting:-}" ] && !' 'if false && !'
HOLD_CASE=off;     mutant "a run waits without being asked to" '[ "$hold" = 1 ] && [ -e "$pause_file" ]' '[ -e "$pause_file" ]'
HOLD_CASE=""
VERBOSE=1 toolchain_suite "$here/run.sh"; real=$?
[ "$real" = 0 ] || { echo "run tree: $real toolchain checks failed on the real run.sh"; exit 1; }
suite() { toolchain_suite "$1"; }   # the mutants below answer to the toolchain checks
mutant "a recorded run by another Xcode starts" '[ "$record" = 0 ] || { log "a recorded run would be refused by the gate; not started (--no-record to try)"; exit 2; }' ':'
mutant "the release's Xcode not looked at" 'if [ -z "$part" ] && ! other=' 'if false && ! other='
mutant "a run's findings aren't kept" 'mkdir -p "$ledger"; keep_ledger; fi' 'ledger=""; fi'
mutant "a part that never started counts as an attempt" '|| rm -rf "$partdir"' '|| true'
mutant "no check after the build" 'same_toolchain "after the build"' 'true'
mutant "no check between methods" 'same_toolchain "before $m"' 'true'
mutant "no check at the end" 'same_toolchain "at the end"' 'true'
mutant "a failed setup not checked" 'same_toolchain "at the Simulator setup"; ' ''
mutant "a void run keeps its DerivedData" '  rm -rf "$dd"
  exit 4' '  exit 4'
mutant "a void run exits like a failure" 'exit 4' 'exit 1'
mutant "a run started beside a void run's results" 'then start again"; exit 2' 'then start again"'
mutant "a scope list from outside reaches a full run" 'TAPMATRIX_SCOPE_ROWS=""' ':'
mutant "the app read from the build's disk" 'app="$(find "$products/' 'app="$(find "$dd/Build/Products/'
mutant "the tests read from the build's disk" 'xctestrun="$(find "$products"' 'xctestrun="$(find "$dd/Build/Products"'
mutant "the copy of the build stays" '[ -s "$stopping" ] || rm -rf "$work/products"' ':'
mutant "the copy isn't compared with the build" '&& diff -rq "$dd/Build/Products" "$products" ' ''
mutant "a link to a fixed path isn't looked for" '[ -z "$(find "$products" -type l' '[ -z "$(false && find "$products" -type l'
mutant "the Mac's own disk not checked" 'enough_space /tmp 10 && ' ''
mutant "the build disk not checked" '&& enough_space /Volumes/xHome/DevCache 30 ' ''
mutant "a build disk that isn't mounted" '[ -d /Volumes/xHome/DevCache ] ||' 'true ||'
mutant "simctl not checked" 'toolchain.py simctl --within 60 ||' 'toolchain.py versions --within 60 ||'
mutant "the lock note's literal date" 'echo \"free (tap-matrix $short released \$(date +%H:%M:%S))\"' "echo 'free (tap-matrix \$short released \\\$(date +%H:%M:%S))'"
# Teardown (the real sim_session.sh) with a simctl that hangs: it names the Simulator and returns.
w="$t/w"; mkdir -p "$w" "$t/s"; echo UDID-1 > "$w/udid"; cp "$here/toolchain.py" "$t/s/"
sed 's/--within 60/--within 2/' "$here/sim_session.sh" > "$t/s/sim_session.sh"
VERBOSE=1; fails=0; began=$SECONDS
check "a teardown whose simctl hangs names the Simulator left" 0 "UDID-1 (tapmatrix-r1) is LEFT" - -- \
  env PATH="$bin:$PATH" T="$t" SIMCTL=hang TAPMATRIX_WORK="$w" TAPMATRIX_EVIDENCE="$t" TAPMATRIX_RUN=r1 bash "$t/s/sim_session.sh" teardown
expect "... within its limit" [ $((SECONDS - began)) -lt 15 ]
[ "$fails" = 0 ] || { echo "run tree: the teardown check failed"; exit 1; }
# A stop between simctl create and the saved id: teardown finds the Simulator by this run's exact name, and only that.
teardown() { env PATH="$bin:$PATH" T="$t" SIMCTL=devices TAPMATRIX_WORK="$w" TAPMATRIX_EVIDENCE="$t" TAPMATRIX_RUN=r1 bash "${1:-$here/sim_session.sh}" teardown; }
others='B tapmatrix-r11
C tapmatrix-r2
D xtapmatrix-r1
E iPhone'
devices_are() { [ "$(cat "$t/devices")" = "$1" ]; }
printf 'A tapmatrix-r1\n%s\n' "$others" > "$t/devices"; rm -f "$w"/*; : > "$w/creating"; teardown > /dev/null
expect "a Simulator whose id was never saved is deleted by its exact name; others stay" devices_are "$others"
printf 'A tapmatrix-r1\n%s\n' "$others" > "$t/devices"; rm -f "$w"/*; echo A > "$w/udid"; : > "$w/creating"; teardown > /dev/null
expect "... and by its saved id" devices_are "$others"
printf 'A tapmatrix-r1\n%s\n' "$others" > "$t/devices"; rm -f "$w"/*; before="$(cat "$t/devices")"; teardown > /dev/null
expect "... and none is looked for when none was made" devices_are "$before"
sed 's/d.get("name") == sys.argv\[1\]/str(d.get("name")).startswith(sys.argv[1])/' "$here/sim_session.sh" > "$t/s/wide.sh"; cp "$here/toolchain.py" "$t/s/"
printf 'A tapmatrix-r1\n%s\n' "$others" > "$t/devices"; rm -f "$w"/*; : > "$w/creating"; teardown "$t/s/wide.sh" > /dev/null
if devices_are "$others"; then echo "FAIL mutant NOT caught: a name that only begins like it"; exit 1; else echo "ok   mutant caught: a name that only begins like it"; fi
[ "$fails" = 0 ] || { echo "run tree: the teardown by name failed"; exit 1; }
echo "run tree: all tests passed"
