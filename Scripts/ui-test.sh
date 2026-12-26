#!/bin/sh
# Drives the app against a pretend Mac. Give an iPad's id (from `xcrun devicectl list devices`) to run on it.
#     ./Scripts/ui-test.sh [device-id]
set -eu
cd "$(dirname "$0")/.."
command -v xcodegen >/dev/null && xcodegen generate
if [ $# -gt 0 ]; then where="id=$1"; else where="platform=iOS Simulator,name=iPad Pro 11-inch (M5)"; fi
exec xcodebuild -project Farside.xcodeproj -scheme Farside -destination "$where" -derivedDataPath build/ui -jobs 3 \
    -allowProvisioningUpdates -skipPackagePluginValidation -only-testing:FarsideUITests/MenuTests test
