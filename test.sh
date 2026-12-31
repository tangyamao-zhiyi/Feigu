#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
swiftc -O -module-cache-path "$PWD/.build/cache" Sources/ATVV/*.swift Sources/Core/*.swift Sources/App/CenterKeyHID.swift Tests/BlackKeyTests.swift Tests/RecordingTests.swift Tests/main.swift -o .build/check
.build/check "$@"
swiftc -parse-as-library -module-cache-path "$PWD/.build/cache" Sources/App/QuickScreenshot.swift Tests/Screenshot/main.swift -o .build/check-screenshot
.build/check-screenshot
swiftc -module-cache-path "$PWD/.build/cache" Sources/ATVV/*.swift Sources/Core/*.swift Sources/App/{ChatDelivery,RingWindow,RemoteWindowActions}.swift Tests/Delivery/SimulatedUI.swift -o .build/check-delivery
.build/check-delivery --setup
.build/check-delivery --messenger
.build/check-delivery --followup
.build/check-delivery --editing
.build/check-delivery --ring-window
.build/check-delivery --slideshow
.build/check-delivery --bottom
.build/check-delivery
.build/check-delivery --gpt-empty
.build/check-delivery --gpt-empty control
.build/check-delivery --gpt-tab
.build/check-delivery --chrome-draft
.build/check-delivery --busy-draft

bash Tests/Daily/run.sh

bash Tests/SkyMic/run.sh

swiftc -module-cache-path "$PWD/.build/cache" Sources/Core/FeiguLanguage.swift Tests/InterfaceLanguage/main.swift -o .build/check-language
.build/check-language -FeiguInterfaceLanguage zh
.build/check-language -FeiguInterfaceLanguage en
