#!/bin/sh
# Tests the microphone driver without installing it. Give a built .driver bundle to test that instead of the source.
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
if [ $# -gt 0 ]; then
    clang -Wall -Wextra -Wno-unused-parameter DriverTests/main.c -framework CoreFoundation -Wl,-U,_FarsideMicrophoneCreate -o "$out/test"
else
    clang -Wall -Wextra -Wno-unused-parameter -fsanitize=address,undefined DriverTests/main.c Driver/FarsideMicrophone.c -framework CoreFoundation -o "$out/test"
fi
"$out/test" "$@"
