#!/usr/bin/env bash
#
# Copy the Hearth Brain add-ons (production `hearth_brain` and `hearth_brain_sandbox`) and their
# integration to Home Assistant over the Samba shares.
# It only copies files: it installs, starts and restarts nothing.
#
# Prereq: two Samba shares (the Samba share HA add-on) are mounted under $HA_VOLUMES (/Volumes):
#   - the add-on share: `addons` on older Home Assistant, `local_apps` on newer releases (exactly
#     one of them; set HA_ADDONS_DIR to choose when both are mounted);
#   - the `config` share.
#
# Then, in Home Assistant (DOCS.md "Install it"):
#   1. Settings > Add-ons > Add-on Store > ⋮ > Check for updates; install and start Hearth Brain
#      (and Hearth Brain (sandbox), once).
#   2. Settings > System > Restart (a new custom integration needs a full restart).
#   3. Settings > Devices & services: confirm each discovered Hearth Brain.
#
set -euo pipefail

HA_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VOLUMES="${HA_VOLUMES:-/Volumes}"
CONFIG_DIR="${HA_CONFIG_DIR:-$VOLUMES/config}"

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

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

[ -d "$CONFIG_DIR" ] || fail "the HA config share is not mounted at $CONFIG_DIR. Mount the 'config' share (Samba share HA add-on) and retry."

COMPONENT_TARGET="$CONFIG_DIR/custom_components/hearth_brain"

# A local add-on needs only these: the image comes from GHCR (config.yaml `image:`).
ADDONS=(hearth_brain hearth_brain_sandbox)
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
