#!/bin/bash
set -euo pipefail
macos_root="$(cd "$(dirname "$0")/.." && pwd)"
repo_root="$(cd "$macos_root/.." && pwd)"
cd "$macos_root"

app_ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' ParcelZip/Info.plist)"
ext_ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' ParcelZipFinderSync/Info.plist)"
if [[ "$app_ver" != "$ext_ver" ]]; then
    echo "ERROR: Version mismatch between ParcelZip/Info.plist ($app_ver) and ParcelZipFinderSync/Info.plist ($ext_ver)" >&2
    exit 1
fi
version="${1:-$app_ver}"
if [[ "$version" != "$app_ver" ]]; then
    echo "ERROR: Requested version ($version) does not match Info.plist ($app_ver)" >&2
    exit 1
fi
if [[ "$version" =~ ^[0-9]+\.[0-9]+$ ]]; then
    version="${version}.0"
fi

scripts/fetch-7zz.sh
[[ -f Resources/AppIcon.icns ]] || python3 "$repo_root/shared/tools/generate-icon.py"
python3 scripts/generate-xcodeproj.py

identity="${CODE_SIGN_IDENTITY:--}"
xcodebuild -project ParcelZip.xcodeproj -scheme ParcelZip -configuration Release \
    -derivedDataPath "$repo_root/build/DerivedData" ARCHS=arm64 "CODE_SIGN_IDENTITY=$identity" CODE_SIGNING_ALLOWED=YES build

product="$repo_root/build/DerivedData/Build/Products/Release/ParcelZip.app"
extension="Contents/PlugIns/ParcelZipFinderSync.appex"
binary="$product/Contents/Resources/Bin/7zz"
cp -f "$macos_root/Resources/Bin/7zz" "$binary.tmp" && mv -f "$binary.tmp" "$binary"
chmod u+w,a+rx "$binary"
/usr/bin/codesign --force --sign "$identity" --timestamp=none "$binary"
/usr/bin/codesign --force --sign "$identity" --timestamp=none \
    --entitlements ParcelZipFinderSync/ParcelZipFinderSync.entitlements "$product/$extension"
/usr/bin/codesign --force --sign "$identity" --timestamp=none \
    --entitlements ParcelZip/ParcelZip.entitlements "$product"
/usr/bin/codesign --verify --strict --deep "$product"
/usr/bin/codesign --verify --strict "$binary"

out_dir="$repo_root/build/release"
mkdir -p "$out_dir"
dmg_name="ParcelZip-${version}-arm64.dmg"
dmg_path="$out_dir/$dmg_name"
sha_path="$dmg_path.sha256"

stage="$(mktemp -d "${TMPDIR:-/tmp}/ParcelZip-dmg.XXXXXX")"
cleanup() {
    rm -rf "$stage"
}
trap cleanup EXIT

ditto "$product" "$stage/ParcelZip.app"
ln -s /Applications "$stage/Applications"
/usr/bin/codesign --verify --strict --deep "$stage/ParcelZip.app"

rm -f "$dmg_path" "$sha_path"
/usr/bin/hdiutil create \
    -volname "ParcelZip ${version}" \
    -srcfolder "$stage" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$dmg_path"

/usr/bin/hdiutil verify "$dmg_path"
(cd "$out_dir" && /usr/bin/shasum -a 256 "$dmg_name" > "$sha_path")

# Remove temporary DerivedData app bundle from LaunchServices so Spotlight won't index a duplicate copy
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$product" >/dev/null 2>&1 || true

echo "Created $dmg_path"
cat "$sha_path"
