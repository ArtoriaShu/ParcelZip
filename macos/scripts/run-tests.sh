#!/bin/bash
set -euo pipefail

macos_root="$(cd "$(dirname "$0")/.." && pwd)"
repo_root="$(cd "$macos_root/.." && pwd)"
cd "$repo_root"

"$macos_root/scripts/fetch-7zz.sh"

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/ParcelZip-macos-tests.XXXXXX")"
cleanup() {
    rm -rf "$tmp_dir"
}
trap cleanup EXIT

corpus_dir="${PARCELZIP_CORPUS_DIR:-$tmp_dir/corpus}"
if [[ -z "${PARCELZIP_CORPUS_DIR:-}" ]]; then
    (
        cd "$tmp_dir"
        python3 "$repo_root/shared/tools/generate-test-corpus.py" \
            --out corpus \
            --7z "$macos_root/Resources/Bin/7zz"
    )
fi

binary_out="$tmp_dir/verify_parcelzip"
accel_obj="$tmp_dir/FastZipAccel.o"
swift_sources=(
    "$macos_root"/Shared/*.swift
    "$macos_root"/ParcelZip/Core/*.swift
    "$macos_root/Tests/verify_parcelzip.swift"
)

echo "Compiling macOS verification suite..."
xcrun clang -O3 -c "$macos_root/ParcelZip/Core/FastZipAccel.c" -o "$accel_obj"
xcrun swiftc \
    -parse-as-library \
    -swift-version 6 \
    -O \
    -DDEBUG \
    -import-objc-header "$macos_root/ParcelZip/Core/FastZipAccel.h" \
    -lz \
    -framework Cocoa \
    -framework CryptoKit \
    -o "$binary_out" \
    "$accel_obj" \
    "${swift_sources[@]}"

echo "Running macOS verification suite..."
PARCELZIP_CORPUS_DIR="$corpus_dir" "$binary_out" "$@"
