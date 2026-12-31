#!/bin/bash
# Run separately from headless checks with an active Mac audio output and pasteboard service.
set -euo pipefail
cd "$(dirname "$0")/../.."
d=.build/saved-playback
mkdir -p "$d"
sed '/^@main$/,$d' Sources/App/CaptureApp.swift > "$d/CaptureApp.swift"
swiftc -module-cache-path "$PWD/.build/cache" Sources/ATVV/*.swift Sources/Core/*.swift \
    Sources/App/{ChatDelivery,WeChatPreview,CenterKeyHID,BluetoothManager,QuickScreenshot,RemoteAppControls,RingWindow,RemoteWindowActions,SkyAudioDevice,VoiceSender,SetupGuide}.swift \
    "$d/CaptureApp.swift" Tests/Playback/Saved.swift -o "$d/check"
if [[ "${1:-}" != "--build-only" ]]; then "$d/check"; fi
