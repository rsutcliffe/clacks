#!/bin/sh
# Builds Farside Helper and zips it into the iPad app, which can then install it on a Mac.
# The zip carries your signing identity, so it is not kept in git. Run again after changing the helper.
set -eu
cd "$(dirname "$0")/.."
xcodegen generate >/dev/null          # picks up new files
xcodebuild -quiet -project Farside.xcodeproj -scheme "Farside Helper" -configuration Release -derivedDataPath build -destination 'generic/platform=macOS' -jobs 4 build
Scripts/test-driver.sh "build/Build/Products/Release/Farside Helper.app/Contents/Resources/FarsideMicrophone.driver"
mkdir -p App/Bundled
rm -f App/Bundled/FarsideHelper.zip
ditto -c -k --norsrc --keepParent "build/Build/Products/Release/Farside Helper.app" App/Bundled/FarsideHelper.zip
xcodegen generate >/dev/null
ls -l App/Bundled/FarsideHelper.zip
