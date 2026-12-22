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
        python3 -I "$TEST_DIR/fake_ha.py" --scenario "$1" --request-log "$REQUEST_LOG" \
            --port-file "$CASE_DIR/port" --nonce "$FAKE_NONCE" &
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
expect "the leave was sent within 22 s of the join" leave_within 22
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

expect "a failed join sends no leave (no place in line)" \
    [ "$(count_requests '.body.command == "leave"')" -eq 0 ]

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
for case in line-502 line-502-once refused-502 refused-502-once refused-hangs refused-role-502; do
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
expect "it says production could not be read, and that the leave goes all the same" \
    out_has "production's snapshot answered 502 brain error: the leave goes all the same"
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

echo "- a leave naming its target that doesn't end is not waited for (15 s, or 22 s after the join)"
start_fake target-hangs
EXTRA_ENV="BRAIN_E2E_WAIT_SECONDS=60 BRAIN_E2E_LEAVE_BY_SECONDS=60" run_e2e
expect "the plain leave follows after 15 s" awk -v d="$(leave_to_leave)" 'BEGIN { exit !(d >= 14 && d <= 18) }'
expect "the check fails, naming the target" out_has "FAIL  leave-and-clean: the leave naming its target"
expect "not in line afterwards" not_in_line
start_fake target-hangs
EXTRA_ENV="BRAIN_E2E_WAIT_SECONDS=60 BRAIN_E2E_LEAVE_BY_SECONDS=11" run_e2e
expect "the leave-by time comes first" awk -v d="$(join_to_last_leave)" 'BEGIN { exit !(d >= 9 && d <= 13.5) }'
expect "the target was named first" [ "$(leave_targets | jq -c '[length, .[0] != null, .[1] == null]')" = '[2,true,true]' ]
expect "not in line afterwards" not_in_line
start_fake ok
EXTRA_ENV="BRAIN_E2E_LEAVE_BY_SECONDS=5" run_e2e
expect "too late for two leaves: the plain one goes at once" [ "$(leave_targets)" = '[null]' ]
expect "... and the check fails, saying why" out_has "FAIL  leave-and-clean: too late after the join"
expect "... not in line afterwards" not_in_line

echo "- the clean-up's watch-only off runs every guard first, and a held place is still left"
start_fake autoon-fails-then-prod-hold
run_e2e --write-record
expect "a hold seen only by the clean-up: the run fails" [ "$RC" -ne 0 ]
# The hard rule (2026-12-18): a place that may be held is left even during a hold, once Auto is off.
expect "the clean-up still turns watch-only off once, Auto being off" \
    [ "$(count_requests '.body.command == "watchOnlyOff"')" -eq 2 ]
expect "the clean-up still leaves the place (one leave)" [ "$(count_requests '.body.command == "leave"')" -eq 1 ]
expect "the clean-up leaves the line" not_in_line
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
# The checks end ("E2E FAILED"), then the exit trap waits up to 5 s for the slow join: TERM then.
tries=0
until grep -q "E2E FAILED" "$TERM_OUT" 2>/dev/null || [ "$tries" -gt 300 ]; do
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
expect "the clean-up was reached before the TERM" out_has "E2E FAILED"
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
start_fake spot-late
EXTRA_ENV="BRAIN_E2E_LEAVE_BY_SECONDS=2" run_e2e --write-record
expect "a slow step past the leave-by time fails the run" rc_is 1
expect "it says it is leaving at the time limit" out_has "LEAVING NOW: in line"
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

echo "- shellcheck"
# -x follows brain-e2e.sh into every lib/ and checks/ file, so they are checked together.
SHELL_FILES="$SCRIPT $TEST_DIR/run-tests.sh"
# shellcheck disable=SC2016 # a literal $E2E_DIR in the pattern
expect "every checks/ file is sourced by brain-e2e.sh" \
    [ "$(find "$E2E_DIR/checks" -name '*.sh' | wc -l | tr -d ' ')" -eq "$(grep -c '^\. "\$E2E_DIR/checks/' "$SCRIPT")" ]
# shellcheck disable=SC2086 # the list is word-split on purpose
if OUT="$(shellcheck -x -S style $SHELL_FILES 2>&1)"; then pass "shellcheck is clean"; else fail "shellcheck"; fi

echo
echo "$PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
