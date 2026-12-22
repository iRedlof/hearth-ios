#!/bin/bash
# main_latest.sh's own tests, with a stand-in for curl (no network), and that ios-release.yml runs it
# in both jobs before anything else that matters.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
a="$(printf 'a%.0s' $(seq 1 40))"; b="$(printf 'b%.0s' $(seq 1 40))"
cat > "$t/curl" <<'S'
#!/bin/bash
cat > "$FAKE/stdin"; printf '%s\n' "$*" > "$FAKE/args"; printf '%s' "$(cat "$FAKE/answer")"; exit "$(cat "$FAKE/rc")"
S
chmod +x "$t/curl"
# try <want rc> <sha> <curl's answer> <curl's rc> <name> <words it must say>
try() {
  printf '%s' "$3" > "$t/answer"; echo "$4" > "$t/rc"; rc=0
  FAKE="$t" PATH="$t:$PATH" GH_TOKEN=made-up GITHUB_REPOSITORY=o/r bash "$here/main_latest.sh" "$2" > "$t/out" 2>&1 || rc=$?
  [ "$rc" = "$1" ] && grep -q -- "$6" "$t/out" && echo "ok   $5" || { echo "FAIL $5 (rc $rc)"; cat "$t/out"; exit 1; }
}
try 0 "$a" "$a" 0 "main's latest commit runs" "is main's latest commit"
grep -q "/repos/o/r/commits/heads/main" "$t/args" && ! grep -q made-up "$t/args" && grep -q "Bearer made-up" "$t/stdin" \
  && echo "ok   it asks for main, and the token is not on the command line" || { echo "FAIL the request"; exit 1; }
try 1 "$a" "$b" 0 "an older commit, or a branch's, is refused" "main's latest commit is bbbbbbbbbbbb"
try 1 "$a" "" 22 "no answer from GitHub is a refusal" "Couldn't read main's latest commit"
try 1 "$a" '{"message":"x"}' 0 "an answer that isn't a commit id is a refusal" "isn't a commit id"
try 1 "abc123" "$a" 0 "a short commit id is refused" "not a full commit id"
python3 -I - "$here/../../.github/workflows/ios-release.yml" <<'P'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
jobs = dict(re.findall(r"(?ms)^  (test|release):\n(.*?)(?=^  \w+:\n|\Z)", text))
call = 'bash scripts/tap-matrix/main_latest.sh "$GITHUB_SHA"'
for name, later in (("test", "check_record.py"), ("release", "secrets.")):
    body = jobs[name]
    assert body.count(call) == 1 and body.index(call) < body.index(later), f"{name}: the check is missing or late"
P
echo "ok   ios-release.yml checks it first in both jobs"
echo "main latest: all tests passed"
