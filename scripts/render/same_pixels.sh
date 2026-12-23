#!/bin/bash
# Compares two folders of render shots pixel for pixel: every PNG of one must be in the other, the same
# size, with no pixel different. For a change that must not be seen (QA-177's touch areas).
#   scripts/render/same_pixels.sh <before> <after> [name prefix]
set -euo pipefail
[ $# -ge 2 ] || { echo "usage: same_pixels.sh <before> <after> [name prefix]"; exit 2; }
before="$1"; after="$2"; prefix="${3:-}"
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
names() { (cd "$1" && find . -maxdepth 1 -name "${prefix}*.png" | sort); }
names "$before" > "$t/before.txt"; names "$after" > "$t/after.txt"
[ -s "$t/before.txt" ] || { echo "FAIL: no ${prefix}*.png in $before: nothing was compared"; exit 1; }
diff "$t/before.txt" "$t/after.txt" || { echo "FAIL: the two folders don't hold the same shots"; exit 1; }
different=0; total=0
while IFS= read -r name; do
  total=$((total + 1))
  # Decoded to bitmaps, so a PNG's own metadata never counts.
  sips -s format bmp "$before/$name" --out "$t/a.bmp" > /dev/null
  sips -s format bmp "$after/$name" --out "$t/b.bmp" > /dev/null
  cmp -s "$t/a.bmp" "$t/b.bmp" || { echo "DIFFERENT: $name"; different=$((different + 1)); }
done < "$t/before.txt"
echo "$total shots compared, $different different"
[ "$different" -eq 0 ]
