#!/bin/zsh
set -euo pipefail
project_dir="${0:A:h:h}"
staging_dir="$1"
worker_executable="$2"
shift 2
signing=("$@")
if (( ! ${#signing[@]} )); then signing=(--sign -); fi

# The entry point checks the bundle type before constructing the SwiftUI app.
# Clone the executable on APFS. Each role has its own launchd lifetime.
for role in junk disk applications windows menu audio ocr; do
  service_id="com.darkside.TAIO.$role"
  bundle="$staging_dir/Contents/XPCServices/$service_id.xpc"
  mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
  cp -c "$worker_executable" "$bundle/Contents/MacOS/$role"
  cp -R "$project_dir/Sources/TAIO/Localization/"*.lproj "$bundle/Contents/Resources/"
  sed -e "s/@ROLE@/$role/g" "$project_dir/Resources/Worker.plist" > "$bundle/Contents/Info.plist"
  codesign --force "${signing[@]}" "$bundle"
done
