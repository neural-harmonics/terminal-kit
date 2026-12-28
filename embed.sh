#!/bin/sh
# Run from an Xcode host post-build phase after both tool targets have built.
set -eu
cd "$(dirname "$0")"
dest="${TARGET_BUILD_DIR:?}/${UNLOCALIZED_RESOURCES_FOLDER_PATH:?}/Remote"
mkdir -p "$dest/integration/v1"
rsync -a --delete Helper/integration/v1/ "$dest/integration/v1/"
if [ "${1:-}" = "--local-only" ]; then
    # Remove stale host-specific payloads from incremental direct SSH builds.
    for payload in helper.tar go-version darwin-arm64 darwin-amd64 linux-arm64 linux-amd64; do
        if [ -f "$dest/$payload" ]; then unlink "$dest/$payload"; fi
    done
fi
destination="$TARGET_BUILD_DIR/$EXECUTABLE_FOLDER_PATH"
mkdir -p "$destination"
for helper in TerminalDaemon TerminalTools; do
    source="$BUILT_PRODUCTS_DIR/$helper"
    if [ -x "$destination/$helper" ] && cmp -s "$source" "$destination/$helper"; then continue; fi
    # Running sessions may still map the previous executable.
    staged=$(mktemp "$destination/.$helper.XXXXXX")
    trap 'rm -f "$staged"' EXIT
    cp -p "$source" "$staged"
    mv -f "$staged" "$destination/$helper"
    trap - EXIT
done
