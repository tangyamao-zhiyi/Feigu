import Foundation
import AVFoundation

// Validate in-memory WAV decoding without playing audio or opening an input device.
for seconds in [10.656,90] {
    let rate = 16000
    let count = Int((seconds * Double(rate)).rounded())
    let audio = (0..<count).map { Int16(8000 * sin(2 * Double.pi * 440 * Double($0) / Double(rate))) }
    let snapshot = PreviewClip(rate:rate,samples:audio)
    for filter in [false,true] {
        let start = ProcessInfo.processInfo.systemUptime
        let bytes = snapshot.waveData(reduceNoise:filter)
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let player = try AVAudioPlayer(data:bytes)
        precondition(player.numberOfChannels == 1 && player.format.sampleRate == 16000)
        precondition(abs(player.duration-seconds) < 0.0001)
        print("PASS AVAudioPlayer 16k mono duration=\(player.duration) filter=\(filter) processing_ms=\(Int(elapsed*1000))")
    }
}
