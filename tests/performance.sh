#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
cargo build --release
mkdir -p build
sources=()
for f in Mac/*.swift; do
  if [ "$f" != Mac/main.swift ]; then sources+=("$f"); fi
done
swiftc -O -swift-version 5 "${sources[@]}" tests/Performance/main.swift -L target/release -leditor -o build/performance
build/performance
