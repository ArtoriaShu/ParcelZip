#!/bin/bash
set -euo pipefail
macos_root="$(cd "$(dirname "$0")/.." && pwd)"
repo_root="$(cd "$macos_root/.." && pwd)"
cd "$macos_root"

scripts/fetch-7zz.sh
[[ -f Resources/AppIcon.icns ]] || python3 "$repo_root/shared/tools/generate-icon.py"
python3 scripts/generate-xcodeproj.py

identity="${CODE_SIGN_IDENTITY:--}"
for setting in "$@"; do
    case "$setting" in CODE_SIGN_IDENTITY=*) identity="${setting#*=}" ;; esac
done
xcodebuild -project ParcelZip.xcodeproj -scheme ParcelZip -configuration Release \
    -derivedDataPath "$repo_root/build/DerivedData" ARCHS=arm64 "CODE_SIGN_IDENTITY=$identity" CODE_SIGNING_ALLOWED=YES "$@" build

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

destination=/Applications/ParcelZip.app
stage="$(mktemp -d /Applications/.ParcelZip-install.XXXXXX)"
cleanup() {
    if [[ -e "$stage/previous.app" && ! -e "$destination" ]]; then
        mv "$stage/previous.app" "$destination" || return
    fi
    rm -rf "$stage"
}
trap cleanup EXIT
ditto "$product" "$stage/ParcelZip.app"
/usr/bin/codesign --verify --strict --deep "$stage/ParcelZip.app"
if [[ -e "$destination" ]]; then mv "$destination" "$stage/previous.app"; fi
mv "$stage/ParcelZip.app" "$destination"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$product" >/dev/null 2>&1 || true
rm -rf "$repo_root/build/DerivedData/Build/Products/Release/ParcelZip.app" "$repo_root/build/DerivedData/Build/Products/Release/ParcelZipFinderSync.appex"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$destination"
/usr/bin/pluginkit -a "$destination/$extension"
/usr/bin/pluginkit -e use -i com.parcelzip.app.FinderSync
echo "Installed $destination"
/usr/bin/pluginkit -m -v -i com.parcelzip.app.FinderSync
