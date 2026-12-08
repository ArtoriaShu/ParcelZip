#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
destination="$root/Resources/Bin/7zz"
sfx_destination="$root/Resources/Bin/7z.sfx"
url="https://www.7-zip.org/a/7z2602-mac.tar.xz"
archive_sha256="1cf6760579502f87e591ff5c73a005ec50b3e4d6f507e8b038382d563c3175b9"
binary_sha256="9c56cf3379a0d8544e9244958b96fdc7c17f9ce70f5a160eb2b41f5f3df96d8c"
# Official Windows GUI self-extractor module (7z.sfx) from the 7-Zip 26.02 x64 installer.
# It is a Windows PE stub that ParcelZip prepends to .7z payloads to build self-extracting .exe archives.
sfx_installer_url="https://www.7-zip.org/a/7z2602-x64.exe"
sfx_installer_sha256="6745fa76dc2ea031596d8678f6f6b99c3c1b435b4164a63485adbbc7b8d82ef0"
sfx_sha256="b46b816df1f76de1c698fada3c3747f71c7c38eb6bb9ba714b0ab7fef1ca40de"

verify_binary() {
    [[ -x "$1" ]] && [[ "$(shasum -a 256 "$1" | awk '{print $1}')" == "$binary_sha256" ]] && lipo -archs "$1" 2>/dev/null | grep -qw arm64
}

verify_sfx() {
    [[ -f "$1" ]] && [[ "$(shasum -a 256 "$1" | awk '{print $1}')" == "$sfx_sha256" ]]
}

if verify_binary "$destination" && verify_sfx "$sfx_destination"; then
    exit 0
fi

mkdir -p "$(dirname "$destination")"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

if ! verify_binary "$destination"; then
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
fi

if ! verify_sfx "$sfx_destination"; then
    echo "Fetching the official 7z.sfx module from the 7-Zip 26.02 Windows x64 installer..."
    curl -fL "$sfx_installer_url" -o "$tmp/7z2602-x64.exe"
    actual_installer_sha="$(shasum -a 256 "$tmp/7z2602-x64.exe" | awk '{print $1}')"
    if [[ "$actual_installer_sha" != "$sfx_installer_sha256" ]]; then
        echo "SHA-256 mismatch for 7z2602-x64.exe: expected $sfx_installer_sha256, got $actual_installer_sha" >&2
        exit 1
    fi
    mkdir -p "$tmp/sfx"
    "$destination" x -y -bso0 -bsp0 "-o$tmp/sfx" "$tmp/7z2602-x64.exe" 7z.sfx
    if ! verify_sfx "$tmp/sfx/7z.sfx"; then
        echo "Extracted 7z.sfx failed SHA-256 verification" >&2
        exit 1
    fi
    mv "$tmp/sfx/7z.sfx" "$sfx_destination"
    chmod 0644 "$sfx_destination"
    echo "Verified $sfx_destination (7-Zip 26.02 Windows GUI SFX module)"
fi
