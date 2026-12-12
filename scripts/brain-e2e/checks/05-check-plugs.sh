# shellcheck shell=bash
# Check 5: an on-demand plug check runs and finishes, then the saved site's station details
# (brain 0.3.9, "Avoid shared chargers") are read. Reading the stations list asks the brain for
# them. Within WAIT_SECONDS at least one charger has been read (sharedRead, sharedCheckedAt), and
# every station carries the shared fields. The brain makes at most one anonymous station-detail
# call per 30 s, cached 7 days per charger, so a site read within the week answers at once, with
# no ChargePoint call at all.
check_check_plugs() {
    run_command checkPlugs || { problem "$COMMAND_PROBLEM"; return 1; }
    check_shared_read
}

check_shared_read() {
    local path="admin/accounts/$ACCOUNT_ID/location/stations" deadline
    deadline=$(($(now_epoch) + WAIT_SECONDS))
    while :; do
        sandbox_call GET "$path"
        [ "$HTTP_STATUS" = 200 ] || { problem "location/stations answered $HTTP_STATUS $(reply_error)"; return 1; }
        [ "$(json_field '(.stations | type) == "array" and (.stations | length) > 0
            and all(.stations[]; has("shared") and (.autoExcluded | type) == "boolean")')" = true ] ||
            { problem "the stations list carries no shared fields"; return 1; }
        if [ "$(json_field '.sharedRead >= 1 and (.sharedCheckedAt | type) == "string"')" = true ]; then
            return 0
        fi
        [ "$(now_epoch)" -lt "$deadline" ] || { problem "no station detail was read in ${WAIT_SECONDS}s"; return 1; }
        sleep "$POLL_SECONDS"
    done
}
