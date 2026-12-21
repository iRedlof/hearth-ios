#!/bin/bash
# The scope's pins and approval binding (re-review C-1 of a97d9d2f): they hold in a fresh SHALLOW
# clone with hostile diff/abbrev config (they depend on content only), and a changed pinned file
# or a changed definition fails. Runs on the committed HEAD.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; repo="$(cd "$here/../.." && pwd)"
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
git clone -q --depth 1 --no-local "file://$repo" "$t/c" 2>/dev/null || git clone -q --depth 1 "file://$repo" "$t/c"
cd "$t/c"
git config core.abbrev 5; git config diff.noprefix true; git config diff.mnemonicPrefix true; git config color.ui always
python3 -I scripts/tap-matrix/scope_pins.py --check > "$t/out.txt" 2>&1 \
  && echo "ok   C-1: the pins and the approval's binding hold in a fresh shallow clone with other diff config" \
  || { echo "FAIL C-1: pins fail in a fresh shallow clone"; cat "$t/out.txt"; exit 1; }
f="$(python3 -I -c 'import json; print(sorted(json.load(open("docs/tap-matrix/scopes.json"))["cp-surfaces"]["pinned"])[0])')"
echo "// later" >> "$f"; git -c user.email=t@e -c user.name=t commit -qam "edit a pinned file"
if python3 -I scripts/tap-matrix/scope_pins.py --check > "$t/out.txt" 2>&1; then echo "FAIL a changed pinned file passed"; exit 1; fi
grep -q "pinned file $f changed" "$t/out.txt" && echo "ok   a changed pinned file fails (for its own reason)" || { cat "$t/out.txt"; exit 1; }
git reset -q --hard HEAD~1
python3 -I - <<'PY'
import json; p = "docs/tap-matrix/scopes.json"; d = json.load(open(p)); d["cp-surfaces"]["paths"].append("Hearth/*")
open(p, "w").write(json.dumps(d, indent=1, ensure_ascii=False) + "\n")
PY
if python3 -I scripts/tap-matrix/scope_pins.py --check > "$t/out.txt" 2>&1; then echo "FAIL a widened scope passed under the old approval"; exit 1; fi
grep -q "isn't the one its approval was given for" "$t/out.txt" && echo "ok   a widened scope invalidates its approval (for its own reason)" || { cat "$t/out.txt"; exit 1; }
if ! python3 -I - <<'PY'
import sys; sys.path.insert(0, "scripts/tap-matrix"); import scope_pins
try:
    scope_pins.pin(".", "HEAD", "scripts/tap-matrix")
except ValueError:
    sys.exit(0)
sys.exit(1)
PY
then echo "FAIL a pin of a directory (one '040000 tree' line) was accepted"; exit 1; fi
echo "ok   a pin of something that isn't one file (a directory) is refused"
echo "scope pins: all tests passed"
