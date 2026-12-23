#!/bin/bash
# The build a split run made on GitHub (tap-matrix-sim.yml), for the Mac's part of it:
#
#   scripts/tap-matrix/fetch_ci_build.sh <run id> <commit> <out dir> <products dir> <kept dir>
#
# The first call downloads it and keeps it in <kept dir> once every check has passed; later calls take it from there, so a network
# fault in the night stops no part. Every check on the files is made each time, on the kept ones too.
# Writes <out>/plan.json, build.json, toolchain.txt (what built it), run-toolchain.txt (what GitHub runs it with) and puts the products in <products dir>. Refuses unless the run is
# this workflow's at exactly <commit>, the tar has the digest the build job wrote down, the products have the hashes in
# build.json (ci_part.py products), the plan has a Mac part, the release's Xcode built them, and this Mac runs
# them with the same Xcode as GitHub does.
set -euo pipefail
run="$1"; sha="$2"; out="$3"; dd="$4"; kept="$5"; from="$kept"; new=""
here="$(cd "$(dirname "$0")" && pwd)"
no() { echo "fetch_ci_build: $1"; exit 1; }
if [ ! -d "$kept" ]; then
slug="$(gh repo view --json nameWithOwner --jq .nameWithOwner)"
[ "$(gh api "repos/$slug/actions/runs/$run" --jq '.path + " " + .head_sha')" = ".github/workflows/tap-matrix-sim.yml $sha" ] \
  || no "run $run isn't tap-matrix-sim.yml's at $sha"
mkdir -p "$(dirname "$kept")"; new="$(mktemp -d "$kept.new-XXXXXX")"; from="$new"; mkdir "$new/said" "$new/tar"
# The plan and the build are made once, and kept when shards are run again: their names carry their own attempt.
names="$(gh api --paginate "repos/$slug/actions/runs/$run/artifacts" --jq '.artifacts[] | select(.expired | not) | .name')"
latest() { printf '%s\n' "$names" | grep -E "^tapmatrix-$1-a[0-9]+$" | sort -V | tail -1; }
for what in plan identity products; do
  name="$(latest "$what" || true)"; [ -n "$name" ] || no "run $run has no $what (not built yet, or expired)"
  dest="$new/said"; [ "$what" != products ] || dest="$new/tar"
  gh run download "$run" --repo "$slug" --name "$name" --dir "$dest" || no "$name can't be downloaded"
done
fi
mkdir -p "$out"; cp -R "$from/said/." "$out/"; rm -rf "$dd"; mkdir -p "$dd"
[ "$(shasum -a 256 "$from/tar/products.tar" | cut -d' ' -f1)" = "$(cat "$out/products.sha256")" ] || no "the products aren't the build job's tar"
tar -C "$dd" -xf "$from/tar/products.tar"
[ "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["sha"])' "$out/plan.json")" = "$sha" ] || no "the plan is for another commit"
python3 -I "$here/ci_part.py" methods --plan "$out/plan.json" --part mac-1 >/dev/null || no "the plan has no Mac part"
python3 -I "$here/ci_part.py" products --plan "$out/plan.json" --build "$out/build.json" --dd "$dd" || no "the products aren't the build's"
python3 -I "$here/release_xcode.py" --built-by "$(cat "$out/toolchain.txt")" || no "the matrix must test what the release's Xcode builds"
mine="$(python3 -I "$here/toolchain.py" versions)"; theirs="$(cat "$out/run-toolchain.txt")"
[ "${mine%%, CoreSimulator*}" = "${theirs%%, CoreSimulator*}" ] || no "GitHub runs it with ${theirs%%, CoreSimulator*}, this Mac has ${mine%%, CoreSimulator*}"
[ -z "$new" ] || mv "$new" "$kept"
echo "fetch_ci_build: run $run$([ -n "$new" ] || echo " (kept here)"), built by $(cat "$out/toolchain.txt"), for $sha"
