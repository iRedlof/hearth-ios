#!/usr/bin/env bash
#
# The Hearth Brain promotion gate, and the only way production's add-on version moves.
#
#   scripts/brain-promote.sh <x.y.z>   Promote production (ha/hearth_brain/config.yaml) to <x.y.z>
#                                      and commit `chore(brain): promote <x.y.z> to production`.
#   scripts/brain-promote.sh --check   The CI job promotion-gate: production's current version must
#                                      be allowed. It changes nothing.
#
# A version is allowed when ha/releases/<x.y.z>.json is a pass record of the sandbox's live E2E
# (scripts/brain-e2e.sh --write-record; the format is in ha/releases/README.md) and the record's
# imageDigest equals GHCR's digest for that tag of production's `image:`. So production can't move
# to a version that never passed on the sandbox, or whose image was replaced after it passed, and
# hand-editing config.yaml only makes CI fail. The one exception is PRE_GATE_VERSION, the version
# production ran before this gate existed: it is allowed without a record and is never a target.
#
# Every failure is fail-closed: a missing or unreadable record, a check that is not "passed", or a
# GHCR that can't be read all refuse. Needs bash, git, curl and jq.
set -euo pipefail

PRE_GATE_VERSION="0.2.15"
REGISTRY="ghcr.io"
ARCH="amd64"
VERSION_RE='^[0-9]+\.[0-9]+\.[0-9]+$'
DIGEST_RE='^sha256:[0-9a-f]{64}$'
RUN_AT_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})$'
MANIFEST_TYPES="application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.docker.distribution.manifest.v2+json"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PRODUCTION_REL="ha/hearth_brain/config.yaml"
PRODUCTION="$ROOT/$PRODUCTION_REL"
SANDBOX_REL="ha/hearth_brain_sandbox/config.yaml"
RELEASES_REL="ha/releases"

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

usage() {
    echo "usage: scripts/brain-promote.sh <x.y.z> | --check" >&2
    exit 2
}

# The `version: "x.y.z"` line of an add-on config.yaml.
config_version() {
    sed -n 's/^version: "\(.*\)"$/\1/p' "$1"
}

# The `image: "..."` line of an add-on config.yaml.
config_image() {
    sed -n 's/^image: "\(.*\)"$/\1/p' "$1"
}

# A pass record vouches for the image the sandbox ran, so production must pull the same one.
check_same_image() {
    local production sandbox
    production=$(config_image "$PRODUCTION")
    sandbox=$(config_image "$ROOT/$SANDBOX_REL")
    [ -n "$production" ] || fail "$PRODUCTION_REL has no image"
    [ "$production" = "$sandbox" ] ||
        fail "$PRODUCTION_REL image \"$production\" is not the sandbox's image \"$sandbox\" ($SANDBOX_REL); refusing"
}

# Production's image repository, `ghcr.io/<owner>/<name>` with {arch} filled in.
production_repository() {
    local image
    image=$(config_image "$PRODUCTION")
    image="${image//\{arch\}/$ARCH}"
    [[ "$image" == "$REGISTRY/"* ]] || fail "$PRODUCTION_REL: image \"$image\" is not on $REGISTRY"
    echo "${image#"$REGISTRY/"}"
}

# GHCR's manifest digest for <repository>:<tag>, read anonymously (the package is public, as the
# Supervisor pulls it without credentials). Transient failures are retried; any other error refuses.
registry_digest() {
    local repository="$1" tag="$2" token headers digest
    token=$(curl -fsS --max-time 30 --retry 3 --retry-connrefused "https://$REGISTRY/token?scope=repository:$repository:pull" | jq -er '.token') ||
        fail "could not get a GHCR pull token for $repository; refusing"
    headers=$(curl -fsSI --max-time 30 --retry 3 --retry-connrefused -H "Authorization: Bearer $token" -H "Accept: $MANIFEST_TYPES" \
        "https://$REGISTRY/v2/$repository/manifests/$tag") ||
        fail "GHCR has no readable $REGISTRY/$repository:$tag (not published, or GHCR unreachable); refusing"
    digest=$(tr -d '\r' <<<"$headers" | awk -F': ' 'tolower($1) == "docker-content-digest" { print $2 }' | tail -n 1)
    [[ "$digest" =~ $DIGEST_RE ]] || fail "GHCR gave no digest for $REGISTRY/$repository:$tag; refusing"
    echo "$digest"
}

# Refuses unless ha/releases/<version>.json is a complete pass record whose digest GHCR serves.
check_record() {
    local version="$1" record_rel="$RELEASES_REL/$1.json" record problem recorded published repository
    record="$ROOT/$record_rel"
    [ -f "$record" ] || fail "$version has no pass record ($record_rel): run scripts/brain-e2e.sh --write-record against the sandbox first"
    jq -e 'type == "object"' "$record" >/dev/null 2>&1 || fail "$record_rel is not a JSON object"

    problem=$(jq -r --arg v "$version" --arg digest "$DIGEST_RE" --arg runAt "$RUN_AT_RE" '
        if .version != $v then "version is \(.version | tojson), not \($v | tojson)"
        elif .sandboxE2E != "passed" then "sandboxE2E is \(.sandboxE2E | tojson), not \"passed\""
        elif (.imageDigest | type) != "string" or (.imageDigest | test($digest) | not) then "imageDigest is not sha256:<64 hex>"
        elif (.runAt | type) != "string" or (.runAt | test($runAt) | not) then "runAt is not an ISO 8601 time"
        elif .runner != "brain-e2e.sh" then "runner is \(.runner | tojson), not \"brain-e2e.sh\""
        elif (.checks | type) != "array" or (.checks | length) == 0 then "checks is not a non-empty list"
        elif any(.checks[]; (type != "object") or ((.name | type) != "string") or (.name == "") or (.result != "passed"))
            then "checks has an entry that is unnamed or not \"passed\""
        else empty end' "$record")
    [ -z "$problem" ] || fail "$record_rel does not show a sandbox pass: $problem"

    recorded=$(jq -r '.imageDigest' "$record")
    repository=$(production_repository)
    published=$(registry_digest "$repository" "$version")
    [ "$recorded" = "$published" ] ||
        fail "$record_rel records image digest $recorded, but GHCR serves $published for $REGISTRY/$repository:$version; the image changed after the sandbox run"
}

check_gate() {
    local version
    version=$(config_version "$PRODUCTION")
    [[ "$version" =~ $VERSION_RE ]] || fail "$PRODUCTION_REL has no x.y.z version (found \"$version\")"
    check_same_image
    if [ "$version" = "$PRE_GATE_VERSION" ]; then
        echo "Production is $version, the version from before the promotion gate: no pass record needed."
        return
    fi
    check_record "$version"
    echo "Production $version has a sandbox pass record whose image digest GHCR serves."
}

promote() {
    local version="$1" current branch newest
    cd "$ROOT"
    current=$(config_version "$PRODUCTION")
    [[ "$current" =~ $VERSION_RE ]] || fail "$PRODUCTION_REL has no x.y.z version (found \"$current\")"
    newest=$(printf '%s\n%s\n' "$current" "$version" | sort -V | tail -n 1)
    [ "$version" != "$current" ] && [ "$newest" = "$version" ] ||
        fail "production is $current; promote only to a newer version, not $version"

    branch=$(git symbolic-ref --quiet --short HEAD) || fail "HEAD is detached; promote on a branch and open a PR"
    [ "$branch" != "main" ] || fail "on main; promote on a branch and open a PR"
    git diff --quiet HEAD -- "$PRODUCTION_REL" || fail "$PRODUCTION_REL has uncommitted changes; commit or discard them first"
    check_same_image

    # The promote commit sits on top of the committed record it relied on, so the PR's gate checks
    # exactly that record.
    local record_rel="$RELEASES_REL/$version.json"
    if [ -e "$record_rel" ]; then
        git cat-file -e "HEAD:$record_rel" 2>/dev/null ||
            fail "$record_rel is not committed; commit the pass record first, then promote"
        git diff --quiet HEAD -- "$record_rel" ||
            fail "$record_rel has uncommitted changes; the committed record is the one promoted"
    fi

    check_record "$version"

    sed -i.bak "s/^version: \"$current\"\$/version: \"$version\"/" "$PRODUCTION"
    rm -f "$PRODUCTION.bak"
    [ "$(config_version "$PRODUCTION")" = "$version" ] &&
        [ "$(git diff --numstat -- "$PRODUCTION_REL")" = "$(printf '1\t1\t%s' "$PRODUCTION_REL")" ] || {
        git checkout -- "$PRODUCTION_REL"
        fail "could not change only the version line of $PRODUCTION_REL; left it unchanged"
    }

    git commit --quiet --only -m "chore(brain): promote $version to production" -- "$PRODUCTION_REL"
    echo "Promoted production to $version ($(git rev-parse --short HEAD)). Push the branch and open a PR."
}

[ "$#" -eq 1 ] || usage
case "$1" in
    --check) check_gate ;;
    -*) usage ;;
    *)
        [[ "$1" =~ $VERSION_RE ]] || fail "the version must be x.y.z (got \"$1\")"
        promote "$1"
        ;;
esac
