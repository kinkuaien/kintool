#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

destination="${1:-$PWD/build}"
identity="${SIGNING_IDENTITY:--}"
profile="${NOTARY_KEYCHAIN_PROFILE:-}"
signing=(--force --sign "$identity")
if [[ "$identity" != "-" ]]; then
    signing+=(--options runtime --timestamp)
elif [[ -n "$profile" ]]; then
    echo "Notarization requires a Developer ID Application signing identity." >&2
    exit 1
fi

mkdir -p "$destination"
destination="$(cd "$destination" && pwd)"
staging="$(mktemp -d /tmp/kintool-build.XXXXXXXX)"
trap 'rm -rf "$staging"' EXIT
app="$staging/kintool.app"
ext="$app/Contents/PlugIns/ToolkitFinder.appex"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$ext/Contents/MacOS"
cp Info.plist "$app/Contents/Info.plist"
cp FinderExtension/Info.plist "$ext/Contents/Info.plist"

iconset="$staging/AppIcon.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    /usr/bin/sips -z "$size" "$size" Resources/AppIcon.png \
        --out "$iconset/icon_${size}x${size}.png" >/dev/null
    doubled=$((size * 2))
    /usr/bin/sips -z "$doubled" "$doubled" Resources/AppIcon.png \
        --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
/usr/bin/iconutil --convert icns --output "$app/Contents/Resources/AppIcon.icns" "$iconset"

for architecture in arm64 x86_64; do
    target="$architecture-apple-macosx13.0"
    xcrun swiftc -O -application-extension -parse-as-library -target "$target" \
        Shared/*.swift FinderExtension/FinderExtension.swift -Xlinker -e -Xlinker _NSExtensionMain \
        -o "$staging/finder-$architecture"
    xcrun swiftc -O -target "$target" -I NativeArchive Shared/*.swift App/*.swift Modules/*.swift \
        SystemTools.swift WorkflowTools.swift ClipboardArchiveTools.swift -o "$staging/host-$architecture"
done
xcrun lipo -create "$staging/finder-arm64" "$staging/finder-x86_64" -output "$ext/Contents/MacOS/ToolkitFinder"
xcrun lipo -create "$staging/host-arm64" "$staging/host-x86_64" -output "$app/Contents/MacOS/kintool"
for executable in "$app/Contents/MacOS/kintool" "$ext/Contents/MacOS/ToolkitFinder"; do
    architectures=" $(xcrun lipo -archs "$executable") "
    [[ "$architectures" == *" arm64 "* && "$architectures" == *" x86_64 "* ]]
done

codesign "${signing[@]}" --entitlements FinderExtension/Entitlements.plist "$ext"
codesign "${signing[@]}" --entitlements App/Entitlements.plist "$app"
codesign --verify --deep --strict --all-architectures "$app"
"$app/Contents/MacOS/kintool" --self-test
xcrun swiftc Shared/*.swift FinderExtension/FinderExtension.swift Tests/FinderMenu/main.swift -o "$staging/test-finder"
"$staging/test-finder"

if [[ -n "$profile" ]]; then
    summary="$(codesign -d --verbose=4 "$app" 2>&1)"
    if [[ "$summary" != *"Authority=Developer ID Application:"* ]]; then
        echo "The selected identity is not a Developer ID Application certificate." >&2
        exit 1
    fi
    /usr/bin/ditto -c -k --norsrc --keepParent "$app" "$staging/submission.zip"
    submission="$staging/notary.json"
    xcrun notarytool submit "$staging/submission.zip" --keychain-profile "$profile" --wait --output-format json >"$submission"
    status="$(plutil -extract status raw -o - "$submission")"
    if [[ "$status" != "Accepted" ]]; then
        cat "$submission" >&2
        exit 1
    fi
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    spctl --assess --type execute --verbose=2 "$app"
fi

/usr/bin/ditto -c -k --norsrc --keepParent "$app" "$staging/kintool.zip"
mv -f "$staging/kintool.zip" "$destination/kintool.zip"
