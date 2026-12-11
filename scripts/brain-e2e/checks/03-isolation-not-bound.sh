# shellcheck shell=bash
# Check 3: a random, never-bound install reaches no account (409 not-bound).
check_isolation_not_bound() {
    PROBE_INSTALL="$(new_request_id)"
    sandbox_call GET "phone/snapshot?client=iphone" "" "X-Hearth-Install: $PROBE_INSTALL"
    if ! { [ "$HTTP_STATUS" = 409 ] && [ "$(reply_error)" = not-bound ]; }; then
        problem "a random install was answered $HTTP_STATUS $(reply_error), not 409 not-bound"
        return 1
    fi
}
