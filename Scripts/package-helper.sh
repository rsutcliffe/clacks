#!/bin/sh
# Builds Clacks Helper and zips it into the iPad app, which can then install it on a Mac.
# The zip carries your signing identity, so it is not kept in git. Run again after changing the helper.
set -eu
cd "$(dirname "$0")/.."
xcodegen generate >/dev/null          # picks up new files
build=$(git rev-list --count HEAD)     # tells one build of the helper from another
xcodebuild -quiet -project Farside.xcodeproj -scheme "Farside Helper" -configuration Release -derivedDataPath build -destination 'generic/platform=macOS' -jobs 3 -skipPackagePluginValidation CURRENT_PROJECT_VERSION="$build" build
Scripts/test-driver.sh "build/Build/Products/Release/Clacks Helper.app/Contents/Resources/FarsideMicrophone.driver"
mkdir -p App/Bundled
rm -f App/Bundled/FarsideHelper.zip
ditto -c -k --norsrc --keepParent "build/Build/Products/Release/Clacks Helper.app" App/Bundled/FarsideHelper.zip
plist="build/Build/Products/Release/Clacks Helper.app/Contents/Info.plist"
printf '%s %s\n' "$(plutil -extract CFBundleShortVersionString raw "$plist")" "$(plutil -extract CFBundleVersion raw "$plist")" > App/Bundled/FarsideHelper.version
xcodegen generate >/dev/null
ls -l App/Bundled/FarsideHelper.zip
