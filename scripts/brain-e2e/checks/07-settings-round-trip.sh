# shellcheck shell=bash
# Check 7: the accept mode changes and changes back, and the saved location is set again.
# put_setting <path> <body> <jq field> <expected>: 200 and the reply's field is the expected value.
put_setting() {
    sandbox_call PUT "$1" "$2"
    [ "$HTTP_STATUS" = 200 ] && [ "$(json_field "$3")" = "$4" ]
}

check_settings_round_trip() {
    snapshot || { problem "the snapshot answered $HTTP_STATUS"; return 1; }
    [ "$(snap '.run.active')" = false ] || { problem "a run is active; end it before testing"; return 1; }
    local original other path="admin/accounts/$ACCOUNT_ID/settings"
    original="$(snap '.settings.acceptMode')"
    case "$original" in
        rightAway) other=lastTwoMinutes ;;
        lastTwoMinutes) other=rightAway ;;
        *) problem "unexpected accept mode"; return 1 ;;
    esac
    ACCEPT_MODE_ORIGINAL="$original"
    put_setting "$path" "$(jq -cn --arg m "$other" '{acceptMode: $m}')" '.acceptMode' "$other" ||
        { problem "setting the accept mode answered $HTTP_STATUS $(reply_error)"; return 1; }
    put_setting "$path" "$(jq -cn --arg m "$original" '{acceptMode: $m}')" '.acceptMode' "$original" ||
        { problem "restoring the accept mode answered $HTTP_STATUS $(reply_error)"; return 1; }
    ACCEPT_MODE_ORIGINAL=""
    put_setting "$path" "$(jq -cn --arg id "$SAVED_LOCATION_ID" '{location: {id: $id}}')" '.location.id' \
        "$SAVED_LOCATION_ID" || { problem "setting the location answered $HTTP_STATUS $(reply_error)"; return 1; }
    snapshot || { problem "the snapshot answered $HTTP_STATUS"; return 1; }
    if [ "$(snap '.settings.acceptMode')" != "$original" ] || [ "$(snap '.settings.location.id')" != "$SAVED_LOCATION_ID" ]; then
        problem "the snapshot does not show the restored settings"
        return 1
    fi
}
