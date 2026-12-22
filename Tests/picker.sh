#!/bin/zsh
set -eu
cd "${0:A:h:h}"
mkdir -p build
sources=(Sources/*.swift)
swiftc -target arm64-apple-macos14.0 ${sources:#Sources/main.swift} Tests/Picker.swift -o build/picker-tests
build/picker-tests
