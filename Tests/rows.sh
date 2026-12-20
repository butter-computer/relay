#!/bin/zsh
set -eu
cd "${0:A:h:h}"
mkdir -p build
swiftc -target arm64-apple-macos14.0 Sources/{App,Desktop,Library,Model,Notch,Sidebar,Transcript,Transfer,Views}.swift Tests/SidebarRows.swift -o build/sidebar-tests
build/sidebar-tests
