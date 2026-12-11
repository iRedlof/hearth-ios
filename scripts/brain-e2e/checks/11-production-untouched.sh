# shellcheck shell=bash
# Check 11: production's sign-in count is the same as before the run (production_baseline).

# read_production_signins: PRODUCTION_SIGNINS from production's admin/brain (GET only), or 1.
read_production_signins() {
    production_brain_read
    [ "$HTTP_STATUS" = 200 ] || return 1
    [ "$(json_field '.role')" = production ] || return 1
    if [ "$(json_field '.ipHold.held == true')" = true ]; then
        stop_for_hold "$(json_field '.ipHold.until // empty')"
    fi
    PRODUCTION_SIGNINS="$(json_field '.gate.signInsThisHour')"
    [[ "$PRODUCTION_SIGNINS" =~ ^[0-9]+$ ]]
}

# production_baseline: before the first check. Without it check 11 could never pass.
production_baseline() {
    read_production_signins ||
        refuse "$EXIT_CHECK_FAILED" "cannot read production's sign-in count (GET …/production/admin/brain); check 11 could never pass"
    PRODUCTION_SIGNINS_BEFORE="$PRODUCTION_SIGNINS"
}

check_production_untouched() {
    read_production_signins || { problem "cannot read production's sign-in count"; return 1; }
    [ "$PRODUCTION_SIGNINS" = "$PRODUCTION_SIGNINS_BEFORE" ] ||
        { problem "production's sign-ins this hour went $PRODUCTION_SIGNINS_BEFORE -> $PRODUCTION_SIGNINS during the run"; return 1; }
}
