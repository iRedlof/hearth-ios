# shellcheck shell=bash
# Check 4: the test account is signed in. Only a signed-out account gets one "Sign in now"; a
# rejected, capped or credential-less account is never signed in by this script.
readonly SIGNED_OUT_HEALTH="retrying"

check_sign_in_state() {
    snapshot || { problem "the snapshot answered $HTTP_STATUS"; return 1; }
    local health
    health="$(snap '.health // "<none>"')"
    if [ "$health" = signingIn ]; then
        wait_snapshot '.health != "signingIn"' || { problem "the sign-in did not settle"; return 1; }
        health="$(snap '.health // "<none>"')"
    fi
    case "$health" in
        signedIn) return 0 ;;
        "$SIGNED_OUT_HEALTH") ;;
        noCredentials) problem "no saved credentials: enter the test password on /dashboard/brain-sandbox"; return 1 ;;
        *) problem "sign-in health is $health; not signing in (docs/BRAIN-TESTING.md)"; return 1 ;;
    esac
    say "    signed out: one Sign in now"
    run_command signIn || { problem "$COMMAND_PROBLEM"; return 1; }
    wait_snapshot '.health == "signedIn"' || { problem "still not signed in after one Sign in now"; return 1; }
}
