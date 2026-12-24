#!/usr/bin/env bash
#
# Tests for scripts/brain-e2e.sh against a fake Home Assistant (fake_ha.py) on 127.0.0.1.
# Nothing here reaches a real Home Assistant, brain or ChargePoint account.
#
# Usage: scripts/brain-e2e/test/run-tests.sh
# Needs: python3 with aiohttp, jq, curl, shellcheck.
#
set -euo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
E2E_DIR="$(cd "$TEST_DIR/.." && pwd)"
SCRIPT="$(cd "$E2E_DIR/.." && pwd)/brain-e2e.sh"
LEAVE_NOW="$(cd "$E2E_DIR/.." && pwd)/brain-leave-now.sh"
FAKE_TOKEN="fake-ha-token-0123456789"
FAKE_EMAIL="sandbox.tester@example.invalid"
FAKE_DIGEST="sha256:$(printf 'ab%.0s' $(seq 32))"
REPO_ROOT="$(cd "$E2E_DIR/../.." && pwd)"
PROMOTE_REF="origin/feat/brain-mt-sandbox"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/brain-e2e-test.XXXXXX")"
FAKE_PID=""
PROXY_PID=""
PASSED=0
FAILED=0

cleanup() {
    stop_fake
    stop_proxy
    rm -rf "$WORK"
}
trap cleanup EXIT

stop_fake() {
    if [ -n "$FAKE_PID" ]; then
        kill "$FAKE_PID" 2>/dev/null || true
        wait "$FAKE_PID" 2>/dev/null || true
        FAKE_PID=""
    fi
}

stop_proxy() {
    if [ -n "$PROXY_PID" ]; then
        kill "$PROXY_PID" 2>/dev/null || true
        wait "$PROXY_PID" 2>/dev/null || true
        PROXY_PID=""
    fi
}

wait_for_port() { # wait_for_port <port file>
    local tries=0
    while [ ! -s "$1" ]; do
        tries=$((tries + 1))
        if [ "$tries" -gt 100 ]; then
            echo "a fake server did not start" >&2
            exit 1
        fi
        sleep 0.1
    done
}

# start_fake <scenario>: a fresh fake HA that identifies itself with a fresh per-run nonce (the
# script's test mode), a fresh request log and a fresh state directory.
start_fake() { launch_fake "$1" "$(python3 -I -c 'import secrets; print(secrets.token_hex(16))')"; }

# start_real <scenario>: the same server without the nonce: /_fake/state is 404, as on a real
# Home Assistant (or an SSH tunnel to one), so the script must apply every real-mode guard.
start_real() { launch_fake "$1" ""; }

launch_fake() { # launch_fake <scenario> <nonce or empty>
    stop_fake
    # mktemp, not $RANDOM: a reused directory would hand back an old fake's port file.
    CASE_DIR="$(mktemp -d "$WORK/$1.XXXXXX")"
    mkdir -p "$CASE_DIR/state" "$CASE_DIR/releases"
    REQUEST_LOG="$CASE_DIR/requests.jsonl"
    : >"$REQUEST_LOG"
    FAKE_NONCE="$2"
    if [ -n "$FAKE_NONCE" ]; then
        # shellcheck disable=SC2086 # FAKE_PACE is plain words or nothing
        python3 -I "$TEST_DIR/fake_ha.py" --scenario "$1" --request-log "$REQUEST_LOG" \
            --port-file "$CASE_DIR/port" --nonce "$FAKE_NONCE" ${FAKE_PACE:-} &
    else
        python3 -I "$TEST_DIR/fake_ha.py" --scenario "$1" --request-log "$REQUEST_LOG" \
            --port-file "$CASE_DIR/port" &
    fi
    FAKE_PID=$!
    wait_for_port "$CASE_DIR/port"
    FAKE_URL="http://127.0.0.1:$(cat "$CASE_DIR/port")"
}

# start_proxy: a second server standing in for an HTTP proxy; PROXY_LOG records anything sent.
start_proxy() {
    stop_proxy
    PROXY_LOG="$CASE_DIR/proxy.jsonl"
    : >"$PROXY_LOG"
    python3 -I "$TEST_DIR/fake_ha.py" --scenario ok --request-log "$PROXY_LOG" \
        --port-file "$CASE_DIR/proxy-port" &
    PROXY_PID=$!
    wait_for_port "$CASE_DIR/proxy-port"
    PROXY_URL="http://127.0.0.1:$(cat "$CASE_DIR/proxy-port")"
}

# run_e2e [args...]: the script against the fake; sets RC and OUT (stdout + stderr).
run_e2e() {
    set +e
    # shellcheck disable=SC2086 # EXTRA_ENV is NAME=value words (no spaces in a value) or nothing
    OUT="$(env -i PATH="$PATH" HOME="$CASE_DIR" TMPDIR="$CASE_DIR" \
        HEARTH_HA_URL="$FAKE_URL" \
        HEARTH_HA_TOKEN="$FAKE_TOKEN" \
        BRAIN_E2E_TEST_EMAIL="$FAKE_EMAIL" \
        BRAIN_E2E_LAT="47.6205" BRAIN_E2E_LON="-122.3493" \
        BRAIN_E2E_STATE_DIR="$CASE_DIR/state" \
        BRAIN_E2E_RELEASES_DIR="$CASE_DIR/releases" \
        BRAIN_E2E_REGISTRY_URL="$FAKE_URL" \
        BRAIN_E2E_POLL_SECONDS="0.1" \
        BRAIN_E2E_WAIT_SECONDS="5" \
        BRAIN_E2E_FAKE_NONCE="${FAKE_NONCE:-}" \
        ${EXTRA_ENV:-} \
        bash "$SCRIPT" "$@" 2>&1)"
    RC=$?
    set -e
}

fake_state() { curl -sS --noproxy '*' "$FAKE_URL/_fake/state"; }

# How many logged requests match a jq filter.
count_requests() { jq -s "[.[] | select($1)] | length" "$REQUEST_LOG"; }

pass() {
    PASSED=$((PASSED + 1))
    echo "  ok   $1"
}

fail() {
    FAILED=$((FAILED + 1))
    echo "  FAIL $1"
    # shellcheck disable=SC2001 # indents every line
    echo "$OUT" | sed 's/^/       | /'
}

expect() { # expect <name> <condition...>
    local name="$1"
    shift
    if "$@" >/dev/null; then pass "$name"; else fail "$name"; fi
}

rc_is() { [ "$RC" -eq "$1" ]; }
out_has() { grep -qF -- "$1" <<<"$OUT"; }
out_lacks() { ! grep -qiF -- "$1" <<<"$OUT"; }
no_requests() { [ "$(wc -l <"$REQUEST_LOG" | tr -d ' ')" -eq 0 ]; }
no_commands() { [ "$(count_requests '.path | endswith("/command")')" -eq 0 ]; }
no_record() { [ -z "$(ls -A "$CASE_DIR/releases")" ]; }
# Production is only ever read, and only at its one admin/brain view.
# Production is only ever read: GET admin/brain and GET the legacy snapshot (no query), nothing else.
production_read_only() {
    [ "$(count_requests '(.path | contains("/production/")) and ((.method != "GET") or (.query != "")
        or ((.path != "/api/hearth_brain/production/admin/brain") and (.path != "/api/hearth_brain/production/snapshot")))')" -eq 0 ]
}
hold_marked() { [ -f "$CASE_DIR/state/hold-until" ]; }
production_snapshot_reads() { count_requests '.path == "/api/hearth_brain/production/snapshot"'; }
# The HA token never leaves for the registry.
registry_never_sees_ha_token() {
    [ "$(count_requests '((.path == "/token") or (.path | startswith("/v2/"))) and .ha_token')" -eq 0 ]
}
fake_is() { fake_state | jq -e "$1"; }
watch_only_on() { [ "$(fake_state | jq -r .watchOnly)" = "true" ]; }
auto_off() { [ "$(fake_state | jq -r .auto)" = "false" ]; }
not_in_line() { [ "$(fake_state | jq -r .inLine)" = "false" ]; }
# No autoOn while watch-only is off, and no watchOnlyOff while Auto is on (the fake counts both).
no_violations() { [ "$(fake_state | jq -r .violations)" = "0" ]; }
run_ended() { [ "$(fake_state | jq -r .runActive)" = "false" ]; }
# The leaves sent, in order: the target each one named, or null.
leave_targets() { jq -sc '[.[] | select(.body.command == "leave") | .body.target]' "$REQUEST_LOG"; }
# Seconds from the first leave posted to the second (999 when there is no second).
leave_to_leave() {
    jq -s '[.[] | select(.body.command == "leave") | .t] | if length > 1 then .[1] - .[0] else 999 end' "$REQUEST_LOG"
}
# Seconds from the first join posted to the first leave posted (999 when either is missing).
join_to_leave() {
    jq -s '([.[] | select(.body.command == "join")][0].t) as $j | ([.[] | select(.body.command == "leave")][0].t) as $l
        | if $j and $l then ($l - $j) else 999 end' "$REQUEST_LOG"
}
# Seconds from the first join posted to the last leave posted (999 when either is missing).
join_to_last_leave() {
    jq -s '([.[] | select(.body.command == "join")][0].t) as $j | ([.[] | select(.body.command == "leave")] | last | .t) as $l
        | if $j and $l then ($l - $j) else 999 end' "$REQUEST_LOG"
}
# Reads of production between the last watch-only off and the last leave, and after that leave.
production_reads_on_the_way_out() {
    jq -s '([.[] | select(.body.command == "watchOnlyOff")] | last | .t) as $off | ([.[] | select(.body.command == "leave")] | last | .t) as $l
        | [.[] | select((.path | contains("/production/")) and .t > $off and .t < $l)] | length' "$REQUEST_LOG"
}
production_reads_after_the_leave() {
    jq -s '([.[] | select(.body.command == "leave")] | last | .t) as $l
        | [.[] | select((.path | contains("/production/")) and .t > $l)] | length' "$REQUEST_LOG"
}
log_reads_before_the_leave() {
    jq -s '([.[] | select(.body.command == "leave")] | last | .t) as $l
        | [.[] | select((.path | endswith("/logs")) and .t < $l)] | length' "$REQUEST_LOG"
}
# The call right before the last leave, as METHOD:<last word of its path>.
call_before_last_leave() {
    jq -rs '([.[] | select(.body.command == "leave")] | last | .t) as $l
        | [.[] | select(.method != "WS" and .t < $l)] | last | .method + ":" + (.path | split("/") | last)' "$REQUEST_LOG"
}
leave_within() { awk -v d="$(join_to_leave)" -v m="$1" 'BEGIN { exit !(d <= m) }'; }

echo "brain-e2e.sh guard tests"

echo "- refuses production by flag, by environment, and any unknown argument"
start_fake ok
run_e2e --instance production
expect "--instance production exits 64" rc_is 64
expect "--instance production makes no request" no_requests
run_e2e --instance=production
expect "--instance=production exits 64" rc_is 64
EXTRA_ENV="BRAIN_E2E_INSTANCE=production" run_e2e
expect "BRAIN_E2E_INSTANCE=production exits 64" rc_is 64
expect "BRAIN_E2E_INSTANCE=production makes no request" no_requests
run_e2e --url https://example.invalid
expect "an unknown flag exits 64" rc_is 64
EXTRA_ENV="HEARTH_HA_URL=http://ha.example.invalid:8123" run_e2e
expect "a plain-http HA that is not loopback exits 78" rc_is 78
expect "a bad HA URL makes no request" no_requests

EXTRA_ENV="HEARTH_HA_URL=https://ha.example.invalid" run_e2e
expect "test-only overrides are refused against a real HA (78)" rc_is 78
expect "it names the override" out_has "BRAIN_E2E_STATE_DIR is only for the tests"
expect "the refused overrides make no request" no_requests
EXTRA_ENV="BRAIN_E2E_TEST_EMAIL=" run_e2e
expect "a missing test email exits 78" rc_is 78
expect "a missing test email makes no request" no_requests

echo "- a loopback server that is not the fake gets every real-mode guard"
start_real ok
EXTRA_ENV="BRAIN_E2E_STATE_DIR= BRAIN_E2E_RELEASES_DIR= BRAIN_E2E_REGISTRY_URL= BRAIN_E2E_LOCKS_DIR=/nowhere" run_e2e
expect "the quiet-Mac check can't be pointed elsewhere (78)" rc_is 78
expect "it names the override" out_has "BRAIN_E2E_LOCKS_DIR is only for the tests"
run_e2e
expect "the test overrides are refused (78)" rc_is 78
expect "it names the override" out_has "BRAIN_E2E_STATE_DIR is only for the tests"
expect "it makes no request" no_requests
start_fake ok
EXTRA_ENV="BRAIN_E2E_FAKE_NONCE=" run_e2e
expect "the fake without the run's nonce gets real mode (78)" rc_is 78
start_fake ok
EXTRA_ENV="BRAIN_E2E_FAKE_NONCE=0123456789abcdef0123456789abcdef" run_e2e
expect "a wrong nonce gets real mode (78)" rc_is 78
expect "a wrong nonce makes no request" no_requests
start_real ok
REAL_STATE="$CASE_DIR/.local/state/hearth/brain-e2e"
mkdir -p "$REAL_STATE"
date +%s >"$REAL_STATE/runs"
date +%s >>"$REAL_STATE/runs"
real_mode_env="BRAIN_E2E_STATE_DIR= BRAIN_E2E_RELEASES_DIR= BRAIN_E2E_REGISTRY_URL="
EXTRA_ENV="$real_mode_env" run_e2e
expect "real mode keeps the 2-an-hour limit in the real state directory (75)" rc_is 75
expect "the limited run makes no request" no_requests
printf '%s\n' "$(($(date +%s) + 3600))" >"$REAL_STATE/hold-until"
: >"$REAL_STATE/runs"
EXTRA_ENV="$real_mode_env" run_e2e
expect "real mode keeps the DataDome hold (75)" rc_is 75
expect "the held run makes no request" no_requests

echo "- production 0.2.16 (no admin/brain): its legacy snapshot is the baseline"
start_fake prod-0216
run_e2e --write-record
expect "a healthy 0.2.16 production: the run passes" rc_is 0
expect "the record is written" [ -f "$CASE_DIR/releases/0.3.0.json" ]
expect "production is only read (admin/brain, snapshot)" production_read_only
expect "production's snapshot is read at the start, between steps and at the end" \
    [ "$(production_snapshot_reads)" -ge 11 ]
start_fake prod-0216-signin
run_e2e --write-record
expect "a 0.2.16 sign-in during the run fails production-untouched" out_has "FAIL  production-untouched"
expect "it exits 1" rc_is 1
expect "it writes no record" no_record

echo "- a production sign-in hold or DataDome block refuses to start (69)"
for case in prod-blocked prod-capped prod-held prod-alert prod-note; do
    start_fake "$case"
    run_e2e --write-record
    expect "$case: exits 69" rc_is 69
    expect "$case: says production is held" out_has "STOP: production reports"
    expect "$case: writes the hold marker" hold_marked
    expect "$case: no sandbox command" no_commands
    expect "$case: no record" no_record
    : >"$REQUEST_LOG"
    run_e2e
    expect "$case: the next run is refused (75) without a request" [ "$RC" -eq 75 ]
    expect "$case: ... and makes no request" no_requests
done
for case in prod-held-past prod-note-old; do
    start_fake "$case"
    run_e2e
    expect "$case: an expired or old hold is not a hold (passes)" rc_is 0
done

echo "- production turning blocked mid-run stops before the next ChargePoint step"
start_fake prod-midrun
run_e2e --write-record
expect "it exits 69" rc_is 69
expect "it names production" out_has "STOP: production reports"
expect "it sends no join or leave" [ "$(count_requests '.body.command == "join" or .body.command == "leave"')" -eq 0 ]
expect "watch-only is back on" watch_only_on
expect "it writes the hold marker" hold_marked
expect "it writes no record" no_record

echo "- a set proxy is never used"
start_fake ok
start_proxy
EXTRA_ENV="http_proxy=$PROXY_URL HTTP_PROXY=$PROXY_URL https_proxy=$PROXY_URL HTTPS_PROXY=$PROXY_URL all_proxy=$PROXY_URL ALL_PROXY=$PROXY_URL" \
    run_e2e
expect "the run passes with proxies set" rc_is 0
expect "the proxy received nothing" [ "$(wc -l <"$PROXY_LOG" | tr -d ' ')" -eq 0 ]
stop_proxy

echo "- refuses an instance whose role is not sandbox"
start_fake role-production
run_e2e --write-record
expect "role production exits 65" rc_is 65
expect "role production: only the one role read" [ "$(wc -l <"$REQUEST_LOG" | tr -d ' ')" -eq 1 ]
expect "role production: no command" no_commands
expect "role production: no record" no_record
start_fake role-missing
run_e2e
expect "a missing role exits 65" rc_is 65
expect "a missing role: no command" no_commands

echo "- a full pass writes a valid record"
start_fake ok
run_e2e --write-record
expect "the pass exits 0" rc_is 0
RECORD="$CASE_DIR/releases/0.3.0.json"
expect "the record is written" [ -f "$RECORD" ]
expect "the record has exactly the schema's keys" \
    jq -e 'keys == ["checks","imageDigest","runAt","runner","sandboxE2E","version"]' "$RECORD"
# shellcheck disable=SC2016 # a jq program
expect "the record carries the digest GHCR serves" jq -e --arg d "$FAKE_DIGEST" '.imageDigest == $d' "$RECORD"
expect "the record names version, digest, runner and passed" \
    jq -e '.version == "0.3.0" and .sandboxE2E == "passed" and .runner == "brain-e2e.sh"
        and (.imageDigest | test("^sha256:[0-9a-f]{64}$"))
        and (.runAt | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))' "$RECORD"
expect "the record lists the 11 checks, all passed" \
    jq -e '(.checks | length) == 11 and all(.checks[]; (keys == ["name","result"]) and .result == "passed")' "$RECORD"
expect "the record's check names are in order" \
    jq -e '[.checks[].name] == ["health-version","account-is-test","isolation-not-bound","sign-in-state",
        "check-plugs","location-search","settings-round-trip","join-and-auto-on-off","leave-and-clean",
        "no-secrets-in-log","production-untouched"]' "$RECORD"
expect "watch-only is on afterwards" watch_only_on
expect "Auto is off afterwards" auto_off
expect "not in line afterwards" not_in_line
expect "watch-only was turned off twice, always confirmed" \
    [ "$(count_requests '.body.command == "watchOnlyOff" and .body.confirmed == true')" -eq 2 ]
expect "the commands ran in the approved order" \
    [ "$(jq -sc '[.[] | select(.path | endswith("/command")) | .body.command]' "$REQUEST_LOG")" = \
        '["checkPlugs","watchOnlyOff","join","watchOnlyOn","autoOn","autoOff","watchOnlyOff","leave","watchOnlyOn"]' ]
expect "Auto was on only while watch-only was on" no_violations
expect "the run ended" run_ended
expect "the leave was sent within 17 s of the join" leave_within 17
expect "the leave named the snapshot's own target, whole (QA-183)" \
    [ "$(leave_targets)" = '[{"phase":"WAITING","stationIds":[1,2],"deviceId":null,"port":null,"startMs":null}]' ]
expect "it says the leave named its target" out_has "the leave named the place it was shown"
expect "the isolation probe used a random install" \
    [ "$(count_requests '.path == "/api/hearth_brain/sandbox/phone/snapshot" and (.install | test("^[0-9a-f-]{36}$"))')" -eq 1 ]
expect "production is only read at admin/brain" production_read_only
expect "production was read before and after" \
    [ "$(count_requests '.path == "/api/hearth_brain/production/admin/brain"')" -eq 2 ]
expect "the registry never sees the HA token" registry_never_sees_ha_token
expect "no credentials are ever sent" [ "$(count_requests '.path | endswith("/credentials")')" -eq 0 ]
expect "no signIn is sent while signed in" [ "$(count_requests '.body.command == "signIn"')" -eq 0 ]
expect "the output never shows the email" out_lacks "$FAKE_EMAIL"
expect "the output never shows the HA token" out_lacks "$FAKE_TOKEN"
expect "the releases directory holds only the record (no temporary file)" \
    [ "$(ls -A "$CASE_DIR/releases")" = "0.3.0.json" ]
: >"$REQUEST_LOG"
run_e2e --write-record
expect "a second run refuses to overwrite the record" rc_is 1
expect "the refusal comes before any command" no_commands

echo "- the written record passes brain-promote.sh --check (the promotion gate)"
promotion_gate() { # promotion_gate <digest GHCR serves>: brain-promote.sh --check on the record
    local gate
    gate="$(mktemp -d "$WORK/gate.XXXXXX")"
    local rel
    mkdir -p "$gate/scripts" "$gate/ha/hearth_brain" "$gate/ha/hearth_brain_sandbox" "$gate/ha/releases" "$gate/bin"
    # The gate reads the record's expected check list from brain-e2e.sh itself.
    for rel in scripts/brain-promote.sh scripts/brain-e2e.sh ha/hearth_brain_sandbox/config.yaml; do
        if [ -f "$REPO_ROOT/$rel" ]; then
            cp "$REPO_ROOT/$rel" "$gate/$rel"
        else # until Lane E's branch is merged here
            git -C "$REPO_ROOT" show "$PROMOTE_REF:$rel" >"$gate/$rel" || return 2
        fi
    done
    sed 's/^version: ".*"$/version: "0.3.0"/' "$REPO_ROOT/ha/hearth_brain/config.yaml" >"$gate/ha/hearth_brain/config.yaml"
    if [ ! -f "$RECORD" ]; then # the full pass above failed: nothing to gate
        RC=2
        OUT="no record was written"
        return 0
    fi
    cp "$RECORD" "$gate/ha/releases/0.3.0.json"
    # The digest source: a fake curl standing in for GHCR (as Lane E's test_brain_promote.py does).
    cat >"$gate/bin/curl" <<'CURL'
#!/usr/bin/env bash
url="${*: -1}"
if [[ "$url" == https://ghcr.io/token* ]]; then
    echo '{"token":"fake-token"}'
elif [[ "$url" == https://ghcr.io/v2/iredlof/hearth-brain-amd64/manifests/0.3.0 ]]; then
    printf 'HTTP/2 200\r\ndocker-content-digest: %s\r\n\r\n' "$FAKE_DIGEST"
else
    exit 22
fi
CURL
    chmod +x "$gate/bin/curl"
    set +e
    OUT="$(PATH="$gate/bin:$PATH" FAKE_DIGEST="$1" bash "$gate/scripts/brain-promote.sh" --check 2>&1)"
    RC=$?
    set -e
}
promotion_gate "$FAKE_DIGEST"
expect "brain-promote.sh --check accepts the record" rc_is 0
promotion_gate "sha256:$(printf 'cd%.0s' $(seq 32))"
expect "brain-promote.sh --check refuses it when GHCR serves another digest" rc_is 1
expect "the refusal is the digest comparison" out_has "the image changed after the sandbox run"

echo "- a run without --write-record writes nothing"
start_fake ok
run_e2e
expect "the pass exits 0" rc_is 0
expect "no record without --write-record" no_record

echo "- a leaked email fails the run"
start_fake leak
run_e2e --write-record
expect "the leak exits 1" rc_is 1
expect "the leak names the failed check" out_has "no-secrets-in-log"
expect "the leak writes no record" no_record
expect "the leak never prints the email" out_lacks "$FAKE_EMAIL"

echo "- production's rolling sign-in hour may drop, but no sign-in count may rise"
start_fake hour-ageout
run_e2e --write-record
expect "an old sign-in leaving the hour (1 -> 0) passes" rc_is 0
expect "it writes the record" [ -f "$CASE_DIR/releases/0.3.0.json" ]
start_fake masked-signin
run_e2e --write-record
expect "a new sign-in hidden by an age-out (hour 1 -> 1, today 1 -> 2) fails" rc_is 1
expect "it names production-untouched" out_has "FAIL  production-untouched"
expect "it says production signed in" out_has "signed in during the run"
expect "it writes no record" no_record
start_fake midnight
run_e2e --write-record
expect "a run across production's midnight fails (safe)" rc_is 1
expect "it says the day rolled over" out_has "day rolled over"
expect "it writes no record" no_record

echo "- production's sign-in count must not rise"
start_fake prod-signin
run_e2e --write-record
expect "a production sign-in exits 1" rc_is 1
expect "it names production-untouched" out_has "production-untouched"
expect "it writes no record" no_record

echo "- the isolation probe must be not-bound"
start_fake bound
run_e2e --write-record
expect "a bound probe exits 1" rc_is 1
expect "a bound probe acts on nothing" no_commands
expect "a bound probe writes no record" no_record

echo "- a brain without station details fails check-plugs (0.3.9)"
start_fake no-shared
run_e2e --write-record
expect "no shared fields fails check-plugs" out_has "FAIL  check-plugs: the stations list carries no shared fields"
expect "it exits 1" rc_is 1
expect "it writes no record" no_record
expect "watch-only is back on" watch_only_on

echo "- the account must be the test account"
start_fake not-test
run_e2e
expect "a non-test account exits 1" rc_is 1
expect "a non-test account acts on nothing" no_commands

echo "- a failed step restores watch-only"
start_fake join-fails
run_e2e --write-record
expect "a failed join exits 1" rc_is 1
expect "watch-only is back on" watch_only_on
expect "Auto is off" auto_off
expect "a failed join writes no record" no_record

echo "- a join that failed, was dropped or went unanswered may hold a place: it is left all the same (review of #324)"
left_after_a_lost_join() { # left_after_a_lost_join <name>
    expect "$1: exits 1" rc_is 1
    expect "$1: one leave is sent" [ "$(leave_targets)" = '[null]' ]
    expect "$1: ... at once" leave_within 3
    expect "$1: not in line afterwards" not_in_line
    expect "$1: ATTENTION says what to do" out_has "ATTENTION: the join isn't known to have finished"
    expect "$1: watch-only is back on" watch_only_on
    expect "$1: no record" no_record
}
start_fake join-fails
run_e2e --write-record
left_after_a_lost_join "a join that took no place"
start_fake join-lost
run_e2e --write-record
left_after_a_lost_join "a join ChargePoint took, its reply lost and its place not shown"
expect "... and the place was really held" fake_is '.place.joined and .place.left'
start_fake join-dropped
run_e2e --write-record
left_after_a_lost_join "the brain restarted during the join"
expect "... and the place was really held" fake_is '.place.joined and .place.left'
start_fake join-unanswered
run_e2e --write-record
expect "a join answered 502 but taken: one leave is sent" [ "$(leave_targets)" = '[null]' ]
expect "... not in line afterwards" not_in_line
expect "... it exits 1 with watch-only back on" watch_only_on
start_fake join-lost-blind
EXTRA_ENV="BRAIN_E2E_LEAVE_BY_SECONDS=5" run_e2e --write-record
expect "the snapshot can't be read after the join: a leave is sent all the same" [ "$(leave_targets)" = '[null]' ]
expect "... by the limit" leave_within 5
expect "... not in line afterwards" not_in_line
expect "... and ATTENTION, since nothing shows it" out_has "ATTENTION: could not restore the sandbox test account: leave-sent-but-not-confirmed"
# A leave that fails because ChargePoint can't be read proves nothing, though no place shows.
unproved_leave() { # unproved_leave <name>
    expect "$1: exits 1" rc_is 1
    expect "$1: both leaves are sent" [ "$(leave_targets)" = '[null,null]' ]
    expect "$1: ATTENTION, in the brain's own words" out_has "still-in-line(the leave ended failed: Couldn't check ChargePoint first; nothing was sent)"
    expect "$1: it says what to run" out_has "A place may be held even if the dashboard shows none. Run scripts/brain-leave-now.sh now"
    expect "$1: the place is really still held" fake_is '.inLine and .watchOnly'
}
start_fake join-lost-down
run_e2e --write-record
unproved_leave "a lost join, and ChargePoint can't be read"
start_fake join-unseen-down
run_e2e --write-record
unproved_leave "a join that finished with no place shown, and ChargePoint can't be read"
start_fake join-lost-back
run_e2e --write-record
expect "ChargePoint can be read again: a second leave goes" [ "$(leave_targets)" = '[null,null]' ]
expect "... not in line afterwards" not_in_line
expect "... ATTENTION for the join says how the leave ended" out_has "A leave was sent (it ended finished"

echo "- brain 0.3.12+: a join's row ends before its re-read; the run waits for the place"
start_fake reread-after
run_e2e --write-record
expect "a join whose place comes after its row passes" rc_is 0
expect "no ATTENTION for a place that came a moment later" out_lacks "ATTENTION"
expect "not in line afterwards" not_in_line
expect "watch-only is back on" watch_only_on

echo "- a join still running at a failure is waited for, then left"
start_fake join-slow
run_e2e --write-record
expect "a slow join fails the run" rc_is 1
expect "the clean-up leaves once the join settles" [ "$(count_requests '.body.command == "leave"')" -eq 1 ]
expect "not in line afterwards" not_in_line
expect "watch-only is back on" watch_only_on
expect "a slow join writes no record" no_record
expect "no ATTENTION: the snapshot shows the slow join finished" out_lacks "ATTENTION"
start_fake join-stuck
run_e2e
expect "a join that never settles fails the run" rc_is 1
expect "it raises ATTENTION" out_has "ATTENTION"
expect "it still sends the leave at once (it waits behind the join)" \
    [ "$(count_requests '.body.command == "leave"')" -eq 1 ]
expect "watch-only is back on after a stuck join" watch_only_on

echo "- Auto is on only while watch-only is on, and off before any watch-only off"
start_fake autooff-fails
run_e2e --write-record
expect "Auto that won't turn off fails the run" rc_is 1
expect "it fails join-and-auto-on-off" out_has "FAIL  join-and-auto-on-off"
expect "it raises ATTENTION" out_has "ATTENTION"
expect "it never turns watch-only off while Auto is on" no_violations
expect "it sends no leave (the leave needs watch-only off)" [ "$(count_requests '.body.command == "leave"')" -eq 0 ]
expect "watch-only stays on" watch_only_on
expect "it writes no record" no_record
start_fake leave-fails
run_e2e --write-record
expect "a failed leave fails the run" rc_is 1
expect "it fails leave-and-clean" out_has "FAIL  leave-and-clean"
expect "it raises ATTENTION for the place it couldn't leave" out_has "ATTENTION"
expect "a failed leave: no violation" no_violations
expect "a failed leave: watch-only is back on" watch_only_on
expect "a failed leave: Auto is off" auto_off
start_fake run-lingers
run_e2e --write-record
expect "a run that doesn't end after the leave fails the run" rc_is 1
expect "it fails leave-and-clean" out_has "FAIL  leave-and-clean"
expect "it raises ATTENTION for the run" out_has "ATTENTION"
expect "a lingering run: watch-only is on" watch_only_on
expect "a lingering run: no record" no_record

echo "- a leave that names its target and is refused: a plain leave at once, and the step fails (QA-183)"
for case in target-wrong target-now-offer target-400 target-500; do
    start_fake "$case"
    run_e2e --write-record
    expect "$case: the run fails" rc_is 1
    expect "$case: it fails leave-and-clean, naming the target" out_has "FAIL  leave-and-clean: the leave naming its target"
    expect "$case: exactly two leaves, the second with no target" \
        [ "$(leave_targets | jq -c '[length, .[0] != null, .[1] == null]')" = '[2,true,true]' ]
    expect "$case: the plain leave follows within 2 s" awk -v d="$(leave_to_leave)" 'BEGIN { exit !(d <= 2) }'
    expect "$case: one join only" [ "$(count_requests '.body.command == "join"')" -eq 1 ]
    expect "$case: not in line afterwards" not_in_line
    expect "$case: nothing left for ATTENTION" out_lacks "ATTENTION"
    expect "$case: watch-only is back on" watch_only_on
    expect "$case: no Auto/watch-only violation" no_violations
    expect "$case: no record" no_record
done
start_fake target-wrong
run_e2e
expect "a wrong target: the brain's own words are reported" out_has "The offer changed — check again"
start_fake target-wrong
EXTRA_ENV="BRAIN_E2E_POLL_SECONDS=4" run_e2e
expect "a refusal is seen at the in-line pace, not the slower one after a leave" \
    awk -v d="$(leave_to_leave)" 'BEGIN { exit !(d <= 3.5) }'
start_fake target-missing
run_e2e --write-record
expect "no target to name while in line fails the step" out_has "FAIL  leave-and-clean: the snapshot named no target"
expect "no target: one plain leave" [ "$(leave_targets)" = '[null]' ]
expect "no target: not in line afterwards" not_in_line
expect "no target: watch-only is back on" watch_only_on
expect "no target: no record" no_record
start_fake no-leave-target
run_e2e
expect "a brain that takes no target is left as before (passes)" rc_is 0
expect "... with one plain leave" [ "$(leave_targets)" = '[null]' ]
expect "... and the run says so" out_has "this brain takes no target with a leave"

echo "- nothing but the sandbox's own role may stop the plain leave (review of #324)"
# refused-*: the target is refused first. line-*: the run stops before check 9.
for case in line-502 line-502-once refused-502 refused-502-once refused-hangs refused-role-502 refused-role-hangs; do
    start_fake "$case"
    run_e2e --write-record
    expect "$case: the run fails" [ "$RC" -ne 0 ]
    expect "$case: not in line afterwards" not_in_line
    expect "$case: the last leave is plain" [ "$(leave_targets | jq -c 'length > 0 and .[-1] == null')" = true ]
    expect "$case: the plain leave goes within 8 s of the join" \
        awk -v d="$(join_to_last_leave)" 'BEGIN { exit !(d <= 8) }'
    expect "$case: nothing left for ATTENTION" out_lacks "ATTENTION"
    expect "$case: watch-only is back on" watch_only_on
    expect "$case: Auto is off" auto_off
    expect "$case: no Auto/watch-only violation" no_violations
    expect "$case: production is only read" production_read_only
    expect "$case: no record" no_record
done
start_fake refused-502
run_e2e
expect "production is not read from watch-only off to the last leave" [ "$(production_reads_on_the_way_out)" = 0 ]
expect "... and is read again after it" [ "$(production_reads_after_the_leave)" -ge 1 ]
expect "the sandbox's role is read right before the plain leave" [ "$(call_before_last_leave)" = GET:brain ]
start_fake refused-role-502
run_e2e
expect "a role that can't be read is asked for again in the same step (1, not 65)" rc_is 1
start_fake refused-role-gone
run_e2e
expect "a role that can't be read at all stops the plain leave" [ "$(leave_targets | jq -c '[length, .[0] != null]')" = '[1,true]' ]
expect "... and raises ATTENTION" out_has "ATTENTION"
start_fake refused-role-production
run_e2e
expect "a role that is no longer sandbox stops the plain leave" \
    [ "$(leave_targets | jq -c '[length, .[0] != null]')" = '[1,true]' ]
expect "... and raises ATTENTION" out_has "ATTENTION"

echo "- a leave that finished but did not take is sent again, and only a place seen gone counts"
start_fake leave-ignored-once
run_e2e --write-record
expect "the run fails" rc_is 1
expect "it says the place stayed" out_has "FAIL  leave-and-clean: the leave finished, but the place is still there"
expect "a second, plain leave goes" [ "$(leave_targets | jq -c '[length, .[0] != null, .[1] == null]')" = '[2,true,true]' ]
expect "not in line afterwards" not_in_line
expect "nothing left for ATTENTION" out_lacks "ATTENTION"
expect "watch-only is back on" watch_only_on
expect "no record" no_record
start_fake leave-ignored
run_e2e
expect "a place that never goes raises ATTENTION" out_has "still-in-line"
expect "... after two more leaves, no more" [ "$(leave_targets | jq -c length)" = 3 ]
expect "... with watch-only back on" watch_only_on

echo "- a leave naming its target that doesn't end is waited for only until the plain leave is due"
start_fake target-hangs
EXTRA_ENV="BRAIN_E2E_WAIT_SECONDS=60 BRAIN_E2E_LEAVE_BY_SECONDS=11" run_e2e
expect "the plain leave is sent by then, and not much sooner" awk -v d="$(join_to_last_leave)" 'BEGIN { exit !(d >= 9 && d <= 11) }'
expect "the check fails as not tested" out_has "FAIL  leave-and-clean: NOT TESTED: the leave naming its target"
expect "the target was named first" [ "$(leave_targets | jq -c '[length, .[0] != null, .[1] == null]')" = '[2,true,true]' ]
expect "not in line afterwards" not_in_line
start_fake ok
EXTRA_ENV="BRAIN_E2E_LEAVE_BY_SECONDS=5" run_e2e
expect "too late for two leaves: the plain one goes at once" [ "$(leave_targets)" = '[null]' ]
expect "... and the check fails, saying why" out_has "FAIL  leave-and-clean: NOT TESTED: too late after the join"
expect "... not in line afterwards" not_in_line

echo "- out of line within 30 s of the join, with the real limits, at 20 ms, 150 ms and 1 s per call"
# ChargePoint's own times are the slowest seen live: a join 5.9 s, a leave 5.9 s, a re-read 2.5 s. At
# 1 s the calls slow down with the join: a Home Assistant that slow before it is not joined on at all.
SLOW_FROM_JOIN="--delay 1 --delay-from join"
IN_TIME_CASES="ok target-wrong target-now-offer target-hangs target-400 target-missing no-leave-target offer-after-join
line-502 refused-502 refused-role-502 leave-ignored-once autoon-fails-then-prod-hold join-takes-9.7 snapshot-hangs
join-lost join-dropped"

# timed_run <scenario> <pace words>: one run at the real limits in its own shell; writes $TIMED/<name>.
timed_run() (
    trap stop_fake EXIT
    FAKE_PID=""
    local scenario="$1" join=5.9
    [ "$scenario" = join-takes-9.7 ] && scenario=ok && join=9.7
    FAKE_PACE="$2 --live-times $join 5.9 2.5"
    start_fake "$scenario"
    EXTRA_ENV="BRAIN_E2E_POLL_SECONDS=5 BRAIN_E2E_WAIT_SECONDS=60" run_e2e
    {
        printf '%s\n' "$OUT"
        printf 'RC %s\n' "$RC"
        printf 'STATE %s\n' "$(fake_state)"
        printf 'SENT %s\n' "$(jq -sc '([.[] | select(.body.command == "join")][0].t) as $j | {join: $j,
            plain: [.[] | select(.body.command == "leave" and .body.target == null) | .t - $j],
            named: [.[] | select(.body.target != null) | .t - $j]}' "$REQUEST_LOG")"
    } >"$3"
)

wait_all() { # wait_all <pids>
    local pid
    for pid in $1; do wait "$pid" || true; done
}
timed_state() { sed -n 's/^STATE //p' <<<"$OUT" | jq -e "$1"; }
timed_sent() { sed -n 's/^SENT //p' <<<"$OUT" | jq -e "$1"; }
left_after_join() { # seconds from the join sent to the place gone at ChargePoint, for the messages
    jq -n --argjson s "$(sed -n 's/^STATE //p' <<<"$OUT")" --argjson j "$(timed_sent .join)" '(($s.place.left // 1e12) - $j) * 10 | round / 10'
}

for pace in "--delay 0.02" "--delay 0.15" "$SLOW_FROM_JOIN" "--delay 1 --delay-from leave"; do
    TIMED="$(mktemp -d "$WORK/timed.XXXXXX")"
    # Four side by side: each takes about 30 s, nearly all of it waiting. More would slow each other down.
    TIMED_JOBS=""
    for case in $IN_TIME_CASES; do
        timed_run "$case" "$pace" "$TIMED/$case" &
        TIMED_JOBS="$TIMED_JOBS $!"
        [ "$(wc -w <<<"$TIMED_JOBS")" -lt 4 ] || { wait_all "$TIMED_JOBS"; TIMED_JOBS=""; }
    done
    wait_all "$TIMED_JOBS"
    for case in $IN_TIME_CASES; do
        OUT="$(cat "$TIMED/$case")"
        name="$pace, $case"
        echo "       $name: left $(left_after_join) s after the join; sent $(timed_sent '{plain, named}' | jq -c 'map_values(map(. * 10 | round / 10))')"
        expect "$name: a join was sent" timed_sent '.join != null'
        # At 1 s a call from the join on there is no time for a target: the plain leave is the first one.
        # One that ChargePoint confirms and ignores is only seen too late for a second to end in time.
        if [ "$case" = leave-ignored-once ] && [ "$pace" = "$SLOW_FROM_JOIN" ]; then
            expect "$name: a second leave goes, and it is out" timed_sent '.plain | length == 2'
            continue
        fi
        expect "$name: out of line within 30 s of the join" awk -v d="$(left_after_join)" 'BEGIN { exit !(d <= 30) }'
        expect "$name: not in line, watch-only on, Auto off, never both" \
            timed_state '(.inLine | not) and .watchOnly and (.auto | not) and .violations == 0'
        # (One sent because a leave ChargePoint had confirmed didn't take is later; 30 s above still holds.)
        [ "$case" = leave-ignored-once ] ||
            expect "$name: the first plain leave, if any, is sent by 17 s" timed_sent '(.plain | length) == 0 or .plain[0] <= 17'
        expect "$name: a target is only named by 12 s" timed_sent '.named | all(. <= 12)'
        case "$case" in
            snapshot-hangs) ;; # Out of line, and it says it couldn't see it.
            join-lost | join-dropped) expect "$name: ATTENTION for the join" out_has "ATTENTION: the join isn't known to have finished" ;;
            *) expect "$name: nothing left for ATTENTION" out_lacks "ATTENTION" ;;
        esac
    done
done

echo "- the usual live times: a leave naming its target passes; calls over 1 s: no join at all"
FAKE_PACE="--delay 0.15 --live-times 5.9 4.6 2.5"
start_fake ok
EXTRA_ENV="BRAIN_E2E_POLL_SECONDS=5 BRAIN_E2E_WAIT_SECONDS=60" run_e2e --write-record
expect "it passes" rc_is 0
expect "with one leave, naming its target" [ "$(leave_targets | jq -c '[length, .[0] != null]')" = '[1,true]' ]
FAKE_PACE="--delay 1.1"
start_fake ok
EXTRA_ENV="BRAIN_E2E_WAIT_SECONDS=60" run_e2e --write-record
FAKE_PACE=""
expect "over 1 s a call: the run fails" rc_is 1
expect "... saying it does not join, and why" out_has "not joining: a snapshot took"
expect "... and no join is sent" [ "$(count_requests '.body.command == "join" or .body.command == "leave"')" -eq 0 ]
expect "... with watch-only back on" watch_only_on

echo "- the trial in two parts: A is everything with a plain leave, B a join and only the named leave"
# As on the sandbox (one ChargePoint call per 3 s, two saved up before the join): the join ends at 2.6 s, the
# place shows 3.8 s later, and the read the run starts with takes 3 s more. A leave waits behind it.
PART_COMMIT="$(printf 'c%.0s' $(seq 40))"
PART_ENV="BRAIN_E2E_POLL_SECONDS=1 BRAIN_E2E_WAIT_SECONDS=60 BRAIN_E2E_SCRIPT_COMMIT=$PART_COMMIT"
parts_state() { echo "$CASE_DIR/state/parts"; }
commands_sent() { jq -sc '[.[] | select(.path | endswith("/command")) | .body.command]' "$REQUEST_LOG"; }
saved_part() { jq -e "$2" "$(find "$(parts_state)" -name "2*-$1.json" | sort | tail -1)"; } # saved_part <a|b> <filter>
# given_part_a [jq change] [minutes since its join] [last]: a passed part A as the script saved one (PART_A, below).
given_part_a() {
    mkdir -p "$(parts_state)"
    jq --argjson at "$(($(date +%s) - ${2:-40} * 60))" "(.joinSentAt = (\$at | todateiso8601)) | ${1:-.}" "$PART_A" >"$(parts_state)/a.json"
    echo "${3:-a-saved}" >"$(parts_state)/last"
}
part_b() { # part_b <scenario> <leave seconds> <profile seconds>: B after a good A
    FAKE_PACE="--delay 0.1 --live-times 2.6 $2 3.8 --profile $3"
    start_fake "$1"
    FAKE_PACE=""
    given_part_a
    EXTRA_ENV="$PART_ENV" run_e2e --part b
    local name="B, $1 ($2 s, $3 s)"
    expect "$name: one join" [ "$(count_requests '.body.command == "join"')" -eq 1 ]
    expect "$name: not in line, watch-only on, Auto never on" \
        fake_is '(.inLine | not) and .watchOnly and (.auto | not) and .violations == 0'
    # shellcheck disable=SC2016 # jq's variables
    expect "$name: the plain leave, if any, is sent by 17 s" \
        jq -se '([.[] | select(.body.command == "join")][0].t) as $j
            | [.[] | select(.body.command == "leave" and .body.target == null) | .t - $j] | all(. <= 17)' "$REQUEST_LOG"
    expect "$name: nothing left for ATTENTION" out_lacks "ATTENTION"
    if [ "$RC" != 0 ]; then
        expect "$name: no record" no_record
        expect "$name: saved as not passed" saved_part b '.passed == false'
        expect "$name: its A is used up" [ "$(cat "$(parts_state)/last")" = b-started ]
    fi
}
both_leaves() { [ "$(leave_targets | jq -c '[length, .[0] != null, .[1] == null]')" = '[2,true,true]' ]; }

FAKE_PACE="--delay 0.1 --live-times 2.6 4 3.8 --profile 3"
start_fake ok
FAKE_PACE=""
EXTRA_ENV="$PART_ENV" run_e2e --part a
expect "A passes" rc_is 0
expect "A: one plain leave" [ "$(leave_targets)" = '[null]' ]
expect "A: every check, the leave under its own name" saved_part a '[.checks[].name] == ["health-version","account-is-test",
    "isolation-not-bound","sign-in-state","check-plugs","location-search","settings-round-trip","join-and-auto-on-off",
    "plain-leave-and-clean","no-secrets-in-log","production-untouched"] and all(.checks[]; .result == "passed")'
expect "A: it writes no record" no_record
expect "A: saved with its commit, image and join" saved_part a \
    ".passed and .scriptCommit == \"$PART_COMMIT\" and .version == \"0.3.0\" and (.imageDigest | startswith(\"sha256:\")) and (.joinSentAt | test(\"^[0-9T:-]{19}[.][0-9]{3}Z\$\"))"
expect "A: saved with ChargePoint's answer to the leave" saved_part a \
    '[.commands[] | select(.command == "leave") | .outcome, .calls[-1].call, .calls[-1].status] == ["finished", "leave", "200"]'
PART_A="$WORK/part-a.json"
cp "$(parts_state)/a.json" "$PART_A"
no_ids_in() { ! grep -qE "acc_|$FAKE_TOKEN|$FAKE_EMAIL|[0-9a-f]{8}-[0-9a-f]{4}-|https?:|127\.0" "$1"; }
expect "A: the data hold no id, token, email or address" no_ids_in "$PART_A"
: >"$REQUEST_LOG"
rm -f "$CASE_DIR/state/runs"
EXTRA_ENV="$PART_ENV" run_e2e --part b
expect "B right after A is refused: 32 minutes" rc_is 75
expect "... saying so, before any call" out_has "at least 32 min must pass"
expect "... and nothing was sent" [ "$(count_requests 'true')" -eq 0 ]
expect "... and A is still good" [ "$(cat "$(parts_state)/last")" = a-saved ]

part_b ok 4 3
expect "B in time: it passes" rc_is 0
expect "B: only a plug check before the join, and nothing between the join and the leave" \
    [ "$(commands_sent)" = '["checkPlugs","watchOnlyOff","join","leave","watchOnlyOn"]' ]
expect "B: one leave, naming its target" [ "$(leave_targets | jq -c '[length, .[0] != null]')" = '[1,true]' ]
RECORD="$CASE_DIR/releases/0.3.0.json"
# shellcheck disable=SC2016 # jq's variables
expect "B: the record names both parts and their data" jq -e --arg c "$PART_COMMIT" \
    --arg a "$(shasum -a 256 "$(parts_state)/a.json" | cut -d' ' -f1)" '
    (keys == ["imageDigest","parts","runAt","runner","sandboxE2E","scriptCommit","version"]) and .scriptCommit == $c
    and [.parts[].part] == ["a","b"] and .parts[0].dataSha256 == $a and (.parts[1].dataSha256 | test("^[0-9a-f]{64}$"))
    and all(.parts[].checks[]; .result == "passed")' "$RECORD"
expect "B: the record holds no id, token, email or address" no_ids_in "$RECORD"
expect "B: its data hold no id, token, email or address" no_ids_in "$(find "$(parts_state)" -name '2*-b.json')"
cp "$RECORD" "$WORK/two-parts.json"
# The gate on the record B wrote, its commit made the gate repository's own.
two_part_gate() {
    local gate rel
    gate="$(mktemp -d "$WORK/gate2.XXXXXX")"
    mkdir -p "$gate/scripts" "$gate/ha/hearth_brain" "$gate/ha/hearth_brain_sandbox" "$gate/ha/releases" "$gate/bin"
    for rel in scripts/brain-promote.sh scripts/brain-e2e.sh ha/hearth_brain_sandbox/config.yaml; do cp "$REPO_ROOT/$rel" "$gate/$rel"; done
    sed 's/^version: ".*"$/version: "0.3.0"/' "$REPO_ROOT/ha/hearth_brain/config.yaml" >"$gate/ha/hearth_brain/config.yaml"
    git -C "$gate" init -q && git -C "$gate" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m t
    jq --arg c "$(git -C "$gate" rev-parse HEAD)" --argjson back "$1" '.scriptCommit = $c | .parts |= map(.scriptCommit = $c)
        | .parts[0].joinSentAt |= (.[19:] as $rest | .[0:19] + "Z" | fromdateiso8601 + $back | todateiso8601 | .[0:19] + $rest)' "$WORK/two-parts.json" >"$gate/ha/releases/0.3.0.json"
    # shellcheck disable=SC2016 # the fake curl's own variables
    printf '#!/usr/bin/env bash\ncase "${*: -1}" in\n*/token*) echo "{\\"token\\":\\"t\\"}" ;;\n*) printf "docker-content-digest: %%s\\r\\n\\r\\n" "$FAKE_DIGEST" ;;\nesac\n' >"$gate/bin/curl"
    chmod +x "$gate/bin/curl"
    set +e
    OUT="$(PATH="$gate/bin:$PATH" FAKE_DIGEST="$FAKE_DIGEST" bash "$gate/scripts/brain-promote.sh" --check 2>&1)"
    RC=$?
    set -e
}
rm -f "$CASE_DIR/state/runs"
: >"$REQUEST_LOG"
EXTRA_ENV="$PART_ENV" run_e2e --part b
expect "a second B with the same A is refused" rc_is 75
expect "... before any call" [ "$(count_requests 'true')" -eq 0 ]

two_part_gate 0
expect "the promotion gate accepts the record B wrote" rc_is 0
two_part_gate 600
expect "... and refuses it with joins 30 minutes apart" rc_is 1

# The gap between the joins, to the millisecond (QA-419), in part B's preflight and in the record it writes: the
# library alone, with its clock set. The parts are the two that passed above.
GAP_B="$(find "$(parts_state)" -name '2*-b.json' | sort | tail -1)"
gap_case() { # gap_case <preflight|record> <A's joinSentAt> <B's join or now, epoch ms>
    local dir
    dir="$(mktemp -d "$WORK/gap.XXXXXX")"
    mkdir -p "$dir/state/parts"
    jq --arg at "$2" '.joinSentAt = $at' "$PART_A" >"$dir/state/parts/a.json"
    echo a-saved >"$dir/state/parts/last"
    set +e
    # shellcheck disable=SC2016 # the inner shell's variables
    OUT="$(env -i PATH="$PATH" DIR="$dir" WHAT="$1" AT_MS="$3" B="$GAP_B" LIB="$E2E_DIR/lib/parts.sh" SCRIPT="$SCRIPT" \
        COMMIT="$PART_COMMIT" bash -c '
        set -euo pipefail
        say() { echo "$*"; }
        warn() { echo "$*" >&2; }
        refuse() { echo "$2" >&2; exit "$1"; }
        now_ms() { echo "$AT_MS"; }
        now_epoch() { echo "$((AT_MS / 1000))"; }
        PYTHON=python3 EXIT_CONFIG=78 EXIT_TEMPFAIL=75 EXIT_CHECK_FAILED=1 TEST_HARNESS=1 PART=b
        BRAIN_E2E_SCRIPT_COMMIT="$COMMIT" STATE_DIR="$DIR/state" RELEASES_DIR="$DIR/releases" BRAIN_VERSION=0.3.0
        . "$LIB"
        [ "$WHAT" = record ] || { prepare_part; exit; }
        eval "$(awk "/^readonly PART_[AB]_CHECKS=\"/ { on = 1 } on { print } on && /\"\$/ { on = 0 }" "$SCRIPT")"
        jq --arg at "$(iso_of_ms "$AT_MS")" ".joinSentAt = \$at" "$B" >"$DIR/b.json"
        PART_A_FILE="$DIR/state/parts/a.json" PART_FILE="$DIR/b.json"
        write_two_part_record' 2>&1)"
    RC=$?
    set -e
    GAP_DIR="$dir"
}
# 1798065300 is 2026-12-23T22:35:00Z, so 32 minutes later is 1798067220.
for what in preflight record; do
    code=75
    [ "$what" = preflight ] || code=1
    gap_case "$what" 2026-12-23T22:35:00.000Z 1798067220000
    expect "$what, joins 32 min apart to the millisecond: good" rc_is 0
    gap_case "$what" 2026-12-23T22:35:00.999Z 1798067220999
    expect "$what, the same late in the second: good" rc_is 0
    gap_case "$what" 2026-12-23T22:35:00.008Z 1798067220009
    expect "$what, a millisecond more: good" rc_is 0
    gap_case "$what" 2026-12-23T22:35:00.500Z 1798067220499
    expect "$what, a millisecond short: refused" rc_is "$code"
    gap_case "$what" 2026-12-23T22:35:00.999Z 1798067220000
    expect "$what, 32 min in whole seconds but really short: refused" rc_is "$code"
    expect "... for the gap, not as unreadable" out_lacks "can't be read"
    gap_case "$what" 2026-12-23T22:35:00Z 1798067220000
    expect "$what, a join in whole seconds counts as late in its second: refused" rc_is "$code"
    gap_case "$what" 2026-12-23T22:35:00Z 1798067220999
    expect "$what, a join in whole seconds, far enough apart: good" rc_is 0
    gap_case "$what" 2026-12-23T22:35:00.250Z 1798151700250
    expect "$what, 24 h to the millisecond: good" rc_is 0
    gap_case "$what" 2026-12-23T22:35:00.250Z 1798151700251
    expect "$what, a millisecond over 24 h: refused" rc_is "$code"
done
gap_case record 2026-12-23T22:35:00.123Z 1798067223045
expect "the record keeps both joins to the millisecond" jq -e '[.parts[].joinSentAt]
    == ["2026-12-23T22:35:00.123Z", "2026-12-23T23:07:03.045Z"]' "$GAP_DIR/releases/0.3.0.json"
# A `date` without %N: the clock still counts milliseconds.
mkdir -p "$WORK/old-date"
# shellcheck disable=SC2016 # the fake date's own variables
printf '#!/bin/sh\ncase "$1" in +%%s.%%N) echo "$(/bin/date +%%s).N" ;; *) exec /bin/date "$@" ;; esac\n' >"$WORK/old-date/date"
chmod +x "$WORK/old-date/date"
# shellcheck disable=SC2016 # the inner shell's variables
expect "a date without %N: still milliseconds" env PATH="$WORK/old-date:$PATH" LIB="$E2E_DIR/lib/guard.sh" bash -c '
    . "$LIB"; PYTHON=python3
    for _ in 1 2 3; do t="$(now_ms)"; [[ "$t" =~ ^[0-9]{13}$ ]] || exit 1; [ "${t:10}" = 000 ] || exit 0; sleep 0.01; done; exit 1'

part_b target-late 4 3
expect "B, the target shows 2 s after the place: it waits for it and passes" rc_is 0
expect "... with one leave, naming it" [ "$(leave_targets | jq -c '[length, .[0] != null]')" = '[1,true]' ]
part_b target-missing 4 3
expect "B, the target never shows: not passed" rc_is 1
expect "... with one plain leave" [ "$(leave_targets)" = '[null]' ]
part_b no-leave-target 4 3
expect "B, a brain that takes no target: not passed" rc_is 1
part_b ok 6.3 4
expect "B late, ChargePoint's OK before the plain leave's first call: it passes" rc_is 0
expect "... though the plain leave was sent" both_leaves
expect "... and it says so" out_has "ChargePoint confirmed it before the plain leave"
for case in late-overlap late-too-close late-no-call late-not-ok late-odd-line late-no-timeline; do
    part_b "$case" 6.3 4
    expect "B, $case: not passed" rc_is 1
    expect "B, $case: NOT TESTED" out_has "FAIL  named-leave-and-clean: NOT TESTED: the leave naming its target"
    expect "B, $case: saved as not tested" saved_part b '[.checks[] | select(.name == "named-leave-and-clean").result] == ["not-tested"]'
    expect "B, $case: both leaves were sent" both_leaves
done
part_b target-wrong 4 3
expect "B, the named leave refused in time, the plain one works: not passed" rc_is 1
expect "... naming the refusal" out_has "FAIL  named-leave-and-clean: the leave naming its target failed"
part_b target-wrong 4 11
expect "B, the named leave refused late, the plain one works: not passed" rc_is 1
part_b target-hangs 4 3
expect "B, the named leave never ends, the plain one works: not passed" rc_is 1
part_b offer-after-join 4 3
expect "B, an offer: left at once, not passed" rc_is 1
expect "... with one plain leave" [ "$(leave_targets)" = '[null]' ]

echo "- a part counts only when its data show the join and the leave"
part_quickly() { # part_quickly <a|b> <scenario>
    FAKE_PACE="--delay 0.02 --live-times 1 1 1"
    start_fake "$2"
    FAKE_PACE=""
    [ "$1" = a ] || given_part_a
    EXTRA_ENV="$PART_ENV" run_e2e --part "$1"
}
for case in timeline-502 snapshot-502; do
    for part in a b; do
        part_quickly "$part" "$case"
        expect "$part, $case: not passed" rc_is 1
        expect "$part, $case: it says why" out_has "part $part doesn't count: its data don't show"
        expect "$part, $case: saved as not passed" saved_part "$part" '.passed == false and all(.checks[]; .result == "passed")'
        expect "$part, $case: no record" no_record
        expect "$part, $case: no B can follow" [ "$(cat "$(parts_state)/last")" = "$part-started" ]
    done
done
for case in timeline-502-once snapshot-502-once timeline-long; do
    part_quickly a "$case"
    expect "a, $case: passes" rc_is 0
    expect "a, $case: the join's call is in its data" saved_part a \
        '[.commands[] | select(.command == "join") | .outcome, .calls[-1].status] == ["finished", "200"]'
done
FAKE_PACE="--delay 0.02 --live-times 1 1 1"
start_fake ok
FAKE_PACE=""
given_part_a '.commands |= map(select(.command != "leave"))'
EXTRA_ENV="$PART_ENV" run_e2e --part b
expect "an A whose data lack the leave: no record" no_record
expect "... and it says why" out_has "a part's data don't show its join and its leave"
start_fake ok
given_part_a
printf '%s\n%s\n' "$(date +%s)" "$(date +%s)" >"$CASE_DIR/state/runs"
EXTRA_ENV="$PART_ENV" run_e2e --part a
expect "an A over the hourly limit is refused" rc_is 75
expect "... and the A before it is still good" [ "$(cat "$(parts_state)/last")" = a-saved ]

echo "- part B is refused before any call unless its A fits"
refused_b() { # refused_b <what> [change] [minutes] [last]
    start_fake ok
    given_part_a "${@:2}"
    EXTRA_ENV="$PART_ENV" run_e2e --part b
    expect "$1: refused" rc_is 75
    expect "$1: before any call" [ "$(count_requests 'true')" -eq 0 ]
    expect "$1: no record" no_record
}
refused_b "31 minutes" . 31
refused_b "over 24 h" . 1441
refused_b "another commit" '.scriptCommit = "d" * 40'
refused_b "an A that didn't pass" '.passed = false'
refused_b "a B in A's place" '.part = "b"'
refused_b "an A that never ended" . 40 1766500000
refused_b "an A that had its B" . 40 b-started
refused_b "an unreadable A" 'del(.joinSentAt)'
start_fake ok
EXTRA_ENV="$PART_ENV" run_e2e --part b
expect "no A at all: refused" rc_is 75
for change in '.version = "0.2.9"' '.imageDigest = "sha256:" + "e" * 64'; do
    start_fake ok
    given_part_a "$change"
    EXTRA_ENV="$PART_ENV" run_e2e --part b
    expect "A had $change: fails before the join" rc_is 1
    expect "... with no join" [ "$(count_requests '.body.command == "join"')" -eq 0 ]
    expect "... no record" no_record
done
for change in '.checks[8].result = "not-tested"' '.checks |= .[:-1]' '.checks[8].name = "leave-and-clean"'; do
    FAKE_PACE="--delay 0.1 --live-times 1 1 1"
    start_fake ok
    FAKE_PACE=""
    given_part_a "$change"
    EXTRA_ENV="$PART_ENV" run_e2e --part b
    expect "A's results changed ($change): no record" no_record
    expect "... and it says why" out_has "not every check of both parts passed"
done
start_fake join-fails
EXTRA_ENV="$PART_ENV" run_e2e --part a
expect "an A that fails: saved as not passed" saved_part a '.passed == false'
expect "... and no B can follow it" [ "$(cat "$(parts_state)/last")" != a-saved ]
start_fake ok
EXTRA_ENV="BRAIN_E2E_SCRIPT_COMMIT=short" run_e2e --part a
expect "a commit that isn't a full one is refused" rc_is 78
start_fake ok
run_e2e --part a --write-record
expect "--part with --write-record is refused" rc_is 64
run_e2e --part c
expect "--part c is refused" rc_is 64
expect "... before any call" [ "$(count_requests 'true')" -eq 0 ]
# A worktree with changes: the script from a repository of its own, once clean and once not.
DIRTY="$(mktemp -d "$WORK/dirty.XXXXXX")"
mkdir -p "$DIRTY/ha" "$DIRTY/scripts"
cp -R "$REPO_ROOT/scripts/brain-e2e.sh" "$REPO_ROOT/scripts/brain-e2e" "$DIRTY/scripts/"
cp -R "$REPO_ROOT/ha/hearth_brain" "$DIRTY/ha/"
git -C "$DIRTY" init -q && git -C "$DIRTY" add -A &&
    git -C "$DIRTY" -c user.name=t -c user.email=t@example.invalid commit -qm t
SCRIPT_WAS="$SCRIPT"
SCRIPT="$DIRTY/scripts/brain-e2e.sh"
start_fake join-fails
run_e2e --part a
expect "a clean worktree: part A runs, and names its commit" saved_part a ".scriptCommit == \"$(git -C "$DIRTY" rev-parse HEAD)\""
echo x >"$DIRTY/new-file"
start_fake ok
run_e2e --part a
expect "a worktree with a new file: refused" rc_is 78
expect "... before any call" [ "$(count_requests 'true')" -eq 0 ]
SCRIPT="$SCRIPT_WAS"

echo "- brain-leave-now.sh: the place of a run that was killed"
# held_place <scenario> [seconds since the join]: the fake as a killed run leaves it, in line, watch-only
# off ("auto": watch-only on and Auto on).
held_place() {
    FAKE_PACE="--live-times 1 1 1"
    start_fake "$1"
    FAKE_PACE=""
    local word words="watchOnlyOff join" wait="${2:-2.5}"
    [ "$wait" = auto ] && words="$words watchOnlyOn autoOn" && wait=3
    for word in $words; do
        curl -sS --noproxy '*' -o /dev/null -H "Authorization: Bearer $FAKE_TOKEN" -H 'Content-Type: application/json' \
            -d "$(jq -cn --arg c "$word" --arg id "$(python3 -I -c 'import uuid; print(uuid.uuid4())')" \
                '{command: $c, source: "dashboard", requestId: $id} + (if $c == "watchOnlyOff" then {confirmed: true} else {} end)')" \
            "$FAKE_URL/api/hearth_brain/sandbox/admin/accounts/acc_7K3M9QZP/command"
    done
    sleep "$wait"
    : >"$REQUEST_LOG"
}
leave_by_hand() {
    set +e
    OUT="$(env -i PATH="$PATH" HOME="$CASE_DIR" TMPDIR="$CASE_DIR" HEARTH_HA_URL="$FAKE_URL" HEARTH_HA_TOKEN="$FAKE_TOKEN" \
        BRAIN_LEAVE_NOW_WAIT_SECONDS=6 BRAIN_LEAVE_NOW_RETRY_SECONDS=2 bash "$LEAVE_NOW" 2>&1)"
    RC=$?
    set -e
}
sent_words() { jq -sc '[.[] | select(.body.command) | .body.command]' "$REQUEST_LOG"; }
# Seconds between the last two snapshots before watch-only went on, and that no earlier one was trusted.
last_looks_apart() {
    jq -s '([.[] | select(.body.command == "watchOnlyOn")][0].t) as $on
        | [.[] | select((.path | endswith("/snapshot")) and .t < $on) | .t] | .[-1] - .[-2]' "$REQUEST_LOG"
}
held_place ok
leave_by_hand
expect "it exits 0" rc_is 0
expect "it says OUT OF LINE" out_has "OUT OF LINE"
expect "... and to look once in the ChargePoint app" out_has "Look once in the ChargePoint app too"
expect "Auto off, watch-only off, leave, watch-only on" [ "$(sent_words)" = '["autoOff","watchOnlyOff","leave","watchOnlyOn"]' ]
expect "the last two looks are 3 s apart" awk -v d="$(last_looks_apart)" 'BEGIN { exit !(d >= 3) }'
expect "not in line, watch-only on" fake_is '(.inLine | not) and .watchOnly'
expect "production gets nothing" [ "$(count_requests '.path | contains("/production/")')" -eq 0 ]
expect "the token is never shown" out_lacks "$FAKE_TOKEN"
held_place join-slow 0
leave_by_hand
expect "a join still running: its leave waits behind it, and it is out" rc_is 0
expect "... really out of line" fake_is '(.inLine | not) and .watchOnly and .place.left > .place.joined'
held_place leave-ignored-once
leave_by_hand
expect "a leave that didn't take is sent again" [ "$(sent_words)" = '["autoOff","watchOnlyOff","leave","watchOnlyOff","leave","watchOnlyOn"]' ]
expect "... then it is out" rc_is 0
held_place leave-blinks
leave_by_hand
expect "one look without the place is not enough: it leaves again" [ "$(leave_targets)" = '[null,null]' ]
expect "... then it is out" fake_is '.inLine | not'
held_place leave-ignored
leave_by_hand
expect "a place that stays is NOT CONFIRMED (1)" rc_is 1
expect "... it says so" out_has "NOT CONFIRMED"
expect "... with what to do next" out_has "/dashboard/brain-sandbox"
expect "... never OUT OF LINE" out_lacks "OUT OF LINE,"
expect "... after 3 leaves, with watch-only on" fake_is '.watchOnly and .inLine'
held_place join-lost-down
leave_by_hand
expect "a lost join, and ChargePoint can't be read: exits 1" rc_is 1
expect "... STILL UNKNOWN, in the brain's own words" out_has "STILL UNKNOWN: no leave could show whether the place is gone. The last of 3 ended failed: Couldn't check ChargePoint first; nothing was sent"
expect "... never OUT OF LINE" out_lacks "OUT OF LINE,"
expect "... with what to do next" out_has "Wait 2 minutes and run this script again"
expect "... after 3 leaves, 2 s apart here" [ "$(jq -s '[.[] | select(.body.command == "leave") | .t] | length == 3 and .[1] - .[0] >= 2 and .[2] - .[1] >= 2' "$REQUEST_LOG")" = true ]
expect "... the place is really still held, watch-only on" fake_is '.inLine and .watchOnly'
held_place join-lost-back
leave_by_hand
expect "ChargePoint can be read again: OUT OF LINE after the second leave" rc_is 0
expect "... two leaves" [ "$(leave_targets)" = '[null,null]' ]
expect "... really out of line" fake_is '(.inLine | not) and .watchOnly'
held_place join-fails
leave_by_hand
expect "nothing held: the brain's \"Not in line\" is enough" rc_is 0
expect "... after one leave" [ "$(leave_targets)" = '[null]' ]
held_place leave-stuck
leave_by_hand
expect "a leave that never ends is NOT CONFIRMED" out_has "NOT CONFIRMED: the leave is not known to have ended"
expect "... and watch-only stays off, or it would stop that leave" fake_is '.watchOnly | not'
expect "... which it says" out_has "Watch-only is OFF"
held_place autooff-fails auto
leave_by_hand
expect "Auto that won't turn off: no watch-only off, no leave" [ "$(sent_words)" = '["autoOff","autoOff"]' ]
expect "... NOT CONFIRMED" out_has "NOT CONFIRMED: Auto did not turn off"
for case in role-production role-missing; do
    held_place "$case"
    leave_by_hand
    expect "$case: exits 65" rc_is 65
    expect "$case: sends nothing" no_commands
done
held_place not-test
leave_by_hand
expect "not one test account: NOT CONFIRMED" out_has "NOT CONFIRMED"
expect "... and sends nothing" no_commands

echo "- the clean-up's watch-only off runs every guard first, and a held place is still left"
start_fake autoon-fails-then-prod-hold
run_e2e --write-record
expect "a hold seen only by the clean-up: the run fails" [ "$RC" -ne 0 ]
# The hard rule (2026-12-18): a place that may be held is left even during a hold, once Auto is off.
expect "the clean-up still turns watch-only off once, Auto being off" \
    [ "$(count_requests '.body.command == "watchOnlyOff"')" -eq 2 ]
expect "the clean-up still leaves the place (one leave)" [ "$(count_requests '.body.command == "leave"')" -eq 1 ]
expect "the clean-up leaves the line" not_in_line
expect "it leaves before checks 10 and 11 read anything" [ "$(log_reads_before_the_leave)" = 0 ]
expect "with the line left, nothing is left for ATTENTION" out_lacks "ATTENTION"
expect "it says production is held" out_has "STOP: production reports"
expect "it writes the hold marker" hold_marked
expect "watch-only stays on" watch_only_on
expect "no Auto/watch-only violation" no_violations

echo "- a TERM during the clean-up can't skip the final watch-only on"
start_fake join-slow
TERM_OUT="$CASE_DIR/term-run.out"
env -i PATH="$PATH" HOME="$CASE_DIR" TMPDIR="$CASE_DIR" HEARTH_HA_URL="$FAKE_URL" HEARTH_HA_TOKEN="$FAKE_TOKEN" \
    BRAIN_E2E_TEST_EMAIL="$FAKE_EMAIL" BRAIN_E2E_LAT="47.6205" BRAIN_E2E_LON="-122.3493" \
    BRAIN_E2E_STATE_DIR="$CASE_DIR/state" BRAIN_E2E_RELEASES_DIR="$CASE_DIR/releases" \
    BRAIN_E2E_REGISTRY_URL="$FAKE_URL" BRAIN_E2E_POLL_SECONDS="0.1" BRAIN_E2E_WAIT_SECONDS="5" \
    BRAIN_E2E_FAKE_NONCE="$FAKE_NONCE" bash "$SCRIPT" >"$TERM_OUT" 2>&1 &
TERM_PID=$!
# The step fails, then the clean-up waits up to 5 s for the slow join: TERM then.
tries=0
until grep -q "FAIL  join-and-auto-on-off" "$TERM_OUT" 2>/dev/null || [ "$tries" -gt 300 ]; do
    sleep 0.1
    tries=$((tries + 1))
done
sleep 0.5
kill -TERM "$TERM_PID" 2>/dev/null || true
sleep 0.2
kill -TERM "$TERM_PID" 2>/dev/null || true
set +e
wait "$TERM_PID"
set -e
OUT="$(cat "$TERM_OUT")"
expect "the clean-up was reached before the TERM" out_has "FAIL  join-and-auto-on-off"
expect "the TERM came before its end" out_lacks "E2E FAILED"
expect "the clean-up still left the line" not_in_line
expect "the clean-up still turned watch-only back on" watch_only_on
expect "the last command was watchOnlyOn" \
    [ "$(jq -sr '[.[] | select(.path | endswith("/command")) | .body.command] | last' "$REQUEST_LOG")" = watchOnlyOn ]

echo "- in line at most 30 s, and out at once on an offer (the hard rule)"
start_fake offer-after-join
run_e2e --write-record
expect "an offer fails the run" rc_is 1
expect "it says it is leaving for the offer" out_has "LEAVING NOW: an offer"
expect "it leaves exactly once" [ "$(count_requests '.body.command == "leave"')" -eq 1 ]
expect "it leaves within 3 s of the join" leave_within 3
expect "it never turns Auto on with an offer showing" [ "$(count_requests '.body.command == "autoOn"')" -eq 0 ]
expect "an offer: not in line afterwards" not_in_line
expect "an offer: watch-only is back on" watch_only_on
expect "an offer: no Auto/watch-only violation" no_violations
expect "an offer: no record" no_record
start_fake offer-before-auto
run_e2e
expect "an offer while Auto on is still queued: watch-only goes off only after both ran" no_violations
expect "... and it is out of line" not_in_line
start_fake spot-late
EXTRA_ENV="BRAIN_E2E_LEAVE_BY_SECONDS=2" run_e2e --write-record
expect "a slow step past the leave-by time fails the run" rc_is 1
expect "it says it is leaving at the time limit" out_has "LEAVING NOW: time to leave"
expect "it leaves within 2 s (+1.5 s) of the join" leave_within 3.5
expect "a slow step: not in line afterwards" not_in_line
expect "a slow step: watch-only is back on" watch_only_on
expect "a slow step: no record" no_record
start_fake hold-in-line
run_e2e --write-record
expect "a hold while in line stops the run (69)" rc_is 69
expect "it still leaves the held place (one leave)" [ "$(count_requests '.body.command == "leave"')" -eq 1 ]
expect "it leaves within 3 s of the join" leave_within 3
expect "a hold in line: not in line afterwards" not_in_line
expect "a hold in line: watch-only is back on" watch_only_on
expect "a hold in line: no Auto/watch-only violation" no_violations
start_fake ok
EXTRA_ENV="HEARTH_HA_URL=https://ha.example.invalid BRAIN_E2E_STATE_DIR= BRAIN_E2E_RELEASES_DIR= BRAIN_E2E_REGISTRY_URL= BRAIN_E2E_LEAVE_BY_SECONDS=2" run_e2e
expect "the leave-by override is refused against a real HA (78)" rc_is 78
expect "it names the override" out_has "BRAIN_E2E_LEAVE_BY_SECONDS is only for the tests"

echo "- sign-in: one Sign in now only when signed out"
start_fake health-retrying
run_e2e
expect "signed out: the run passes" rc_is 0
expect "signed out: exactly one signIn" [ "$(count_requests '.body.command == "signIn"')" -eq 1 ]
for health in noCredentials rejected capped; do
    start_fake "health-$health"
    run_e2e --write-record
    expect "$health: exits 1" rc_is 1
    expect "$health: no signIn" [ "$(count_requests '.body.command == "signIn"')" -eq 0 ]
    expect "$health: names sign-in-state" out_has "FAIL  sign-in-state"
    expect "$health: no record" no_record
done
start_fake health-blocked
run_e2e --write-record
expect "blocked (DataDome): stops with 69" rc_is 69
expect "blocked: no signIn" [ "$(count_requests '.body.command == "signIn"')" -eq 0 ]
expect "blocked: no record" no_record

echo "- the Supervisor info (the real reply's shape) must show a pulled, local add-on"
expect "the fake's info has the real key set, with no image" \
    jq -e '(has("image") | not) and .build == false and .repository == "local" and (keys | length) == 74' \
    "$TEST_DIR/fixtures/supervisor-addon-info.json"
start_fake image-present
run_e2e
expect "an info that also names the right image passes" rc_is 0
for case in image-wrong built-locally not-local; do
    start_fake "$case"
    run_e2e
    expect "$case: exits 1" rc_is 1
    expect "$case: fails health-version" out_has "FAIL  health-version"
    expect "$case: acts on nothing" no_commands
done

echo "- a redirected websocket never gets the token"
start_fake ws-redirect
run_e2e --write-record
expect "a redirect fails health-version" out_has "FAIL  health-version"
expect "a redirect exits 1" rc_is 1
expect "the redirect target never receives the token" \
    [ "$(count_requests '.path == "/evil-websocket" and .has_token')" -eq 0 ]
expect "the redirect target is reached (the test redirects for real)" \
    [ "$(count_requests '.path == "/evil-websocket"')" -ge 1 ]
expect "a redirect acts on nothing" no_commands

echo "- a DataDome hold stops the run and later runs"
start_fake datadome
run_e2e --write-record
expect "a hold exits 69" rc_is 69
expect "a hold sends no command" no_commands
expect "a hold writes no record" no_record
: >"$REQUEST_LOG"
run_e2e
expect "the next run is refused (75)" rc_is 75
expect "the refused run makes no request" no_requests
start_fake datadome-midrun
run_e2e --write-record
expect "a hold mid-run exits 69" rc_is 69
expect "a hold mid-run restores watch-only" watch_only_on
expect "a hold mid-run sends no join or leave" \
    [ "$(count_requests '.body.command == "join" or .body.command == "leave"')" -eq 0 ]

start_fake ok
printf 'not-a-time\n' >"$CASE_DIR/state/hold-until"
run_e2e
expect "an unreadable hold marker refuses (75)" rc_is 75
expect "an unreadable hold marker makes no request" no_requests
expect "the unreadable marker is kept" [ -f "$CASE_DIR/state/hold-until" ]

echo "- at most 2 runs an hour"
start_fake ok
run_e2e
run_e2e
expect "two runs pass" rc_is 0
: >"$REQUEST_LOG"
run_e2e
expect "the third run in an hour exits 75" rc_is 75
expect "the third run makes no request" no_requests

echo "- only on a quiet Mac: load under 10, no build lock held, no quiet time"
LOCKS="$WORK/locks"
mkdir "$LOCKS"
: >"$LOCKS/xcodebuild.lock"
: >"$LOCKS/xcodebuild.who"
quiet_run() { EXTRA_ENV="BRAIN_E2E_LOCKS_DIR=$LOCKS BRAIN_E2E_LOAD=$1" run_e2e; } # quiet_run <load>
refused_as_busy() { # refused_as_busy <name> <words>
    expect "$1: exits 75" rc_is 75
    expect "$1: says why" out_has "$2"
    expect "$1: makes no request" no_requests
    expect "$1: is not counted as a run" [ ! -e "$CASE_DIR/state/runs" ]
}
start_fake ok
quiet_run 10
refused_as_busy "a load of 10" "the load is 10"
start_fake ok
hold_locks() { # hold_locks <lock files>: until free_locks
    : >"$WORK/holder"
    python3 -I -c 'import fcntl, sys, time
held = [open(p) for p in sys.argv[1:]]
for f in held: fcntl.flock(f, fcntl.LOCK_EX)
print("held", flush=True); time.sleep(600)' "$@" >"$WORK/holder" &
    HOLDER=$!
    until [ -s "$WORK/holder" ]; do sleep 0.1; done
}
free_locks() {
    kill "$HOLDER" 2>/dev/null || true
    wait "$HOLDER" 2>/dev/null || true
}
hold_locks "$LOCKS/xcodebuild.lock"
quiet_run 1
refused_as_busy "a held build lock" "xcodebuild.lock is held"
start_fake ok
echo "tap-matrix $HOLDER (held 13:53:49)" >"$LOCKS/xcodebuild.who"
quiet_run 1
refused_as_busy "a lock somebody else holds" "xcodebuild.lock is held"
start_fake ok
echo "trial $HOLDER (held 15:00:00)" >"$LOCKS/xcodebuild.who"
quiet_run 1
expect "a lock held for the trial itself doesn't refuse it" rc_is 0
LET_GO="$HOLDER"
free_locks
hold_locks "$LOCKS/xcodebuild.lock"
for who in "trial $LET_GO (held 15:00:00)" "trial $$ (held 15:00:00)" "trial (held 15:00:00)"; do
    start_fake ok
    echo "$who" >"$LOCKS/xcodebuild.who"
    quiet_run 1
    name="another's lock under the name of a trial that let go"
    [ "$who" = "trial $$ (held 15:00:00)" ] && name="... of a process that doesn't have it open"
    [ "$who" = "trial (held 15:00:00)" ] && name="... of no process"
    refused_as_busy "$name" "xcodebuild.lock is held"
done
mkdir "$WORK/slow"
printf '#!/bin/sh\nexec sleep 20\n' >"$WORK/slow/lsof"
chmod +x "$WORK/slow/lsof"
start_fake ok
echo "trial $HOLDER (held 15:00:00)" >"$LOCKS/xcodebuild.who"
SECONDS=0
PATH="$WORK/slow:$PATH" quiet_run 1
refused_as_busy "a lock whose holder can't be looked up" "xcodebuild.lock is held"
expect "... within 15 s" [ "$SECONDS" -lt 15 ]
free_locks
start_fake ok
: >"$LOCKS/portal.lock"
hold_locks "$LOCKS/xcodebuild.lock" "$LOCKS/portal.lock"
echo "trial $HOLDER (held 15:00:00)" >"$LOCKS/xcodebuild.who"
quiet_run 1
free_locks
refused_as_busy "the trial's own lock and another's" "not quiet: portal.lock is held"
start_fake ok
hold_locks "$LOCKS/xcodebuild.lock"
echo "trial $HOLDER (held 15:00:00)" >"$LOCKS/xcodebuild.who"
quiet_run 10
free_locks
refused_as_busy "the trial's own lock at a load of 10" "the load is 10"
start_fake ok
HEARTH_LOCKS_DIR="$LOCKS" python3 -I "$E2E_DIR/hold-mac.py" sim-03 >"$WORK/hold-mac" &
HOLDER=$!
until grep -q HELD "$WORK/hold-mac"; do sleep 0.1; done
quiet_run 1
expect "hold-mac.py holds the locks for the trial" rc_is 0
expect "... all three" [ "$(cat "$LOCKS"/{portal,sim-03,xcodebuild}.who | grep -c "^trial $HOLDER ")" -eq 3 ]
# shellcheck disable=SC2016 # its own shell's $1
expect "... really held" bash -c '! python3 -I -c "import fcntl, sys; fcntl.flock(open(sys.argv[1]), fcntl.LOCK_EX | fcntl.LOCK_NB)" "$1" 2>/dev/null' _ "$LOCKS/portal.lock"
free_locks
expect "... and takes its name off when it lets go" [ -z "$(cat "$LOCKS"/{portal,sim-03,xcodebuild}.who)" ]
hold_refused() { # hold_refused <locks folder>: it stops by itself within 10 s, saying REFUSED
    ! HEARTH_LOCKS_DIR="$1" perl -e 'alarm 10; exec @ARGV' python3 -I "$E2E_DIR/hold-mac.py" >"$WORK/hold-mac" 2>&1 && grep -q REFUSED "$WORK/hold-mac"
}
echo "not to be touched" >"$WORK/elsewhere"
mv "$LOCKS/portal.who" "$LOCKS/portal.was"
ln -s "$WORK/elsewhere" "$LOCKS/portal.who"
expect "a .who that is a link is refused" hold_refused "$LOCKS"
expect "... and what it links to is untouched" grep -qx "not to be touched" "$WORK/elsewhere"
mv "$LOCKS/portal.was" "$LOCKS/portal.who"
ln -s "$LOCKS" "$WORK/linked-locks"
expect "a locks folder that is a link is refused" hold_refused "$WORK/linked-locks"
start_fake ok
: >"$LOCKS/RECORDED"
quiet_run 1
rm "$LOCKS/RECORDED"
refused_as_busy "quiet time" "quiet time is on"
start_fake ok
quiet_run nonsense
refused_as_busy "a load that can't be read" "could not be read"
start_fake ok
quiet_run 9.9
expect "a load under 10 with every lock free runs" rc_is 0
real_check() { # what a real run asks for, whatever the test overrides say
    BRAIN_E2E_LOAD=1 BRAIN_E2E_LOCKS_DIR=/nowhere bash -c '. "$1"; TEST_HARNESS=0; PYTHON=echo; refuse_if_busy' _ "$E2E_DIR/lib/guard.sh" 2>&1 || true
}
expect "a real run reads this Mac's own load and /tmp/hearth-locks" grep -q -- "-I - 10 /tmp/hearth-locks\. Run" <<<"$(real_check | sed 's/  */ /g; s/ \././')"

echo "- shellcheck"
# -x follows brain-e2e.sh into every lib/ and checks/ file, so they are checked together.
SHELL_FILES="$SCRIPT $LEAVE_NOW $TEST_DIR/run-tests.sh"
# shellcheck disable=SC2016 # a literal $E2E_DIR in the pattern
expect "every checks/ file is sourced by brain-e2e.sh" \
    [ "$(find "$E2E_DIR/checks" -name '*.sh' | wc -l | tr -d ' ')" -eq "$(grep -c '^\. "\$E2E_DIR/checks/' "$SCRIPT")" ]
# shellcheck disable=SC2086 # the list is word-split on purpose
if OUT="$(shellcheck -x -S style $SHELL_FILES 2>&1)"; then pass "shellcheck is clean"; else fail "shellcheck"; fi

echo
echo "$PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
