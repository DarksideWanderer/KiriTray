#!/bin/zsh
set -euo pipefail
project_dir="${0:A:h:h}"
fixture_dir="$project_dir/.build/ScrollFixture.app"
mkdir -p "$fixture_dir/Contents/MacOS"
xcrun swiftc -O -module-cache-path "$project_dir/.build/ModuleCache" \
  "$project_dir/Scripts/UITests/ScrollCaptureFixture.swift" -framework AppKit \
  -o "$fixture_dir/Contents/MacOS/ScrollFixture"
cat > "$fixture_dir/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.darkside.TAIO.ScrollFixture</string>
<key>CFBundleName</key><string>TAIO Scroll Fixture</string>
<key>CFBundleExecutable</key><string>ScrollFixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$fixture_dir"
print "$fixture_dir"
