#!/usr/bin/env bash
# Smoke test for a built Hearth Brain image, run by CI (.github/workflows/brain.yml):
#
#     ha/hearth_brain/tools/smoke-test.sh <image>
#
# Starts the image the way the Supervisor does (Docker's init, /data mounted, options.json in it)
# but with no SUPERVISOR_TOKEN and no network at all (`--network none`), so it also proves the
# brain starts without the Supervisor and makes no ChargePoint call without credentials.
#
# Pass 1 (a fresh /data, no HEARTH_BRAIN_ROLE: the sandbox) checks:
# - GET /v1/health answers {"ok":true,...} on 8099 within 20 s (probed from inside the
#   container, over loopback, with bash's /dev/tcp);
# - GET /v1/brain (with the shared secret) answers role "sandbox" and version = the image's;
# - the brain runs as the hearth user with no capabilities and no_new_privs;
# - /data is 0700 and every entry the brain created under it (dotfiles and subfolders too) is a
#   0600 file or 0700 directory owned by hearth: the 0.3 layout, secret, accounts.json (no
#   account yet) and master.key, and no 0.2 single-account file at the root;
# - the time zone option was applied;
# - SIGTERM stops it with exit code 0 within 10 s (the Supervisor's stop timeout).
# Pass 2 (the same /data, as a restore or an older image could leave it, now with
# HEARTH_BRAIN_ROLE=production) first makes every file root-owned and plants /data/evil ->
# /etc/passwd, then forces the entrypoint's capability fallback, and checks: healthy again, role
# "production", the shared secret reused, every file hearth-owned again, the link itself re-owned
# but /etc/passwd still root's, the same privilege checks, and a clean stop.
# Pass 3 (a 0.2.15 /data: the brain tests' Fixtures/data-0.2.15, files 0600 as 0.2.15 wrote them,
# role production) checks the 0.3 migration on first boot: legacy-0.2/ kept, gate.json written
# (the IP history), accounts.json and master.key written, and credentials.json, session.json and
# push-tokens.json gone from the root (and from legacy-0.2/).
set -euo pipefail

IMAGE=${1:?usage: smoke-test.sh <image>}
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
FIXTURE="$REPO/brain/Tests/BrainCoreTests/Fixtures/data-0.2.15"
VERSION=$(sed -n 's/^version: "\(.*\)"$/\1/p' "$REPO/ha/hearth_brain_sandbox/config.yaml")
NAME="hearth-brain-smoke-$$"
HEALTH_DEADLINE_S=20
STOP_DEADLINE_S=10
NO_CAPS=0000000000000000
DATA=$(mktemp -d)

cleanup() {
    docker rm -f "$NAME" >/dev/null 2>&1 || true
    # The container chowned the directory to its hearth user; empty it through Docker.
    docker run --rm --network none --entrypoint /usr/bin/find -v "$DATA:/data" "$IMAGE" /data -mindepth 1 -delete \
        >/dev/null 2>&1 || true
    rmdir "$DATA" 2>/dev/null || true
}
trap cleanup EXIT

fail() {
    echo "::error::$1"
    echo "---- container log ----"
    docker logs "$NAME" 2>&1 || true
    exit 1
}

# Runs `script` as root in a throwaway container over the same /data (no brain).
as_root_on_data() {
    docker run --rm --network none --entrypoint /bin/bash -v "$DATA:/data" "$IMAGE" -c "$1"
}

probe() {
    docker exec "$NAME" bash -c 'exec 3<>/dev/tcp/127.0.0.1/8099 &&
        printf "GET /v1/health HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n" >&3 &&
        timeout 3 cat <&3' 2>/dev/null
}

# GET /v1/brain with the shared secret (read from /data/secret inside the container, never printed).
brain_info() {
    docker exec "$NAME" bash -c 'secret=$(cat /data/secret) && exec 3<>/dev/tcp/127.0.0.1/8099 &&
        printf "GET /v1/brain HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer %s\r\nConnection: close\r\n\r\n" \
            "$secret" >&3 && timeout 3 cat <&3' 2>/dev/null | tail -n 1
}

check_role() { # expected role
    local info
    info=$(brain_info) || fail "GET /v1/brain did not answer"
    grep -q "\"role\":\"$1\"" <<<"$info" || fail "GET /v1/brain does not say role $1: $info"
    grep -q "\"version\":\"$VERSION\"" <<<"$info" || fail "GET /v1/brain does not say version $VERSION: $info"
    echo "PASS GET /v1/brain: role $1, version $VERSION"
}

start() { # extra docker run arguments...
    docker run -d --name "$NAME" --init --network none -v "$DATA:/data" "$@" "$IMAGE" >/dev/null
    local started reply
    started=$(date +%s)
    while :; do
        if reply=$(probe) && grep -q '"ok":true' <<<"$reply"; then
            echo "PASS health after $(($(date +%s) - started)) s: $(tail -n 1 <<<"$reply")"
            return
        fi
        [ "$(docker inspect -f '{{.State.Running}}' "$NAME")" = "true" ] || fail "the brain exited before it answered /v1/health"
        (($(date +%s) - started < HEALTH_DEADLINE_S)) || fail "GET /v1/health did not answer ok within ${HEALTH_DEADLINE_S} s"
        sleep 0.5
    done
}

check_privileges() {
    local status user_id field
    status=$(docker exec "$NAME" bash -c 'for s in /proc/[0-9]*/status; do
        if grep -q "^Name:[[:space:]]*HearthBrain$" "$s"; then cat "$s"; fi; done')
    [ -n "$status" ] || fail "no HearthBrain process found"
    user_id=$(docker exec "$NAME" id -u hearth)
    [ "$(grep '^Uid:' <<<"$status" | cut -f2)" = "$user_id" ] || fail "HearthBrain does not run as hearth ($user_id)"
    for field in CapInh CapPrm CapEff CapBnd CapAmb; do
        [ "$(grep "^$field:" <<<"$status" | cut -f2)" = "$NO_CAPS" ] || fail "HearthBrain has $field $(grep "^$field:" <<<"$status")"
    done
    [ "$(grep '^NoNewPrivs:' <<<"$status" | cut -f2)" = "1" ] || fail "HearthBrain runs without no_new_privs"
    echo "PASS HearthBrain runs as hearth (uid $user_id), no capabilities, no_new_privs"
}

# /data is 0700 hearth; every entry below it is a 0600 hearth file or a 0700 hearth directory,
# except options.json (the Supervisor's) and the planted link `evil` (checked separately in pass
# 2). The 0.3 layout: the files named are there, and no 0.2 single-account file is left at the
# root (they live under accounts/<id>/, or were archived by the migration).
check_data() { # files that must exist under /data...
    local listing bad file
    listing=$(docker exec "$NAME" find /data -printf '%m %u %y %p\n')
    echo "$listing"
    grep -qx '700 hearth d /data' <<<"$listing" || fail "/data is not 0700 and owned by hearth"
    for file in secret accounts.json master.key "$@"; do
        grep -qx "600 hearth f /data/$file" <<<"$listing" || fail "/data/$file is missing or not a 0600 hearth file"
    done
    for file in credentials.json session.json push-tokens.json device.json signin.json brain.sqlite settings.json \
        run.json legacy-0.2/credentials.json legacy-0.2/session.json legacy-0.2/push-tokens.json; do
        if grep -q " /data/$file\$" <<<"$listing"; then fail "/data/$file must not exist in 0.3"; fi
    done
    bad=$(grep -v -x -e '700 hearth d /data' -e '[0-7]* hearth f /data/options.json' -e '[0-7]* [a-z]* l /data/evil' \
        <<<"$listing" | grep -v -e '^600 hearth f ' -e '^700 hearth d ' || true)
    [ -z "$bad" ] || fail "not a 0600 hearth file or 0700 hearth directory: $bad"
    echo "PASS /data is 0700, in the 0.3 layout, and every entry the brain keeps is 0600 / 0700 hearth"
}

stop() {
    local stop_started code
    echo "Sending SIGTERM"
    stop_started=$(date +%s)
    docker kill --signal TERM "$NAME" >/dev/null
    code=$(timeout "$STOP_DEADLINE_S" docker wait "$NAME") || fail "the brain did not exit within ${STOP_DEADLINE_S} s of SIGTERM"
    [ "$code" = "0" ] || fail "the brain exited with code $code after SIGTERM"
    echo "PASS clean exit (code 0) $(($(date +%s) - stop_started)) s after SIGTERM"
    echo "---- container log ----"
    docker logs "$NAME" 2>&1
    docker rm "$NAME" >/dev/null
}

cat >"$DATA/options.json" <<'JSON'
{"time_zone": "America/Los_Angeles", "retention_days": 90, "log_level": "info"}
JSON

echo "== Pass 1: fresh /data ($IMAGE, no SUPERVISOR_TOKEN, no network, no HEARTH_BRAIN_ROLE)"
start
check_role sandbox
check_privileges
check_data
logs=$(docker logs "$NAME" 2>&1)
grep -q 'time zone America/Los_Angeles' <<<"$logs" || fail "the time_zone option was not applied"
if grep -qi 'not a known time zone' <<<"$logs"; then fail "the time zone was rejected"; fi
echo "PASS time zone America/Los_Angeles applied"
stop

echo "== Pass 2: root-owned files, /data/evil -> /etc/passwd, capability fallback forced"
as_root_on_data 'chown -R -h root:root /data && ln -s /etc/passwd /data/evil && find /data -printf "%m %u %y %p\n"'
start -e HEARTH_BRAIN_TEST_CAP_FALLBACK=1 -e HEARTH_BRAIN_ROLE=production
check_role production
check_privileges
check_data
docker exec "$NAME" find /data/evil -printf '%u %y %p -> %l\n' | grep -qx 'hearth l /data/evil -> /etc/passwd' \
    || fail "the planted link was not re-owned as a link"
[ "$(docker exec "$NAME" stat -c '%U:%G %a' /etc/passwd)" = "root:root 644" ] || fail "/etc/passwd changed owner or mode"
echo "PASS the link was re-owned, /etc/passwd is still root:root 644"
logs=$(docker logs "$NAME" 2>&1)
grep -q 'hearth-brain-start: setpriv cannot drop "all" capabilities here' <<<"$logs" || fail "the capability fallback did not run"
if grep -q -e 'Created the shared secret' -e 'damaged' <<<"$logs"; then fail "the restart did not reuse its files"; fi
echo "PASS capability fallback logged; the shared secret and files were reused"
stop

echo "== Pass 3: a 0.2.15 /data (role production): the 0.3 migration on first boot"
# As root in a throwaway container (the brain's hearth user owns /data by now): empty it, copy the
# fixture in with 0.2.15's modes (it wrote every file 0600; git checks the fixture out 0644), and
# put this run's options.json back.
docker run --rm --network none --entrypoint /bin/bash -v "$DATA:/data" -v "$FIXTURE:/fixture:ro" "$IMAGE" -c '
    set -e
    cp /data/options.json /tmp/options.json
    find /data -mindepth 1 -delete
    cp -R /fixture/. /data/
    find /data -type f -exec chmod 600 {} +
    cp /tmp/options.json /data/options.json
    find /data -printf "%m %u %y %p\n"'
start -e HEARTH_BRAIN_ROLE=production
check_role production
check_data gate.json
docker exec "$NAME" test -d /data/legacy-0.2 || fail "the 0.2 files were not archived into legacy-0.2/"
logs=$(docker logs "$NAME" 2>&1)
grep -q 'Migrated the 0.2 files into legacy-0.2/' <<<"$logs" || fail "the migration did not run"
echo "PASS the 0.2.15 files were archived, their secrets deleted; gate.json, accounts.json and master.key written"
stop
