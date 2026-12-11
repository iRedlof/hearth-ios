# shellcheck shell=bash
# Check 8: watch-only off (confirmed), join, leave, watch-only on. The exit trap puts watch-only
# back on and leaves the line if any step fails.
check_watch_only_join_leave() {
    snapshot || { problem "the snapshot answered $HTTP_STATUS"; return 1; }
    [ "$(snap '.spot == null and .run.active == false')" = true ] ||
        { problem "the test account is already in line or in a run"; return 1; }
    WATCH_ONLY_OFF=1
    post_command watchOnlyOff '{"confirmed":true}' || { problem "$COMMAND_PROBLEM"; return 1; }
    wait_snapshot '.watchOnly == false' || { problem "watch-only did not turn off"; return 1; }
    JOINED=1
    run_command join || { problem "$COMMAND_PROBLEM"; return 1; }
    run_command leave || { problem "$COMMAND_PROBLEM"; return 1; }
    JOINED=0
    post_command watchOnlyOn || { problem "$COMMAND_PROBLEM"; return 1; }
    wait_snapshot '.watchOnly == true' || { problem "watch-only did not turn back on"; return 1; }
    WATCH_ONLY_OFF=0
}
