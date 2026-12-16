#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
scratch_dir="$project_dir/.build/capture-isolation"
app_dir="$project_dir/.build/CaptureIsolation/KiriTray.app"
module="${1:-none}"
module_flags=()
display_name="KiriTray 截图隔离验证"
case "$module" in
  none) ;;
  finder|ibar|itab|clipboard|dock|flykey)
    module_flags=(-Xswiftc "-DTAIO_CAPTURE_WITH_${module:u}")
    app_dir="$project_dir/.build/CaptureIsolation-$module/KiriTray.app"
    display_name="KiriTray 截图 + $module 隔离验证"
    ;;
  *) print -u2 "Usage: $0 [none|finder|ibar|itab|clipboard|dock|flykey]"; exit 2 ;;
esac
if (( $# > 1 )); then
  print -u2 "Choose only one additional module."
  exit 2
fi
cd "$project_dir"

env CLANG_MODULE_CACHE_PATH="$project_dir/.build/ModuleCache" swift build \
  --configuration release --product KiriTray --disable-sandbox \
  --cache-path "$project_dir/.build/cache" --config-path "$project_dir/.build/config" \
  --security-path "$project_dir/.build/security" --scratch-path "$scratch_dir" \
  -Xswiftc -DTAIO_CAPTURE_ISOLATION "${module_flags[@]}"

mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources"
cp "$scratch_dir/release/KiriTray" "$app_dir/Contents/MacOS/KiriTray"
cp -R "$project_dir/Sources/TAIO/Localization/"*.lproj "$app_dir/Contents/Resources/"
cp -R "$project_dir/Resources/"*.lproj "$app_dir/Contents/Resources/"
cp "$project_dir/Resources/Info.plist" "$app_dir/Contents/Info.plist"
cp "$project_dir/Resources/PkgInfo" "$app_dir/Contents/PkgInfo"
iconset="$scratch_dir/AppIcon.iconset"
xcrun swift -module-cache-path "$project_dir/.build/ModuleCache" "$project_dir/Scripts/generate-app-icon.swift" "$iconset"
xcrun iconutil --convert icns --output "$app_dir/Contents/Resources/AppIcon.icns" "$iconset"
/usr/libexec/PlistBuddy -c 'Set :CFBundleName KiriTray Capture Isolation' "$app_dir/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $display_name" "$app_dir/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Delete :CFBundleURLTypes' "$app_dir/Contents/Info.plist"
chmod 755 "$app_dir/Contents/MacOS/KiriTray"
codesign --force --sign - --entitlements "$project_dir/Resources/TAIO.entitlements" \
  --requirements '=designated => identifier "com.darkside.TAIO"' "$app_dir"
codesign --verify --deep --strict "$app_dir"
print "$app_dir"
