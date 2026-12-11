#!/usr/bin/env bash
#
# Copy the Hearth Brain add-ons (production `hearth_brain` and `hearth_brain_sandbox`) and their
# integration to Home Assistant over the Samba shares.
# It only copies files: it installs, starts and restarts nothing.
#
#   ha/deploy.sh                 Both add-ons and the integration, from merged, gated code only.
#   ha/deploy.sh --sandbox-only  Only the sandbox add-on folder, from any checkout (below).
#
# In both modes, before anything else, it refuses unless each add-on's config.yaml has its own
# identity: `slug: hearth_brain` with `HEARTH_BRAIN_ROLE: production`, and `slug:
# hearth_brain_sandbox` with `HEARTH_BRAIN_ROLE: sandbox`. A swapped slug or role would hand one
# add-on the other's data or limits.
#
# Before it copies anything, a full deploy also refuses unless:
#   - the working tree is clean (no modified, staged or untracked file; ignored files are fine);
#   - HEAD is origin/main, after a `git fetch origin main`: only merged code reaches Home Assistant;
#   - `scripts/brain-promote.sh --check` passes: production's version has a sandbox pass record
#     whose image GHCR serves (ha/releases/README.md);
#   - GHCR has the sandbox version's tag (`scripts/brain-promote.sh --sandbox-published`), so a
#     deploy started before the publish job finished is refused instead of failing to install.
#
# `--sandbox-only` is the one override. It copies only `hearth_brain_sandbox` (never the production
# add-on, never the integration), so it skips the clean-tree, origin/main and promotion checks,
# which guard production. It still needs the sandbox version's tag in GHCR, and only the add-on
# share. Use it to refresh the sandbox add-on (its options, docs or icon) from a branch.
#
# Prereq: two Samba shares (the Samba share HA add-on) are mounted under $HA_VOLUMES (/Volumes):
#   - the add-on share: `addons` on older Home Assistant, `local_apps` on newer releases (exactly
#     one of them; set HA_ADDONS_DIR to choose when both are mounted);
#   - the `config` share (not needed with --sandbox-only).
#
# Then, in Home Assistant (DOCS.md "Install it"):
#   0. Before updating production: take a full Home Assistant backup (ha/releases/README.md).
#   1. Settings > Add-ons > Add-on Store > ⋮ > Check for updates; install and start Hearth Brain
#      (and Hearth Brain (sandbox), once).
#   2. Settings > System > Restart (a new custom integration needs a full restart).
#   3. Settings > Devices & services: confirm each discovered Hearth Brain.
#
set -euo pipefail

HA_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HA_DIR/.." && pwd)"
PROMOTE="$ROOT/scripts/brain-promote.sh"
VOLUMES="${HA_VOLUMES:-/Volumes}"
CONFIG_DIR="${HA_CONFIG_DIR:-$VOLUMES/config}"

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

usage() {
    echo "usage: ha/deploy.sh [--sandbox-only]" >&2
    exit 2
}

SANDBOX_ONLY=0
case "$#:${1:-}" in
    0:) ;;
    1:--sandbox-only) SANDBOX_ONLY=1 ;;
    *) usage ;;
esac

# Exactly one `slug:` line and one `HEARTH_BRAIN_ROLE:` line, with these values.
check_identity() {
    local addon="$1" slug="$2" role="$3" config="ha/$1/config.yaml" slugs roles
    [ -f "$ROOT/$config" ] || fail "$config is missing; nothing was copied"
    slugs=$(grep -E '^slug:' "$ROOT/$config" || true)
    roles=$(grep -E '^[[:space:]]*HEARTH_BRAIN_ROLE:' "$ROOT/$config" || true)
    [ "$slugs" = "slug: $slug" ] ||
        fail "$config must have exactly \"slug: $slug\" (found: ${slugs:-none}); nothing was copied"
    [ "$roles" = "  HEARTH_BRAIN_ROLE: $role" ] ||
        fail "$config must set exactly HEARTH_BRAIN_ROLE: $role under environment (found: ${roles:-none}); nothing was copied"
}

check_identity hearth_brain hearth_brain production
check_identity hearth_brain_sandbox hearth_brain_sandbox sandbox

# Production's guards: only merged, gated code. Nothing has been copied yet when one refuses.
check_release() {
    local status head main
    status=$(git -C "$ROOT" status --porcelain) || fail "could not read the git status of $ROOT"
    [ -z "$status" ] || fail "the working tree is not clean; deploy only committed, merged code:
$status"
    git -C "$ROOT" fetch --quiet origin main || fail "could not fetch origin main; refusing"
    head=$(git -C "$ROOT" rev-parse HEAD)
    main=$(git -C "$ROOT" rev-parse refs/remotes/origin/main)
    [ "$head" = "$main" ] ||
        fail "HEAD ($head) is not origin/main ($main); check out main, pull, and deploy only what is merged"
    echo "==> Promotion gate"
    "$PROMOTE" --check
}

if [ "$SANDBOX_ONLY" = 1 ]; then
    echo "==> Sandbox only: copying hearth_brain_sandbox, not production or the integration"
else
    check_release
fi
echo "==> Sandbox image"
"$PROMOTE" --sandbox-published

if [ -n "${HA_ADDONS_DIR:-}" ]; then
    ADDONS_DIR="$HA_ADDONS_DIR"
    [ -d "$ADDONS_DIR" ] || fail "HA_ADDONS_DIR $ADDONS_DIR is not a mounted add-on share"
elif [ -d "$VOLUMES/addons" ] && [ -d "$VOLUMES/local_apps" ]; then
    fail "both $VOLUMES/addons and $VOLUMES/local_apps are mounted; set HA_ADDONS_DIR to the add-on share to use"
elif [ -d "$VOLUMES/addons" ]; then
    ADDONS_DIR="$VOLUMES/addons"
elif [ -d "$VOLUMES/local_apps" ]; then
    ADDONS_DIR="$VOLUMES/local_apps"
else
    fail "no add-on share is mounted: neither $VOLUMES/addons nor $VOLUMES/local_apps exists. Mount the add-on share (Samba share HA add-on; called local_apps on newer Home Assistant) and retry."
fi

[ "$SANDBOX_ONLY" = 1 ] || [ -d "$CONFIG_DIR" ] || fail "the HA config share is not mounted at $CONFIG_DIR. Mount the 'config' share (Samba share HA add-on) and retry."

COMPONENT_TARGET="$CONFIG_DIR/custom_components/hearth_brain"

# A local add-on needs only these: the image comes from GHCR (config.yaml `image:`).
ADDONS=(hearth_brain hearth_brain_sandbox)
[ "$SANDBOX_ONLY" = 0 ] || ADDONS=(hearth_brain_sandbox)
ADDON_FILES=(config.yaml DOCS.md icon.png)

for addon in "${ADDONS[@]}"; do
    for file in "${ADDON_FILES[@]}"; do
        [ -f "$HA_DIR/$addon/$file" ] || fail "$HA_DIR/$addon/$file is missing; nothing was copied"
    done
done

for addon in "${ADDONS[@]}"; do
    target="$ADDONS_DIR/$addon"
    echo "==> Add-on to $target"
    rm -rf "$target"
    mkdir -p "$target"
    for file in "${ADDON_FILES[@]}"; do
        cp "$HA_DIR/$addon/$file" "$target/"
    done
done

if [ "$SANDBOX_ONLY" = 1 ]; then
    echo "==> Done. In Home Assistant: Check for updates in the Add-on Store, then update or"
    echo "    restart Hearth Brain (sandbox)."
    exit 0
fi

echo "==> Integration to $COMPONENT_TARGET"
rm -rf "$COMPONENT_TARGET"
mkdir -p "$COMPONENT_TARGET"
(cd "$HA_DIR/custom_components/hearth_brain" && find . -name __pycache__ -prune -o -type f -print) |
    while IFS= read -r file; do
        mkdir -p "$COMPONENT_TARGET/$(dirname "$file")"
        cp "$HA_DIR/custom_components/hearth_brain/$file" "$COMPONENT_TARGET/$file"
    done

echo "==> Done. In Home Assistant: Check for updates in the Add-on Store, install and start"
echo "    Hearth Brain (and Hearth Brain (sandbox)), restart Home Assistant, then confirm each"
echo "    Hearth Brain in Devices & services."
