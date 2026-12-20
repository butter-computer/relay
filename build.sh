#!/bin/zsh
set -eu
cd "${0:A:h}"
app=build/Relay.app
mkdir -p "$app/Contents/MacOS"
swiftc -O -whole-module-optimization -target arm64-apple-macos14.0 Sources/*.swift -o "$app/Contents/MacOS/Relay"
cp Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
echo "Built $app"
