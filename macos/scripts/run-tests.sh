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

accel_obj="$tmp_dir/FastZipAccel.o"
xcrun clang -O3 -c "$macos_root/ParcelZip/Core/FastZipAccel.c" -o "$accel_obj"
swift_flags=(
    -parse-as-library -swift-version 6 -DDEBUG
    -import-objc-header "$macos_root/ParcelZip/Core/FastZipAccel.h"
    -lz -framework Cocoa -framework CryptoKit
)
core_sources=("$macos_root"/Shared/*.swift "$macos_root"/ParcelZip/Core/*.swift)

if [[ $# -eq 0 || "${1:-}" == "--password-flow-only" ]]; then
    echo "Compiling macOS document flow tests..."
    app_sources=()
    for source in "$macos_root"/ParcelZip/App/*.swift; do
        if [[ "${source##*/}" != ParcelZipApp.swift ]]; then
            app_sources+=("$source")
        fi
    done
    xcrun swiftc "${swift_flags[@]}" -o "$tmp_dir/verify_password_flow" "$accel_obj" \
        "${core_sources[@]}" "${app_sources[@]}" \
        "$macos_root"/ParcelZip/{UI,ViewModels}/*.swift "$macos_root/Tests/verify_password_flow.swift"
    python3 "$macos_root/Tests/make_password_fixtures.py" "$tmp_dir"
    # Keep the app's preview cache and nested workspaces isolated from the user's running app.
    TMPDIR="$tmp_dir" "$tmp_dir/verify_password_flow" "$tmp_dir" "$@"
    if [[ "${1:-}" == "--password-flow-only" ]]; then
        exit 0
    fi
fi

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

echo "Compiling macOS verification suite..."
xcrun swiftc "${swift_flags[@]}" -O -o "$binary_out" "$accel_obj" \
    "${core_sources[@]}" "$macos_root/Tests/verify_parcelzip.swift"

echo "Running macOS verification suite..."
PARCELZIP_CORPUS_DIR="$corpus_dir" "$binary_out" "$@"
