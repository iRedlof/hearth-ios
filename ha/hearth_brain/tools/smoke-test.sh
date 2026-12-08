#!/usr/bin/env bash
# Smoke test for a built Hearth Brain image, run by CI (.github/workflows/brain.yml):
#
#     ha/hearth_brain/tools/smoke-test.sh <image>
#
# Starts the image the way the Supervisor does (Docker's init, /data mounted, options.json in it)
# but with no SUPERVISOR_TOKEN and no network at all (`--network none`), so it also proves the
# brain starts without the Supervisor and makes no ChargePoint call without credentials. Checks:
# - GET /v1/health answers {"ok":true,...} on 8099 within 20 s (probed from inside the
#   container, over loopback, with bash's /dev/tcp);
# - the brain runs as the hearth user, not root;
# - every file the brain created in /data is mode 0600, and /data itself is 0700;
# - the time zone option was applied;
# - SIGTERM stops it with exit code 0 within 10 s (the Supervisor's stop timeout).
set -euo pipefail

IMAGE=${1:?usage: smoke-test.sh <image>}
NAME="hearth-brain-smoke-$$"
HEALTH_DEADLINE_S=20
STOP_DEADLINE_S=10
DATA=$(mktemp -d)

cleanup() {
    docker rm -f "$NAME" >/dev/null 2>&1 || true
    # The container chowned the directory to its hearth user; remove it through Docker.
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

cat >"$DATA/options.json" <<'JSON'
{"time_zone": "America/Los_Angeles", "retention_days": 90, "log_level": "info"}
JSON

probe() {
    docker exec "$NAME" bash -c 'exec 3<>/dev/tcp/127.0.0.1/8099 &&
        printf "GET /v1/health HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n" >&3 &&
        timeout 3 cat <&3' 2>/dev/null
}

echo "Starting $IMAGE (no SUPERVISOR_TOKEN, no network)"
docker run -d --name "$NAME" --init --network none -v "$DATA:/data" "$IMAGE" >/dev/null
started=$(date +%s)

body=""
while :; do
    if reply=$(probe) && grep -q '"ok":true' <<<"$reply"; then
        body=$(tail -n 1 <<<"$reply")
        break
    fi
    [ "$(docker inspect -f '{{.State.Running}}' "$NAME")" = "true" ] || fail "the brain exited before it answered /v1/health"
    (($(date +%s) - started < HEALTH_DEADLINE_S)) || fail "GET /v1/health did not answer ok within ${HEALTH_DEADLINE_S} s"
    sleep 0.5
done
echo "PASS health after $(($(date +%s) - started)) s: $body"

uid=$(docker exec "$NAME" bash -c 'for s in /proc/[0-9]*/status; do
    if grep -q "^Name:[[:space:]]*HearthBrain$" "$s"; then grep "^Uid:" "$s" | cut -f2; fi; done')
user_id=$(docker exec "$NAME" id -u hearth)
[ -n "$uid" ] || fail "no HearthBrain process found"
[ "$uid" = "$user_id" ] || fail "HearthBrain runs as uid $uid, expected hearth ($user_id)"
echo "PASS HearthBrain runs as hearth (uid $uid)"

modes=$(docker exec "$NAME" bash -c "stat -c '%a %U %n' /data /data/*")
echo "$modes"
grep -q '^700 hearth /data$' <<<"$modes" || fail "/data is not 0700 and owned by hearth"
for file in secret device.json brain.sqlite; do
    grep -q "^600 hearth /data/$file\$" <<<"$modes" || fail "/data/$file is missing or not 0600 hearth"
done
if grep -v -e '^700 hearth /data$' -e ' /data/options.json$' <<<"$modes" | grep -v '^600 hearth ' ; then
    fail "a file in /data is not 0600 hearth"
fi
echo "PASS /data is 0700 and every file the brain created is 0600"

logs=$(docker logs "$NAME" 2>&1)
grep -q 'time zone America/Los_Angeles' <<<"$logs" || fail "the time_zone option was not applied"
if grep -qi 'not a known time zone' <<<"$logs"; then fail "the time zone was rejected"; fi
echo "PASS time zone America/Los_Angeles applied"

echo "Sending SIGTERM"
stop_started=$(date +%s)
docker kill --signal TERM "$NAME" >/dev/null
code=$(timeout "$STOP_DEADLINE_S" docker wait "$NAME") || fail "the brain did not exit within ${STOP_DEADLINE_S} s of SIGTERM"
elapsed=$(($(date +%s) - stop_started))
[ "$code" = "0" ] || fail "the brain exited with code $code after SIGTERM"
echo "PASS clean exit (code 0) ${elapsed} s after SIGTERM"

echo "---- container log ----"
docker logs "$NAME" 2>&1
