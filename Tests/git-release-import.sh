#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
xcrun swiftc LiveContainerSwiftUI/Utilities/Git*.swift \
  LiveContainerSwiftUI/Utilities/IPAIntegrity.swift \
  Tests/GitReleaseImportTests.swift -o "$work/test"
"$work/test" "$@"
