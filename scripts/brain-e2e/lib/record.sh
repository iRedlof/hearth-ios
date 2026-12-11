# shellcheck shell=bash
#
# The pass record (Task 5's schema), ha/releases/<version>.json:
#   {"version","imageDigest":"sha256:…","sandboxE2E":"passed","runAt":"<ISO>","runner":"brain-e2e.sh",
#    "checks":[{"name","result"}]}
# Written only by write_record, and only when every check passed.

# write_record <results file: one "name result" per line>
write_record() {
    local results="$1" path tmp checks
    [[ "$BRAIN_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || refuse "$EXIT_CHECK_FAILED" "no version to record"
    [[ "$IMAGE_DIGEST" =~ ^sha256:[0-9a-f]{64}$ ]] || refuse "$EXIT_CHECK_FAILED" "no image digest to record"
    if grep -qv ' passed$' "$results" || [ "$(wc -l <"$results" | tr -d ' ')" -ne "$CHECK_COUNT" ]; then
        refuse "$EXIT_CHECK_FAILED" "not every check passed; no record"
    fi
    mkdir -p "$RELEASES_DIR"
    path="$RELEASES_DIR/$BRAIN_VERSION.json"
    [ ! -e "$path" ] || refuse "$EXIT_CHECK_FAILED" "$path already exists"
    checks="$(jq -R 'split(" ") | {name: .[0], result: .[1]}' "$results" | jq -cs .)"
    tmp="$path.tmp.$$"
    RECORD_TMP="$tmp" # removed by the exit trap on any failure
    # runAt: when the run finished (ha/releases/README.md).
    RUN_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    jq -n --arg version "$BRAIN_VERSION" --arg digest "$IMAGE_DIGEST" --arg runAt "$RUN_AT" \
        --argjson checks "$checks" \
        '{version: $version, imageDigest: $digest, sandboxE2E: "passed", runAt: $runAt,
          runner: "brain-e2e.sh", checks: $checks}' >"$tmp" ||
        refuse "$EXIT_CHECK_FAILED" "could not write the record"
    jq -e '.sandboxE2E == "passed" and all(.checks[]; .result == "passed")' "$tmp" >/dev/null ||
        refuse "$EXIT_CHECK_FAILED" "the record did not validate"
    # ln is atomic and never replaces an existing record; then the temporary name goes.
    ln "$tmp" "$path" 2>/dev/null || refuse "$EXIT_CHECK_FAILED" "$path already exists"
    rm -f "$tmp"
    RECORD_TMP=""
    say "Wrote $path"
}
