#!/bin/bash
set -euo pipefail

source_dir="$(cd "$(dirname "$0")" && pwd -P)"
repo_dir="$(cd "$source_dir/.." && pwd -P)"
output_dir="$repo_dir/dist"
name="$(plutil -extract CFBundleName raw "$source_dir/Info.plist")"
mkdir -p "$output_dir"
build_dir="$(mktemp -d "$output_dir/.build.XXXXXX")"
trap 'rm -rf "$build_dir"' EXIT

app="$build_dir/$name.app"
iconset="$build_dir/AppIcon.iconset"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$iconset"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 "$source_dir"/*.swift \
    -o "$app/Contents/MacOS/TrialObserver"
cp "$source_dir/Info.plist" "$app/Contents/Info.plist"
cp "$repo_dir/LICENSE" "$app/Contents/Resources/LICENSE"

for points in 16 32 128 256 512; do
    for scale in 1 2; do
        pixels=$((points * scale))
        suffix=""
        if [[ "$scale" -eq 2 ]]; then
            suffix="@2x"
        fi
        sips --resampleHeightWidth "$pixels" "$pixels" "$source_dir/AppIcon.png" \
            --out "$iconset/icon_${points}x${points}$suffix.png" >/dev/null
    done
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign "${XIAOYOUYU_SIGNING_IDENTITY:--}" "$app"
codesign --verify --strict "$app"

release="$output_dir/Xiaoyouyu-macOS-arm64.zip"
ditto -c -k --keepParent "$app" "$build_dir/Xiaoyouyu-macOS-arm64.zip"
mv -f "$build_dir/Xiaoyouyu-macOS-arm64.zip" "$release"
printf '%s\n' "$release"
