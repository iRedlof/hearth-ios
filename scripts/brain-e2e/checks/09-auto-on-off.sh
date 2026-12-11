# shellcheck shell=bash
# Check 9: Auto on, then off (with watch-only on, so Auto takes no step).
check_auto_on_off() {
    snapshot || { problem "the snapshot answered $HTTP_STATUS"; return 1; }
    [ "$(snap '.run.auto')" = false ] || { problem "Auto is already on"; return 1; }
    AUTO_ON=1
    run_command autoOn || { problem "$COMMAND_PROBLEM"; return 1; }
    wait_snapshot '.run.auto == true' || { problem "Auto did not turn on"; return 1; }
    run_command autoOff || { problem "$COMMAND_PROBLEM"; return 1; }
    wait_snapshot '.run.auto == false' || { problem "Auto did not turn off"; return 1; }
    AUTO_ON=0
}
