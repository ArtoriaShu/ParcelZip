#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
destination="$root/Resources/Bin/7zz"
url="https://www.7-zip.org/a/7z2602-mac.tar.xz"
archive_sha256="1cf6760579502f87e591ff5c73a005ec50b3e4d6f507e8b038382d563c3175b9"
binary_sha256="9c56cf3379a0d8544e9244958b96fdc7c17f9ce70f5a160eb2b41f5f3df96d8c"

verify_binary() {
    [[ -x "$1" ]] && [[ "$(shasum -a 256 "$1" | awk '{print $1}')" == "$binary_sha256" ]] && lipo -archs "$1" 2>/dev/null | grep -qw arm64
}

if verify_binary "$destination"; then
    exit 0
fi

mkdir -p "$(dirname "$destination")"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

echo "Fetching official 7-Zip 26.02 macOS binary..."
curl -fL "$url" -o "$tmp/7z2602-mac.tar.xz"
actual_archive_sha="$(shasum -a 256 "$tmp/7z2602-mac.tar.xz" | awk '{print $1}')"
if [[ "$actual_archive_sha" != "$archive_sha256" ]]; then
    echo "SHA-256 mismatch for 7z2602-mac.tar.xz: expected $archive_sha256, got $actual_archive_sha" >&2
    exit 1
fi

tar -xf "$tmp/7z2602-mac.tar.xz" -C "$tmp" 7zz
chmod +x "$tmp/7zz"
if ! verify_binary "$tmp/7zz"; then
    echo "Extracted 7zz binary failed SHA-256 or arm64 verification" >&2
    exit 1
fi

mv "$tmp/7zz" "$destination"
echo "Verified $destination (7-Zip 26.02 arm64)"
