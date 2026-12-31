#!/bin/bash
# Exercise the app controller and BLE queue together. Replace hardware, panels
# and workspace endpoints only. No real windows, keyboard or Bluetooth device.
set -euo pipefail
cd "$(dirname "$0")/../.."
d=.build/daily
mkdir -p "$d"
cat Sources/App/BluetoothManager.swift Tests/Daily/Transport.swift > "$d/TransportFixture.swift"
sed -n '1,3p; /final class VoiceSender: ObservableObject/,/^}/p' Sources/App/VoiceSender.swift |
    sed -e 's/^final class VoiceSender:/@MainActor final class VoiceSender:/' \
        -e 's/try await LocalSpeech.transcribe(audio)/MessengerFixture.dictation/' > "$d/Sender.swift"
sed '/^struct Envelope: View/,$d' Sources/App/CaptureApp.swift > "$d/Model.swift"
swiftc -D DAILY_SIMULATION -module-cache-path "$PWD/.build/cache" Sources/ATVV/*.swift Sources/Core/*.swift Sources/App/{ChatDelivery,WeChatPreview,SkyAudioDevice,RemoteWindowActions}.swift Tests/Delivery/SimulatedUI.swift \
    "$d"/{TransportFixture,Sender,Model}.swift Tests/Daily/Simulation.swift -o "$d/simulation"
"$d/simulation" --folder
"$d/simulation" --switch-mac
"$d/simulation"
"$d/simulation" --chat-voice
"$d/simulation" --ring-only
"$d/simulation" --sky-rounds
"$d/simulation" --sky-only --sky-silence
