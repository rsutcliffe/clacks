#!/bin/sh
# Archives the App Store copy, which carries no Mac code: Apple wants an app to be self-contained.
set -eu
cd "$(dirname "$0")/.."
zip=App/Bundled/FarsideHelper.zip aside=build/helper-aside.zip
mkdir -p build
if [ -f "$zip" ]; then mv "$zip" "$aside"; trap 'mv "$aside" "$zip"; xcodegen generate >/dev/null' EXIT; fi
if grep -rniE 'IntentDescription\(".*mac' App Widgets; then echo "Apple rejects \"Mac\" in an intent description (ITMS-90626)" >&2; exit 1; fi
xcodegen generate >/dev/null
xcodebuild -quiet -project Farside.xcodeproj -scheme Farside -destination 'generic/platform=iOS' -archivePath build/Clacks.xcarchive -jobs 4 -allowProvisioningUpdates -skipPackagePluginValidation archive
app=build/Clacks.xcarchive/Products/Applications/Farside.app
if find "$app" -name '*Helper*' -o -name '*.driver' | grep -q .; then echo "Mac code found in $app" >&2; exit 1; fi
echo "Store archive: build/Clacks.xcarchive"
