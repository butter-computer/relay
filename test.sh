#!/bin/zsh
set -eu
cd "${0:A:h}"
mkdir -p build
swiftc -O -target arm64-apple-macos14.0 Sources/{Library,LocalSessions,Native,Exchange,Destinations,Transcript,Transfer}.swift Tests/main.swift -o build/tests
build/tests "$@"
swiftc -target arm64-apple-macos14.0 Sources/{Library,LocalSessions,Native,Exchange,Destinations,Transcript,Transfer}.swift Tests/ExchangeTests.swift -o build/exchange-tests
build/exchange-tests "$@"
swiftc -target arm64-apple-macos14.0 Sources/{Desktop,Library,LocalSessions,Native,Exchange,Destinations,Model,Sidebar,Transcript,Transfer}.swift Tests/Drop.swift -o build/drop-tests
build/drop-tests
Tests/picker.sh
swiftc -target arm64-apple-macos14.0 Sources/{Desktop,Library,LocalSessions,Native,Exchange,Destinations,Model,Sidebar,Transcript,Transfer}.swift Tests/ClaudeRows.swift -o build/claude-tests
build/claude-tests "$@"
if [[ " $* " != *" --headless "* ]]; then
    build/claude-tests --system-hit
    Tests/rows.sh
fi
