#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Teleprompter.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"

swiftc -O -swift-version 5 -o "$APP/Contents/MacOS/Teleprompter" Sources/main.swift
codesign --force --sign - "$APP"
echo "Built $APP"
