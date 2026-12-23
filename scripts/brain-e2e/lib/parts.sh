# shellcheck shell=bash
#
# A full trial in two parts (`--part a`, then `--part b`), for a sandbox too slow to do everything within one
# place in line. Part A: everything, Auto included, and a plain leave. Part B: a join and only the leave that
# names its target. Each part saves its own results and data in $STATE_DIR/parts, passed or not; only part
# B writes the record (ha/releases/<version>.json), and only when every check of both parts passed.
#
# Strict: B directly follows an A that passed. A part that failed, was NOT TESTED or never ended means both
# run again. B is refused, before any call, unless A
# - is the last part that ran, passed, and has had no B yet;
# - ran from the same script commit (a worktree with changes is refused for both);
# - joined PART_GAP_SECONDS to PART_SPAN_SECONDS ago.
# The version and the image digest are compared in B's first check, before its join.

readonly PART_GAP_SECONDS=1920   # 32 min between the two joins
readonly PART_SPAN_SECONDS=86400 # both within 24 h

PART_SAVED=0
PART_A_FILE=""
# Every command of the run, "word id" per line, so that its calls can be saved without its id.
RUN_COMMANDS=""

parts_dir() { printf '%s\n' "$STATE_DIR/parts"; }
sha256_of() { "$PYTHON" -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$1"; }
iso_of_ms() { "$PYTHON" -I -c 'import datetime, sys
print(datetime.datetime.fromtimestamp(int(sys.argv[1]) // 1000, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))' "$1"; }

# read_script_commit: SCRIPT_COMMIT, the full commit this runs from. Refuses a worktree with any change.
read_script_commit() {
    if [ "$TEST_HARNESS" = 1 ] && [ -n "${BRAIN_E2E_SCRIPT_COMMIT:-}" ]; then
        SCRIPT_COMMIT="$BRAIN_E2E_SCRIPT_COMMIT"
    else
        local changes
        changes="$(git -C "$REPO_ROOT" status --porcelain --untracked-files=all 2>/dev/null)" ||
            refuse "$EXIT_CONFIG" "can't read this worktree's state; a part names the commit it ran from"
        [ -z "$changes" ] || refuse "$EXIT_CONFIG" "this worktree has changes; a part runs only from a commit"
        SCRIPT_COMMIT="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || true)"
    fi
    [[ "$SCRIPT_COMMIT" =~ ^[0-9a-f]{40}$ ]] || refuse "$EXIT_CONFIG" "can't read the commit this runs from"
}

# prepare_part: before the run is counted and before any call. For B: finds its A and takes it.
prepare_part() {
    [ -n "$PART" ] || return 0
    read_script_commit
    local dir
    dir="$(parts_dir)"
    mkdir -p "$dir" || refuse "$EXIT_CONFIG" "can't write $dir"
    chmod 700 "$dir"
    if [ "$PART" = a ]; then
        date +%s >"$dir/last" || refuse "$EXIT_CONFIG" "can't write $dir"
        return 0
    fi
    local problem
    [ "$(cat "$dir/last" 2>/dev/null)" = "a-saved" ] && [ -f "$dir/a.json" ] ||
        refuse "$EXIT_TEMPFAIL" "part B needs a part A right before it that ended and has had no part B yet"
    problem="$(jq -r --argjson now "$(now_epoch)" --arg commit "$SCRIPT_COMMIT" \
        --argjson gap "$PART_GAP_SECONDS" --argjson span "$PART_SPAN_SECONDS" '
        if .part != "a" or .passed != true then "part A did not pass: run both parts again"
        elif .scriptCommit != $commit then "part A ran from another commit: run both parts again"
        else ($now - (.joinSentAt | fromdateiso8601)) as $age
        | if $age < $gap then "part A joined \($age / 60 | floor) min ago; at least \($gap / 60) min must pass"
          elif $age > $span then "part A joined more than \($span / 3600) h ago: run both parts again"
          else empty end end' "$dir/a.json" 2>/dev/null)" || problem="part A's results can't be read: run both parts again"
    [ -z "$problem" ] || refuse "$EXIT_TEMPFAIL" "$problem"
    PART_A_FILE="$dir/a.json"
}

# take_part_a: this B uses A up, whatever becomes of it (not when the run was refused before any call).
take_part_a() { [ "$PART" != b ] || echo "b-started" >"$(parts_dir)/last" || refuse "$EXIT_CONFIG" "can't write $(parts_dir)"; }

# same_image_as_part_a: in B's first check, before its join.
same_image_as_part_a() {
    [ "$PART" = b ] || return 0
    [ "$(jq -r '"\(.version) \(.imageDigest)"' "$PART_A_FILE")" = "$BRAIN_VERSION $IMAGE_DIGEST" ] ||
        { problem "part A ran on another version or image: run both parts again"; return 1; }
}

# save_part <results file> <passed: true or false>: once per run, at its end or in the exit trap. The data
# are the run's commands and the ChargePoint calls they made, from the brain, with no id, note or address:
# only words this script knows, times and status codes.
save_part() {
    [ -n "$PART" ] && [ "$PART_SAVED" = 0 ] && [ -n "${SCRIPT_COMMIT:-}" ] || return 0
    PART_SAVED=1
    local dir file events=/dev/null rows=/dev/null joined=""
    dir="$(parts_dir)"
    file="$dir/$(date -u +%Y%m%dT%H%M%SZ)-$PART.json"
    if [ -n "$ACCOUNT_ID" ]; then
        sandbox_call GET "admin/accounts/$ACCOUNT_ID/events?limit=100"
        [ "$HTTP_STATUS" = 200 ] && events="$WORK_DIR/part-events" && cp "$HTTP_BODY" "$events"
        sandbox_call GET "admin/accounts/$ACCOUNT_ID/snapshot?client=dashboard"
        [ "$HTTP_STATUS" = 200 ] && rows="$WORK_DIR/part-rows" && cp "$HTTP_BODY" "$rows"
    fi
    [ -z "$JOIN_SENT_MS" ] || joined="$(iso_of_ms "$JOIN_SENT_MS")"
    if jq -n --arg part "$PART" --arg version "${BRAIN_VERSION:-}" --arg digest "${IMAGE_DIGEST:-}" --arg commit "$SCRIPT_COMMIT" \
        --arg joined "$joined" --arg runAt "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson passed "$2" \
        --rawfile results "$1" --arg commands "$RUN_COMMANDS" --slurpfile events "$events" --slurpfile rows "$rows" "$PART_DATA" \
        >"$file.tmp" && mv "$file.tmp" "$file"; then
        say "Part $PART saved: $file"
    else
        rm -f "$file.tmp"
        warn "ATTENTION: part $PART could not be saved; it doesn't count"
        return 1
    fi
    if [ "$PART" = a ] && [ "$2" = true ]; then
        cp "$file" "$dir/a.json" && echo "a-saved" >"$dir/last" || return 1
    fi
    PART_FILE="$file"
}

# shellcheck disable=SC2016 # jq's variables
readonly PART_DATA='
    def lines($t): $t | split("\n") | map(select(. != "") | split(" "));
    ($events[0].events? // []) as $ev | ($rows[0].requests? // []) as $rq
    | {part: $part, version: $version, imageDigest: $digest, scriptCommit: $commit,
       joinSentAt: (if $joined == "" then null else $joined end), runAt: $runAt, passed: $passed,
       checks: (lines($results) | map({name: .[0], result: .[1]})),
       commands: (lines($commands) | map(.[0] as $word | .[1] as $id
         | ([$rq[] | select(.id == $id)][0]) as $row
         | {command: $word, outcome: ($row.outcome // null), notInLine: ($row.note == "Not in line"),
            durationMs: ($row.durationMs // null),
            calls: ([$ev[] | select(.kind == "requestStep" and .detail.request == $id)
                | select(.text | startswith("ChargePoint call"))
                | (.id | capture("^(?<t>[0-9]{13})-").t | tonumber) as $answered
                | ((.text | capture("^ChargePoint call · (?<host>map host|account host) · (?<call>[a-z ]+) · (?<status>[0-9]{3}) · (?<ms>[0-9]+) ms$"))
                    // {call: "unreadable", status: null, ms: null})
                | {call, status, answeredMs: $answered, tookMs: (if .ms == null then null else (.ms | tonumber) end)}]
                | reverse)}))}'

# write_two_part_record: part B's own end, after the account was put back.
write_two_part_record() {
    local path="$RELEASES_DIR/$BRAIN_VERSION.json" tmp a="$PART_A_FILE" b="$PART_FILE" problem
    problem="$(jq -rn --slurpfile a "$a" --slurpfile b "$b" --argjson gap "$PART_GAP_SECONDS" --argjson span "$PART_SPAN_SECONDS" \
        --argjson na "$(check_names "$PART_A_CHECKS")" --argjson nb "$(check_names "$PART_B_CHECKS")" '
        $a[0] as $a | $b[0] as $b | (($b.joinSentAt | fromdateiso8601) - ($a.joinSentAt | fromdateiso8601)) as $between
        | if [$a.part, $b.part] != ["a", "b"] then "the parts are not A and B"
          elif ($a.passed and $b.passed) != true then "a part did not pass"
          elif [$a.version, $a.imageDigest, $a.scriptCommit] != [$b.version, $b.imageDigest, $b.scriptCommit]
            then "the parts differ in version, image or script commit"
          elif $a.checks != [$na[] | {name: ., result: "passed"}] or $b.checks != [$nb[] | {name: ., result: "passed"}]
            then "not every check of both parts passed"
          elif $between < $gap or $between > $span then "the joins were \($between) s apart"
          else empty end')" || problem="the parts can't be read"
    [ -z "$problem" ] || refuse "$EXIT_CHECK_FAILED" "$problem; no record"
    mkdir -p "$RELEASES_DIR"
    tmp="$path.tmp.$$"
    RECORD_TMP="$tmp"
    jq -n --slurpfile a "$a" --slurpfile b "$b" --arg ha "$(sha256_of "$a")" --arg hb "$(sha256_of "$b")" '
        def part($p; $sha): {part: $p.part, version: $p.version, imageDigest: $p.imageDigest, scriptCommit: $p.scriptCommit,
            joinSentAt: $p.joinSentAt, runAt: $p.runAt, dataSha256: $sha, checks: $p.checks};
        {version: $b[0].version, imageDigest: $b[0].imageDigest, sandboxE2E: "passed", runAt: $b[0].runAt,
         runner: "brain-e2e.sh", scriptCommit: $b[0].scriptCommit, parts: [part($a[0]; $ha), part($b[0]; $hb)]}' >"$tmp" ||
        refuse "$EXIT_CHECK_FAILED" "could not write the record"
    ln "$tmp" "$path" 2>/dev/null || refuse "$EXIT_CHECK_FAILED" "$path already exists"
    rm -f "$tmp"
    RECORD_TMP=""
    say "Wrote $path (parts A and B)"
}

# check_names "<name:function ...>": the names, as a JSON list.
check_names() { tr -s '[:space:]' '\n' <<<"$1" | sed -e '/^$/d' -e 's/:.*$//' | jq -R . | jq -cs .; }
