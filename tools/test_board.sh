#!/bin/bash
# Tests the Mac app's board files.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cp tools/test_board.swift "$T/main.swift"
swiftc -swift-version 5 Sources/{BoardFile,Store}.swift "$T/main.swift" -o "$T/test"
"$T/test"
