#!/bin/bash
set -euo pipefail

if [[ "$#" -lt 1 || "$#" -gt 2 ]]; then
    echo 'Usage: install-local.sh <kintool.zip> [Applications directory]' >&2
    exit 2
fi
archive="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
applications="${2:-$HOME/Applications}"
bundle_id=local.kinkuaienkin.mactoolkit
extension_id="$bundle_id.finder"

plist_value() {
    /usr/libexec/PlistBuddy -c "Print $2" "$1/Contents/Info.plist"
}

pids_at() {
    ps -axo pid=,comm= | KINTOOL_EXECUTABLE="$1" awk '{
        path = $0
        sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "", path)
        if (path == ENVIRON["KINTOOL_EXECUTABLE"]) print $1
    }'
}

stop_at() {
    local executable="$1" pid attempt
    for pid in $(pids_at "$executable"); do
        kill -TERM "$pid" 2>/dev/null || true
    done
    for ((attempt = 0; attempt < 30; attempt++)); do
        if [[ -z "$(pids_at "$executable")" ]]; then return 0; fi
        sleep 0.15
    done
    echo "Process did not exit: $executable" >&2
    return 1
}

# This installer consumes only the app ZIP produced by build.sh.
entries="$(/usr/bin/unzip -Z1 "$archive")"
if [[ -z "$entries" ]] || ! awk '
    $0 !~ /^kintool[.]app(\/|$)/ || $0 ~ /(^|\/)[.][.](\/|$)/ { exit 1 }
' <<<"$entries"; then
    echo "Invalid kintool archive layout." >&2
    exit 1
fi

mkdir -p "$applications"
applications="$(cd "$applications" && pwd -P)"
app="$applications/kintool.app"
host="$app/Contents/MacOS/kintool"
ext="$app/Contents/PlugIns/ToolkitFinder.appex"
ext_binary="$ext/Contents/MacOS/ToolkitFinder"
lock="$applications/.kintool-install.lock"
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

if ! mkdir "$lock" 2>/dev/null; then
    echo "Another kintool installation may be running: $lock" >&2
    exit 1
fi
trap 'rmdir "$lock"' EXIT
state="$(mktemp -d "$applications/.kintool-upgrade.XXXXXXXX")"
candidate="$state/incoming/kintool.app"
previous="$state/previous.bundle"
failed="$state/failed.bundle"
restore_old=0
installed_new=0
committed=0
was_running=0
election=""

register_bundle() {
    pluginkit -a "$ext" || return
    if [[ -n "$election" ]]; then pluginkit -e "$election" -i "$extension_id" || return; fi
    "$lsregister" -f "$app"
}

cleanup() {
    local status=$?
    trap - EXIT HUP INT TERM
    set +e
    if [[ "$committed" == 0 ]]; then
        if [[ "$installed_new" == 1 ]]; then
            stop_at "$host"
            pluginkit -r "$ext"
            stop_at "$ext_binary"
            mv "$app" "$failed"
        fi
        if [[ -d "$previous" && ! -e "$app" ]]; then mv "$previous" "$app"; fi
        if [[ "$restore_old" == 1 ]]; then
            if [[ -d "$app" && ! -d "$previous" ]]; then
                register_bundle || echo "Could not re-register the restored copy." >&2
                if [[ "$was_running" == 1 ]]; then open "$app"; fi
                echo "Restored the previous kintool." >&2
            else
                echo "Recovery copy retained at $previous" >&2
            fi
        fi
    fi
    rm -rf "$state/incoming"
    rmdir "$state" 2>/dev/null || true
    rmdir "$lock"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

mkdir "$state/incoming"
/usr/bin/ditto -x -k "$archive" "$state/incoming"
candidate_ext="$candidate/Contents/PlugIns/ToolkitFinder.appex"
[[ -d "$candidate" && ! -L "$candidate" && -d "$candidate_ext" ]]
[[ "$(plist_value "$candidate" CFBundleIdentifier)" == "$bundle_id" ]]
[[ "$(plist_value "$candidate_ext" CFBundleIdentifier)" == "$extension_id" ]]
[[ -x "$candidate/Contents/MacOS/kintool" && -x "$candidate_ext/Contents/MacOS/ToolkitFinder" ]]
candidate_version="$(plist_value "$candidate" CFBundleShortVersionString)"
[[ "$(plist_value "$candidate_ext" CFBundleShortVersionString)" == "$candidate_version" ]]
codesign --verify --deep --strict --all-architectures "$candidate"

if [[ -e "$app" || -L "$app" ]]; then
    [[ -d "$app" && ! -L "$app" && "$(plist_value "$app" CFBundleIdentifier)" == "$bundle_id" ]]
    old_requirement="$(codesign -d -r- "$app" 2>&1 | sed -n 's/^designated => //p')"
    if [[ -z "$old_requirement" ]] || ! codesign --verify -R="$old_requirement" "$candidate" 2>/dev/null; then
        echo "The new app does not satisfy the previous signing requirement. macOS may ask you to grant permissions again." >&2
    fi
    if [[ -n "$(pids_at "$host")" ]]; then was_running=1; fi
    registered="$(pluginkit -m -Av -i "$extension_id")"
    while IFS= read -r line; do
        [[ "$line" == *"$ext" ]] || continue
        if [[ "$line" =~ ^[[:space:]]*\+ ]]; then election=use; fi
        if [[ "$line" =~ ^[[:space:]]*- ]]; then election=ignore; fi
    done <<<"$registered"
    restore_old=1
    stop_at "$host"
    if [[ "$registered" == *"$ext"* ]]; then pluginkit -r "$ext"; fi
    stop_at "$ext_binary"
    mv "$app" "$previous"
fi

mv "$candidate" "$app"
installed_new=1
codesign --verify --deep --strict --all-architectures "$app"
register_bundle
open "$app"
confirmed=0
for ((attempt = 0; attempt < 40; attempt++)); do
    registered="$(pluginkit -m -Av -i "$extension_id")"
    while IFS= read -r line; do
        if [[ "$line" == *"$extension_id($candidate_version)"*"$ext" ]]; then confirmed=1; break; fi
    done <<<"$registered"
    if [[ "$confirmed" == 1 ]]; then break; fi
    sleep 0.25
done
if [[ "$confirmed" == 0 ]]; then
    echo "Cannot confirm Finder extension registration." >&2
    printf '%s\n' "$registered" >&2
    exit 1
fi

for ((attempt = 0; attempt < 40; attempt++)); do
    if [[ -n "$(pids_at "$host")" ]]; then break; fi
    sleep 0.2
done
if [[ -z "$(pids_at "$host")" ]]; then
    echo "Installed kintool did not launch." >&2
    exit 1
fi

committed=1
echo "Installed kintool $candidate_version: $app"
if [[ -d "$previous" ]]; then echo "Backup: $previous"; fi
