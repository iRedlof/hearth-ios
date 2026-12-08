#!/usr/bin/env bash
# Smoke test for a built Hearth Brain image, run by CI (.github/workflows/brain.yml):
#
#     ha/hearth_brain/tools/smoke-test.sh <image>
#
# Starts the image the way the Supervisor does (Docker's init, /data mounted, options.json in it)
# but with no SUPERVISOR_TOKEN and no network at all (`--network none`), so it also proves the
# brain starts without the Supervisor and makes no ChargePoint call without credentials.
#
# Pass 1 (a fresh /data) checks:
# - GET /v1/health answers {"ok":true,...} on 8099 within 20 s (probed from inside the
#   container, over loopback, with bash's /dev/tcp);
# - the brain runs as the hearth user with no capabilities and no_new_privs;
# - /data is 0700 and every entry the brain created under it (dotfiles and subfolders too) is a
#   0600 file owned by hearth;
# - the time zone option was applied;
# - SIGTERM stops it with exit code 0 within 10 s (the Supervisor's stop timeout).
# Pass 2 (the same /data, as a restore or an older image could leave it) first makes every file
# root-owned and plants /data/evil -> /etc/passwd, then forces the entrypoint's capability
# fallback, and checks: healthy again, the shared secret reused, every file hearth-owned again,
# the link itself re-owned but /etc/passwd still root's, the same privilege checks, and a clean stop.
set -euo pipefail

IMAGE=${1:?usage: smoke-test.sh <image>}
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

# /data is 0700 hearth; every entry below it is a 0600 hearth file, except options.json (the
# Supervisor's) and the planted link `evil` (checked separately in pass 2).
check_data() {
    local listing bad
    listing=$(docker exec "$NAME" find /data -printf '%m %u %y %p\n')
    echo "$listing"
    grep -qx '700 hearth d /data' <<<"$listing" || fail "/data is not 0700 and owned by hearth"
    for file in secret device.json signin.json brain.sqlite; do
        grep -qx "600 hearth f /data/$file" <<<"$listing" || fail "/data/$file is missing or not a 0600 hearth file"
    done
    bad=$(grep -v -x -e '700 hearth d /data' -e '[0-7]* hearth f /data/options.json' -e '[0-7]* [a-z]* l /data/evil' \
        <<<"$listing" | grep -v '^600 hearth f ' || true)
    [ -z "$bad" ] || fail "not a 0600 hearth file: $bad"
    echo "PASS /data is 0700 and every entry the brain keeps is a 0600 hearth file"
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

echo "== Pass 1: fresh /data ($IMAGE, no SUPERVISOR_TOKEN, no network)"
start
check_privileges
check_data
logs=$(docker logs "$NAME" 2>&1)
grep -q 'time zone America/Los_Angeles' <<<"$logs" || fail "the time_zone option was not applied"
if grep -qi 'not a known time zone' <<<"$logs"; then fail "the time zone was rejected"; fi
echo "PASS time zone America/Los_Angeles applied"
stop

echo "== Pass 2: root-owned files, /data/evil -> /etc/passwd, capability fallback forced"
as_root_on_data 'chown -R -h root:root /data && ln -s /etc/passwd /data/evil && find /data -printf "%m %u %y %p\n"'
start -e HEARTH_BRAIN_TEST_CAP_FALLBACK=1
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
