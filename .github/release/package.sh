#!/bin/bash
set -euo pipefail
export MACOSX_DEPLOYMENT_TARGET=15.0
export CARGO_TARGET_DIR="$RUNNER_TEMP/pe-cargo"
rustup toolchain install stable --profile minimal --target x86_64-apple-darwin,aarch64-apple-darwin
export RUSTUP_TOOLCHAIN=stable
root="$PWD"
while read -r sha tag <&3; do
  src="$RUNNER_TEMP/pe-$sha"
  git worktree add --detach "$src" "$sha"
  out="$root/build/releases/$tag"
  mkdir -p "$out"
  (
    cd "$src"
    cargo test --release
    mkdir -p build
    swift Icon.swift
    app="build/image/PE.app"
    mkdir -p "$app/Contents/"{Resources,MacOS}
    cp Info.plist "$app/Contents/"
    plist="$app/Contents/Info.plist"
    plutil -insert PECommit -string "$sha" "$plist"
    plutil -insert PERelease -string "$tag" "$plist"
    plutil -replace CFBundleVersion -string "$(git rev-list --count HEAD)" "$plist"
    if [[ $tag == v* ]]; then
      plutil -replace CFBundleShortVersionString -string "${tag#v}" "$plist"
    fi
    iconutil -c icns build/Icon.iconset -o "$app/Contents/Resources/Icon.icns"
    for target in aarch64-apple-darwin x86_64-apple-darwin; do
      arch=${target%%-apple-*}
      if [[ $arch == aarch64 ]]; then arch=arm64; fi
      cargo build --locked --release --target "$target"
      swiftc -O -swift-version 5 -target "$arch-apple-macosx15.0" Mac/*.swift \
        -L "$CARGO_TARGET_DIR/$target/release" -leditor -framework AppKit -o "build/$arch"
    done
    exe="$app/Contents/MacOS/PE"
    lipo -create build/arm64 build/x86_64 -output "$exe"
    archs=" $(lipo -archs "$exe") "
    [[ "$archs" == *" arm64 "* && "$archs" == *" x86_64 "* ]]
    codesign --force --sign - "$app"
    codesign --verify --strict "$app"
    ln -s /Applications build/image/Applications
    hdiutil create -quiet -volname PE -srcfolder build/image -format UDZO "$out/PE.dmg"
    hdiutil verify -quiet "$out/PE.dmg"
  )
  git worktree remove --force "$src"
done 3< build/plan
