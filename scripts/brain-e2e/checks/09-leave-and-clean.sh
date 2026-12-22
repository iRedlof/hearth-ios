# shellcheck shell=bash
# Check 9: with Auto off (post_command refuses watch-only off otherwise), watch-only off
# (confirmed), leave, watch-only on, then the run must end: out of line with no run, within the
# wait, else ATTENTION.
check_leave_and_clean() {
    [ "$JOINED" = 1 ] || { problem "check 8 left no place to leave"; return 1; }
    WATCH_ONLY_OFF=1
    post_command watchOnlyOff '{"confirmed":true}' || { problem "$COMMAND_PROBLEM"; return 1; }
    wait_snapshot '.watchOnly == false' || { problem "watch-only did not turn off"; return 1; }
    leave_naming_target || return 1
    JOINED=0
    JOIN_REQUEST_ID=""
    post_command watchOnlyOn || { problem "$COMMAND_PROBLEM"; return 1; }
    wait_snapshot '.watchOnly == true' || { problem "watch-only did not turn back on"; return 1; }
    WATCH_ONLY_OFF=0
    if ! wait_snapshot '.spot == null and .run.active == false'; then
        warn "ATTENTION: the sandbox run did not end after the leave. End it on /dashboard/brain-sandbox."
        problem "the run did not end within ${WAIT_SECONDS}s of the leave"
        return 1
    fi
}

# leave_naming_target: the leave, naming the snapshot's own target when the brain takes one (0.3.42,
# QA-183). Whatever stops that leave, a plain one follows at once (restore_line), so the test account
# is never left in line, and the check fails: the target was not proved. With no target in the
# snapshot the plain leave goes first, and the check fails the same.
leave_naming_target() {
    local target why
    if [ "$(snap '.capabilities.leaveTarget == true')" != true ]; then
        run_command leave || { problem "$COMMAND_PROBLEM"; return 1; }
        say "        this brain takes no target with a leave; a plain one was sent"
        return 0
    fi
    target="$(snap '.target // empty | tojson')"
    if [ -z "$target" ]; then
        why="the snapshot named no target while in line"
    else
        LEAVE_MAY_BE_REFUSED=1
        if run_command leave "{\"target\":$target}"; then
            LEAVE_MAY_BE_REFUSED=0
            say "        the leave named the place it was shown: $(snap_text "$target")"
            return 0
        fi
        LEAVE_MAY_BE_REFUSED=0
        why="the leave naming its target failed ($COMMAND_PROBLEM)"
    fi
    restore_line
    [ "$JOINED" = 0 ] && LINE_PROBLEM=" then left with a plain leave"
    problem "$why;$LINE_PROBLEM"
}

# snap_text <target JSON>: its phase, the only part worth a line in the output.
snap_text() { jq -r '.phase' <<<"$1" 2>/dev/null || true; }
