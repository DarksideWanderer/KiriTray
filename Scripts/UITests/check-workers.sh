#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$(mktemp -d "$PWD/.build/WorkerCheck.XXXXXXXX")"
trap '[[ "$root" == "$PWD"/.build/WorkerCheck.???????? ]] && rm -rf -- "$root"' EXIT
contents="$root/WorkerCheck.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp -R Sources/TAIO/Localization/*.lproj "$contents/Resources/"
cp Resources/Info.plist "$contents/Info.plist"
plutil -replace CFBundleIdentifier -string com.darkside.TAIO.WorkerCheck "$contents/Info.plist"
grep -v '/TAIOApp.swift.o$' .build/debug/KiriTray.product/Objects.LinkFileList > "$root/objects"
xcrun swiftc -module-name WorkerCheck -parse-as-library -module-cache-path .build/ModuleCache -I .build/debug/Modules -I Sources/CArchive \
    Scripts/UITests/WorkerCheck.swift -Xlinker -filelist -Xlinker "$root/objects" -o "$contents/MacOS/KiriTray"
case "${1:-}" in
  "") zsh Scripts/package-workers.sh "$root/WorkerCheck.app" "$PWD/.build/debug/KiriTray" ;;
  --distribution)
    # Exercise the signed release services inside a disposable host. Never
    # attach the failure-injection tests to an installed application.
    services=".build/distribution/KiriTray.app/Contents/XPCServices"
    codesign --verify --deep --strict .build/distribution/KiriTray.app
    ditto "$services" "$contents/XPCServices"
    ;;
  *) print -u2 "Usage: $0 [--distribution]"; exit 2 ;;
esac
codesign --force --sign - "$contents/.."
"$contents/MacOS/KiriTray"
