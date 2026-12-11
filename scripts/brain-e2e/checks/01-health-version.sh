# shellcheck shell=bash
# Check 1: the sandbox brain answers, and its version is the add-on's running version with a
# published image digest.
check_health_version() {
    guard_sandbox || return 1
    [[ "$BRAIN_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { problem "admin/brain gave no version"; return 1; }
    sandbox_addon_info
    [ "$HTTP_STATUS" = 200 ] || { problem "no Supervisor info for $SANDBOX_SLUG"; return 1; }
    [ "$(json_field '.slug')" = "$SANDBOX_SLUG" ] || { problem "the Supervisor info is not $SANDBOX_SLUG's"; return 1; }
    [ "$(json_field '.state')" = started ] || { problem "the sandbox add-on is $(json_field '.state'), not started"; return 1; }
    local addon_version image repository
    addon_version="$(json_field '.version')"
    [ "$addon_version" = "$BRAIN_VERSION" ] ||
        { problem "the add-on runs $addon_version but the brain answers $BRAIN_VERSION"; return 1; }
    repository="$(image_repository)"
    [ -n "$repository" ] || { problem "ha/hearth_brain/config.yaml names no GHCR image"; return 1; }
    image="$(json_field '.image // empty')"
    case "$image" in
        "ghcr.io/$repository" | "ghcr.io/${repository%-amd64}-{arch}") ;;
        "") problem "the Supervisor info names no image"; return 1 ;;
        *) problem "the sandbox add-on runs an image other than ghcr.io/$repository"; return 1 ;;
    esac
    IMAGE_DIGEST="$(registry_digest "$repository" "$BRAIN_VERSION")"
    [ -n "$IMAGE_DIGEST" ] || { problem "GHCR has no digest for $repository:$BRAIN_VERSION"; return 1; }
    if [ "$WRITE_RECORD" = 1 ] && [ -e "$RELEASES_DIR/$BRAIN_VERSION.json" ]; then
        problem "ha/releases/$BRAIN_VERSION.json already exists; remove it to record a new pass"
        return 1
    fi
    say "    sandbox $BRAIN_VERSION, $IMAGE_DIGEST"
}
