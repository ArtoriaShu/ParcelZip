#!/bin/bash
set -euo pipefail

macos_root="$(cd "$(dirname "$0")/.." && pwd)"
repo_root="$(cd "$macos_root/.." && pwd)"
cd "$repo_root"

"$macos_root/scripts/fetch-7zz.sh"

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/ParcelZip-macos-perf.XXXXXX")"
cleanup() {
    rm -rf "$tmp_dir"
}
trap cleanup EXIT

binary_out="$tmp_dir/verify_parcelzip"
swift_sources=(
    "$macos_root"/Shared/*.swift
    "$macos_root"/ParcelZip/Core/*.swift
    "$macos_root/Tests/verify_parcelzip.swift"
)

echo "Compiling macOS core benchmark probe (Release -O)..."
xcrun swiftc \
    -parse-as-library \
    -swift-version 6 \
    -O \
    -DDEBUG \
    -lz \
    -framework Cocoa \
    -framework CryptoKit \
    -o "$binary_out" \
    "${swift_sources[@]}"

python3 "$repo_root/shared/tools/run-perf-benchmark.py" \
    --7z "$macos_root/Resources/Bin/7zz" \
    --macos-core-bin "$binary_out" \
    "$@"
