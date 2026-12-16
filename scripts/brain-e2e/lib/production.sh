# shellcheck shell=bash
#
# brain-e2e production guard. Production is only ever read (production_brain_read and
# production_snapshot_read, both constant GETs).
#
# Until production runs 0.3 it has no GET /v1/brain, so the cross-instance DataDome relay can't
# tell the sandbox about production's holds. So production's legacy snapshot is read before the
# run, before every check and before every ChargePoint-touching command. A sign-in health of
# blocked or capped, a sign-in hold still ahead, or any DataDome block it reports
# (lib/production_hold.py) stops the run with exit 69 and the hold marker, as a sandbox hold does.

# guard_production: 0 when production's snapshot shows no hold (or, in the exit trap, when it does:
# the hold is then marked). 1 with PRODUCTION_PROBLEM when it can't be read or understood.
guard_production() {
    local file found rc reason until
    PRODUCTION_PROBLEM=""
    production_snapshot_read
    if [ "$HTTP_STATUS" != 200 ]; then
        PRODUCTION_PROBLEM="production's snapshot answered $HTTP_STATUS $(reply_error)"
        return 1
    fi
    file="$WORK_DIR/production-snapshot"
    cp "$HTTP_BODY" "$file"
    found="$("$PYTHON" -I "$E2E_DIR/lib/production_hold.py" "$file")" && rc=0 || rc=$?
    if [ "$rc" != 0 ]; then
        PRODUCTION_PROBLEM="production's snapshot could not be read"
        return 1
    fi
    if [ -n "$found" ]; then
        reason="${found%%$'\t'*}"
        until="${found#*$'\t'}"
        stop_for_hold "$until" production "$reason"
    fi
    return 0
}

# read_production_signins: PRODUCTION_HOUR and PRODUCTION_DAY, or 1.
# - PRODUCTION_HOUR: 0.3's admin/brain gate.signInsThisHour (after its ipHold check), or "none"
#   on a 0.2.x production with no admin/brain. A rolling hour: it drops when an old sign-in
#   leaves it, so only a rise means a sign-in.
# - PRODUCTION_DAY: the snapshot's signIn.loginsToday + failedLoginsToday (always read). It only
#   rises within a day, so a sign-in that an age-out hides from the hour still shows here.
read_production_signins() {
    production_brain_read
    PRODUCTION_HOUR=none
    if [ "$HTTP_STATUS" = 200 ] && [ "$(json_field '.role')" = production ]; then
        if [ "$(json_field '.ipHold.held == true')" = true ]; then
            stop_for_hold "$(json_field '.ipHold.until // empty')" production "it reports an IP hold"
        fi
        PRODUCTION_HOUR="$(json_field '.gate.signInsThisHour')"
        [[ "$PRODUCTION_HOUR" =~ ^[0-9]+$ ]] || return 1
    fi
    production_snapshot_read
    [ "$HTTP_STATUS" = 200 ] || return 1
    PRODUCTION_DAY="$(json_field '(.signIn.loginsToday // empty) + (.signIn.failedLoginsToday // 0)')"
    [[ "$PRODUCTION_DAY" =~ ^[0-9]+$ ]]
}

# production_baseline: before the first check. Production must show no hold, and its sign-in
# count must be readable (else check 11 could never pass).
production_baseline() {
    guard_production || refuse "$EXIT_CHECK_FAILED" "$PRODUCTION_PROBLEM; can't tell whether production is held"
    read_production_signins ||
        refuse "$EXIT_CHECK_FAILED" "cannot read production's sign-in count; check 11 could never pass"
    PRODUCTION_HOUR_BEFORE="$PRODUCTION_HOUR"
    PRODUCTION_DAY_BEFORE="$PRODUCTION_DAY"
}
