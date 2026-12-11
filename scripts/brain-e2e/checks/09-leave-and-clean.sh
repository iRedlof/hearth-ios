# shellcheck shell=bash
# Check 9: with Auto off (post_command refuses watch-only off otherwise), watch-only off
# (confirmed), leave, watch-only on, then the run must end: out of line with no run, within the
# wait, else ATTENTION.
check_leave_and_clean() {
    [ "$JOINED" = 1 ] || { problem "check 8 left no place to leave"; return 1; }
    WATCH_ONLY_OFF=1
    post_command watchOnlyOff '{"confirmed":true}' || { problem "$COMMAND_PROBLEM"; return 1; }
    wait_snapshot '.watchOnly == false' || { problem "watch-only did not turn off"; return 1; }
    run_command leave || { problem "$COMMAND_PROBLEM"; return 1; }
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
