# shellcheck shell=bash
# Check 8: watch-only off (confirmed), join, watch-only on, then Auto on and off while in line.
# The brain takes autoOn only with a place in line at the saved location (or a run), and Auto is
# only ever on while watch-only is on (post_command refuses otherwise), so Auto takes no step.
# Check 9 leaves. On any failure the exit trap turns Auto off first, then leaves, then turns
# watch-only back on (restore_account).
check_join_and_auto_on_off() {
    join_once || return 1
    # From here every second counts (check 9's leave needs 5 of them): a snapshot already read is not
    # read again; watch-only on, in force once answered, is confirmed by the snapshot before autoOn;
    # and Auto on is sent before the place shows. The join's end started the run it needs, and it
    # waits in the brain's queue until the join's re-read, which finds the place, is done.
    post_command watchOnlyOn || { problem "$COMMAND_PROBLEM"; return 1; }
    AUTO_ON=1
    run_command autoOn || { problem "$COMMAND_PROBLEM"; return 1; }
    WATCH_ONLY_OFF=0
    [ "$(snap '.spot != null')" = true ] || wait_snapshot '.spot != null' ||
        { problem "no place in line shows after the join"; return 1; }
    [ "$(snap '.run.auto')" = true ] || wait_snapshot '.run.auto == true' || { problem "Auto did not turn on"; return 1; }
    run_command autoOff || { problem "$COMMAND_PROBLEM"; return 1; }
    [ "$(snap '.run.auto')" = false ] || wait_snapshot '.run.auto == false' || { problem "Auto did not turn off"; return 1; }
    AUTO_ON=0
}

# join_once: watch-only off (confirmed), the join, and its end.
join_once() {
    snapshot || { problem "the snapshot answered $HTTP_STATUS"; return 1; }
    [ "$(snap '.spot == null and .run.active == false and .run.auto == false')" = true ] ||
        { problem "the test account is already in line, in a run or on Auto"; return 1; }
    WATCH_ONLY_OFF=1
    post_command watchOnlyOff '{"confirmed":true}' || { problem "$COMMAND_PROBLEM"; return 1; }
    wait_snapshot '.watchOnly == false' || { problem "watch-only did not turn off"; return 1; }
    fast_enough_to_leave || return 1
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
    JOIN_FINISHED=1
}

# Part B's join (no Auto, watch-only stays off): once the place and its target show, check 9 leaves.
# The brain shows the place first; the target comes after its read of the site's plugs, when that is due. Check
# 5's plug check has just made that read, so it isn't; the pause lets the brain's pace (one call per
# 3 s, two saved up) fill again, so the join doesn't wait for it.
readonly PACE_REFILL_SECONDS=6
check_join_only() {
    sleep "$PACE_REFILL_SECONDS"
    join_once || return 1
    wait_snapshot '.spot != null and .target != null' && return 0
    [ "$(snap '.spot != null')" = true ] || { problem "no place in line shows after the join"; return 1; }
    problem "NOT TESTED: the place shows, but no target to name"
}

# fast_enough_to_leave: three snapshots right before the join, none over MAX_CALL_MS. Leaving in time
# is counted at the pace seen from here on (SLOWEST_CALL_MS), so with a slower Home Assistant the script does not join.
fast_enough_to_leave() {
    local before took
    SLOWEST_CALL_MS=0
    for _ in 1 2 3; do
        before="$(now_ms)"
        snapshot || { problem "not joining: the snapshot answered $HTTP_STATUS"; return 1; }
        took=$(($(now_ms) - before))
        [ "$took" -le "$MAX_CALL_MS" ] ||
            { problem "not joining: a snapshot took ${took} ms (the limit is ${MAX_CALL_MS} ms), too slow to leave in time"; return 1; }
    done
}
