#!/usr/bin/env bash
#
# The Hearth Brain promotion gate, and the only way production's add-on version moves.
#
#   scripts/brain-promote.sh <x.y.z>   Promote production (ha/hearth_brain/config.yaml) to <x.y.z>
#                                      and commit `chore(brain): promote <x.y.z> to production`.
#   scripts/brain-promote.sh --check   The CI job promotion-gate: production's current version must
#                                      be allowed. It changes nothing.
#   scripts/brain-promote.sh --sandbox-published
#                                      GHCR serves the sandbox config.yaml version's tag (ha/deploy.sh
#                                      runs it, so a deploy can't start before the publish job ends).
#   scripts/brain-promote.sh --guard-version <base>
#                                      The brain workflow on pull requests: when the branch changes
#                                      what goes into the brain image since <base> (IMAGE_PATHS:
#                                      brain and HearthCore sources, the add-on image files),
#                                      GHCR must NOT have the sandbox version's tag yet. The publish
#                                      job pushes only an absent tag, so code merged under a
#                                      published version would never be built (2026-12-11: 0.3.2 was
#                                      published from #146 and #147's brain half never shipped).
#                                      Bump the version (BrainVersion and the sandbox config.yaml).
#
# A version is allowed when ha/releases/<x.y.z>.json is a pass record of the sandbox's live E2E
# (scripts/brain-e2e.sh --write-record; the format is in ha/releases/README.md) listing exactly
# that script's CHECKS, in order, all passed (or a record of a trial in two parts, check_two_part_record), and the record's imageDigest equals GHCR's digest for
# that tag of production's `image:`. So production can't move
# to a version that never passed on the sandbox, or whose image was replaced after it passed, and
# hand-editing config.yaml only makes CI fail. The one exception is PRE_GATE_VERSION, the version
# production ran before this gate existed: it is allowed without a record and is never a target.
#
# Every failure is fail-closed: a missing or unreadable record, a check that is not "passed", or a
# GHCR that can't be read all refuse. Needs bash, git, curl and jq.
set -euo pipefail

PRE_GATE_VERSION="0.2.16"
REGISTRY="ghcr.io"
ARCH="amd64"
VERSION_RE='^[0-9]+\.[0-9]+\.[0-9]+$'
DIGEST_RE='^sha256:[0-9a-f]{64}$'
RUN_AT_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:[0-9]{2})$'
COMMIT_RE='^[0-9a-f]{40}$'
# A two-part record's times are UTC, as the script writes them: the joins to the millisecond (to the second in
# records from before QA-419), the ends to the second.
JOIN_AT_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{3})?Z$'
PART_AT_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'
# As in scripts/brain-e2e/lib/parts.sh (ha/tests/test_brain_promote.py compares them).
PART_GAP_SECONDS=1920
PART_SPAN_SECONDS=86400
MANIFEST_TYPES="application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.docker.distribution.manifest.v2+json"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PRODUCTION_REL="ha/hearth_brain/config.yaml"
PRODUCTION="$ROOT/$PRODUCTION_REL"
SANDBOX_REL="ha/hearth_brain_sandbox/config.yaml"
E2E_REL="scripts/brain-e2e.sh"
CHECK_NAME_RE='^[a-z0-9]+(-[a-z0-9]+)*$'
RELEASES_REL="ha/releases"

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

usage() {
    echo "usage: scripts/brain-promote.sh <x.y.z> | --check | --sandbox-published | --guard-version <base>" >&2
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

# The live E2E's check names, one per line in run order: the `name` of each `name:function` in
# scripts/brain-e2e.sh's `readonly CHECKS="..."`, which must agree with its CHECK_COUNT. Read from
# the script, never copied, so a record can't pass with an older or shorter list. Fails closed.
e2e_check_names() { # e2e_check_names [PART_A_ or PART_B_]: the full run's list, or a part's
    local script="$ROOT/$E2E_REL" names count expected name prefix="${1:-}"
    [ -f "$script" ] || fail "$E2E_REL is missing: the gate reads the E2E's check list from it"
    names=$(awk -v start="readonly ${prefix}CHECKS=\"" '
        index($0, start) == 1 { on = 1; $0 = substr($0, length(start) + 1) }
        on { done = sub(/".*$/, ""); print; if (done) exit }' "$script" |
        tr -s '[:blank:]' '\n' | sed -e '/^$/d' -e 's/:.*$//')
    [ -n "$names" ] || fail "$E2E_REL has no readable ${prefix}CHECKS list; refusing"
    while IFS= read -r name; do
        [[ "$name" =~ $CHECK_NAME_RE ]] || fail "$E2E_REL ${prefix}CHECKS has an unreadable name \"$name\"; refusing"
    done <<<"$names"
    count=$(wc -l <<<"$names" | tr -d ' ')
    expected=$(sed -n 's/^readonly '"$prefix"'CHECK_COUNT=\([0-9][0-9]*\)$/\1/p' "$script")
    [ "$count" = "$expected" ] ||
        fail "$E2E_REL lists $count ${prefix}CHECKS but ${prefix}CHECK_COUNT is ${expected:-<none>}; refusing"
    [ "$(sort -u <<<"$names" | wc -l | tr -d ' ')" = "$count" ] || fail "$E2E_REL CHECKS repeats a name; refusing"
    echo "$names"
}

# Refuses unless ha/releases/<version>.json is a complete pass record whose digest GHCR serves.
check_record() {
    local version="$1" record_rel="$RELEASES_REL/$1.json" record problem names
    record="$ROOT/$record_rel"
    [ -f "$record" ] || fail "$version has no pass record ($record_rel): run scripts/brain-e2e.sh --write-record against the sandbox first"
    jq -e 'type == "object"' "$record" >/dev/null 2>&1 || fail "$record_rel is not a JSON object"
    if jq -e 'has("parts")' "$record" >/dev/null; then
        check_two_part_record "$version" "$record" "$record_rel"
        check_record_digest "$version" "$record" "$record_rel"
        return
    fi
    names=$(e2e_check_names)

    problem=$(jq -r --arg v "$version" --arg digest "$DIGEST_RE" --arg runAt "$RUN_AT_RE" \
        --argjson names "$(jq -R . <<<"$names" | jq -cs .)" '
        if .version != $v then "version is \(.version | tojson), not \($v | tojson)"
        elif .sandboxE2E != "passed" then "sandboxE2E is \(.sandboxE2E | tojson), not \"passed\""
        elif (.imageDigest | type) != "string" or (.imageDigest | test($digest) | not) then "imageDigest is not sha256:<64 hex>"
        elif (.runAt | type) != "string" or (.runAt | test($runAt) | not) then "runAt is not an ISO 8601 time"
        elif .runner != "brain-e2e.sh" then "runner is \(.runner | tojson), not \"brain-e2e.sh\""
        elif (.checks | type) != "array" or (.checks | length) == 0 then "checks is not a non-empty list"
        elif any(.checks[]; (type != "object") or ((.name | type) != "string") or (.name == "") or (.result != "passed"))
            then "checks has an entry that is unnamed or not \"passed\" (scripts/brain-e2e.sh records only a full pass)"
        elif [.checks[].name] != $names
            then "checks are \([.checks[].name] | join(",")), not scripts/brain-e2e.sh CHECKS in order (\($names | join(",")))"
        else empty end' "$record")
    [ -z "$problem" ] || fail "$record_rel does not show a sandbox pass: $problem"
    check_record_digest "$version" "$record" "$record_rel"
}

# A trial in two parts (scripts/brain-e2e.sh --part a, then --part b): exactly A then B, every check of each
# passed, on one version, image and script commit, the joins PART_GAP_SECONDS to PART_SPAN_SECONDS apart.
# No other field, so nothing unread can be in it. The script commit must be in HEAD's history: one that
# can't be found (a shallow clone too) is refused.
check_two_part_record() {
    local version="$1" record="$2" record_rel="$3" names_a names_b problem commit
    names_a=$(e2e_check_names PART_A_)
    names_b=$(e2e_check_names PART_B_)
    problem=$(jq -r --arg v "$version" --arg digest "$DIGEST_RE" --arg joinAt "$JOIN_AT_RE" --arg at "$PART_AT_RE" --arg sha "$COMMIT_RE" \
        --argjson gap "$PART_GAP_SECONDS" --argjson span "$PART_SPAN_SECONDS" \
        --argjson a "$(jq -R . <<<"$names_a" | jq -cs .)" --argjson b "$(jq -R . <<<"$names_b" | jq -cs .)" '
        def all_passed($names): [$names[] | {name: ., result: "passed"}];
        def text($re): type == "string" and test($re);
        # As in scripts/brain-e2e/lib/parts.sh: a join in whole seconds counts as $late ms later.
        def join_ms($late): (.[0:19] + "Z" | fromdateiso8601) * 1000 + (if length == 24 then ("1" + .[20:23] | tonumber) - 1000 else $late end);
        . as $r
        | if (keys != ["imageDigest", "parts", "runAt", "runner", "sandboxE2E", "scriptCommit", "version"])
            then "a two-part record has exactly the fields of ha/releases/README.md, not \(keys | join(","))"
        elif .version != $v then "version is \(.version | tojson), not \($v | tojson)"
        elif .sandboxE2E != "passed" then "sandboxE2E is \(.sandboxE2E | tojson), not \"passed\""
        elif (.imageDigest | text($digest) | not) then "imageDigest is not sha256:<64 hex>"
        elif .runner != "brain-e2e.sh" then "runner is \(.runner | tojson), not \"brain-e2e.sh\""
        elif (.scriptCommit | text($sha) | not) then "scriptCommit is not a full commit"
        elif (.parts | type) != "array" or [.parts[] | objects | .part] != ["a", "b"] or (.parts | length) != 2
            then "parts are not exactly a then b"
        elif any(.parts[]; keys != ["checks", "dataSha256", "imageDigest", "joinSentAt", "part", "runAt", "scriptCommit", "version"])
            then "a part has a missing or an extra field"
        elif any(.parts[]; .version != $r.version or .imageDigest != $r.imageDigest or .scriptCommit != $r.scriptCommit)
            then "the parts differ in version, imageDigest or scriptCommit"
        elif any(.parts[]; .dataSha256 | text("^[0-9a-f]{64}$") | not) then "a dataSha256 is not 64 hex"
        elif any(.parts[]; (.joinSentAt | text($joinAt) | not) or (.runAt | text($at) | not))
            then "a joinSentAt or runAt is not a UTC time"
        elif .runAt != .parts[1].runAt then "runAt is not the end of part b"
        elif .parts[0].checks != all_passed($a) then "the checks of part a are not PART_A_CHECKS of scripts/brain-e2e.sh, all passed"
        elif .parts[1].checks != all_passed($b) then "the checks of part b are not PART_B_CHECKS of scripts/brain-e2e.sh, all passed"
        else [.parts[] | (.joinSentAt | join_ms(0) / 1000 | floor), (.runAt | fromdateiso8601)] as [$ja, $ea, $jb, $eb]
        | (((.parts[1].joinSentAt | join_ms(0)) - (.parts[0].joinSentAt | join_ms(999))) / 1000) as $between
        | if $ea < $ja or $jb < $ea or $eb < $jb then "the times are out of order"
          elif $between < $gap then "the joins are \($between) s apart, less than \($gap)"
          elif $between > $span then "the joins are \($between) s apart, more than \($span)"
          else empty end end' "$record") || fail "$record_rel can't be read as a two-part record"
    [ -z "$problem" ] || fail "$record_rel does not show a sandbox pass: $problem"
    commit=$(jq -r '.scriptCommit' "$record")
    git -C "$ROOT" merge-base --is-ancestor "$commit" HEAD 2>/dev/null ||
        fail "$record_rel names script commit $commit, which is not in this branch's history (or this is a shallow clone: fetch it all)"
}

# The script a promotion relies on is the one the trial ran: a two-part record's commit and HEAD have the same
# scripts/brain-e2e.sh and scripts/brain-e2e/. (Not in --check: later changes to the script are fine there.)
check_scripts_unchanged() {
    local record="$ROOT/$RELEASES_REL/$1.json" commit
    commit=$(jq -r '.scriptCommit // empty' "$record")
    [ -n "$commit" ] || return 0
    git -C "$ROOT" diff --quiet "$commit" HEAD -- "$E2E_REL" "${E2E_REL%.sh}" ||
        fail "scripts/brain-e2e changed since the trial's commit $commit; the record is for another script"
}

# The image GHCR serves for the tag is the one the sandbox ran.
check_record_digest() {
    local version="$1" record="$2" record_rel="$3" recorded repository published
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

# The sandbox's version is the tag the publish job pushes; until it exists the add-on can't install.
check_sandbox_published() {
    local version repository digest
    check_same_image
    version=$(config_version "$ROOT/$SANDBOX_REL")
    [[ "$version" =~ $VERSION_RE ]] || fail "$SANDBOX_REL has no x.y.z version (found \"$version\")"
    repository=$(production_repository)
    digest=$(registry_digest "$repository" "$version")
    echo "The sandbox version is published: $REGISTRY/$repository:$version ($digest)."
}

# What goes into the brain image (ha/hearth_brain/Dockerfile): the brain's and HearthCore's
# sources and package files (the brain compiles HearthCore in, so an app PR that changes it
# changes the brain too and needs a new version), and the add-on's Dockerfile, its ignore file and
# rootfs. Not either package's tests, the add-ons' config.yaml (a promote or a version bump moves
# them), their docs or icons.
IMAGE_PATHS='^((brain|HearthCore)/(Sources/|Package\.swift$|Package\.resolved$)|ha/hearth_brain/(Dockerfile$|Dockerfile\.dockerignore$|rootfs/))'

# GHCR's HTTP status for <repository>:<tag> (200 published, 404 not), read anonymously. No answer
# at all refuses: the guard must never pass because GHCR could not be asked.
registry_status() {
    local repository="$1" tag="$2" token status
    token=$(curl -fsS --max-time 30 --retry 3 --retry-connrefused "https://$REGISTRY/token?scope=repository:$repository:pull" | jq -er '.token') ||
        fail "could not get a GHCR pull token for $repository; refusing"
    status=$(curl -sS -o /dev/null -I --max-time 30 --retry 3 --retry-connrefused -w '%{http_code}' \
        -H "Authorization: Bearer $token" -H "Accept: $MANIFEST_TYPES" \
        "https://$REGISTRY/v2/$repository/manifests/$tag") ||
        fail "GHCR could not be reached for $REGISTRY/$repository:$tag; refusing"
    echo "$status"
}

# The branch may change the image only under a version GHCR doesn't have yet.
check_guard_version() {
    local base="$1" changed version repository status
    git -C "$ROOT" rev-parse --verify --quiet "$base^{commit}" >/dev/null ||
        fail "no commit \"$base\" to compare with; fetch the base branch first"
    changed=$(git -C "$ROOT" diff --name-only "$base...HEAD" | grep -E "$IMAGE_PATHS" || true)
    if [ -z "$changed" ]; then
        echo "Since $base nothing that goes into the brain image changed: no new version needed."
        return
    fi
    check_same_image
    version=$(config_version "$ROOT/$SANDBOX_REL")
    [[ "$version" =~ $VERSION_RE ]] || fail "$SANDBOX_REL has no x.y.z version (found \"$version\")"
    repository=$(production_repository)
    status=$(registry_status "$repository" "$version")
    case "$status" in
        404)
            echo "The brain image changes, and $version is not published yet: the publish job will build it."
            ;;
        200)
            fail "$version is already published ($REGISTRY/$repository:$version), but this branch changes the brain image:
$changed
The publish job pushes only a tag that is absent, so this code would never ship. Bump the version
(brain/Sources/BrainCore/BrainVersion.swift and $SANDBOX_REL) first."
            ;;
        *)
            fail "GHCR answered $status for $REGISTRY/$repository:$version, so it can't tell whether it is published; refusing"
            ;;
    esac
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
    check_scripts_unchanged "$version"

    sed -i.bak "s/^version: \"$current\"\$/version: \"$version\"/" "$PRODUCTION"
    rm -f "$PRODUCTION.bak"
    [ "$(config_version "$PRODUCTION")" = "$version" ] &&
        [ "$(git diff --numstat -- "$PRODUCTION_REL")" = "$(printf '1\t1\t%s' "$PRODUCTION_REL")" ] || {
        git checkout -- "$PRODUCTION_REL"
        fail "could not change only the version line of $PRODUCTION_REL; left it unchanged"
    }

    git commit --quiet --only -m "chore(brain): promote $version to production" -- "$PRODUCTION_REL"
    echo "Promoted production to $version ($(git rev-parse --short HEAD)). Push the branch and open a PR."
    echo
    echo "BEFORE you update production in Home Assistant: take a full Home Assistant backup"
    echo "(Settings > System > Backups > Backup now), right before the update. It is the only way back:"
    echo "a rollback restores that backup and sets production's version back to $PRE_GATE_VERSION"
    echo "(see \"Rolling back\" in ha/releases/README.md)."
}

if [ "$#" -eq 2 ] && [ "$1" = "--guard-version" ]; then
    check_guard_version "$2"
    exit 0
fi
[ "$#" -eq 1 ] || usage
case "$1" in
    --check) check_gate ;;
    --sandbox-published) check_sandbox_published ;;
    -*) usage ;;
    *)
        [[ "$1" =~ $VERSION_RE ]] || fail "the version must be x.y.z (got \"$1\")"
        promote "$1"
        ;;
esac
