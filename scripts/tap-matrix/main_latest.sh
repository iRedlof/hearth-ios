#!/bin/bash
# Refuses (exit 1) unless <sha> is the latest commit of main on GitHub (ios-release.yml).
# Usage: GH_TOKEN=… GITHUB_REPOSITORY=owner/name main_latest.sh <40-hex sha>
# The checkout keeps no credentials, so this asks the API; no answer, or an odd one, is a refusal.
set -euo pipefail
sha="${1:-}"; hex='^[0-9a-f]{40}$'
[[ "$sha" =~ $hex ]] || { echo "::error::main_latest.sh: not a full commit id: '$sha'"; exit 1; }
url="${GITHUB_API_URL:-https://api.github.com}/repos/${GITHUB_REPOSITORY:?}/commits/heads/main"
# The token goes in on stdin, never on the command line.
latest="$(printf 'Authorization: Bearer %s\n' "${GH_TOKEN:?}" \
  | curl -fsS --max-time 30 --retry 3 -H @- -H 'Accept: application/vnd.github.sha' "$url")" \
  || { echo "::error::Couldn't read main's latest commit from GitHub, so this release is refused."; exit 1; }
[[ "$latest" =~ $hex ]] || { echo "::error::GitHub's answer for main isn't a commit id, so this release is refused."; exit 1; }
if [ "$latest" != "$sha" ]; then
  echo "::error::This run is for ${sha:0:12}, but main's latest commit is ${latest:0:12}. Start a new release run on main."
  exit 1
fi
echo "${sha:0:12} is main's latest commit."
