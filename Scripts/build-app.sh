#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
build_dir="$project_dir/.build"
signing=(--sign -)
compiler_options=()
host_requirement=(--requirements '=designated => identifier "com.darkside.TAIO"')
finder_requirement=(--requirements '=designated => identifier "com.darkside.TAIO.FinderSync"')
entitlements="$project_dir/Resources/TAIO.entitlements"
case "${1:-}" in
  "") dist_dir="$project_dir/dist" ;;
  --preview) dist_dir="$build_dir/preview" ;;
  --distribution)
    dist_dir="$build_dir/distribution"
    # SwiftPM's Bundle.module embeds an absolute checkout path. Packaged apps
    # and services read their own lproj directories and need no such fallback.
    compiler_options=(-Xswiftc -DKIRITRAY_DISTRIBUTION -debug-info-format none --enable-dead-strip)
    host_requirement=()
    finder_requirement=()
    entitlements="$project_dir/Resources/Distribution.entitlements"
    if [[ -n "${KIRITRAY_SIGNING_IDENTITY:-}" ]]; then
      signing=(--sign "$KIRITRAY_SIGNING_IDENTITY" --options runtime --timestamp)
    else
      signing=(--sign - --options runtime --timestamp=none)
    fi
    ;;
  *) print -u2 "Usage: Scripts/build-app.sh [--preview|--distribution]"; exit 1 ;;
esac
app_dir="$dist_dir/KiriTray.app"
staging_dir="$dist_dir/.KiriTray.app.staging"
build_configuration="${TAIO_BUILD_CONFIGURATION:-release}"
build_jobs="${TAIO_BUILD_JOBS:-2}"
if [[ "$build_jobs" != <1-> ]]; then
  print -u2 "TAIO_BUILD_JOBS must be a positive integer"
  exit 1
fi
case "$build_configuration" in
  debug) ;;
  # SwiftPM schedules jobs separately from whole-module code generation.
  release) compiler_options+=(-Xswiftc -num-threads -Xswiftc "$build_jobs") ;;
  *) print -u2 "TAIO_BUILD_CONFIGURATION must be debug or release"; exit 1 ;;
esac

cd "$project_dir"
env CLANG_MODULE_CACHE_PATH="$build_dir/ModuleCache" swift build \
  --jobs "$build_jobs" \
  --configuration "$build_configuration" \
  --disable-sandbox \
  --cache-path "$build_dir/cache" \
  --config-path "$build_dir/config" \
  --security-path "$build_dir/security" \
  --scratch-path "$build_dir" "${compiler_options[@]}"

rm -rf "$staging_dir"
mkdir -p "$staging_dir/Contents/MacOS" "$staging_dir/Contents/Resources"
cp "$build_dir/$build_configuration/KiriTray" "$staging_dir/Contents/MacOS/KiriTray"
cp "$build_dir/$build_configuration/TAIOPowerHelper" "$staging_dir/Contents/MacOS/TAIOPowerHelper"
codesign --force "${signing[@]}" "$staging_dir/Contents/MacOS/TAIOPowerHelper"
cp "$project_dir/LICENSE" "$project_dir/NOTICE" "$staging_dir/Contents/Resources/"
cp -R "$project_dir/Sources/TAIO/Localization/"*.lproj "$staging_dir/Contents/Resources/"
cp -R "$project_dir/Resources/"*.lproj "$staging_dir/Contents/Resources/"
cp "$project_dir/Resources/Info.plist" "$staging_dir/Contents/Info.plist"
cp "$project_dir/Resources/PkgInfo" "$staging_dir/Contents/PkgInfo"
# Generate the icon from the project's vector drawing on a clean checkout.
iconset="$build_dir/AppIcon.iconset"
xcrun swift -module-cache-path "$build_dir/ModuleCache" "$project_dir/Scripts/generate-app-icon.swift" "$iconset"
xcrun iconutil --convert icns --output "$staging_dir/Contents/Resources/AppIcon.icns" "$iconset"
chmod 755 "$staging_dir/Contents/MacOS/KiriTray"
extension_dir="$staging_dir/Contents/PlugIns/TAIOFinderSync.appex"
mkdir -p "$extension_dir/Contents/MacOS" "$extension_dir/Contents/Resources"
cp -R "$project_dir/Extensions/TAIOFinderSync/"*.lproj "$extension_dir/Contents/Resources/"
xcrun swiftc -O -parse-as-library -module-name TAIOFinderSync -target arm64-apple-macos15.0 \
  -module-cache-path "$build_dir/ModuleCache" \
  "$project_dir/Extensions/TAIOFinderSync/FinderSync.swift" \
  "$project_dir/Sources/TAIO/Localization.swift" \
  "$project_dir/Sources/TAIO/FinderMenuProtocol.swift" \
  "$project_dir/Sources/TAIO/MenuIcon.swift" \
  "$project_dir/Sources/TAIO/FinderContextMenu.swift" \
  -framework FinderSync -framework AppKit -Xlinker -e -Xlinker _NSExtensionMain \
  -o "$extension_dir/Contents/MacOS/TAIOFinderSync"
cp "$project_dir/Extensions/TAIOFinderSync/Info.plist" "$extension_dir/Contents/Info.plist"
codesign --force "${signing[@]}" --entitlements "$project_dir/Extensions/TAIOFinderSync/Extension.entitlements" \
  "${finder_requirement[@]}" "$extension_dir"
zsh "$project_dir/Scripts/package-workers.sh" "$staging_dir" "$staging_dir/Contents/MacOS/KiriTray" "${signing[@]}"
# Local builds retain the original TCC requirements. Distributed builds let
# codesign derive the designated requirement from the actual signature.
codesign --force "${signing[@]}" --entitlements "$entitlements" "${host_requirement[@]}" "$staging_dir"
codesign --verify --deep --strict "$staging_dir"

rm -rf "$app_dir"
mv "$staging_dir" "$app_dir"
# Atomic bundle replacement invalidates PlugInKit's old extension record.
# Register the final path; preserve the user's existing enable/disable choice.
if [[ -z "${1:-}" ]]; then
  pluginkit -a "$app_dir/Contents/PlugIns/TAIOFinderSync.appex"
fi
print "$app_dir"
