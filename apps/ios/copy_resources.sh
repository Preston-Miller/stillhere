#!/bin/sh
# Xcode build phase: copy the shared UI (packages/ui) and the library (the built index and the documents it cites)
# into the app bundle. packages/ stays the single source of truth for Mac, Windows and iPhone.
set -eu
REPO="$SRCROOT/../.."   # apps/ios -> repository root
DEST="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
mkdir -p "$DEST/web" "$DEST/library"
rsync -a --delete --exclude '.DS_Store' "$REPO/packages/ui/" "$DEST/web/"
rsync -a --delete --exclude '.DS_Store' "$REPO/packages/library/Final_Sources" "$DEST/library/"
cp "$REPO/packages/library/library.sqlite" "$DEST/library/library.sqlite"
cp "$REPO/apps/desktop/MAPS_URL" "$DEST/MAPS_URL"   # where state maps download from
