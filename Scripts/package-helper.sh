#!/bin/sh
# Builds Clacks Helper and zips it into the iPad app, which can then install it on a Mac.
# The zip carries your signing identity, so it is not kept in git. Run again after changing the helper.
set -eu
cd "$(dirname "$0")/.."
mode=${1:-}
set -- Helper Shared Driver Packages/FarsideKit/Sources/FastLink project.yml
# When the helper's own sources last changed, so that a change to the app alone does not ask for a new helper.
build=$(git log -1 --date=format:%y%m%d%H%M --format=%cd -- "$@")
# --if-stale is for the app build (see project.yml): it packages again only an existing zip that is out of date.
if [ "$mode" = --if-stale ]; then
  [ -f App/Bundled/FarsideHelper.zip ] || exit 0       # never packaged, so the app is built without a helper
  [ "$(cut -d' ' -f2 App/Bundled/FarsideHelper.version 2>/dev/null)" != "$build" ] || [ -n "$(git status --porcelain -- "$@")" ] || exit 0
else
  xcodegen generate >/dev/null                          # picks up new files
fi
xcodebuild -quiet -project Farside.xcodeproj -scheme "Farside Helper" -configuration Release -derivedDataPath build -destination 'generic/platform=macOS' -jobs 3 -skipPackagePluginValidation CURRENT_PROJECT_VERSION="$build" build
Scripts/test-driver.sh "build/Build/Products/Release/Clacks Helper.app/Contents/Resources/FarsideMicrophone.driver"
mkdir -p App/Bundled
rm -f App/Bundled/FarsideHelper.zip
ditto -c -k --norsrc --keepParent "build/Build/Products/Release/Clacks Helper.app" App/Bundled/FarsideHelper.zip
plist="build/Build/Products/Release/Clacks Helper.app/Contents/Info.plist"
printf '%s %s\n' "$(plutil -extract CFBundleShortVersionString raw "$plist")" "$(plutil -extract CFBundleVersion raw "$plist")" > App/Bundled/FarsideHelper.version
[ "$mode" = --if-stale ] || xcodegen generate >/dev/null
ls -l App/Bundled/FarsideHelper.zip
