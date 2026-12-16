#!/bin/zsh
set -euo pipefail

cd "${0:A:h:h}"
fail() { print -u2 -- "$*"; exit 1; }
plist() { /usr/bin/plutil -extract "$2" raw "$1/Contents/Info.plist"; }
mode="${1:-}"
version="${2:-}"
version_pattern='^[0-9]+\.[0-9]+\.[0-9]+(-[a-zA-Z0-9]+(\.[a-zA-Z0-9]+)*)?$'
[[ $# -eq 2 && "$version" =~ $version_pattern ]] ||
  fail "Usage: Scripts/package-release.sh --ad-hoc|--notarize 0.1.0-beta.1"
[[ "${version%%-*}" == "$(/usr/bin/plutil -extract CFBundleShortVersionString raw Resources/Info.plist)" ]] ||
  fail "Version does not match Resources/Info.plist"
[[ "$(uname -m)" == arm64 ]] || fail "Build on an Apple Silicon Mac."

name="KiriTray-$version-macOS-arm64"
case "$mode" in
  --ad-hoc)
    unset KIRITRAY_SIGNING_IDENTITY
    name+="-unnotarized"
    ;;
  --notarize)
    : "${KIRITRAY_SIGNING_IDENTITY:?Set the SHA-1 of a Developer ID Application identity}"
    : "${KIRITRAY_NOTARY_PROFILE:?Set the name of a notarytool Keychain profile}"
    /usr/bin/security find-identity -v -p codesigning |
      awk -v cert="$KIRITRAY_SIGNING_IDENTITY" '$2 == cert && /"Developer ID Application:/ { found=1 } END { exit !found }' ||
      fail "Valid Developer ID Application identity unavailable."
    ;;
  *) fail "Choose --ad-hoc or --notarize explicitly." ;;
esac

dest="$PWD/dist/releases/$name"
[[ ! -e "$dest" ]] || fail "A release already exists at $dest"
mkdir -p "$PWD/dist/releases"
work="$(mktemp -d "$PWD/dist/releases/.package.XXXXXXXX")"
mount_dir="$work/check"
mounted=0
cleanup() {
  if (( mounted )); then
    /usr/bin/hdiutil detach "$mount_dir" || return 1
  fi
  [[ "$work" == "$PWD"/dist/releases/.package.???????? ]] && rm -rf -- "$work"
}
trap cleanup EXIT
mkdir "$work/volume" "$work/output" "$mount_dir"

TAIO_BUILD_CONFIGURATION=release Scripts/build-app.sh --distribution
app="$work/volume/KiriTray.app"
/usr/bin/ditto --norsrc --noextattr --noacl .build/distribution/KiriTray.app "$app"
ln -s /Applications "$work/volume/Applications"
extension="$app/Contents/PlugIns/TAIOFinderSync.appex"
workers=("$app"/Contents/XPCServices/*.xpc(N))
(( ${#workers} == 7 )) || fail "Expected seven XPC services."
[[ "$(plist "$app" CFBundleShortVersionString)" == "${version%%-*}" &&
   "$(plist "$extension" CFBundleShortVersionString)" == "${version%%-*}" ]] ||
  fail "Unexpected application or extension version."
build="$(plist "$app" CFBundleVersion)"
for bundle in "$app" "$extension" "${workers[@]}"; do
  [[ "$(plist "$bundle" CFBundleVersion)" == "$build" ]] || fail "Build mismatch in $bundle"
done
for exe in "$app"/Contents/MacOS/* "$extension"/Contents/MacOS/* "$app"/Contents/XPCServices/*.xpc/Contents/MacOS/*; do
  [[ "$(lipo -archs "$exe")" == arm64 ]] || fail "Wrong architecture in $exe"
  signature="$(codesign -dv --verbose=4 "$exe" 2>&1)"
  [[ "$signature" == *runtime* ]] || fail "Missing Hardened Runtime on $exe"
  if [[ "$mode" == --notarize ]]; then
    [[ "$signature" == *"Authority=Developer ID Application:"* && "$signature" == *"Timestamp="* ]] ||
      fail "Missing Developer ID signature or secure timestamp on $exe"
  else
    [[ "$signature" == *"Signature=adhoc"* ]] || fail "Unexpected identity on $exe"
  fi
  if LC_ALL=C grep -aEq '/Users/[^/]+/|/private/var/folders/|/\.build/[^/]+/release/' "$exe"; then
    fail "Build path found in $exe"
  fi
done
codesign --verify --deep --strict --verbose=2 "$app"

dmg="$work/output/$name.dmg"
hdiutil create -quiet -volname KiriTray -fs HFS+ -format UDZO -imagekey zlib-level=9 \
  -srcfolder "$work/volume" "$dmg"
if [[ "$mode" == --notarize ]]; then
  codesign --sign "$KIRITRAY_SIGNING_IDENTITY" --timestamp --identifier com.darkside.TAIO.dmg "$dmg"
  xcrun notarytool submit "$dmg" --keychain-profile "$KIRITRAY_NOTARY_PROFILE" \
    --wait --output-format plist > "$work/notarization.plist" ||
    { cat "$work/notarization.plist" >&2; fail "Notarization submission failed."; }
  plutil -p "$work/notarization.plist"
  [[ "$(plutil -extract status raw "$work/notarization.plist")" == Accepted ]] ||
    fail "Apple did not accept this build. Inspect the submission with notarytool log."
  xcrun stapler staple "$dmg"
  xcrun stapler validate "$dmg"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
fi
hdiutil verify -quiet "$dmg"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mount_dir" "$dmg" > /dev/null
mounted=1
[[ "$(readlink "$mount_dir/Applications")" == /Applications ]] || fail "Applications link is missing."
codesign --verify --deep --strict "$mount_dir/KiriTray.app"
diff -qr "$app" "$mount_dir/KiriTray.app"
hdiutil detach -quiet "$mount_dir"
mounted=0
(
  cd "$work/output"
  shasum -a 256 "$name.dmg" > "$name.dmg.sha256"
  shasum -a 256 -c "$name.dmg.sha256"
)
mv "$work/output" "$dest"
print "Verified $dest/$name.dmg (build $build)"
