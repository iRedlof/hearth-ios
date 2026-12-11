# shellcheck shell=bash
# Check 10: the sandbox add-on's log holds no test email, no probe install id and no HA token.
# A match is reported by kind only: the matching line is never printed.
check_no_secrets_in_log() {
    [ -n "${TEST_EMAIL:-}" ] ||
        { problem "no test email to look for: set BRAIN_E2E_TEST_EMAIL or Keychain $KEYCHAIN_EMAIL_SERVICE"; return 1; }
    sandbox_logs
    [ "$HTTP_STATUS" = 200 ] || { problem "the sandbox log answered $HTTP_STATUS"; return 1; }
    local log="$HTTP_BODY" patterns="$WORK_DIR/pattern"
    (umask 077 && printf '%s\n' "$TEST_EMAIL" >"$patterns")
    grep -qiF -f "$patterns" "$log" && { problem "the test account's email appears in the sandbox log"; return 1; }
    printf '%s\n' "$HA_TOKEN" >"$patterns"
    grep -qF -f "$patterns" "$log" && { problem "the HA token appears in the sandbox log"; return 1; }
    if [ -n "${PROBE_INSTALL:-}" ]; then
        printf '%s\n' "$PROBE_INSTALL" >"$patterns"
        grep -qiF -f "$patterns" "$log" && { problem "the probe's install id appears in the sandbox log"; return 1; }
    fi
    rm -f "$patterns"
    return 0
}
