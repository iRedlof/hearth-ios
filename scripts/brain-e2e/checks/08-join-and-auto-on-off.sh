# shellcheck shell=bash
# Check 8: watch-only off (confirmed), join, watch-only on, then Auto on and off while in line.
# The brain takes autoOn only with a place in line at the saved location (or a run), and Auto is
# only ever on while watch-only is on (post_command refuses otherwise), so Auto takes no step.
# Check 9 leaves. On any failure the exit trap turns Auto off first, then leaves, then turns
# watch-only back on (restore_account).
check_join_and_auto_on_off() {
    snapshot || { problem "the snapshot answered $HTTP_STATUS"; return 1; }
    [ "$(snap '.spot == null and .run.active == false and .run.auto == false')" = true ] ||
        { problem "the test account is already in line, in a run or on Auto"; return 1; }
    WATCH_ONLY_OFF=1
    post_command watchOnlyOff '{"confirmed":true}' || { problem "$COMMAND_PROBLEM"; return 1; }
    wait_snapshot '.watchOnly == false' || { problem "watch-only did not turn off"; return 1; }
    JOINED=1
    if ! post_command join; then
        # Nothing was sent, or the brain refused it outright: no place can have been taken. Any
        # other answer (5xx, no answer) may hide an accepted join; the exit trap settles it.
        case "$POSTED:$HTTP_STATUS" in 0:* | 1:400 | 1:409 | 1:423 | 1:429) JOINED=0 ;; esac
        problem "$COMMAND_PROBLEM"
        return 1
    fi
    wait_request "$JOIN_REQUEST_ID"
    [ "$WAIT_OUTCOME" = finished ] || { problem "join ended $WAIT_OUTCOME"; return 1; }
    wait_snapshot '.spot != null' || { problem "no place in line shows after the join"; return 1; }
    post_command watchOnlyOn || { problem "$COMMAND_PROBLEM"; return 1; }
    wait_snapshot '.watchOnly == true' || { problem "watch-only did not turn back on"; return 1; }
    WATCH_ONLY_OFF=0
    AUTO_ON=1
    run_command autoOn || { problem "$COMMAND_PROBLEM"; return 1; }
    wait_snapshot '.run.auto == true' || { problem "Auto did not turn on"; return 1; }
    run_command autoOff || { problem "$COMMAND_PROBLEM"; return 1; }
    wait_snapshot '.run.auto == false' || { problem "Auto did not turn off"; return 1; }
    AUTO_ON=0
}
