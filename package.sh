#!/bin/bash
# Build a single Installer product. Only the two component packages are installed.
set -euo pipefail
cd "$(dirname "$0")"
if [[ ${1:-} != --from-build ]]; then
    bash build.sh
    bash Driver/build.sh
fi
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
minimum=$(plutil -extract LSMinimumSystemVersion raw Info.plist)
micVersion=$(plutil -extract CFBundleShortVersionString raw Driver/Info.plist)
mkdir -p .build output
stage=$(mktemp -d "$PWD/.build/installer-$version.XXXXXX")
echo "Installer staging: $stage"
app="$stage/飞咕.app"
driver="$stage/FeiguMic.driver"
ditto "Build/$version/飞咕.app" "$app"
ditto .build/FeiguMic/FeiguMic.driver "$driver"
cmp Info.plist "$app/Contents/Info.plist"
cmp Driver/Info.plist "$driver/Contents/Info.plist"
product="output/飞咕-$version-完整安装包-AppleSilicon.pkg"
args=()
if [[ -n ${FEIGU_APP_IDENTITY:-} || -n ${FEIGU_INSTALLER_IDENTITY:-} ]]; then
    : "${FEIGU_APP_IDENTITY:?Developer ID Application required}"
    : "${FEIGU_INSTALLER_IDENTITY:?Developer ID Installer required}"
    for bundle in "$app" "$driver"; do
        codesign --force --options runtime --timestamp --sign "$FEIGU_APP_IDENTITY" "$bundle"
    done
    args=(--sign "$FEIGU_INSTALLER_IDENTITY" --timestamp)
else
    echo 'Local development build. No Developer ID installer signature or notarization.'
fi
codesign --verify --strict --deep "$app"
codesign --verify --strict "$driver"
pkgbuild --component "$app" --install-location /Applications \
    --identifier local.aivoiceremote.pkg.Feigu --version "$version" --ownership recommended "$stage/Feigu.pkg"
pkgbuild --component "$driver" --install-location /Library/Audio/Plug-Ins/HAL \
    --identifier local.aivoiceremote.pkg.FeiguMic --version "$micVersion" --ownership recommended "$stage/FeiguMic.pkg"
sed -e "s/@VERSION@/$version/g" -e "s/@MINIMUM@/$minimum/g" \
    -e "s/@MIC_VERSION@/$micVersion/g" Installer/Distribution.xml > "$stage/Distribution.xml"
productbuild --distribution "$stage/Distribution.xml" --package-path "$stage" \
    --resources Installer/Resources ${args[@]+"${args[@]}"} "$stage/Feigu-Installer.pkg"
bash Installer/verify.sh "$stage/Feigu-Installer.pkg" "$stage"
mv "$stage/Feigu-Installer.pkg" "$product"
echo "$product"
