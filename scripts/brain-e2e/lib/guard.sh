# shellcheck shell=bash
#
# brain-e2e guards: what the script refuses before it calls anything.
#
# Production is unreachable by construction:
# - the instance is the constant INSTANCE ("sandbox"); there is no flag or setting that changes it;
#   `--instance` and BRAIN_E2E_INSTANCE exist only to be refused when they name anything else;
# - every brain call goes through sandbox_call (lib/http.sh), which builds the path from INSTANCE;
# - the one production call, production_brain_read, is a GET of one constant path;
# - before any check, the sandbox's own `GET …/sandbox/admin/brain` must say role "sandbox".

readonly INSTANCE="sandbox"
readonly SANDBOX_SLUG="local_hearth_brain_sandbox"
readonly MAX_RUNS_PER_HOUR=2
readonly RUN_WINDOW_SECONDS=3600
# A DataDome hold stops runs for at least this long, or to the reported end if later.
readonly MIN_HOLD_SECONDS=7200
readonly KEYCHAIN_TOKEN_SERVICE="hearth-ha-token"
readonly KEYCHAIN_EMAIL_SERVICE="hearth-cp-test-email"
readonly KEYCHAIN_ACCOUNT="claude"

readonly EXIT_CHECK_FAILED=1
readonly EXIT_USAGE=64
readonly EXIT_NOT_SANDBOX=65
readonly EXIT_DATADOME=69
readonly EXIT_TEMPFAIL=75
readonly EXIT_CONFIG=78

say() { printf '%s\n' "$*"; }
warn() { printf '%s\n' "$*" >&2; }

refuse() { # refuse <exit code> <message>
    warn "REFUSED: $2"
    exit "$1"
}

usage() {
    cat <<'EOF'
Usage: scripts/brain-e2e.sh [--write-record | --part a | --part b]

Runs the live E2E against the SANDBOX brain only (docs/BRAIN-TESTING.md).
  --write-record   when every check passes, write ha/releases/<version>.json
  --part a         everything, with a plain leave: the first half of a trial in two parts
  --part b         a join and only the leave that names its target, 32 min to 24 h after part A's join;
                   when every check of both passed, write ha/releases/<version>.json

There is no option that targets production.
EOF
}

# parse_args "$@": sets WRITE_RECORD, or PART (a or b). Anything that names another instance is refused.
parse_args() {
    WRITE_RECORD=0
    PART=""
    if [ -n "${BRAIN_E2E_INSTANCE:-}" ] && [ "$BRAIN_E2E_INSTANCE" != "$INSTANCE" ]; then
        refuse "$EXIT_USAGE" "BRAIN_E2E_INSTANCE must be unset or sandbox; this script never targets another instance"
    fi
    while [ $# -gt 0 ]; do
        case "$1" in
            --write-record) WRITE_RECORD=1 ;;
            --part)
                shift
                PART="${1:-}"
                [ "$PART" = a ] || [ "$PART" = b ] || refuse "$EXIT_USAGE" "--part is a or b"
                ;;
            --instance | --instance=*)
                local value="${1#--instance}"
                value="${value#=}"
                if [ -z "$value" ]; then
                    shift
                    value="${1:-}"
                fi
                [ "$value" = "$INSTANCE" ] ||
                    refuse "$EXIT_USAGE" "only the sandbox instance can be tested; this script never targets another instance"
                ;;
            -h | --help)
                usage
                exit 0
                ;;
            *)
                usage >&2
                refuse "$EXIT_USAGE" "unknown argument"
                ;;
        esac
        shift
    done
    [ "$WRITE_RECORD" = 0 ] || [ -z "$PART" ] || refuse "$EXIT_USAGE" "--part b writes the record itself, from both parts"
}

# keychain_read <service>: the item's secret, or nothing.
keychain_read() {
    command -v security >/dev/null 2>&1 || return 0
    security find-generic-password -s "$1" -a "$KEYCHAIN_ACCOUNT" -w 2>/dev/null || true
}

# The Python with aiohttp: this venv when it exists (docs/BRAIN-TESTING.md), else python3.
readonly VENV_PYTHON_REL=".local/share/hearth/brain-e2e-venv/bin/python3"
readonly LOOPBACK_URL='^http://(127\.0\.0\.1|localhost)(:[0-9]{1,5})?$'
readonly HTTPS_URL='^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?$'
# Below these, polling and waiting are only for the tests' fake HA.
readonly MIN_POLL_SECONDS=1
readonly MIN_WAIT_SECONDS=60
# The hard rule (2026-12-18): out of line within 30 s of the join, and at once on an offer.
# The plain leave is SENT at LEAVE_BY_SECONDS at the latest; whatever comes before it (the watchdog,
# check 9's wait for a leave that names a target) stops earlier by what is left to do (leave_lead_ms).
# The slowest live leave took 5.9 s.
readonly LEAVE_BY_SECONDS_REAL=17
# How often the snapshot is read while in line (GETs of the brain only, no ChargePoint call).
readonly IN_LINE_POLL_SECONDS=0.2
# Slower than this per call just before the join, and the script does not join (check 8).
readonly MAX_CALL_MS=1000
# The Mac is quiet: no run at this load or over, nor while anything holds a build lock (refuse_if_busy).
readonly MAX_LOAD=10
readonly BUILD_LOCKS_DIR=/tmp/hearth-locks
readonly FAKE_NONCE_SHAPE='^[0-9a-f]{32}$'

# load_config: HA_BASE, HA_TOKEN, TEST_EMAIL, SEARCH_LAT/LON, STATE_DIR, RELEASES_DIR, REGISTRY_BASE,
# POLL_SECONDS, WAIT_SECONDS, PYTHON. A missing or malformed value refuses before any call.
#
# TEST_HARNESS is 1 only for the tests' fake HA (is_fake_ha). Only then are the test overrides
# honoured (state and releases directories, the registry, polling and waiting under the floors),
# and the Keychain is never read. Anything else, a loopback SSH tunnel to the real HA included,
# gets every real-mode guard and has the overrides refused.
load_config() {
    local tool
    for tool in curl jq python3; do
        command -v "$tool" >/dev/null 2>&1 || refuse "$EXIT_CONFIG" "$tool is required"
    done
    PYTHON="python3"
    [ -x "$HOME/$VENV_PYTHON_REL" ] && PYTHON="$HOME/$VENV_PYTHON_REL"
    "$PYTHON" -I -c 'import aiohttp' 2>/dev/null ||
        refuse "$EXIT_CONFIG" "no aiohttp for the Supervisor websocket: create ~/$VENV_PYTHON_REL (docs/BRAIN-TESTING.md)"

    HA_BASE="${HEARTH_HA_URL:-}"
    [ -n "$HA_BASE" ] || refuse "$EXIT_CONFIG" "set HEARTH_HA_URL to your Home Assistant base URL (https://…)"
    [[ "$HA_BASE" =~ $HTTPS_URL || "$HA_BASE" =~ $LOOPBACK_URL ]] ||
        refuse "$EXIT_CONFIG" "HEARTH_HA_URL must be https://host[:port] with no path"
    TEST_HARNESS=0
    is_fake_ha && TEST_HARNESS=1
    if [ "$TEST_HARNESS" = 0 ]; then
        local name
        for name in BRAIN_E2E_STATE_DIR BRAIN_E2E_RELEASES_DIR BRAIN_E2E_REGISTRY_URL BRAIN_E2E_LEAVE_BY_SECONDS \
            BRAIN_E2E_LOAD BRAIN_E2E_LOCKS_DIR BRAIN_E2E_SCRIPT_COMMIT; do
            [ -z "$(printenv "$name" || true)" ] || refuse "$EXIT_CONFIG" "$name is only for the tests' fake HA"
        done
    fi

    if [ "$TEST_HARNESS" = 1 ]; then
        HA_TOKEN="${HEARTH_HA_TOKEN:-}"
        TEST_EMAIL="${BRAIN_E2E_TEST_EMAIL:-}"
    else
        HA_TOKEN="${HEARTH_HA_TOKEN:-$(keychain_read "$KEYCHAIN_TOKEN_SERVICE")}"
        TEST_EMAIL="${BRAIN_E2E_TEST_EMAIL:-$(keychain_read "$KEYCHAIN_EMAIL_SERVICE")}"
    fi
    [ -n "$HA_TOKEN" ] || refuse "$EXIT_CONFIG" "no HA token: Keychain $KEYCHAIN_TOKEN_SERVICE (account $KEYCHAIN_ACCOUNT)"
    [[ "$HA_TOKEN" =~ ^[A-Za-z0-9._-]+$ ]] || refuse "$EXIT_CONFIG" "the HA token has an unexpected shape"
    # Only grepped for in the sandbox log (check 10); never sent anywhere. Without it check 10 could
    # never pass, so the run is refused before any traffic.
    [[ "$TEST_EMAIL" =~ ^[^[:space:]@]+@[^[:space:]@]+$ ]] ||
        refuse "$EXIT_CONFIG" "no test email: set Keychain $KEYCHAIN_EMAIL_SERVICE (account $KEYCHAIN_ACCOUNT) or BRAIN_E2E_TEST_EMAIL"

    SEARCH_LAT="${BRAIN_E2E_LAT:-}"
    SEARCH_LON="${BRAIN_E2E_LON:-}"
    [[ "$SEARCH_LAT" =~ ^-?[0-9]{1,2}(\.[0-9]{1,8})?$ && "$SEARCH_LON" =~ ^-?[0-9]{1,3}(\.[0-9]{1,8})?$ ]] ||
        refuse "$EXIT_CONFIG" "set BRAIN_E2E_LAT and BRAIN_E2E_LON to the test location (plain decimals)"

    STATE_DIR="${BRAIN_E2E_STATE_DIR:-$HOME/.local/state/hearth/brain-e2e}"
    RELEASES_DIR="${BRAIN_E2E_RELEASES_DIR:-$REPO_ROOT/ha/releases}"
    REGISTRY_BASE="${BRAIN_E2E_REGISTRY_URL:-https://ghcr.io}"
    [[ "$REGISTRY_BASE" =~ $HTTPS_URL || "$REGISTRY_BASE" =~ $LOOPBACK_URL ]] ||
        refuse "$EXIT_CONFIG" "BRAIN_E2E_REGISTRY_URL must be https://host[:port]"
    POLL_SECONDS="${BRAIN_E2E_POLL_SECONDS:-5}"
    WAIT_SECONDS="${BRAIN_E2E_WAIT_SECONDS:-240}"
    [[ "$POLL_SECONDS" =~ ^[0-9]+(\.[0-9]+)?$ && "$WAIT_SECONDS" =~ ^[0-9]+$ ]] ||
        refuse "$EXIT_CONFIG" "BRAIN_E2E_POLL_SECONDS and BRAIN_E2E_WAIT_SECONDS must be numbers"
    LEAVE_BY_SECONDS="$LEAVE_BY_SECONDS_REAL"
    if [ "$TEST_HARNESS" = 1 ] && [ -n "${BRAIN_E2E_LEAVE_BY_SECONDS:-}" ]; then
        [[ "$BRAIN_E2E_LEAVE_BY_SECONDS" =~ ^[0-9]+$ ]] || refuse "$EXIT_CONFIG" "BRAIN_E2E_LEAVE_BY_SECONDS must be whole seconds"
        LEAVE_BY_SECONDS="$BRAIN_E2E_LEAVE_BY_SECONDS"
    fi
    if [ "$TEST_HARNESS" = 0 ]; then
        [ "${POLL_SECONDS%%.*}" -ge "$MIN_POLL_SECONDS" ] || POLL_SECONDS="$MIN_POLL_SECONDS"
        [ "$WAIT_SECONDS" -ge "$MIN_WAIT_SECONDS" ] || WAIT_SECONDS="$MIN_WAIT_SECONDS"
    fi
}

# is_fake_ha: 0 only for the tests' fake HA. It needs all three, none of which a real Home Assistant
# (or a tunnel to one) can meet: a loopback http URL, the run's nonce in BRAIN_E2E_FAKE_NONCE, and
# that nonce echoed by a tokenless GET /_fake/state (a real HA answers 404 or 401). No token is sent.
is_fake_ha() {
    local nonce="${BRAIN_E2E_FAKE_NONCE:-}" answer
    [[ "$HA_BASE" =~ $LOOPBACK_URL && "$nonce" =~ $FAKE_NONCE_SHAPE ]] || return 1
    answer="$(curl -sS --noproxy '*' --proto '=http' --max-redirs 0 -m 5 "$HA_BASE/_fake/state" 2>/dev/null |
        jq -r '.nonce // empty' 2>/dev/null)" || return 1
    [ "$answer" = "$nonce" ]
}

now_epoch() { date +%s; }

# now_ms: epoch milliseconds, from Python where `date` has no %N.
now_ms() {
    local t n
    t="$(date +%s.%N)"
    n="${t#*.}"
    [[ "$n" =~ ^[0-9]{3} ]] || { "$PYTHON" -I -c 'import time; print(time.time_ns() // 1000000)'; return; }
    printf '%s%s\n' "${t%%.*}" "${n:0:3}"
}

# lock_state: the state directory (0700) and one run at a time.
lock_state() {
    mkdir -p "$STATE_DIR"
    chmod 700 "$STATE_DIR"
    mkdir "$STATE_DIR/lock" 2>/dev/null || refuse "$EXIT_TEMPFAIL" "another brain-e2e run holds $STATE_DIR/lock"
    LOCKED=1
}

unlock_state() {
    if [ "${LOCKED:-0}" = 1 ]; then
        rmdir "$STATE_DIR/lock" 2>/dev/null || true
        LOCKED=0
    fi
}

# refuse_if_held: a DataDome hold recorded by an earlier run stops this one before any call.
refuse_if_held() {
    local file="$STATE_DIR/hold-until" until
    [ -f "$file" ] || return 0
    until="$(cat "$file")"
    [[ "$until" =~ ^[0-9]+$ ]] ||
        refuse "$EXIT_TEMPFAIL" "$file is unreadable; a DataDome hold may be in force. Check with the owner before removing it (docs/BRAIN-TESTING.md)"
    if [ "$(now_epoch)" -lt "$until" ]; then
        refuse "$EXIT_TEMPFAIL" "a DataDome hold was seen; no run until $(date -r "$until" 2>/dev/null || echo "$until") (docs/BRAIN-TESTING.md)"
    fi
    rm -f "$file"
}

# refuse_if_busy: a busy Mac makes every call slower, and in line there are only seconds. Refuses at a
# load (1 min) of MAX_LOAD or more, while a build lock (flock) is held, and during quiet time (RECORDED).
# A lock held for this very trial doesn't refuse it: its .who file (xcodebuild.who for xcodebuild.lock)
# says "trial <pid>" (hold-mac.py), and that process is alive with the lock open. A name left behind by a
# trial that let go never counts, whoever holds the lock now.
# What can't be read refuses too. Runs before this run is counted and before any call. The tests' fake
# HA runs on busy machines: there it checks only what BRAIN_E2E_LOAD and BRAIN_E2E_LOCKS_DIR name.
refuse_if_busy() {
    local locks="$BUILD_LOCKS_DIR" load="" busy
    if [ "$TEST_HARNESS" = 1 ]; then
        [ -n "${BRAIN_E2E_LOCKS_DIR:-}" ] || return 0
        locks="$BRAIN_E2E_LOCKS_DIR"
        load="${BRAIN_E2E_LOAD:-}"
    fi
    busy="$("$PYTHON" -I - "$MAX_LOAD" "$locks" "$load" <<'EOF'
import fcntl, os, pathlib, shutil, subprocess, sys
limit, locks, load = float(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3]
load = float(load) if load else os.getloadavg()[0]
why = [f"the load is {load:.0f} (it must be under {limit:.0f})"] if load >= limit else []
def ours(lock):
    who = lock.with_suffix(".who")
    words = who.read_text().split() if who.exists() else []
    if words[:1] != ["trial"] or not words[1:2] or not words[1].isdigit():
        return False
    lsof = shutil.which("lsof") or "/usr/sbin/lsof"
    try:
        opened = subprocess.run([lsof, "-t", "-a", "-p", words[1], str(lock)], capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.TimeoutExpired):
        return False  # not known to be the trial's, so it is somebody's
    return words[1] in opened.stdout.split()
if locks.exists():
    if (locks / "RECORDED").exists():
        why.append("quiet time is on (RECORDED)")
    for lock in sorted(p for p in locks.iterdir() if p.name.endswith(".lock")):
        with open(lock) as held:
            try:
                fcntl.flock(held, fcntl.LOCK_SH | fcntl.LOCK_NB)
            except BlockingIOError:
                if not ours(lock):
                    why.append(f"{lock.name} is held")
print("; ".join(why))
EOF
    )" || busy="its load and build locks could not be read"
    [ -z "$busy" ] || refuse "$EXIT_TEMPFAIL" "this Mac is not quiet: $busy. Run it when nothing is building (docs/BRAIN-TESTING.md)"
}

# remember_hold <iso until or empty>: later runs refuse until max(until, now + MIN_HOLD_SECONDS).
remember_hold() {
    local floor until
    floor=$(($(now_epoch) + MIN_HOLD_SECONDS))
    until="$("$PYTHON" -I -c 'import sys, datetime
try:
    print(int(datetime.datetime.fromisoformat(sys.argv[1]).timestamp()))
except ValueError:
    print(0)' "${1:-x}" 2>/dev/null || echo 0)"
    [[ "$until" =~ ^[0-9]+$ ]] || until=0
    [ "$until" -gt "$floor" ] || until="$floor"
    printf '%s\n' "$until" >"$STATE_DIR/hold-until"
}

# count_run: at most MAX_RUNS_PER_HOUR runs in any hour; this run is counted before its first
# ChargePoint-touching call, whatever its outcome.
count_run() {
    local file="$STATE_DIR/runs" now kept="" recent=0 line
    now="$(now_epoch)"
    if [ -f "$file" ]; then
        while IFS= read -r line; do
            if [[ "$line" =~ ^[0-9]+$ ]] && [ $((now - line)) -lt "$RUN_WINDOW_SECONDS" ]; then
                kept="$kept$line"$'\n'
                recent=$((recent + 1))
            fi
        done <"$file"
    fi
    if [ "$recent" -ge "$MAX_RUNS_PER_HOUR" ]; then
        refuse "$EXIT_TEMPFAIL" "$MAX_RUNS_PER_HOUR E2E runs in the last hour already; wait (docs/BRAIN-TESTING.md)"
    fi
    printf '%s%s\n' "$kept" "$now" >"$file"
}
