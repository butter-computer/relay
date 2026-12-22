#!/bin/zsh
set -eu
cd "${0:A:h:h}"
mkdir -p build
swiftc -target arm64-apple-macos14.0 Sources/{Library,LocalSessions,Native,Exchange,Destinations,Transcript,Transfer}.swift Tests/NativeTests.swift -o build/native-tests
build/native-tests
