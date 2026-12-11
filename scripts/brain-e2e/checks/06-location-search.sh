# shellcheck shell=bash
# Check 6: a location search around BRAIN_E2E_LAT/LON answers sites, including the saved one.
check_location_search() {
    sandbox_call GET "admin/accounts/$ACCOUNT_ID/locations?lat=$SEARCH_LAT&lon=$SEARCH_LON"
    [ "$HTTP_STATUS" = 200 ] || { problem "locations answered $HTTP_STATUS $(reply_error)"; return 1; }
    [ "$(json_field '(.locations | length) > 0 and all(.locations[]; .id | test("^loc-"))')" = true ] ||
        { problem "the search found no sites"; return 1; }
    local found
    found="$WORK_DIR/locations"
    cp "$HTTP_BODY" "$found"
    snapshot || { problem "the snapshot answered $HTTP_STATUS"; return 1; }
    SAVED_LOCATION_ID="$(snap '.settings.location.id // empty')"
    [ -n "$SAVED_LOCATION_ID" ] || { problem "no saved location: pick the test location on /dashboard/brain-sandbox"; return 1; }
    [ "$(jq -r --arg id "$SAVED_LOCATION_ID" 'any(.locations[]; .id == $id)' "$found")" = true ] ||
        { problem "the saved location is not near BRAIN_E2E_LAT/LON"; return 1; }
}
