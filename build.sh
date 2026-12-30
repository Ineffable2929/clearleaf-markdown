#!/bin/zsh
# Builds Clearleaf.app for the Mac you run this on.
#   zsh build.sh
#   BUNDLE_ID=com.yourname.clearleaf DEST=/somewhere/Clearleaf.app zsh build.sh
set -eu
cd "$(dirname "$0")"
BUNDLE_ID=${BUNDLE_ID:-com.example.clearleaf}
DEST=${DEST:-$PWD/Clearleaf.app}
# TEST_COPY=1 builds a copy that never offers to open Markdown files. The tests use it with
# their own BUNDLE_ID, so they never share your app's preferences or drafts.
TEST_COPY=${TEST_COPY:-0}
# Stage outside synced folders so Finder metadata cannot invalidate the signature.
STAGE=$(mktemp -d /tmp/clearleaf-build.XXXXXX)
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Clearleaf.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp vendor/marked/marked.umd.js Sources/render.js Sources/style.css "$APP/Contents/Resources/"
cp vendor/marked/LICENSE.md "$APP/Contents/Resources/Marked-LICENSE.md"
# Editing.swift is shared with iPad and iPhone; its UIKit part is compiled out on the Mac.
xcrun swiftc Sources/*.swift iPad/Sources/Editing.swift -o "$APP/Contents/MacOS/Clearleaf" -framework AppKit -framework WebKit -framework JavaScriptCore -framework UniformTypeIdentifiers -module-cache-path "$PWD/.module-cache"
cp Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP/Contents/Info.plist"
if [[ $TEST_COPY == 1 ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName Clearleaf Test" -c "Set :CFBundleName Clearleaf Test" -c "Delete :CFBundleDocumentTypes" "$APP/Contents/Info.plist"
fi
codesign --force --sign - "$APP"
ditto "$APP" "$DEST"
# Remove only Finder display metadata from the app just built, never quarantine or security metadata.
if xattr -p com.apple.FinderInfo "$DEST" >/dev/null 2>&1; then xattr -d com.apple.FinderInfo "$DEST"; fi
codesign --verify --deep --strict "$DEST"
print "Built $DEST ($BUNDLE_ID)"
