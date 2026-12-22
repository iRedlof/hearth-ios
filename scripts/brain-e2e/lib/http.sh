# shellcheck shell=bash
#
# brain-e2e HTTP: the only functions that make a network call.
#
# - sandbox_call: a hearth_brain view under /api/hearth_brain/sandbox/ (INSTANCE is a constant).
# - production_brain_read: GET /api/hearth_brain/production/admin/brain, and
#   production_snapshot_read: GET /api/hearth_brain/production/snapshot (its legacy snapshot, for
#   a 0.2.x production with no admin/brain). Production gets nothing else, ever.
# - sandbox_logs: the sandbox add-on's log (Supervisor, through HA).
# - sandbox_addon_info: the sandbox add-on's Supervisor info (websocket supervisor/api, GET).
# - registry_digest: GHCR's digest for the image tag, as brain-promote.sh reads it (no HA token).
#
# Every call sets HTTP_STATUS and leaves the reply body in "$HTTP_BODY" (a file). The token is
# passed in a 0600 header file, never on a command line. Redirects are never followed, and no
# proxy is ever used (--noproxy '*'; brain-e2e.sh also unsets every *_proxy variable), so the token
# goes only to HEARTH_HA_URL.

readonly CURL_TIMEOUT=60
# While a place may be held no call may use up the time to leave it: in line a call gets at most
# IN_LINE_CURL_MS, and never runs past the moment to leave (line_stop_ms); once leaving,
# URGENT_CURL_SECONDS.
readonly IN_LINE_CURL_MS=5000
readonly URGENT_CURL_SECONDS=2
readonly MIN_CURL_MS=200

# call_timeout: this call's limit in seconds.
call_timeout() {
    local left
    if [ "$JOINED" != 1 ]; then
        echo "$CURL_TIMEOUT"
        return 0
    fi
    if [ "$TARGET_WAIT" != 1 ] && ! watching_line; then
        echo "$URGENT_CURL_SECONDS"
        return 0
    fi
    left=$(($(line_stop_ms) - $(now_ms)))
    [ "$left" -gt "$IN_LINE_CURL_MS" ] && left="$IN_LINE_CURL_MS"
    [ "$left" -lt "$MIN_CURL_MS" ] && left="$MIN_CURL_MS"
    printf '%d.%03d\n' $((left / 1000)) $((left % 1000))
}

# http_setup: the work directory and the auth header file.
http_setup() {
    WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/brain-e2e.XXXXXX")"
    chmod 700 "$WORK_DIR"
    AUTH_HEADER="$WORK_DIR/auth"
    (umask 077 && printf 'Authorization: Bearer %s\n' "$HA_TOKEN" >"$AUTH_HEADER")
    HTTP_BODY="$WORK_DIR/body"
}

http_teardown() {
    [ -n "${WORK_DIR:-}" ] && rm -rf "$WORK_DIR"
    WORK_DIR=""
}

# _ha_request <method> <path under the HA base> [json body] [extra header]
_ha_request() {
    local method="$1" path="$2" body="${3:-}" header="${4:-}"
    leave_when_due
    local args=(-sS --noproxy '*' --proto '=https,http' --max-redirs 0 -m "$(call_timeout)" -o "$HTTP_BODY"
        -w '%{http_code}' -X "$method" -H "@$AUTH_HEADER")
    if [ -n "$body" ]; then
        printf '%s' "$body" >"$WORK_DIR/request"
        args+=(-H 'Content-Type: application/json' --data-binary "@$WORK_DIR/request")
    fi
    case "$header" in
        Accept:*) ;;
        *) args+=(-H 'Accept: application/json') ;;
    esac
    [ -n "$header" ] && args+=(-H "$header")
    : >"$HTTP_BODY"
    local before took
    before="$(now_ms)"
    HTTP_STATUS="$(curl "${args[@]}" "$HA_BASE$path" 2>/dev/null)" || HTTP_STATUS="000"
    [[ "$HTTP_STATUS" =~ ^[0-9]{3}$ ]] || HTTP_STATUS="000"
    took=$(($(now_ms) - before))
    [ "$took" -le "$SLOWEST_CALL_MS" ] || SLOWEST_CALL_MS="$took"
}

# sandbox_call <method> <sub path> [json body] [extra header]
# The sub path is admin/… or phone/…, letters, digits, _ / - and an optional plain query.
sandbox_call() {
    local method="$1" sub="$2"
    case "$method" in GET | POST | PUT) ;; *) refuse "$EXIT_USAGE" "method $method is not used by this script" ;; esac
    if ! [[ "$sub" =~ ^(admin|phone)/[A-Za-z0-9_/-]+(\?[A-Za-z0-9_=\&.-]+)?$ ]] || [[ "$sub" == *..* || "$sub" == *//* ]]; then
        refuse "$EXIT_USAGE" "refusing a malformed sandbox path"
    fi
    _ha_request "$method" "/api/hearth_brain/$INSTANCE/$sub" "${3:-}" "${4:-}"
}

# production_brain_read and production_snapshot_read: the only production calls, both GETs of
# one constant path. They take no arguments on purpose. The snapshot is read with no `client`, so
# production records no reader.
production_brain_read() {
    [ $# -eq 0 ] || refuse "$EXIT_USAGE" "production_brain_read takes no arguments"
    _ha_request GET "/api/hearth_brain/production/admin/brain"
}

production_snapshot_read() {
    [ $# -eq 0 ] || refuse "$EXIT_USAGE" "production_snapshot_read takes no arguments"
    _ha_request GET "/api/hearth_brain/production/snapshot"
}

sandbox_logs() {
    _ha_request GET "/api/hassio/addons/$SANDBOX_SLUG/logs" "" "Accept: text/plain"
}

# sandbox_addon_info: HTTP_STATUS 200 and {slug, version, state, image} in $HTTP_BODY, or 000.
sandbox_addon_info() {
    : >"$HTTP_BODY"
    if printf '%s' "$HA_TOKEN" | "$PYTHON" -I "$E2E_DIR/lib/supervisor_info.py" "$HA_BASE" >"$HTTP_BODY" 2>/dev/null; then
        HTTP_STATUS=200
    else
        HTTP_STATUS="000"
    fi
}

# GHCR's manifest digest for <repository>:<tag>, read exactly as scripts/brain-promote.sh reads it
# (the promotion gate compares the two): an anonymous pull token, then the manifest HEAD's
# Docker-Content-Digest. Only the base URL can differ (REGISTRY_BASE, a fake in the tests). No HA
# token is sent. Prints the digest, or nothing on any error (the caller fails the check).
readonly MANIFEST_TYPES="application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.docker.distribution.manifest.v2+json"
readonly DIGEST_RE='^sha256:[0-9a-f]{64}$'

registry_digest() {
    local repository="$1" tag="$2" token headers digest
    [[ "$tag" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 0
    token=$(curl -fsS --noproxy '*' --max-time 30 --retry 3 --retry-connrefused "$REGISTRY_BASE/token?scope=repository:$repository:pull" 2>/dev/null |
        jq -er '.token' 2>/dev/null) || return 0
    headers=$(curl -fsSI --noproxy '*' --max-time 30 --retry 3 --retry-connrefused -H "Authorization: Bearer $token" -H "Accept: $MANIFEST_TYPES" \
        "$REGISTRY_BASE/v2/$repository/manifests/$tag" 2>/dev/null) || return 0
    digest=$(tr -d '\r' <<<"$headers" | awk -F': ' 'tolower($1) == "docker-content-digest" { print $2 }' | tail -n 1)
    [[ "$digest" =~ $DIGEST_RE ]] && printf '%s\n' "$digest"
    return 0
}

# image_repository: production's config.yaml `image:` as `<owner>/<name>` with {arch} = amd64,
# the repository brain-promote.sh checks (both add-ons share the image). Nothing if not on GHCR.
image_repository() {
    local image
    image=$(sed -n 's/^image: "\(.*\)"$/\1/p' "$REPO_ROOT/ha/hearth_brain/config.yaml" 2>/dev/null)
    image="${image//\{arch\}/amd64}"
    [[ "$image" == "ghcr.io/"* ]] && printf '%s\n' "${image#ghcr.io/}"
    return 0
}

# json_field <jq filter>: the filter applied to the last body, or nothing if it is not JSON.
json_field() { jq -r "$1" "$HTTP_BODY" 2>/dev/null || true; }

# reply_error: the last body's short {"error"} code, for messages (never the raw body).
reply_error() {
    local error
    error="$(json_field '.error // empty')"
    [[ "$error" =~ ^[A-Za-z0-9\ ._-]{1,80}$ ]] && printf '%s' "$error"
    return 0
}
