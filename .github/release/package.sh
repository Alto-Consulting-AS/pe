#!/bin/bash
set -euo pipefail
export MACOSX_DEPLOYMENT_TARGET=15.0
export CARGO_TARGET_DIR="$RUNNER_TEMP/pe-cargo"
rustup toolchain install stable --profile minimal --target x86_64-apple-darwin,aarch64-apple-darwin
export RUSTUP_TOOLCHAIN=stable
root="$PWD"
previous=""
while read -r sha tag <&3; do
  src="$RUNNER_TEMP/pe-$sha"
  git worktree add --detach "$src" "$sha"
  out="$root/build/releases/$tag"
  mkdir -p "$out"
  (
    cd "$src"
    if [[ -n "$previous" ]] && git diff --quiet "$previous" HEAD -- . ':!README.md' ':!.github'; then
      reuse=yes
    else
      reuse=no
      cargo test --release
    fi
    mkdir -p build
    app="build/image/PE.app"
    mkdir -p "$app/Contents/"{Resources,MacOS}
    swift Icon.swift "$app/Contents/Resources/Icon.icns"
    cp Info.plist "$app/Contents/"
    plist="$app/Contents/Info.plist"
    plutil -insert PECommit -string "$sha" "$plist"
    plutil -insert PERelease -string "$tag" "$plist"
    plutil -replace CFBundleVersion -string "$GITHUB_RUN_NUMBER" "$plist"
    if [[ $PE_VERSION =~ ^[0-9]{4}\.(0[1-9]|1[0-2])\.$GITHUB_RUN_NUMBER$ ]]; then
      plutil -replace CFBundleShortVersionString -string "$PE_VERSION" "$plist"
    else
      echo "Invalid PE version for run $GITHUB_RUN_NUMBER" >&2
      exit 1
    fi
    exe="$app/Contents/MacOS/PE"
    if [[ $reuse == yes ]]; then
      cp "$RUNNER_TEMP/pe-universal" "$exe"
    else
      for target in aarch64-apple-darwin x86_64-apple-darwin; do
        arch=${target%%-apple-*}
        if [[ $arch == aarch64 ]]; then arch=arm64; fi
        cargo build --locked --release --target "$target"
        swiftc -Osize -whole-module-optimization -Xlinker -dead_strip -swift-version 5 -target "$arch-apple-macosx15.0" Mac/*.swift \
          -L "$CARGO_TARGET_DIR/$target/release" -leditor -framework AppKit -o "build/$arch"
        strip "build/$arch"
      done
      lipo -create build/arm64 build/x86_64 -output "$exe"
      cp "$exe" "$RUNNER_TEMP/pe-universal"
    fi
    archs=" $(lipo -archs "$exe") "
    [[ "$archs" == *" arm64 "* && "$archs" == *" x86_64 "* ]]
    codesign --force --sign - "$app"
    codesign --verify --strict "$app"
    ln -s /Applications build/image/Applications
    hdiutil create -quiet -volname PE -srcfolder build/image -format UDZO "$out/PE.dmg"
    hdiutil verify -quiet "$out/PE.dmg"
  )
  previous="$sha"
  git worktree remove --force "$src"
done 3< build/plan
