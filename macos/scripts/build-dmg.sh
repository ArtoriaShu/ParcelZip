#!/bin/bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: ./macos/scripts/build-dmg.sh [--force] [version]

Builds Release ParcelZip.app + ParcelZipFinderSync.appex and packages a verified arm64 DMG.

An existing build/release/ParcelZip-<version>-arm64.dmg (or its .sha256) is never replaced
unless --force is passed or PZ_ALLOW_OVERWRITE=1 is set.

The packaged app and extension executables are stripped of local and debug symbols. The matching
.dSYM bundles stay in build/DerivedData/Build/Products/Release/ for crash symbolication.

Default mode (no env vars):
  Ad-hoc codesigning (CODE_SIGN_IDENTITY=-, --timestamp=none, Hardened Runtime off, no notarization).

Opt-in Developer ID / Hardened Runtime / Notarization env vars:
  CODE_SIGN_IDENTITY        Signing identity (default: "-").
                            Example: "Developer ID Application: Your Name (TEAMID)"
  DEVELOPMENT_TEAM          Optional Apple Team ID passed to xcodebuild.
  ENABLE_HARDENED_RUNTIME   Defaults to on with a signing identity and off for ad-hoc builds.
                            Use 0/false/no to disable or 1/true/yes to enable explicitly.
  NOTARY_KEYCHAIN_PROFILE   Optional xcrun notarytool keychain profile name. When set, signs the
                            DMG with CODE_SIGN_IDENTITY, submits for Apple notarization (--wait),
                            staples the ticket, and validates it before writing .sha256.
  NOTARY_KEYCHAIN           Optional custom keychain path passed to notarytool (--keychain).
EOF
}

allow_overwrite=0
positional=()
for arg in "$@"; do
    case "$arg" in
        -h|--help) usage; exit 0 ;;
        -f|--force) allow_overwrite=1 ;;
        -*) echo "ERROR: Unknown option '$arg'" >&2; usage >&2; exit 2 ;;
        *) positional+=("$arg") ;;
    esac
done
if [[ "${#positional[@]}" -gt 1 ]]; then
    usage >&2
    exit 2
fi

is_truthy() {
    case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')" in
        1|true|yes|on) return 0 ;;
        *) return 1 ;;
    esac
}

is_falsy() {
    case "$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')" in
        0|false|no|off) return 0 ;;
        *) return 1 ;;
    esac
}

macos_root="$(cd "$(dirname "$0")/.." && pwd)"
repo_root="$(cd "$macos_root/.." && pwd)"
cd "$macos_root"

app_ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' ParcelZip/Info.plist)"
ext_ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' ParcelZipFinderSync/Info.plist)"
if [[ "$app_ver" != "$ext_ver" ]]; then
    echo "ERROR: Version mismatch between ParcelZip/Info.plist ($app_ver) and ParcelZipFinderSync/Info.plist ($ext_ver)" >&2
    exit 1
fi
version="${positional[0]:-$app_ver}"
if [[ "$version" != "$app_ver" ]]; then
    echo "ERROR: Requested version ($version) does not match Info.plist ($app_ver)" >&2
    exit 1
fi
if [[ "$version" =~ ^[0-9]+\.[0-9]+$ ]]; then
    version="${version}.0"
fi

case "$(printf '%s' "${PZ_ALLOW_OVERWRITE:-}" | tr '[:upper:]' '[:lower:]')" in
    1|true|yes|on) allow_overwrite=1 ;;
esac
release_dir="$repo_root/build/release"
for existing in "$release_dir/ParcelZip-${version}-arm64.dmg" "$release_dir/ParcelZip-${version}-arm64.dmg.sha256"; do
    if [[ -e "$existing" && "$allow_overwrite" -ne 1 ]]; then
        echo "ERROR: $existing already exists. Refusing to overwrite a release artifact;" >&2
        echo "       pass --force or set PZ_ALLOW_OVERWRITE=1 to rebuild it." >&2
        exit 1
    fi
done

identity="${CODE_SIGN_IDENTITY:--}"
team_id="${DEVELOPMENT_TEAM:-}"
notary_profile="${NOTARY_KEYCHAIN_PROFILE:-}"
notary_keychain="${NOTARY_KEYCHAIN:-}"

is_adhoc=0
if [[ "$identity" == "-" ]]; then
    is_adhoc=1
fi

hardened_runtime=0
if [[ -n "${ENABLE_HARDENED_RUNTIME:-}" ]]; then
    if is_truthy "$ENABLE_HARDENED_RUNTIME"; then
        hardened_runtime=1
    elif is_falsy "$ENABLE_HARDENED_RUNTIME"; then
        hardened_runtime=0
    else
        echo "ERROR: Invalid ENABLE_HARDENED_RUNTIME value '$ENABLE_HARDENED_RUNTIME' (expected 0/1/true/false)" >&2
        exit 1
    fi
elif [[ "$is_adhoc" -eq 0 ]]; then
    hardened_runtime=1
fi

if [[ -n "$notary_profile" ]]; then
    if [[ "$is_adhoc" -eq 1 ]]; then
        echo "ERROR: NOTARY_KEYCHAIN_PROFILE requires a non-ad-hoc Developer ID CODE_SIGN_IDENTITY." >&2
        exit 1
    fi
    if [[ "$hardened_runtime" -ne 1 ]]; then
        echo "ERROR: Apple notarization requires Hardened Runtime (do not disable ENABLE_HARDENED_RUNTIME when NOTARY_KEYCHAIN_PROFILE is set)." >&2
        exit 1
    fi
fi

scripts/fetch-7zz.sh
[[ -f Resources/AppIcon.icns ]] || python3 "$repo_root/shared/tools/generate-icon.py"
python3 scripts/generate-xcodeproj.py

xcode_args=(
    -project ParcelZip.xcodeproj
    -scheme ParcelZip
    -configuration Release
    -derivedDataPath "$repo_root/build/DerivedData"
    ARCHS=arm64
    "CODE_SIGN_IDENTITY=$identity"
    CODE_SIGNING_ALLOWED=YES
)
if [[ "$hardened_runtime" -eq 1 ]]; then
    xcode_args+=("ENABLE_HARDENED_RUNTIME=YES")
else
    xcode_args+=("ENABLE_HARDENED_RUNTIME=NO")
fi
if [[ "$is_adhoc" -eq 0 ]]; then
    xcode_args+=("OTHER_CODE_SIGN_FLAGS=--timestamp")
fi
if [[ -n "$team_id" ]]; then
    xcode_args+=("DEVELOPMENT_TEAM=$team_id")
fi

echo "Building ParcelZip ${version} (identity=${identity}, hardened_runtime=${hardened_runtime}, notarize=$([[ -n "$notary_profile" ]] && echo yes || echo no))..."
xcodebuild "${xcode_args[@]}" build

products_dir="$repo_root/build/DerivedData/Build/Products/Release"
product="$products_dir/ParcelZip.app"
extension="Contents/PlugIns/ParcelZipFinderSync.appex"

out_dir="$release_dir"
mkdir -p "$out_dir"
dmg_name="ParcelZip-${version}-arm64.dmg"
dmg_path="$out_dir/$dmg_name"
sha_path="$dmg_path.sha256"

# Stage a fresh copy outside DerivedData before mutating 7zz and re-signing so macOS App Management
# never blocks in-place writes to a LaunchServices-registered bundle in ~/Downloads.
stage="$(mktemp -d "${TMPDIR:-/tmp}/ParcelZip-dmg.XXXXXX")"
cleanup() {
    rm -rf "$stage"
}
trap cleanup EXIT

staged_app="$stage/ParcelZip.app"
ditto "$product" "$staged_app"
binary="$staged_app/Contents/Resources/Bin/7zz"
cp -f "$macos_root/Resources/Bin/7zz" "$binary.tmp"
# The upstream 7zz is a universal (x86_64 + arm64) binary; this DMG is arm64-only, so ship just that slice.
seven_zip_archs="$(/usr/bin/lipo -archs "$binary.tmp")"
if [[ " $seven_zip_archs " == *" arm64 "* && "$seven_zip_archs" == *" "* ]]; then
    /usr/bin/lipo "$binary.tmp" -thin arm64 -output "$binary.thin"
    mv -f "$binary.thin" "$binary.tmp"
    echo "Thinned bundled 7zz to arm64 ($(/usr/bin/stat -f %z "$binary.tmp") bytes)"
fi
mv -f "$binary.tmp" "$binary"
chmod u+w,a+rx "$binary"
if [[ "$(/usr/bin/lipo -archs "$binary")" != *arm64* ]]; then
    echo "ERROR: Bundled 7zz has no arm64 slice" >&2
    exit 1
fi
if [[ ! -f "$staged_app/Contents/Resources/Bin/7z.sfx" ]]; then
    echo "ERROR: Missing bundled 7z.sfx in $staged_app/Contents/Resources/Bin/" >&2
    exit 1
fi

macho_uuid() {
    xcrun dwarfdump --uuid "$1" | awk '{ print $2 }'
}

# `xcodebuild build` skips Xcode's install-time strip step, so strip the staged executables here, before
# re-signing. -x -S drops only local and debug symbols: exported globals, undefined (dyld-bound) symbols,
# and Swift/ObjC runtime metadata sections stay intact.
strip_executable() {
    local executable="$1" dsym="$2" uuid dsym_uuid before after
    if [[ ! -d "$dsym" ]]; then
        echo "ERROR: Missing $dsym; refusing to strip $(basename "$executable") without its debug symbols" >&2
        exit 1
    fi
    uuid="$(macho_uuid "$executable")"
    dsym_uuid="$(macho_uuid "$dsym")"
    if [[ -z "$uuid" || "$uuid" != "$dsym_uuid" ]]; then
        echo "ERROR: $dsym (UUID ${dsym_uuid:-none}) does not match $(basename "$executable") (UUID ${uuid:-none})" >&2
        exit 1
    fi
    before="$(/usr/bin/stat -f %z "$executable")"
    xcrun strip -x -S "$executable"
    after="$(/usr/bin/stat -f %z "$executable")"
    if [[ "$(macho_uuid "$executable")" != "$uuid" ]]; then
        echo "ERROR: Stripping changed the UUID of $(basename "$executable"); its dSYM would no longer match" >&2
        exit 1
    fi
    echo "Stripped $(basename "$executable"): $before -> $after bytes (dSYM: $dsym)"
}

strip_executable "$staged_app/Contents/MacOS/ParcelZip" "$products_dir/ParcelZip.app.dSYM"
strip_executable "$staged_app/$extension/Contents/MacOS/ParcelZipFinderSync" "$products_dir/ParcelZipFinderSync.appex.dSYM"
if [[ -n "$(find "$staged_app" -name '*.dSYM' -print)" ]]; then
    echo "ERROR: Found a .dSYM inside $staged_app; debug symbols must not ship in the DMG" >&2
    exit 1
fi

codesign_flags=(--force --sign "$identity")
if [[ "$is_adhoc" -eq 1 ]]; then
    codesign_flags+=(--timestamp=none)
else
    codesign_flags+=(--timestamp)
fi
if [[ "$hardened_runtime" -eq 1 ]]; then
    codesign_flags+=(--options runtime)
fi

# Inside-out signing: embedded 7zz binary -> FinderSync appex -> main app bundle
/usr/bin/codesign "${codesign_flags[@]}" "$binary"
/usr/bin/codesign "${codesign_flags[@]}" \
    --entitlements ParcelZipFinderSync/ParcelZipFinderSync.entitlements "$staged_app/$extension"
/usr/bin/codesign "${codesign_flags[@]}" \
    --entitlements ParcelZip/ParcelZip.entitlements "$staged_app"

/usr/bin/codesign --verify --strict --deep --verbose=2 "$staged_app"
/usr/bin/codesign --verify --strict --verbose=2 "$binary"

if [[ "$hardened_runtime" -eq 1 ]]; then
    for signed_target in "$binary" "$staged_app/$extension" "$staged_app"; do
        if ! /usr/bin/codesign -dvv "$signed_target" 2>&1 | grep -Eq 'flags=.*runtime'; then
            echo "ERROR: Expected Hardened Runtime flag on $signed_target" >&2
            exit 1
        fi
    done
    echo "Verified Hardened Runtime flags on 7zz, FinderSync.appex, and ParcelZip.app ✓"
fi

ln -s /Applications "$stage/Applications"
/usr/bin/codesign --verify --strict --deep "$staged_app"

rm -f "$dmg_path" "$sha_path"
/usr/bin/hdiutil create \
    -volname "ParcelZip ${version}" \
    -srcfolder "$stage" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$dmg_path"

/usr/bin/hdiutil verify "$dmg_path"

if [[ "$is_adhoc" -eq 0 ]]; then
    echo "Signing DMG with identity '$identity'..."
    /usr/bin/codesign --force --sign "$identity" --timestamp "$dmg_path"
    /usr/bin/codesign --verify --strict --verbose=2 "$dmg_path"
fi

if [[ -n "$notary_profile" ]]; then
    echo "Submitting $dmg_name for Apple notarization (profile: $notary_profile)..."
    notary_credentials=(--keychain-profile "$notary_profile")
    if [[ -n "$notary_keychain" ]]; then
        notary_credentials+=(--keychain "$notary_keychain")
    fi
    submit_exit=0
    notary_result=$(xcrun notarytool submit "$dmg_path" "${notary_credentials[@]}" --wait --output-format json) || submit_exit=$?
    IFS=$'\t' read -r notary_status submission_id <<< "$(python3 -c '
import json
import sys

try:
    reply = json.load(sys.stdin)
    print(reply.get("status") or "Unknown", reply.get("id") or "", sep="\t")
except (ValueError, AttributeError):
    print("Unknown")
' <<< "$notary_result")"
    echo "$notary_result"
    if [[ "$submit_exit" -ne 0 || "$notary_status" != Accepted ]]; then
        echo "ERROR: Notarization failed (status: $notary_status, exit: $submit_exit)." >&2
        if [[ -n "$submission_id" ]]; then
            xcrun notarytool log "$submission_id" "${notary_credentials[@]}" >&2 || true
        fi
        exit 1
    fi

    echo "Stapling and validating notarization ticket..."
    xcrun stapler staple "$dmg_path"
    xcrun stapler validate "$dmg_path"
    /usr/sbin/spctl -a -t open --context context:primary-signature -v "$dmg_path" || true
fi

(cd "$out_dir" && /usr/bin/shasum -a 256 "$dmg_name" > "$sha_path")

# Remove temporary DerivedData app bundle from LaunchServices so Spotlight won't index a duplicate copy
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$product" >/dev/null 2>&1 || true

echo "Created $dmg_path"
cat "$sha_path"
