# shellcheck shell=bash
#
# brain-e2e sandbox helpers: the role guard, the DataDome stop, commands, waiting, and putting
# the test account back the way the run found it (watch-only on, Auto off, out of line).

# What the run changed, so the exit trap can put it back.
WATCH_ONLY_OFF=0
JOINED=0
JOIN_REQUEST_ID=""
# The in-line watchdog: when the join was sent (epoch milliseconds), whether it is known to have
# finished, and when a leave was sent.
JOIN_SENT_MS=""
JOIN_FINISHED=0
# 1 once the clean-up has dealt with a join that isn't known to have finished: said loudly at the end.
JOIN_LOST=0
# 1 when the last leave that ended proves something at ChargePoint (leave_proves), and how it ended.
LEAVE_PROVED=0
LEAVE_ENDED=""
LEAVE_SENT_AT=""
# What the last watch-only command that was answered set: "off", or "" (on, or not known).
WATCH_ONLY_SET=""
# 1 while a leave naming its target is waited for: no wait and no call goes past line_stop_ms.
TARGET_WAIT=0
# On the way out of line (check 9, the clean-up) production is not read: its answer could change
# nothing, a place held on a public charger is left whatever it says. The next check reads it again.
LEAVING=0
# The plain leave (and the watch-only off it needs) also goes even during a hold: a held public
# charger outweighs one more ChargePoint call, and the brain's own gate still decides.
URGENT_LEAVE=0
LEAVE_AGAIN=0
# A plain leave that had not ended when its wait did: it is waited for once more, never sent twice.
PENDING_LEAVE_ID=""
readonly URGENT_WAIT_SECONDS=10
# What the plain leave's calls are counted at (leave_lead_ms): the slowest call since just before the
# join (SLOWEST_CALL_MS, _ha_request), at least LEAD_CALL_MIN_MS; and what is kept for the rest.
SLOWEST_CALL_MS=0
readonly LEAD_CALL_MIN_MS=500
readonly CALL_OVERHEAD_MS=400 # this script's own work around a call, on a busy Mac
readonly LEAD_SLACK_MS=500
# When $SNAPSHOT was read (epoch milliseconds); 0 once a command was sent after it.
SNAPSHOT_MS=0
readonly SNAPSHOT_FRESH_MS=1000
# How long a leave that finished gets to show in the snapshot, and how often the clean-up leaves.
readonly CONFIRM_LEFT_SECONDS=5
readonly CLEAN_UP_LEAVES=2
CLEAN_UP_LEFT="$CLEAN_UP_LEAVES" # over the whole run: the clean-up may run twice (leave_before_more)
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
        sleep "$IN_LINE_POLL_SECONDS"
        sandbox_call GET "admin/brain"
    done
    if [ "$HTTP_STATUS" != 200 ]; then
        leave_when_due # a call cut short by the time to leave says nothing about the role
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

# new_request_id: a random UUID (uuidgen on the Mac: Python takes 0.2 s to start, once per command).
new_request_id() {
    if command -v uuidgen >/dev/null 2>&1; then
        uuidgen | tr '[:upper:]' '[:lower:]'
    else
        "$PYTHON" -I -c 'import uuid; print(uuid.uuid4())'
    fi
}

# snapshot: the account's snapshot into $SNAPSHOT. A sign-in block or a held sign-in is a DataDome
# hold (stop_for_hold).
snapshot() {
    sandbox_call GET "admin/accounts/$ACCOUNT_ID/snapshot?client=dashboard"
    [ "$HTTP_STATUS" = 200 ] || return 1
    SNAPSHOT="$WORK_DIR/snapshot"
    cp "$HTTP_BODY" "$SNAPSHOT"
    SNAPSHOT_MS="$(now_ms)"
    if [ "$(snap '.health == "blocked" or (.signInHeldUntil != null)')" = true ]; then
        stop_for_hold "$(snap '.signInHeldUntil // empty')"
    fi
    if watching_line && [ "$(snap "$OFFER_SHOWN")" = true ]; then
        leave_now "an offer is showing (ACCEPT_PENDING)"
    fi
    return 0
}

# The hard rule's watchdog, on while a join may hold a place and no leave has been sent (never in the
# clean-up itself): an offer in any snapshot, or the time to leave, checked before every call
# (leave_when_due), ends the run at once. The exit trap (restore_account) then leaves, waiting for
# nothing but Auto off.
watching_line() { [ "$CLEANING" = 0 ] && [ "$URGENT_LEAVE" = 0 ] && [ "$JOINED" = 1 ] && [ -n "$JOIN_SENT_MS" ] && [ -z "$LEAVE_SENT_AT" ]; }

leave_now() { # leave_now <reason>
    warn "LEAVING NOW: $1, $((($(now_ms) - JOIN_SENT_MS) / 1000))s after the join."
    exit "$EXIT_CHECK_FAILED"
}

leave_when_due() {
    watching_line || return 0
    [ "$(now_ms)" -lt "$(line_stop_ms)" ] || leave_now "time to leave (the plain leave is sent by ${LEAVE_BY_SECONDS}s)"
}

# leave_lead_ms: how long the plain leave needs before it is sent, from the state now: the role check
# always; watch-only off when it may be on;
# Auto off and two snapshots (it may be seen still running once) when Auto may be on. Each at the pace
# seen since just before the join. A call that is suddenly slower makes the leave that much later: at
# most URGENT_CURL_SECONDS a call.
leave_lead_ms() {
    local calls=1 each=$((SLOWEST_CALL_MS + CALL_OVERHEAD_MS))
    [ "$each" -ge "$LEAD_CALL_MIN_MS" ] || each="$LEAD_CALL_MIN_MS"
    [ "$WATCH_ONLY_SET" = off ] || calls=$((calls + 1))
    [ "$AUTO_ON" = 0 ] || calls=$((calls + 3))
    echo $((calls * each + LEAD_SLACK_MS))
}

# line_stop_ms: when to stop whatever is running, so that the plain leave is sent by LEAVE_BY_SECONDS.
line_stop_ms() { echo $((JOIN_SENT_MS + LEAVE_BY_SECONDS * 1000 - $(leave_lead_ms))); }

# wait_over <deadline ms>: the deadline, or the time to leave during a TARGET_WAIT, has come.
wait_over() {
    local now
    now="$(now_ms)"
    [ "$now" -gt "$1" ] || { [ "$TARGET_WAIT" = 1 ] && [ "$now" -ge "$(line_stop_ms)" ]; }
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

# fresh_snapshot: the last snapshot when it is under a second old and no command was sent since; else a
# new one. Only in line, where every call counts.
fresh_snapshot() {
    [ "$JOINED" = 1 ] && [ $(($(now_ms) - SNAPSHOT_MS)) -le "$SNAPSHOT_FRESH_MS" ] || snapshot
}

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
    # (The plain leave's: restore_line only gets there with Auto off.)
    if [ "$word" = watchOnlyOff ] && [ "$URGENT_LEAVE" != 1 ] &&
        ! { [ "$AUTO_ON" = 0 ] && fresh_snapshot && [ "$(snap '.run.auto')" = false ]; }; then
        COMMAND_PROBLEM="watchOnlyOff not sent: Auto is not off"
        return 1
    fi
    # The plain leave and its watch-only off come right after leave_plainly's own role check.
    if [ "$URGENT_LEAVE" != 1 ] && [[ "$CHARGEPOINT_COMMANDS" == *" $word "* ]]; then
        guard_sandbox || return 1
        if [ "$LEAVING" != 1 ] && ! guard_production; then
            COMMAND_PROBLEM="$word not sent: $PRODUCTION_PROBLEM"
            return 1
        fi
        if [ "$HELD" = 1 ]; then
            COMMAND_PROBLEM="$word not sent: DataDome hold"
            return 1
        fi
    fi
    REQUEST_ID="$(new_request_id)"
    body="$(jq -cn --arg c "$word" --arg id "$REQUEST_ID" --argjson extra "$extra" \
        '{command: $c, source: "dashboard", requestId: $id} + $extra')"
    POSTED=1
    RUN_COMMANDS="$RUN_COMMANDS$([[ "$extra" == *'"target"'* ]] && echo "$word-named" || echo "$word") $REQUEST_ID"$'\n'
    # A join is remembered the moment it is sent, so the exit trap can settle it, and the
    # in-line watchdog times the stay from it.
    if [ "$word" = join ]; then
        JOIN_REQUEST_ID="$REQUEST_ID"
        JOIN_FINISHED=0
        JOIN_SENT_MS="$(now_ms)"
    fi
    [ "$word" = leave ] && LEAVE_SENT_AT="$(now_epoch)"
    [ "$word" = watchOnlyOn ] && WATCH_ONLY_SET=""
    SNAPSHOT_MS=0
    sandbox_call POST "admin/accounts/$ACCOUNT_ID/command" "$body"
    if [ "$HTTP_STATUS" != 202 ] || [ "$(json_field '.requestId // empty')" != "$REQUEST_ID" ]; then
        COMMAND_PROBLEM="$word answered $HTTP_STATUS $(reply_error)"
        return 1
    fi
    # A watch-only change is in force when it is answered (the brain applies it before its 202).
    [ "$word" = watchOnlyOff ] && WATCH_ONLY_SET=off
    return 0
}

# wait_request <requestId>: sets WAIT_OUTCOME to the request's outcome (finished, failed, dropped)
# once it is no longer running, or "timeout". Each poll re-runs the role guard and the hold checks
# (never called in a subshell, so a hold stops the run itself); in line only the snapshot's, since
# every command there runs the role guard itself and a poll may not take twice as long.
wait_request() {
    local id="$1" deadline outcome
    WAIT_OUTCOME="timeout"
    deadline=$(($(now_ms) + WAIT_SECONDS * 1000))
    while ! wait_over "$deadline"; do
        [ "$JOINED" = 1 ] || guard_sandbox || return 0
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
    [ "$1" != leave ] || leave_proves "$REQUEST_ID" || true
    if [ "$WAIT_OUTCOME" != finished ]; then
        COMMAND_PROBLEM="$1 ended $WAIT_OUTCOME$(request_note "$REQUEST_ID")"
        return 1
    fi
    # 0.3.12+: the row ends before the re-read; what follows reads the state it left. The snapshot
    # that showed the row's end may show it already.
    [ "$(snap '.readingAfter == null')" = true ] || wait_settled || true
    return 0
}

# wait_snapshot <jq condition>: 0 once the snapshot meets it, 1 at the deadline.
wait_snapshot() {
    local deadline
    deadline=$(($(now_ms) + WAIT_SECONDS * 1000))
    while ! wait_over "$deadline"; do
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
    deadline=$(($(now_ms) + ${SETTLE_SECONDS:-10} * 1000))
    while ! wait_over "$deadline"; do
        if snapshot && [ "$(snap '.readingAfter == null')" = true ]; then
            return 0
        fi
        sleep "$(poll_now)"
    done
    return 1
}

# leave_proves <request id>: after wait_request, whether that leave's end proves the line at ChargePoint:
# it finished there, or it failed with the brain's exact "Not in line", said only after a fresh read of the
# line. Any other failure ("Couldn't check ChargePoint first; nothing was sent") proves nothing, whatever the
# snapshot shows: the place may never have been read. Keep the words as ActionNotes.notOpen(.leave).
readonly NOT_IN_LINE_NOTE=": Not in line"
leave_proves() {
    local note
    note="$(request_note "$1")"
    LEAVE_ENDED="$WAIT_OUTCOME$note"
    LEAVE_PROVED=0
    [ "$WAIT_OUTCOME" = finished ] || [ "$WAIT_OUTCOME$note" = "failed$NOT_IN_LINE_NOTE" ] || return 1
    LEAVE_PROVED=1
}

# confirm_left <seconds>: 0 with JOINED cleared once the snapshot shows no place after a leave that proves
# it, and only then: a leave can finish at ChargePoint and not take. 1 when the place is still there that
# long after the row's end.
confirm_left() {
    [ "$LEAVE_PROVED" = 1 ] || return 1
    local wait_was="$WAIT_SECONDS" gone=1
    [ "$WAIT_SECONDS" -gt "$1" ] && WAIT_SECONDS="$1"
    wait_snapshot '.spot == null and .readingAfter == null' && gone=0
    WAIT_SECONDS="$wait_was"
    [ "$gone" = 0 ] || return 1
    JOINED=0
    JOIN_REQUEST_ID=""
}

# restore_line: after a join that may have taken a place: leave AT ONCE (the hard rule), however its
# request ended. A join that ended failed or dropped may hold a place all the same: ChargePoint took it and
# its reply was lost, or the brain restarted. The snapshot can't rule that out (its re-read may have failed,
# and it then still shows the line from before the join), but the leave can: the brain reads the line
# at ChargePoint before it sends one, and with no place it ends failed. A join still running is not waited
# for: a leave sent now waits behind it in the brain's queue. The leave (and the watch-only off it needs) goes
# even during a hold, and production is not read first, but never with Auto on, and never to an
# instance that doesn't say it is the sandbox. The account is the one check 2 found: the sandbox's
# only one, marked test (ACCOUNT_ID is set nowhere else).
# Sets LINE_PROBLEM (empty when the line is clear) and JOINED. LEAVE_AGAIN is 1 when one more try
# can help: the leave was not sent, or it ended and the place is still there.
restore_line() {
    LINE_PROBLEM=""
    LEAVE_AGAIN=0
    if [ -z "$JOIN_REQUEST_ID" ]; then
        JOINED=0 # the join was never sent (a guard or a hold stopped it first)
        return 0
    fi
    if [ "$AUTO_ON" = 1 ]; then
        LINE_PROBLEM=" still-in-line(Auto would not turn off)"
        return 0
    fi
    local join_id="$JOIN_REQUEST_ID"
    URGENT_LEAVE=1
    if [ -n "$PENDING_LEAVE_ID" ]; then
        local wait_was="$WAIT_SECONDS"
        [ "$WAIT_SECONDS" -gt "$URGENT_WAIT_SECONDS" ] && WAIT_SECONDS="$URGENT_WAIT_SECONDS"
        settle_leave "$PENDING_LEAVE_ID"
        WAIT_SECONDS="$wait_was"
    else
        leave_plainly
    fi
    URGENT_LEAVE=0
    if join_finished "$join_id"; then JOIN_LOST=0; else JOIN_LOST=1; fi
    return 0
}

# join_finished <request id>: 0 when the join is known to have finished: check 8 saw it, or the last
# snapshot shows it (it was still running when the leave was sent).
join_finished() {
    [ "$JOIN_FINISHED" = 1 ] && return 0
    [ "$(jq -r --arg id "$1" '[.requests[]? | select(.id == $id) | .outcome][0] // empty' "$SNAPSHOT" 2>/dev/null)" = finished ]
}

# leave_plainly: restore_line's own leave, with the watch-only off it needs. One role check, then both
# at once. A watch-only off that wasn't answered may still have been taken, so the leave is sent all
# the same: the brain refuses it (409) if watch-only is on.
leave_plainly() {
    if ! guard_sandbox; then
        LEAVE_AGAIN=1
        LINE_PROBLEM=" still-in-line(the leave was not sent: $COMMAND_PROBLEM)"
        return 0
    fi
    if [ "$WATCH_ONLY_SET" != off ]; then
        WATCH_ONLY_OFF=1
        post_command watchOnlyOff '{"confirmed":true}' || warn "$COMMAND_PROBLEM: the leave goes all the same"
    fi
    if ! post_command leave; then
        LEAVE_AGAIN=1
        LINE_PROBLEM=" still-in-line(the leave was not sent: $COMMAND_PROBLEM)"
        return 0
    fi
    settle_leave "$REQUEST_ID"
}

# settle_leave <request id>: waits for that leave to end, then for the place to be seen gone.
settle_leave() {
    PENDING_LEAVE_ID=""
    wait_request "$1"
    leave_proves "$1" || true
    case "$WAIT_OUTCOME" in
        finished) confirm_left "$CONFIRM_LEFT_SECONDS" && return 0 ;;
        failed) confirm_left 1 && return 0 ;; # only "Not in line" can prove it
        *)
            PENDING_LEAVE_ID="$1"
            LINE_PROBLEM=" leave-sent-but-not-confirmed($WAIT_OUTCOME)"
            return 0
            ;;
    esac
    LEAVE_AGAIN=1
    LINE_PROBLEM=" still-in-line(the leave ended $LEAVE_ENDED)"
}

# restore_account: the exit trap's clean-up. Auto off, then the line left (unless held, or Auto
# could not be turned off), then watch-only on, then the accept mode back. Loud when something could not be put back.
restore_account() {
    [ -n "$ACCOUNT_ID" ] || return 0
    CLEANING=1
    LEAVING="$JOINED"
    local problems=""
    # Auto off first (no ChargePoint call): until it is, watch-only is never turned off.
    if [ "$AUTO_ON" = 1 ]; then
        # With a place maybe held, Auto off (no ChargePoint call) gets at most URGENT_WAIT_SECONDS.
        local wait_was="$WAIT_SECONDS"
        [ "$JOINED" = 1 ] && [ "$WAIT_SECONDS" -gt "$URGENT_WAIT_SECONDS" ] && WAIT_SECONDS="$URGENT_WAIT_SECONDS"
        # Its own row must have ended: an Auto on still in the brain's queue runs before it, and until
        # then the snapshot says Auto is off.
        WAIT_OUTCOME=""
        post_command autoOff && wait_request "$REQUEST_ID"
        if [ "$WAIT_OUTCOME" = finished ] &&
            { [ "$(snap '.run.auto')" = false ] || wait_snapshot '.run.auto == false'; }; then
            AUTO_ON=0
        else
            problems="$problems auto-may-be-on"
        fi
        WAIT_SECONDS="$wait_was"
    fi
    if [ "$JOINED" = 1 ]; then
        LINE_PROBLEM=" still-in-line(after every leave there was to try)"
        if [ -n "$PENDING_LEAVE_ID" ]; then
            restore_line
        elif [ "$CLEAN_UP_LEFT" = 0 ] && confirm_left 1; then
            LINE_PROBLEM=""
        fi
        while [ "$JOINED" = 1 ] && [ -z "$PENDING_LEAVE_ID" ] && [ "$CLEAN_UP_LEFT" -gt 0 ]; do
            CLEAN_UP_LEFT=$((CLEAN_UP_LEFT - 1))
            restore_line
            [ "$LEAVE_AGAIN" = 1 ] || break
        done
        problems="$problems$LINE_PROBLEM"
    fi
    LEAVING=0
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
    if [ "$JOIN_LOST" = 1 ] && [ "$JOINED" = 0 ]; then
        warn "ATTENTION: the join isn't known to have finished. A leave was sent (it ended $LEAVE_ENDED) and no place shows now, but ChargePoint may still show one. Run scripts/brain-leave-now.sh in a minute: it must say OUT OF LINE."
    fi
    if [ -n "$problems" ]; then
        warn "ATTENTION: could not restore the sandbox test account:$problems. Fix it on /dashboard/brain-sandbox (watch-only ON, Auto off, not in line)."
        [ "$JOINED" = 0 ] || warn "A place may be held even if the dashboard shows none. Run scripts/brain-leave-now.sh now: it must say OUT OF LINE."
        return 1
    fi
    return 0
}

# problem <message>: a check's failure reason (printed by the runner), then 1.
problem() {
    CHECK_PROBLEM="$*"
    return 1
}
