#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=.build/FeiguMic
bundle="$out/FeiguMic.driver"
mkdir -p "$bundle/Contents/MacOS" output
plutil -lint Driver/Info.plist
cp Driver/Info.plist "$bundle/Contents/"
clang++ -target arm64-apple-macosx13.0 -O2 -std=c++17 -fblocks -fvisibility=hidden \
    -Wall -Wextra -Werror -bundle Driver/FeiguMic.cpp -framework CoreFoundation -framework CoreAudio \
    -o "$bundle/Contents/MacOS/FeiguMic"
codesign --force --sign "${FEIGU_DRIVER_IDENTITY:--}" --timestamp=none "$bundle"
codesign --verify --strict --verbose=2 "$bundle"
if [[ "${1:-}" == "--package" ]]; then
    # A component package with a single fixed location. No installer scripts
    # or service restarts. Keep the input unavailable until a user arms it.
    pkgbuild --component "$bundle" --install-location /Library/Audio/Plug-Ins/HAL \
        --identifier local.aivoiceremote.pkg.FeiguMic --version 1.0.0 --ownership recommended \
        output/FeiguMic-1.0.0-arm64.pkg
    pkgutil --payload-files output/FeiguMic-1.0.0-arm64.pkg
fi
