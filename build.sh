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
swiftc -swift-version 5 ${FLAGS:--Osize} -whole-module-optimization -Xlinker -dead_strip Mac/*.swift -L target/release -leditor -framework AppKit -o "$app/Contents/MacOS/PE"
strip "$app/Contents/MacOS/PE"
swift Icon.swift "$app/Contents/Resources/Icon.icns"
xattr -cr "$app"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
