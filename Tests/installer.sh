#!/bin/bash
# Only exercise the installer's validation mode. Never replace or launch an app.
set -euo pipefail
if [[ $# != 1 ]]; then echo "Usage: Tests/installer.sh <app.zip>" >&2; exit 2; fi
archive="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
cd "$(dirname "$0")/.."
stage="$(mktemp -d /tmp/kintool-installer-test.XXXXXXXX)"
trap 'rm -rf "$stage"' EXIT

./install-local.sh --check "$archive"
app="$stage/kintool.app"
/usr/bin/ditto -x -k "$archive" "$stage"
reject() {
    if ./install-local.sh --check "$1" >"$stage/output" 2>&1; then
        echo "Unexpected acceptance of $1" >&2
        exit 1
    fi
}
printf 'not an archive' >"$stage/broken.zip"
reject "$stage/broken.zip"
/usr/bin/ditto -c -k --norsrc --keepParent "$app/Contents" "$stage/wrong root.zip"
reject "$stage/wrong root.zip"
ln -s Info.plist "$app/Contents/alias"
/usr/bin/ditto -c -k --norsrc --keepParent "$app" "$stage/symbolic link.zip"
reject "$stage/symbolic link.zip"
rm "$app/Contents/alias"
cp "$app/Contents/Resources/AppIcon.icns" "$stage/icon.icns"
printf 'invalid' >>"$app/Contents/Resources/AppIcon.icns"
/usr/bin/ditto -c -k --norsrc --keepParent "$app" "$stage/invalid signature.zip"
reject "$stage/invalid signature.zip"
mv "$stage/icon.icns" "$app/Contents/Resources/AppIcon.icns"
plutil -replace CFBundleVersion -string '000000' "$app/Contents/PlugIns/ToolkitFinder.appex/Contents/Info.plist"
# This fixture has a consistent signature but incompatible extension version.
codesign --force --sign - "$app/Contents/PlugIns/ToolkitFinder.appex"
codesign --force --sign - "$app"
codesign --verify --deep --strict --all-architectures "$app"
/usr/bin/ditto -c -k --norsrc --keepParent "$app" "$stage/version mismatch.zip"
reject "$stage/version mismatch.zip"
grep -q "version mismatch" "$stage/output"
plutil -replace CFBundleIdentifier -string "invalid.test.app" "$app/Contents/Info.plist"
codesign --force --sign - "$app"
/usr/bin/ditto -c -k --norsrc --keepParent "$app" "$stage/identifier mismatch.zip"
reject "$stage/identifier mismatch.zip"
grep -q "identifier mismatch" "$stage/output"
echo "Installer: valid ZIP accepted, damaged, misplaced, linked, modified, mismatched version and incorrect ID bundles rejected"
