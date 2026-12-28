#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
bundle="Build/$version/$(plutil -extract CFBundleName raw Info.plist).app"
contents="$bundle/Contents"
if [[ ! -f Resources/AppIcon.icns || Resources/FlyingMascot.png -nt Resources/AppIcon.icns || make-icon.sh -nt Resources/AppIcon.icns ]]; then
    bash make-icon.sh
fi
mkdir -p "$contents/MacOS" "$contents/Resources/Licenses" .build/cache
swiftc -target arm64-apple-macosx13.0 -swift-version 5 -O -module-cache-path "$PWD/.build/cache" Sources/ATVV/*.swift Sources/Core/*.swift Sources/App/*.swift -o "$contents/MacOS/AIVoiceRemote"
cp Info.plist "$contents/"
cp Resources/AppIcon.icns "$contents/Resources/"
cp -R Resources/*.lproj "$contents/Resources/"
cp Licenses/* "$contents/Resources/Licenses/"
plutil -lint "$contents/Info.plist"
codesign --force --sign - --timestamp=none "$bundle"
codesign --verify --strict --verbose=2 "$bundle"
file "$contents/MacOS/AIVoiceRemote"
