#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
TEST_DIR="$(mktemp -d)"
trap 'rm -f "$TEST_DIR/main.swift" "$TEST_DIR/check"; rmdir "$TEST_DIR"' EXIT
sed '/\/\/ MARK: - Entry point/,$d' Sources/main.swift > "$TEST_DIR/main.swift"
cat Tests/keyboard.swift >> "$TEST_DIR/main.swift"
swiftc -swift-version 5 -o "$TEST_DIR/check" "$TEST_DIR/main.swift"
"$TEST_DIR/check"
