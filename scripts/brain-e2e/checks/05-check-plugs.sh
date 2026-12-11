# shellcheck shell=bash
# Check 5: an on-demand plug check runs and finishes.
check_check_plugs() {
    run_command checkPlugs || { problem "$COMMAND_PROBLEM"; return 1; }
}
