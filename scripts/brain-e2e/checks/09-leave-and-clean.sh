# shellcheck shell=bash
# Check 9: with Auto off (post_command refuses watch-only off otherwise), watch-only off
# (sent with its confirmation), leave, watch-only on, then the run must end: out of line with no run, within the
# wait, else ATTENTION.
check_leave_and_clean() {
    [ "$JOINED" = 1 ] || { problem "check 8 left no place to leave"; return 1; }
    LEAVING=1
    WATCH_ONLY_OFF=1
    # In force once answered; the brain refuses a leave (409) if it isn't.
    # (Part B joined and left it off.)
    [ "$WATCH_ONLY_SET" = off ] ||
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
# One leave is judged again after the plain one: a named leave still in the brain's queue when the plain
# leave was due (late_leave_named_it). The plain leave goes at the same moment whatever comes of it.
leave_naming_target() {
    local target left why late=0
    if [ "$PART" = a ]; then
        run_command leave || { problem "$COMMAND_PROBLEM"; return 1; }
        return 0
    fi
    if [ "$(snap '.capabilities.leaveTarget == true')" != true ]; then
        run_command leave || { problem "$COMMAND_PROBLEM"; return 1; }
        say "        this brain takes no target with a leave; a plain one was sent"
        [ "$PART" != b ] || { confirm_left "$CONFIRM_LEFT_SECONDS" || true; problem "NOT TESTED: this brain takes no target with a leave"; return 1; }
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
        [ "$WAIT_OUTCOME" = timeout ] && late=1 && why="NOT TESTED: the leave naming its target had not ended when the plain one was due"
    fi
    restore_line
    if [ "$late" = 1 ] && late_leave_named_it "$REQUEST_ID"; then
        say "        the leave named the place it was shown: $(snap_text "$target"); ChargePoint confirmed it before the plain leave, sent meanwhile, made its first call"
        return 0
    fi
    [ "$JOINED" = 0 ] && LINE_PROBLEM=" then left with a plain leave"
    problem "$why;$LINE_PROBLEM"
}

# late_leave_named_it <plain leave's id>: 0 when the named leave is what left, though the plain one had been
# sent before it ended. "Not in line" from the plain leave alone never proves that, so all of this must hold:
# - the named leave's row finished, and no place shows;
# - the brain's timeline has exactly one leave call of the named leave, answered 200 by ChargePoint;
# - every ChargePoint call of the plain leave went out after that answer (their times are in the timeline,
#   to the millisecond), and none of them is a leave call.
# A missing or unreadable line, or calls that overlap, is not proof.
late_leave_named_it() {
    [ "$JOINED" = 0 ] && [ -n "$NAMED_LEAVE_ID" ] && [ -n "$1" ] && [ "$1" != "$NAMED_LEAVE_ID" ] || return 1
    [ "$LEAVE_ENDED" = "failed$NOT_IN_LINE_NOTE" ] || return 1
    [ "$(jq -r --arg id "$NAMED_LEAVE_ID" '[.requests[]? | select(.id == $id and .command == "leave") | .outcome][0] // empty' "$SNAPSHOT" 2>/dev/null)" = finished ] || return 1
    sandbox_call GET "admin/accounts/$ACCOUNT_ID/events?limit=100"
    [ "$HTTP_STATUS" = 200 ] || return 1
    jq -e --arg named "$NAMED_LEAVE_ID" --arg plain "$1" "$NAMED_LEAVE_CAME_FIRST" "$HTTP_BODY" >/dev/null 2>&1
}

# A requestStep line is written just after the call is answered (about 50 ms, live): "ChargePoint call · <host> · <call> · <status> · <ms> ms",
# its time in the id. The ms are from when the call was asked for, the wait for its turn included, so
# answered - ms is the earliest it can have gone out, but for that delay: hence the 500 ms between the two.
# A line of another shape is no proof.
# shellcheck disable=SC2016 # jq's variables
readonly NAMED_LEAVE_CAME_FIRST='
    def calls($id): [.events[] | select(.kind == "requestStep" and .detail.request == $id)
        | select(.text | startswith("ChargePoint call"))
        | (.id | capture("^(?<t>[0-9]{13})-").t | tonumber) as $answered
        | (.text | capture("^ChargePoint call · (?<host>[^·]+) · (?<call>[^·]+) · (?<status>[0-9]{3}) · (?<ms>[0-9]+) ms$")) as $c
        | {answered: $answered, sent: ($answered - ($c.ms | tonumber)), call: $c.call, status: $c.status}];
    def lines($id): [.events[] | select(.kind == "requestStep" and .detail.request == $id)
        | select(.text | startswith("ChargePoint call"))] | length;
    calls($named) as $n | calls($plain) as $p | [$n[] | select(.call == "leave")] as $left
    | ($n | length) == lines($named) and ($p | length) == lines($plain)
    and ($left | length) == 1 and $left[0].status == "200"
    and ($p | length) > 0 and all($p[]; .call != "leave" and .sent > $left[0].answered + 500)'

# leave_with_target <target JSON>: post it and wait until it finished, never past the time the plain
# leave needs. 1 with COMMAND_PROBLEM.
leave_with_target() {
    local ended=0
    WAIT_OUTCOME=""
    NAMED_LEAVE_ID=""
    TARGET_WAIT=1
    if ! post_command leave "{\"target\":$1}"; then
        ended=1
    else
        NAMED_LEAVE_ID="$REQUEST_ID"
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
