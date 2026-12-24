#!/usr/bin/env bash
#
# The live E2E for Hearth Brain, against the SANDBOX instance only (docs/BRAIN-TESTING.md).
#
# Usage: scripts/brain-e2e.sh [--write-record | --part a | --part b]
#
# --part a, --part b: the full trial in two parts, two joins at least 32 min apart (lib/parts.sh). A does
# everything and leaves plainly; B joins and does only the leave that names its target: no Auto, and nothing
# between the join and the leave. Same guards and limits, and each counts as a run. B writes the record
# when every check of both passed; if either did not, both run again.
#
# It refuses, before any call, every other instance (there is no option that targets production),
# a third run within an hour, and any run while an earlier DataDome hold lasts. Before the first
# check, the sandbox's own GET /api/hearth_brain/sandbox/admin/brain must answer role "sandbox".
# Production is only read, never written to: GET …/production/admin/brain before and after (check
# 11), and GET …/production/snapshot, its legacy snapshot, before the run, between checks and before
# every ChargePoint-touching command. A production sign-in hold or DataDome block stops the run
# (exit 69), as a sandbox hold does (lib/production.sh).
#
# Checks, in order (a failure skips the rest except 10 and 11):
#   1 health-version         2 account-is-test       3 isolation-not-bound   4 sign-in-state
#   5 check-plugs            6 location-search       7 settings-round-trip
#   8 join-and-auto-on-off   9 leave-and-clean      10 no-secrets-in-log    11 production-untouched
# 5 also reads the site's station details (0.3.9, "Avoid shared chargers").
# 8: watch-only off (confirmed), join, watch-only on, Auto on, Auto off. 9: watch-only off, leave,
# watch-only on, the run ends; the leave names the snapshot's target when the brain takes one, and a
# plain leave follows at once if that one is refused. Auto is only ever on while watch-only is on.
# On any exit the test account is put back: Auto off first, then out of line, then watch-only on.
#
# --write-record writes ha/releases/<version>.json (Task 5's pass record) only when all 11 passed.
#
# Settings (environment):
#   HEARTH_HA_URL            Home Assistant base URL, https://host[:port] (required)
#   BRAIN_E2E_LAT/LON        the test location's coordinates, plain decimals (required)
#   BRAIN_E2E_TEST_EMAIL     the test account's email, only grepped for in the log
#                            (else Keychain hearth-cp-test-email, account claude)
#   HEARTH_HA_TOKEN          else Keychain hearth-ha-token (account claude)
# Run ledger, lock and hold marker: ~/.local/state/hearth/brain-e2e. The BRAIN_E2E_STATE_DIR,
# _RELEASES_DIR and _REGISTRY_URL overrides work only against the tests' loopback fake HA.
#
# Exit: 0 passed, 1 a check failed, 64 refused argument or instance, 65 not the sandbox,
#       69 DataDome hold (stopped), 75 rate limit / hold / another run, 78 configuration.
#
# shellcheck source-path=SCRIPTDIR/brain-e2e
set -euo pipefail

# No proxy ever sees the HA token: curl also gets --noproxy '*', and aiohttp ignores the
# environment (trust_env is off).
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY ftp_proxy FTP_PROXY no_proxy NO_PROXY

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
E2E_DIR="$SCRIPT_DIR/brain-e2e"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

. "$E2E_DIR/lib/guard.sh"
. "$E2E_DIR/lib/http.sh"
. "$E2E_DIR/lib/brain.sh"
. "$E2E_DIR/lib/record.sh"
. "$E2E_DIR/lib/production.sh"
. "$E2E_DIR/lib/parts.sh"
. "$E2E_DIR/checks/01-health-version.sh"
. "$E2E_DIR/checks/02-account-is-test.sh"
. "$E2E_DIR/checks/03-isolation-not-bound.sh"
. "$E2E_DIR/checks/04-sign-in-state.sh"
. "$E2E_DIR/checks/05-check-plugs.sh"
. "$E2E_DIR/checks/06-location-search.sh"
. "$E2E_DIR/checks/07-settings-round-trip.sh"
. "$E2E_DIR/checks/08-join-and-auto-on-off.sh"
. "$E2E_DIR/checks/09-leave-and-clean.sh"
. "$E2E_DIR/checks/10-no-secrets-in-log.sh"
. "$E2E_DIR/checks/11-production-untouched.sh"

# name:function, in run order. 10 and 11 run even after a failure.
readonly CHECKS="health-version:check_health_version account-is-test:check_account_is_test
isolation-not-bound:check_isolation_not_bound sign-in-state:check_sign_in_state
check-plugs:check_check_plugs location-search:check_location_search
settings-round-trip:check_settings_round_trip join-and-auto-on-off:check_join_and_auto_on_off
leave-and-clean:check_leave_and_clean no-secrets-in-log:check_no_secrets_in_log
production-untouched:check_production_untouched"
# The two parts' own lists (the promote gate reads all three from here).
readonly PART_A_CHECKS="health-version:check_health_version account-is-test:check_account_is_test
isolation-not-bound:check_isolation_not_bound sign-in-state:check_sign_in_state
check-plugs:check_check_plugs location-search:check_location_search
settings-round-trip:check_settings_round_trip join-and-auto-on-off:check_join_and_auto_on_off
plain-leave-and-clean:check_leave_and_clean no-secrets-in-log:check_no_secrets_in_log
production-untouched:check_production_untouched"
readonly PART_B_CHECKS="health-version:check_health_version account-is-test:check_account_is_test
isolation-not-bound:check_isolation_not_bound sign-in-state:check_sign_in_state
check-plugs:check_check_plugs join-only:check_join_only
named-leave-and-clean:check_leave_and_clean no-secrets-in-log:check_no_secrets_in_log
production-untouched:check_production_untouched"
readonly ALWAYS_RUN=" no-secrets-in-log production-untouched "
readonly CHECK_COUNT=11
# shellcheck disable=SC2034 # read by the promote gate
readonly PART_A_CHECK_COUNT=11
# shellcheck disable=SC2034 # read by the promote gate
readonly PART_B_CHECK_COUNT=9

on_exit() {
    local rc=$?
    # First: no signal may cut the clean-up short (it ends with watch-only back on).
    trap '' INT TERM HUP
    trap - EXIT
    if [ -n "${WORK_DIR:-}" ]; then
        restore_account || [ "$rc" -ne 0 ] || rc="$EXIT_CHECK_FAILED"
        # A run cut short is saved too, as not passed. (After the clean-up: a place is left first.)
        [ ! -f "$WORK_DIR/results" ] || save_part "$WORK_DIR/results" false || true
    fi
    [ -n "${RECORD_TMP:-}" ] && rm -f "$RECORD_TMP"
    http_teardown
    unlock_state
    exit "$rc"
}

# leave_before_more: a step failed with a place maybe held: leave now, before checks 10 and 11, not
# at the exit. What can't be put back is tried once more there. A hold it met stops the run.
leave_before_more() {
    [ "$JOINED" = 1 ] || return 0
    restore_account || true
    CLEANING=0
    [ "$HELD" = 0 ] || exit "$EXIT_DATADOME"
}

run_checks() { # run_checks <results file>
    local results="$1" entry name fn skipping=0 failed=0 checks="$CHECKS"
    case "$PART" in a) checks="$PART_A_CHECKS" ;; b) checks="$PART_B_CHECKS" ;; esac
    : >"$results"
    for entry in $checks; do
        name="${entry%%:*}"
        fn="${entry#*:}"
        if [ "$skipping" = 1 ] && [[ "$ALWAYS_RUN" != *" $name "* ]]; then
            say "  skip  $name"
            printf '%s skipped\n' "$name" >>"$results"
            continue
        fi
        CHECK_PROBLEM=""
        # Between steps: production must still show no hold (a hold exits 69 here). Not between the
        # join and the leave: a place is left whatever production says; the next check reads it.
        if [ "$JOINED" != 1 ] && ! guard_production; then
            say "  FAIL  $name: $PRODUCTION_PROBLEM"
            printf '%s failed\n' "$name" >>"$results"
            skipping=1
            failed=1
            continue
        fi
        if "$fn"; then
            say "  pass  $name"
            printf '%s passed\n' "$name" >>"$results"
        else
            say "  FAIL  $name: ${CHECK_PROBLEM:-failed}"
            case "${CHECK_PROBLEM:-}" in
                "NOT TESTED:"*) printf '%s not-tested\n' "$name" >>"$results" ;;
                *) printf '%s failed\n' "$name" >>"$results" ;;
            esac
            skipping=1
            failed=1
            leave_before_more
        fi
    done
    return "$failed"
}

main() {
    parse_args "$@"
    load_config
    lock_state
    trap on_exit EXIT
    trap 'exit 130' INT TERM HUP
    refuse_if_held
    refuse_if_busy
    prepare_part
    count_run
    start_part
    http_setup
    say "Hearth Brain E2E: sandbox only"
    guard_sandbox
    production_baseline
    local results="$WORK_DIR/results"
    if ! run_checks "$results"; then
        save_part "$results" false || true
        say "E2E FAILED; no record written."
        exit "$EXIT_CHECK_FAILED"
    fi
    # Put the account back first: a record is written only for a run that also cleaned up.
    restore_account || exit "$EXIT_CHECK_FAILED"
    if [ -n "$PART" ]; then
        save_part "$results" true || exit "$EXIT_CHECK_FAILED"
        say "E2E part $PART passed: all $(wc -l <"$results" | tr -d ' ') checks."
        [ "$PART" = a ] || write_two_part_record
        return 0
    fi
    say "E2E passed: all $CHECK_COUNT checks."
    if [ "$WRITE_RECORD" = 1 ]; then
        write_record "$results"
    fi
}

main "$@"
