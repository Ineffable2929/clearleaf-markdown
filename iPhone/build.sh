#!/bin/zsh
# Builds the iPhone app without Xcode open.
#   zsh iPhone/build.sh            for the simulator
#   zsh iPhone/build.sh iphoneos   for a device, unsigned (checks that it compiles)
set -eu
cd "$(dirname "$0")"
SDK_KIND="${1:-iphonesimulator}"
if [[ "$SDK_KIND" == iphonesimulator ]]; then TARGET=arm64-apple-ios17.0-simulator; else TARGET=arm64-apple-ios17.0; fi
SDK=$(xcrun --sdk "$SDK_KIND" --show-sdk-path)
STAGE=$(mktemp -d /tmp/clearleaf-iphone-build.XXXXXX)
trap 'rm -rf "$STAGE"' EXIT
OUT="$STAGE/Clearleaf.app"
mkdir -p "$OUT" "$PWD/.module-cache"
SDKROOT="$SDK" xcrun --sdk "$SDK_KIND" swiftc Sources/*.swift -swift-version 5 -sdk "$SDK" -target "$TARGET" -module-cache-path "$PWD/.module-cache" -o "$OUT/Clearleaf" -framework UIKit -framework WebKit -framework JavaScriptCore -framework UniformTypeIdentifiers -framework CryptoKit
cp Info.plist "$OUT/Info.plist"
# Xcode fills this in from the project. Outside Xcode, use the placeholder.
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.example.clearleaf.iphone" "$OUT/Info.plist"
cp Resources/{marked.umd.js,render.js,style.css,Marked-LICENSE.md} "$OUT/"
xcrun actool Assets.xcassets --compile "$OUT" --platform "$SDK_KIND" --minimum-deployment-target 17.0 --target-device iphone --app-icon AppIcon --output-partial-info-plist "$STAGE/icon-info.plist" --output-format human-readable-text
python3 - "$OUT/Info.plist" "$STAGE/icon-info.plist" <<'ICON_PLIST'
import plistlib,sys
from pathlib import Path
main=Path(sys.argv[1]); merged=plistlib.loads(main.read_bytes())
merged.update(plistlib.loads(Path(sys.argv[2]).read_bytes()))
main.write_bytes(plistlib.dumps(merged))
ICON_PLIST
if [[ "$SDK_KIND" == iphonesimulator ]]; then
 cp "Resources/Reading sample.md" "$OUT/"
 codesign --force --sign - "$OUT"
fi
mkdir -p "$PWD/build/$SDK_KIND"
ditto "$OUT" "$PWD/build/$SDK_KIND/Clearleaf.app"
print "Built $PWD/build/$SDK_KIND/Clearleaf.app"
