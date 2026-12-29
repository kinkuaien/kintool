#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

package=0
if [[ "${1:-}" == "--package" ]]; then package=1; shift; fi
if (( $# > 1 )); then echo "Usage: build.sh [--package] [output root]" >&2; exit 2; fi
version="$(plutil -extract CFBundleShortVersionString raw -o - Info.plist)"
build="$(plutil -extract CFBundleVersion raw -o - Info.plist)"
label="kintool v$version"
[[ "$version" =~ ^[0-9]+[.][0-9]+[.][0-9]+$ && "$build" =~ ^[0-9]+$ ]] || {
    echo "Invalid application version." >&2
    exit 1
}
if [[ "$(plutil -extract CFBundleShortVersionString raw -o - FinderExtension/Info.plist)" != "$version" ||
      "$(plutil -extract CFBundleVersion raw -o - FinderExtension/Info.plist)" != "$build" ||
      "$(awk '/^## / { print $2, substr($3,1,index($3,"（")-1); exit }' CHANGELOG.md)" != "$label" ]]; then
    echo "Version mismatch between the app, Finder extension and CHANGELOG.md." >&2
    exit 1
fi
echo "Building $label ($build)"
destination="${1:-$PWD/build}/$label"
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
mounted=0
cleanup() {
    if [[ "$mounted" == 1 ]]; then
        hdiutil detach -quiet "$staging/verify" || {
            echo "Could not detach $staging/verify. Staging directory retained." >&2
            return 1
        }
    fi
    cd /
    rm -rf "$staging"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
# One immutable local source tree for both architectures. Cloud-synced
# workspaces can change file timestamps while the Swift driver is running.
mkdir "$staging/sources" "$staging/tmp"
COPYFILE_DISABLE=1 cp -R App FinderExtension Modules NativeArchive Resources Shared Tests \
    SystemTools.swift WorkflowTools.swift ClipboardArchiveTools.swift Info.plist install-local.sh "$staging/sources/"
cd "$staging/sources"
for info in Info.plist FinderExtension/Info.plist; do
    [[ "$(plutil -extract CFBundleVersion raw -o - "$info")" == "$build" &&
       "$(plutil -extract CFBundleShortVersionString raw -o - "$info")" == "$version" ]] || {
        echo "Version changed while preparing sources." >&2
        exit 1
    }
done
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
    echo "Compiling $architecture"
    target="$architecture-apple-macosx13.0"
    TMPDIR="$staging/tmp/" xcrun swiftc -j 1 -O -whole-module-optimization -application-extension -parse-as-library -target "$target" \
        Shared/*.swift FinderExtension/FinderExtension.swift -Xlinker -e -Xlinker _NSExtensionMain \
        -o "$staging/finder-$architecture"
    TMPDIR="$staging/tmp/" xcrun swiftc -j 1 -O -whole-module-optimization -target "$target" -I NativeArchive Shared/*.swift App/*.swift Modules/*.swift \
        SystemTools.swift WorkflowTools.swift ClipboardArchiveTools.swift -o "$staging/host-$architecture"
done
xcrun lipo -create "$staging/finder-arm64" "$staging/finder-x86_64" -output "$ext/Contents/MacOS/ToolkitFinder"
xcrun lipo -create "$staging/host-arm64" "$staging/host-x86_64" -output "$app/Contents/MacOS/kintool"
for executable in "$app/Contents/MacOS/kintool" "$ext/Contents/MacOS/ToolkitFinder"; do
    architectures=" $(xcrun lipo -archs "$executable") "
    [[ "$architectures" == *" arm64 "* && "$architectures" == *" x86_64 "* ]] || {
        echo "Missing a required architecture in $executable" >&2
        exit 1
    }
done

codesign "${signing[@]}" --entitlements FinderExtension/Entitlements.plist "$ext"
codesign "${signing[@]}" --entitlements App/Entitlements.plist "$app"
codesign --verify --deep --strict --all-architectures "$app"
"$app/Contents/MacOS/kintool" --self-test
xcrun swiftc -j 1 -whole-module-optimization Shared/*.swift FinderExtension/FinderExtension.swift Tests/FinderMenu/main.swift -o "$staging/test-finder"
"$staging/test-finder"
./Tests/regression.sh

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

/usr/bin/ditto -c -k --norsrc --keepParent "$app" "$staging/$label.zip"
if [[ "$package" == 1 ]]; then
    ./Tests/installer.sh "$staging/$label.zip"
    echo "Packaging and verifying $label.dmg"
    mkdir "$staging/image" "$staging/verify"
    /usr/bin/ditto -x -k "$staging/$label.zip" "$staging/image"
    ln -s /Applications "$staging/image/Applications"
    hdiutil create -quiet -format UDZO -fs HFS+ -volname "$label" -srcfolder "$staging/image" "$staging/$label.dmg"
    hdiutil verify -quiet "$staging/$label.dmg"
    hdiutil attach -quiet -readonly -noautoopen -nobrowse -mountpoint "$staging/verify" "$staging/$label.dmg"
    mounted=1
    [[ "$(readlink "$staging/verify/Applications")" == "/Applications" ]] || {
        echo "Invalid Applications link in disk image." >&2
        exit 1
    }
    codesign --verify --deep --strict --all-architectures "$staging/verify/kintool.app"
    diff -qr "$app" "$staging/verify/kintool.app"
    hdiutil detach -quiet "$staging/verify"
    mounted=0
    (cd "$staging" && shasum -a 256 "$label.dmg" "$label.zip" > "$label.sha256" && shasum -a 256 -c "$label.sha256")
    mv -f "$staging/$label.dmg" "$staging/$label.sha256" "$destination/"
else
    ./install-local.sh --check "$staging/$label.zip"
    if [[ -f "$destination/$label.sha256" ]] && ! cmp -s "$staging/$label.zip" "$destination/$label.zip"; then
        echo "A checked release already exists here. Use --package to update it or specify another output root." >&2
        exit 1
    fi
fi
mv -f "$staging/$label.zip" "$destination/$label.zip"
echo "Output: $destination"
