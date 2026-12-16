# shellcheck shell=bash
# Check 11: production made no sign-in during the run (lib/production.sh).
# - Sign-ins today (logins + failed) rose: production signed in. Fail.
# - Sign-ins today fell: production's day rolled over, so the run can't be judged. Fail (safe).
# - The rolling hour rose: a sign-in. Fail. It may fall (an old sign-in leaving the hour).
# - The hourly reading appeared or vanished mid-run (production changed version): fail (safe).

check_production_untouched() {
    read_production_signins || { problem "cannot read production's sign-in count"; return 1; }
    local day0="$PRODUCTION_DAY_BEFORE" day1="$PRODUCTION_DAY" hour0="$PRODUCTION_HOUR_BEFORE" hour1="$PRODUCTION_HOUR"
    if [ "$day1" -gt "$day0" ]; then
        problem "production signed in during the run (sign-ins today $day0 -> $day1)"
        return 1
    fi
    if [ "$day1" -lt "$day0" ]; then
        problem "production's day rolled over during the run (sign-ins today $day0 -> $day1); can't tell, run again"
        return 1
    fi
    if [ "$hour0" = none ] || [ "$hour1" = none ]; then
        [ "$hour0" = "$hour1" ] ||
            { problem "production's hourly sign-in count appeared or vanished during the run ($hour0 -> $hour1)"; return 1; }
        return 0
    fi
    if [ "$hour1" -gt "$hour0" ]; then
        problem "production signed in during the run (sign-ins this hour $hour0 -> $hour1)"
        return 1
    fi
    return 0
}
