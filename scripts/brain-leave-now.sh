#!/usr/bin/env bash
#
# Take the SANDBOX test account out of line, by hand (docs/BRAIN-TESTING.md). For one case only: the
# live E2E (scripts/brain-e2e.sh) was killed (kill -9, a dead Mac) while the account was in line.
#
# Usage: scripts/brain-leave-now.sh   (HEARTH_HA_URL set as for the E2E)
#
# Auto off, watch-only off, a plain leave (at most LEAVES times), then watch-only on. It only ever
# talks to the sandbox (INSTANCE is a constant), and sends nothing unless the instance says it is the
# sandbox and holds exactly one account, a test one.
#
# - A leave waits behind whatever the brain is doing. Until this script's own leave has ended, the
#   snapshot proves nothing, and watch-only on would stop that leave: so it waits for it first.
# - A leave that failed proves the line is empty only with the brain's exact "Not in line", said after a fresh
#   read at ChargePoint. After any other failure ("Couldn't check ChargePoint first") the place may be held
#   and never have been read: it is tried again RETRY_SECONDS later, and after LEAVES tries this says
#   STILL UNKNOWN.
# - OUT OF LINE is said only after such a leave, or one that finished, and two snapshots, CONFIRM_GAP_SECONDS apart, with no place, no re-read
#   under way and no join or leave still running. Anything else is NOT CONFIRMED or STILL UNKNOWN,
#   with what to do.
#
# Exit: 0 out of line, 1 not confirmed or still unknown, 65 not the sandbox, 78 configuration.
#
set -euo pipefail
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY ftp_proxy FTP_PROXY no_proxy NO_PROXY

readonly INSTANCE="sandbox"
readonly LEAVES=3
readonly CALL_SECONDS=5
readonly CONFIRM_GAP_SECONDS=3
# How long the brain may take to end one leave (it may wait behind a join), to show the place gone
# after that, and to turn Auto off.
readonly LEAVE_ENDS_SECONDS="${BRAIN_LEAVE_NOW_WAIT_SECONDS:-90}"
readonly GONE_SECONDS=10
# The brain's words for a leave with nothing to leave (ActionNotes.notOpen(.leave)); and the wait after a
# leave that proved nothing: ChargePoint gets at most LEAVES reads from this script, this far apart.
readonly NOT_IN_LINE_NOTE="Not in line"
readonly RETRY_SECONDS="${BRAIN_LEAVE_NOW_RETRY_SECONDS:-30}"
# A request the brain doesn't list this long after it was sent was never taken.
readonly LISTED_SECONDS=5
readonly AUTO_OFF_SECONDS=20
readonly EXIT_NOT_CONFIRMED=1
readonly EXIT_NOT_SANDBOX=65
readonly EXIT_CONFIG=78

say() { printf '%s\n' "$*"; }
stop() { # stop <exit code> <message>
    printf '%s\n' "$2" >&2
    exit "$1"
}

HA_BASE="${HEARTH_HA_URL:-}"
[[ "$HA_BASE" =~ ^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?$ || "$HA_BASE" =~ ^http://(127\.0\.0\.1|localhost)(:[0-9]{1,5})?$ ]] ||
    stop "$EXIT_CONFIG" "Set HEARTH_HA_URL to https://host[:port], as for the E2E. Nothing was sent."
[[ "$LEAVE_ENDS_SECONDS" =~ ^[0-9]+$ ]] || stop "$EXIT_CONFIG" "BRAIN_LEAVE_NOW_WAIT_SECONDS must be whole seconds. Nothing was sent."
[[ "$RETRY_SECONDS" =~ ^[0-9]+$ ]] || stop "$EXIT_CONFIG" "BRAIN_LEAVE_NOW_RETRY_SECONDS must be whole seconds. Nothing was sent."
for tool in curl jq uuidgen; do
    command -v "$tool" >/dev/null 2>&1 || stop "$EXIT_CONFIG" "$tool is required. Nothing was sent."
done
TOKEN="${HEARTH_HA_TOKEN:-$(security find-generic-password -s hearth-ha-token -a claude -w 2>/dev/null || true)}"
[[ "$TOKEN" =~ ^[A-Za-z0-9._-]+$ ]] || stop "$EXIT_CONFIG" "No HA token (Keychain hearth-ha-token, account claude). Nothing was sent."

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/brain-leave-now.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
(umask 077 && printf 'Authorization: Bearer %s\n' "$TOKEN" >"$WORK_DIR/auth")
BODY="$WORK_DIR/body"
SNAPSHOT="$WORK_DIR/snapshot"
ACCOUNT=""

# call <GET|POST> <path under admin/> [json]: STATUS (000 when nothing answered) and $BODY.
call() {
    local args=(-sS --noproxy '*' --proto '=https,http' --max-redirs 0 -m "$CALL_SECONDS" -X "$1"
        -H "@$WORK_DIR/auth" -H 'Content-Type: application/json' -o "$BODY" -w '%{http_code}')
    [ $# -lt 3 ] || args+=(--data-binary "$3")
    : >"$BODY"
    STATUS="$(curl "${args[@]}" "$HA_BASE/api/hearth_brain/$INSTANCE/admin/$2" 2>/dev/null)" || STATUS="000"
}
field() { jq -r "$1" "$BODY" 2>/dev/null || true; }

snapshot() {
    call GET "accounts/$ACCOUNT/snapshot?client=dashboard"
    [ "$STATUS" = 200 ] && jq -e 'has("spot") and (.requests | type == "array")' "$BODY" >/dev/null 2>&1 &&
        cp "$BODY" "$SNAPSHOT"
}
shows() { [ "$(jq -r "$1" "$SNAPSHOT" 2>/dev/null || true)" = true ]; }

# send <command> [extra json]: posts it; SENT_ID is its request id, whatever the answer.
send() {
    local body extra="{}"
    [ $# -lt 2 ] || extra="$2"
    SENT_ID="$(uuidgen | tr '[:upper:]' '[:lower:]')"
    body="$(jq -cn --arg c "$1" --arg id "$SENT_ID" --argjson x "$extra" '{command: $c, source: "dashboard", requestId: $id} + $x')"
    call POST "accounts/$ACCOUNT/command" "$body"
    say "$1: answered $STATUS"
    [ "$STATUS" = 202 ]
}

# ended <request id> <seconds>: 0 once the brain shows that request ended; OUTCOME says how. 1 when it
# is still running after that long, or was never taken (OUTCOME is then empty).
ended() {
    local from="$SECONDS" until=$((SECONDS + $2))
    while :; do
        OUTCOME=""
        if snapshot; then
            OUTCOME="$(jq -r --arg id "$1" '[.requests[] | select(.id == $id) | .outcome][0] // empty' "$SNAPSHOT")"
            [ -z "$OUTCOME" ] || [ "$OUTCOME" = running ] || return 0
            [ -n "$OUTCOME" ] || [ $((SECONDS - from)) -lt "$LISTED_SECONDS" ] || return 1
        fi
        [ "$SECONDS" -lt "$until" ] || return 1
        sleep 1
    done
}

# nothing_held: a new snapshot with no place, no re-read under way and no join or leave still running.
nothing_held() {
    snapshot && shows '.spot == null and .readingAfter == null
        and ([.requests[] | select((.command | IN("join", "joinAuto", "leave")) and .outcome == "running")] == [])'
}

# seen_out: nothing_held twice, CONFIRM_GAP_SECONDS apart, within GONE_SECONDS.
seen_out() {
    local until=$((SECONDS + GONE_SECONDS))
    while :; do
        if nothing_held; then
            sleep "$CONFIRM_GAP_SECONDS"
            nothing_held && return 0
        fi
        [ "$SECONDS" -lt "$until" ] || return 1
        sleep 1
    done
}

not_confirmed() { # not_confirmed <why> <watch-only now>
    stop "$EXIT_NOT_CONFIRMED" "NOT CONFIRMED: $1. The test account may still be in line. Do this now:
  1. Open /dashboard/brain-sandbox. If it shows a place: Auto off, watch-only off, Leave.
  2. If that doesn't clear it, sign in to the ChargePoint app as the test account and leave there.
  3. Run this script again: it must say OUT OF LINE.
Watch-only is $2; it must be ON when you are done."
}

still_unknown() { # still_unknown <how the last leave ended> <watch-only now>
    stop "$EXIT_NOT_CONFIRMED" "STILL UNKNOWN: no leave could show whether the place is gone. The last of $LEAVES $1. The test account may still be in line, even if the dashboard shows no place. Do this now:
  1. Sign in to the ChargePoint app as the test account. If it shows a place, leave there.
  2. Wait 2 minutes and run this script again. Repeat until it says OUT OF LINE.
Watch-only is $2; it must be ON when you are done."
}

# proves_out: whether the leave that just ended proves the line at ChargePoint; NOTE is the brain's own words.
proves_out() {
    NOTE="$(jq -r --arg id "$SENT_ID" '[.requests[] | select(.id == $id) | .note][0] // empty' "$SNAPSHOT")"
    [ "$OUTCOME" = finished ] || { [ "$OUTCOME" = failed ] && [ "$NOTE" = "$NOT_IN_LINE_NOTE" ]; }
}

for _ in 1 2 3 4 5; do
    call GET brain
    [ "$STATUS" != 200 ] || break
    sleep 1
done
[ "$STATUS" = 200 ] || not_confirmed "Home Assistant or the sandbox did not answer ($STATUS); nothing was sent" "as it was"
ROLE="$(field '.role // "<none>"')"
[ "$ROLE" = "$INSTANCE" ] || stop "$EXIT_NOT_SANDBOX" "STOP: the instance says role \"$ROLE\", not sandbox. Nothing was sent. Use the ChargePoint app, signed in as the test account."
for _ in 1 2 3; do
    call GET accounts
    [ "$STATUS" != 200 ] || break
    sleep 1
done
ACCOUNT="$(field 'select((.accounts | length) == 1 and .accounts[0].test == true) | .accounts[0].id')"
[[ "$ACCOUNT" =~ ^acc_[0-9A-HJKMNP-TV-Z]{8}$ ]] ||
    not_confirmed "the sandbox doesn't show exactly one test account; nothing was sent" "as it was"

# Auto off first: watch-only is never off while Auto is on. Its own request must have ended: an Auto on
# still in the brain's queue runs before it, and until then the snapshot says Auto is off.
AUTO=on
for _ in 1 2; do
    send autoOff || true
    if ended "$SENT_ID" "$AUTO_OFF_SECONDS" && [ "$OUTCOME" = finished ] && shows '.run.auto == false'; then
        AUTO=off
        break
    fi
done
[ "$AUTO" = off ] || not_confirmed "Auto did not turn off, so nothing more was sent" "as it was"

OUT=0
UNKNOWN=""
WHY="the place is still there"
for ((n = 1; n <= LEAVES; n++)); do
    send watchOnlyOff '{"confirmed":true}' || true
    if ! send leave && [ "$STATUS" != 000 ] && [ "$STATUS" -lt 500 ]; then
        WHY="the brain refused the leave ($STATUS)"
        sleep 1
        continue
    fi
    # No answer may hide a leave that was taken: it is looked for like any other.
    if ! ended "$SENT_ID" "$LEAVE_ENDS_SECONDS"; then
        if [ -z "$OUTCOME" ] && [ "$STATUS" = 200 ]; then
            WHY="the brain never took the leave"
            continue
        fi
        not_confirmed "the leave is not known to have ended after ${LEAVE_ENDS_SECONDS} s" "OFF, so that the leave can still go through"
    fi
    if ! proves_out; then
        UNKNOWN="ended $OUTCOME${NOTE:+: $NOTE}"
        say "leave: $UNKNOWN. That doesn't show whether the place is gone ($n of $LEAVES)."
        [ "$n" = "$LEAVES" ] || sleep "$RETRY_SECONDS"
        continue
    fi
    UNKNOWN=""
    say "leave: ended $OUTCOME${NOTE:+: $NOTE}"
    if seen_out; then
        OUT=1
        break
    fi
    WHY="the place is still there, or something is still running, after $n leave(s)"
    say "$WHY"
done

WATCH_ONLY="ON"
send watchOnlyOn && snapshot && shows '.watchOnly == true' || WATCH_ONLY="NOT confirmed on"
[ -z "$UNKNOWN" ] || still_unknown "$UNKNOWN" "$WATCH_ONLY"
[ "$OUT" = 1 ] || not_confirmed "$WHY" "$WATCH_ONLY"
[ "$WATCH_ONLY" = ON ] || stop "$EXIT_NOT_CONFIRMED" "Out of line, but watch-only is $WATCH_ONLY: turn it on at /dashboard/brain-sandbox."
say "OUT OF LINE, Auto off, watch-only on. Look once in the ChargePoint app too, signed in as the test account: it must show no place.
The killed run's lock is left: rmdir ~/.local/state/hearth/brain-e2e/lock"
