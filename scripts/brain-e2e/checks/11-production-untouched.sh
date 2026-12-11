# shellcheck shell=bash
# Check 11: production's sign-in count is the same as before the run (lib/production.sh).

check_production_untouched() {
    read_production_signins || { problem "cannot read production's sign-in count"; return 1; }
    [ "$PRODUCTION_SIGNINS" = "$PRODUCTION_SIGNINS_BEFORE" ] ||
        { problem "production's sign-ins this hour went $PRODUCTION_SIGNINS_BEFORE -> $PRODUCTION_SIGNINS during the run"; return 1; }
}
