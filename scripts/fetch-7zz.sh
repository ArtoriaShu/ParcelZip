#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
directory="$root/Resources/Bin"
mkdir -p "$directory"
binary="$directory/7zz"

if [[ ! -f "$binary" ]]; then
    work="$(mktemp -d "$directory/.fetch-7zz.XXXXXX")"
    trap 'rm -rf "$work"' EXIT
    curl --fail --location --retry 3 --proto '=https' \
        'https://www.7-zip.org/a/7z2600-mac.tar.xz' -o "$work/package.tar.xz"
    tar -tf "$work/package.tar.xz" > "$work/members"
    member="$(awk '$0 == "7zz" || $0 == "./7zz" {print; exit}' "$work/members")"
    [[ -n "$member" ]] || { echo "7zz is missing from the downloaded archive." >&2; exit 1; }
    tar -xOf "$work/package.tar.xz" "$member" > "$work/7zz"
    expected="a00f6d085a82a95f6dfc69ea150e05234a12b6d5d134325dddb964cae6817488"
    actual="$(shasum -a 256 "$work/7zz" | awk '{print $1}')"
    [[ "$actual" == "$expected" ]] || { echo "7zz 26.00 checksum mismatch." >&2; exit 1; }
    /usr/bin/lipo -verify_arch arm64 "$work/7zz"
    chmod 755 "$work/7zz"
    mv "$work/7zz" "$binary"
fi
/usr/bin/lipo -verify_arch arm64 "$binary"
chmod +x "$binary"
