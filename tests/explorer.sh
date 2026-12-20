#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
mkdir -p build
cargo build --release
sources=()
for f in Mac/*.swift; do
  if [ "$f" != Mac/main.swift ]; then sources+=("$f"); fi
done
swiftc -swift-version 5 "${sources[@]}" tests/Explorer/main.swift -L target/release -leditor -o build/explorer-test
build/explorer-test
