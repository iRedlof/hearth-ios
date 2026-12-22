# shellcheck shell=bash
#
# brain-e2e sandbox helpers: the role guard, the DataDome stop, commands, waiting, and putting
# the test account back the way the run found it (watch-only on, Auto off, out of line).

# What the run changed, so the exit trap can put it back.
WATCH_ONLY_OFF=0
JOINED=0
JOIN_REQUEST_ID=""
# The in-line watchdog (in_line_watch): when the join and the leave were sent (epoch seconds).
JOIN_SENT_AT=""
LEAVE_SENT_AT=""
# The clean-up's leave (and the watch-only off it needs) goes even during a hold, and when production
# can't be read: a held public charger outweighs one more ChargePoint call, and the brain's own gate
# still decides.
URGENT_LEAVE=0
LEAVE_AGAIN=0
readonly URGENT_WAIT_SECONDS=10
# How long a leave that finished gets to show in the snapshot, and how often the clean-up leaves.
readonly CONFIRM_LEFT_SECONDS=5
readonly CLEAN_UP_LEAVES=2
# With a place maybe held and nothing else to do about it, an unreadable role is asked for again.
readonly ROLE_TRIES=3
# An offer in the snapshot: the place, the run or the target's phase says ACCEPT_PENDING, or the
# place carries an offer.
# A target alone is no offer: the brain names one whenever the queue is actionable, plain WAITING
# included (BrainPhone.target), so only its phase counts. A bare `.target != null` stopped every real
# run at its first in-line read (0.3.32 sandbox, 2026-12-18 09:57Z).
readonly OFFER_SHOWN='((.spot.offer // null) != null) or ((.spot.state // "") == "ACCEPT_PENDING")
    or ((.run.state // "") == "ACCEPT_PENDING") or ((.target.phase // "") == "ACCEPT_PENDING")'
AUTO_ON=0
ACCEPT_MODE_ORIGINAL=""
HELD=0
CLEANING=0
ACCOUNT_ID=""
readonly ACCOUNT_ID_SHAPE='^acc_[0-9A-HJKMNP-TV-Z]{8}$'
# Commands that make a ChargePoint call, arm a run that will, or open the way to one (watchOnlyOff,
# which precedes every join and leave, the clean-up's too): the sandbox guard, the production
# guard and the hold check run before each. A failed guard sends nothing.
readonly CHARGEPOINT_COMMANDS=" checkPlugs signIn join leave autoOn watchOnlyOff "

# stop_for_hold <until> [production <reason>]: a DataDome hold, the sandbox's or production's.
# Stop now; later runs refuse (remember_hold). In the exit trap it only marks the hold, so the
# clean-up skips every ChargePoint call.
stop_for_hold() {
    if [ "$HELD" = 0 ]; then
        HELD=1
        remember_hold "${1:-}"
        if [ "${2:-}" = production ]; then
            warn "STOP: production reports a sign-in hold or DataDome block (${3:-held}). No more ChargePoint calls; do not re-run before it clears (docs/BRAIN-TESTING.md)."
        else
            warn "STOP: the sandbox reports a DataDome hold. No more ChargePoint calls; do not re-run before the hold ends (docs/BRAIN-TESTING.md)."
        fi
    fi
    [ "$CLEANING" = 1 ] && return 0
    exit "$EXIT_DATADOME"
}

# guard_sandbox: the sandbox's own admin/brain must say role "sandbox", with no ipHold. Run before
# the first check and before every ChargePoint-touching command. Sets BRAIN_VERSION.
guard_sandbox() {
    local tries=1
    [ "$URGENT_LEAVE" = 1 ] && tries="$ROLE_TRIES"
    sandbox_call GET "admin/brain"
    while [ "$HTTP_STATUS" != 200 ] && [ "$tries" -gt 1 ]; do
        tries=$((tries - 1))
        sleep 1
        sandbox_call GET "admin/brain"
    done
    if [ "$HTTP_STATUS" != 200 ]; then
        COMMAND_PROBLEM="the sandbox's role could not be read ($HTTP_STATUS)"
        [ "$CLEANING" = 1 ] && return 1
        refuse "$EXIT_NOT_SANDBOX" "GET …/$INSTANCE/admin/brain answered $HTTP_STATUS $(reply_error); cannot prove the target is the sandbox"
    fi
    local role
    role="$(json_field '.role // "<none>"')"
    if [ "$role" != "sandbox" ]; then
        COMMAND_PROBLEM="the instance answered role \"$role\""
        [ "$CLEANING" = 1 ] && return 1
        refuse "$EXIT_NOT_SANDBOX" "the instance answered role \"$role\", not \"sandbox\"; nothing was done"
    fi
    BRAIN_VERSION="$(json_field '.version // empty')"
    if [ "$(json_field '.ipHold.held == true')" = true ]; then
        stop_for_hold "$(json_field '.ipHold.until // empty')"
    fi
    return 0
}

new_request_id() { "$PYTHON" -I -c 'import uuid; print(uuid.uuid4())'; }

# snapshot: the account's snapshot into $SNAPSHOT. A sign-in block or a held sign-in is a DataDome
# hold (stop_for_hold).
snapshot() {
    sandbox_call GET "admin/accounts/$ACCOUNT_ID/snapshot?client=dashboard"
    [ "$HTTP_STATUS" = 200 ] || return 1
    SNAPSHOT="$WORK_DIR/snapshot"
    cp "$HTTP_BODY" "$SNAPSHOT"
    if [ "$(snap '.health == "blocked" or (.signInHeldUntil != null)')" = true ]; then
        stop_for_hold "$(snap '.signInHeldUntil // empty')"
    fi
    in_line_watch
    return 0
}

# in_line_watch: the hard rule's watchdog, run on every snapshot while a join may hold a place and
# no leave has been sent. An offer showing, or LEAVE_BY_SECONDS since the join was sent, ends the
# run at once: the exit trap (restore_account) then sends the leave without waiting for anything
# but Auto off. Never in the clean-up itself.
in_line_watch() {
    [ "$CLEANING" = 0 ] && [ "$JOINED" = 1 ] && [ -n "$JOIN_SENT_AT" ] && [ -z "$LEAVE_SENT_AT" ] || return 0
    local reason="" elapsed
    elapsed=$(($(now_epoch) - JOIN_SENT_AT))
    if [ "$(snap "$OFFER_SHOWN")" = true ]; then
        reason="an offer is showing (ACCEPT_PENDING), ${elapsed}s after the join"
    elif [ "$elapsed" -ge "$LEAVE_BY_SECONDS" ]; then
        reason="in line ${elapsed}s after the join (the limit is ${LEAVE_BY_SECONDS}s)"
    fi
    [ -n "$reason" ] || return 0
    warn "LEAVING NOW: $reason."
    exit "$EXIT_CHECK_FAILED"
}

# poll_now: the pause between snapshot reads; shorter while a place may be held, until it is seen gone.
poll_now() {
    if [ "$JOINED" = 1 ]; then
        awk -v p="$POLL_SECONDS" -v q="$IN_LINE_POLL_SECONDS" 'BEGIN { print (p < q ? p : q) }'
    else
        printf '%s\n' "$POLL_SECONDS"
    fi
}

snap() { jq -r "$1" "$SNAPSHOT" 2>/dev/null || true; }

# post_command <command> [extra JSON object]: 202 with our requestId, else 1. Sets REQUEST_ID, and
# POSTED (1 once the request was sent, whatever the answer).
post_command() {
    local word="$1" extra="{}" body
    POSTED=0
    [ $# -ge 2 ] && extra="$2"
    # Auto is on only while watch-only is on, and off before any watch-only off: by construction.
    if [ "$word" = autoOn ] && ! { snapshot && [ "$(snap '.watchOnly')" = true ]; }; then
        COMMAND_PROBLEM="autoOn not sent: watch-only is not on"
        return 1
    fi
    if [ "$word" = watchOnlyOff ] && ! { [ "$AUTO_ON" = 0 ] && snapshot && [ "$(snap '.run.auto')" = false ]; }; then
        COMMAND_PROBLEM="watchOnlyOff not sent: Auto is not off"
        return 1
    fi
    if [[ "$CHARGEPOINT_COMMANDS" == *" $word "* ]]; then
        guard_sandbox || return 1
        if ! guard_production; then
            if [ "$URGENT_LEAVE" != 1 ]; then
                COMMAND_PROBLEM="$word not sent: $PRODUCTION_PROBLEM"
                return 1
            fi
            warn "$PRODUCTION_PROBLEM: the leave goes all the same"
        fi
        if [ "$HELD" = 1 ] && [ "$URGENT_LEAVE" != 1 ]; then
            COMMAND_PROBLEM="$word not sent: DataDome hold"
            return 1
        fi
    fi
    REQUEST_ID="$(new_request_id)"
    body="$(jq -cn --arg c "$word" --arg id "$REQUEST_ID" --argjson extra "$extra" \
        '{command: $c, source: "dashboard", requestId: $id} + $extra')"
    POSTED=1
    # A join is remembered the moment it is sent, so the exit trap can settle it, and the
    # in-line watchdog times the stay from it.
    if [ "$word" = join ]; then
        JOIN_REQUEST_ID="$REQUEST_ID"
        JOIN_SENT_AT="$(now_epoch)"
    fi
    [ "$word" = leave ] && LEAVE_SENT_AT="$(now_epoch)"
    sandbox_call POST "admin/accounts/$ACCOUNT_ID/command" "$body"
    if [ "$HTTP_STATUS" != 202 ] || [ "$(json_field '.requestId // empty')" != "$REQUEST_ID" ]; then
        COMMAND_PROBLEM="$word answered $HTTP_STATUS $(reply_error)"
        return 1
    fi
    return 0
}

# wait_request <requestId>: sets WAIT_OUTCOME to the request's outcome (finished, failed, dropped)
# once it is no longer running, or "timeout". Each poll re-runs the role guard and the hold checks
# (never called in a subshell, so a hold stops the run itself).
wait_request() {
    local id="$1" deadline outcome
    WAIT_OUTCOME="timeout"
    deadline=$(($(now_epoch) + WAIT_SECONDS))
    while [ "$(now_epoch)" -le "$deadline" ]; do
        guard_sandbox || return 0
        if snapshot; then
            outcome="$(jq -r --arg id "$id" '[.requests[]? | select(.id == $id) | .outcome][0] // empty' "$SNAPSHOT" 2>/dev/null)"
            if [ -n "$outcome" ] && [ "$outcome" != running ]; then
                WAIT_OUTCOME="$outcome"
                return 0
            fi
        fi
        sleep "$(poll_now)"
    done
    return 0
}

# request_note <requestId>: ": <the row's note>", the brain's own words for how it ended; else nothing.
request_note() {
    jq -r --arg id "$1" '[.requests[]? | select(.id == $id) | .note][0] // empty | ": " + .' "$SNAPSHOT" 2>/dev/null || true
}

# run_command <command> [extra JSON]: post it and wait until it finished. 1 with COMMAND_PROBLEM.
run_command() {
    post_command "$@" || return 1
    wait_request "$REQUEST_ID"
    if [ "$WAIT_OUTCOME" != finished ]; then
        COMMAND_PROBLEM="$1 ended $WAIT_OUTCOME$(request_note "$REQUEST_ID")"
        return 1
    fi
    # 0.3.12+: the row ends before the re-read; what follows reads the state it left.
    wait_settled || true
    return 0
}

# wait_snapshot <jq condition>: 0 once the snapshot meets it, 1 at the deadline.
wait_snapshot() {
    local deadline
    deadline=$(($(now_epoch) + WAIT_SECONDS))
    while [ "$(now_epoch)" -le "$deadline" ]; do
        if snapshot && [ "$(snap "$1")" = true ]; then
            return 0
        fi
        sleep "$(poll_now)"
    done
    return 1
}

# wait_settled: from brain 0.3.12 a command's row ends at ChargePoint's answer and the re-read
# (the place in line) comes after it, the snapshot naming the request in `readingAfter`
# meanwhile. Waits up to SETTLE_SECONDS (default 10) for that to clear, so a check of `.spot` or
# `.run` reads the state the command left; an older brain (no `readingAfter`) returns at once.
# 0 once settled, 1 at the deadline (the caller decides: the snapshot is then still re-reading).
wait_settled() {
    local deadline
    deadline=$(($(now_epoch) + ${SETTLE_SECONDS:-10}))
    while [ "$(now_epoch)" -le "$deadline" ]; do
        if snapshot && [ "$(snap '.readingAfter == null')" = true ]; then
            return 0
        fi
        sleep "$(poll_now)"
    done
    return 1
}

# confirm_left <seconds>: 0 with JOINED cleared once the snapshot shows no place, and only then: a leave
# can finish at ChargePoint and not take. 1 when the place is still there that long after the re-read.
confirm_left() {
    local wait_was="$WAIT_SECONDS" gone=1
    wait_settled || true
    [ "$WAIT_SECONDS" -gt "$1" ] && WAIT_SECONDS="$1"
    wait_snapshot '.spot == null and .readingAfter == null' && gone=0
    WAIT_SECONDS="$wait_was"
    [ "$gone" = 0 ] || return 1
    JOINED=0
    JOIN_REQUEST_ID=""
}

# restore_line: after a join that may have taken a place: leave AT ONCE (the hard rule). Only a
# join whose own request already ended failed or dropped is not left; one still running is not
# waited for, since a leave sent now waits behind it in the brain's queue. The leave (and the
# watch-only off it needs) goes even during a hold and when production can't be read (URGENT_LEAVE),
# but never with Auto on, and never to an instance that doesn't say it is the sandbox.
# Sets LINE_PROBLEM (empty when the line is clear) and JOINED. LEAVE_AGAIN is 1 when one more try
# can help: the leave was not sent, or it ended and the place is still there.
restore_line() {
    local outcome=""
    LINE_PROBLEM=""
    LEAVE_AGAIN=0
    if [ -z "$JOIN_REQUEST_ID" ]; then
        JOINED=0 # the join was never sent (a guard or a hold stopped it first)
        return 0
    fi
    if snapshot; then
        outcome="$(jq -r --arg id "$JOIN_REQUEST_ID" '[.requests[]? | select(.id == $id) | .outcome][0] // empty' "$SNAPSHOT" 2>/dev/null)"
    fi
    case "$outcome" in
        failed | dropped)
            JOINED=0
            return 0
            ;;
    esac
    if [ "$AUTO_ON" = 1 ]; then
        LINE_PROBLEM=" still-in-line(Auto would not turn off)"
        return 0
    fi
    URGENT_LEAVE=1
    leave_plainly
    URGENT_LEAVE=0
    return 0
}

# leave_plainly: restore_line's own leave, with the watch-only off it needs.
leave_plainly() {
    if [ "$(snap '.watchOnly')" != false ]; then
        WATCH_ONLY_OFF=1
        if ! post_command watchOnlyOff '{"confirmed":true}' || ! wait_snapshot '.watchOnly == false'; then
            LEAVE_AGAIN=1
            LINE_PROBLEM=" still-in-line(watch-only would not turn off)"
            return 0
        fi
    fi
    if ! post_command leave; then
        LEAVE_AGAIN=1
        LINE_PROBLEM=" still-in-line(the leave was not sent: $COMMAND_PROBLEM)"
        return 0
    fi
    wait_request "$REQUEST_ID"
    case "$WAIT_OUTCOME" in
        finished) confirm_left "$CONFIRM_LEFT_SECONDS" && return 0 ;;
        failed) confirm_left 1 && return 0 ;; # "not in line" fails, too
        *)
            LINE_PROBLEM=" leave-sent-but-not-confirmed($WAIT_OUTCOME)"
            return 0
            ;;
    esac
    LEAVE_AGAIN=1
    LINE_PROBLEM=" still-in-line(the leave ended $WAIT_OUTCOME)"
}

# restore_account: the exit trap's clean-up. Auto off, then the line left (unless held, or Auto
# could not be turned off), then watch-only on, then the accept mode back. Loud when something could not be put back.
restore_account() {
    [ -n "$ACCOUNT_ID" ] || return 0
    CLEANING=1
    local problems=""
    # Auto off first (no ChargePoint call): until it is, watch-only is never turned off.
    if [ "$AUTO_ON" = 1 ]; then
        # With a place maybe held, Auto off (no ChargePoint call) gets at most URGENT_WAIT_SECONDS.
        local wait_was="$WAIT_SECONDS"
        [ "$JOINED" = 1 ] && [ "$WAIT_SECONDS" -gt "$URGENT_WAIT_SECONDS" ] && WAIT_SECONDS="$URGENT_WAIT_SECONDS"
        if post_command autoOff && wait_snapshot '.run.auto == false'; then
            AUTO_ON=0
        else
            problems="$problems auto-may-be-on"
        fi
        WAIT_SECONDS="$wait_was"
    fi
    if [ "$JOINED" = 1 ]; then
        local leaves
        for ((leaves = 1; leaves <= CLEAN_UP_LEAVES; leaves++)); do
            restore_line
            [ "$JOINED" = 1 ] && [ "$LEAVE_AGAIN" = 1 ] || break
        done
        problems="$problems$LINE_PROBLEM"
    fi
    if [ "$WATCH_ONLY_OFF" = 1 ]; then
        if post_command watchOnlyOn && wait_snapshot '.watchOnly == true'; then
            WATCH_ONLY_OFF=0
        else
            problems="$problems watch-only-may-be-off"
        fi
    fi
    if [ -n "$ACCEPT_MODE_ORIGINAL" ]; then
        sandbox_call PUT "admin/accounts/$ACCOUNT_ID/settings" "$(jq -cn --arg m "$ACCEPT_MODE_ORIGINAL" '{acceptMode: $m}')"
        if [ "$HTTP_STATUS" = 200 ]; then ACCEPT_MODE_ORIGINAL=""; else problems="$problems accept-mode-changed"; fi
    fi
    if [ -n "$problems" ]; then
        warn "ATTENTION: could not restore the sandbox test account:$problems. Fix it on /dashboard/brain-sandbox (watch-only ON, Auto off, not in line)."
        return 1
    fi
    return 0
}

# problem <message>: a check's failure reason (printed by the runner), then 1.
problem() {
    CHECK_PROBLEM="$*"
    return 1
}
