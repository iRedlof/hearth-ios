# shellcheck shell=bash
# Check 9: with Auto off (post_command refuses watch-only off otherwise), watch-only off
# (sent with its confirmation), leave, watch-only on, then the run must end: out of line with no run, within the
# wait, else ATTENTION.
check_leave_and_clean() {
    [ "$JOINED" = 1 ] || { problem "check 8 left no place to leave"; return 1; }
    LEAVING=1
    WATCH_ONLY_OFF=1
    # In force once answered; the brain refuses a leave (409) if it isn't.
    post_command watchOnlyOff '{"confirmed":true}' || { problem "$COMMAND_PROBLEM"; return 1; }
    leave_naming_target || return 1
    confirm_left "$CONFIRM_LEFT_SECONDS" || { problem "the leave finished, but the place is still there"; return 1; }
    LEAVING=0
    post_command watchOnlyOn || { problem "$COMMAND_PROBLEM"; return 1; }
    wait_snapshot '.watchOnly == true' || { problem "watch-only did not turn back on"; return 1; }
    WATCH_ONLY_OFF=0
    if ! wait_snapshot '.spot == null and .run.active == false'; then
        warn "ATTENTION: the sandbox run did not end after the leave. End it on /dashboard/brain-sandbox."
        problem "the run did not end within ${WAIT_SECONDS}s of the leave"
        return 1
    fi
}

# A leave that names its target is waited for until line_stop_ms: 1-2 s before LEAVE_BY_SECONDS, for the
# plain leave's role check, its new id and a little to spare. A leave takes 4-6 s live, so a target is
# only named with at least TARGET_NEEDS_SECONDS left before LEAVE_BY_SECONDS.
readonly TARGET_NEEDS_SECONDS=5

# leave_naming_target: the leave, naming the snapshot's own target when the brain takes one (0.3.42,
# QA-183). If that leave is refused, fails or hasn't ended in time, a plain one follows at once
# (restore_line) and the check fails: the target was not proved. NOT TESTED in its words means there was
# no time to find out, which says nothing about the brain. With no target in the snapshot, or
# too little time left, the plain leave goes first, and the check fails the same.
leave_naming_target() {
    local target left why
    if [ "$(snap '.capabilities.leaveTarget == true')" != true ]; then
        run_command leave || { problem "$COMMAND_PROBLEM"; return 1; }
        say "        this brain takes no target with a leave; a plain one was sent"
        return 0
    fi
    target="$(snap '.target // empty | tojson')"
    left=$((JOIN_SENT_MS + LEAVE_BY_SECONDS * 1000 - $(now_ms)))
    if [ -z "$target" ]; then
        why="the snapshot named no target while in line"
    elif [ "$left" -lt $((TARGET_NEEDS_SECONDS * 1000)) ]; then
        why="NOT TESTED: too late after the join to try a leave naming its target ($((left / 1000))s before the plain leave is due)"
    elif leave_with_target "$target"; then
        say "        the leave named the place it was shown: $(snap_text "$target")"
        return 0
    else
        why="the leave naming its target failed ($COMMAND_PROBLEM)"
        [ "$WAIT_OUTCOME" = timeout ] && why="NOT TESTED: the leave naming its target had not ended when the plain one was due"
    fi
    restore_line
    [ "$JOINED" = 0 ] && LINE_PROBLEM=" then left with a plain leave"
    problem "$why;$LINE_PROBLEM"
}

# leave_with_target <target JSON>: post it and wait until it finished, never past the time the plain
# leave needs. 1 with COMMAND_PROBLEM.
leave_with_target() {
    local ended=0
    WAIT_OUTCOME=""
    TARGET_WAIT=1
    if ! post_command leave "{\"target\":$1}"; then
        ended=1
    else
        wait_request "$REQUEST_ID"
        leave_proves "$REQUEST_ID" || true
        if [ "$WAIT_OUTCOME" != finished ]; then
            COMMAND_PROBLEM="leave ended $WAIT_OUTCOME$(request_note "$REQUEST_ID")"
            ended=1
        fi
    fi
    TARGET_WAIT=0
    return "$ended"
}

# snap_text <target JSON>: its phase, the only part worth a line in the output.
snap_text() { jq -r '.phase' <<<"$1" 2>/dev/null || true; }
