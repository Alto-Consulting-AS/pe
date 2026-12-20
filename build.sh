#!/bin/bash
set -eu
cd "$(dirname "$0")"
cargo build --release
app="$PWD/build/PE.app"
mkdir -p "$app/Contents/"{Resources,MacOS}
cp Info.plist "$app/Contents/"
if [ -e .git ] && revision=$(git rev-parse --verify HEAD); then
  plutil -insert PECommit -string "$revision" "$app/Contents/Info.plist"
fi
swiftc -swift-version 5 ${FLAGS:--O} Mac/*.swift -L target/release -leditor -framework AppKit -o "$app/Contents/MacOS/PE"
swift Icon.swift
iconutil -c icns build/Icon.iconset -o "$app/Contents/Resources/Icon.icns"
xattr -cr "$app"
codesign --force --sign - "$app"
