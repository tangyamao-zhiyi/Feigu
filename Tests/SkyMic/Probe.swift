import Foundation
import CoreAudio
import AVFoundation

// Opt-in system check. Never open an input stream, send audio, click the mic,
// or modify the default output. Offline tests use a separate fixture below.
@main struct SilenceProbe {
    static func main() async {
        guard #available(macOS 14.2,*), CommandLine.arguments.dropFirst()==["--check-default"] else { exit(2) }
        let hal=CoreSkyHAL()
        let previous=hal.current
        let out=CoreSkyHAL.scalar(CoreSkyHAL.system,kAudioHardwarePropertyDefaultOutputDevice)
        let bridge=SkyAudioDevice(hal)
        var ok=false
        print("installed=",hal.installed,"already published=",hal.find(SkyAudioDevice.uid) != nil)
        guard previous != nil, hal.find(SkyAudioDevice.uid)==nil else { exit(2) }
        do {
            try await bridge.start()
            for _ in 0..<10 {
                if AVCaptureDevice.default(for:.audio)?.uniqueID==SkyAudioDevice.uid {break}
                try await Task.sleep(nanoseconds:90_000_000)
            }
            let av=AVCaptureDevice.default(for:.audio)?.uniqueID==SkyAudioDevice.uid
            let allowed=hal.selectable(bridge.device)
            ok=allowed && av && bridge.valid
            print("eligible=",allowed,"CoreAudio default=",bridge.valid,"AV default=",av)
        } catch { print("default-input probe failed:",error) }
        let closed=bridge.close()
        for _ in 0..<40 {
            if hal.current==previous && hal.find(SkyAudioDevice.uid)==nil { break }
            try? await Task.sleep(nanoseconds:100_000_000)
        }
        let removed=hal.find(SkyAudioDevice.uid)==nil
        let unchanged=out==CoreSkyHAL.scalar(CoreSkyHAL.system,kAudioHardwarePropertyDefaultOutputDevice)
        print("restored=",hal.current==previous,"removed=",removed,"same output=",unchanged)
        if !(ok && closed && removed && unchanged && hal.current==previous) { exit(1) }
    }
}
