#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p .build/cache
bash Driver/build.sh
clang++ -std=c++17 -Wall -Wextra -Werror Tests/SkyMic/DriverTests.cpp -framework CoreFoundation -framework CoreAudio -o .build/check-mic-driver
.build/check-mic-driver .build/FeiguMic/FeiguMic.driver/Contents/MacOS/FeiguMic
for name in RouteTests Probe; do
    swiftc -D DAILY_SIMULATION -module-cache-path "$PWD/.build/cache" Sources/App/SkyAudioDevice.swift "Tests/SkyMic/$name.swift" -o ".build/mic-$name"
done
.build/mic-RouteTests
# --check-default is intentionally NOT run by the offline suite.
