import Foundation

/// Single BLE queue. Only short peak history is retained by default.
/// A user-armed microphone check lives in memory for just one press.
final class AudioBufferManager {
    private(set) var levels = [Float]()
    enum PreviewState { case off, armed, capturing, playable }
    private(set) var state: PreviewState = .off
    var enabled: Bool { state == .armed || state == .capturing }
    private(set) var truncated = false
    private var rate = 0
    private var pcm = [Int16]()
    var duration: Double { rate == 0 ? 0 : Double(pcm.count) / Double(rate) }
    func setPreview(_ value: Bool) {
        state = value ? .armed : .off
        pcm = []
        truncated = false
        levels = []
    }
    func begin(rate: Int) {
        self.rate = rate
        levels = []
        pcm = []
        truncated = false
        state = state == .armed ? .capturing : .off
        if state == .capturing { pcm.reserveCapacity(rate * 90) }
    }
    func receive(_ samples: [Int16]) {
        let peak = samples.reduce(0) { max($0, abs(Int($1))) }
        levels.append(sqrt(Float(peak)/32768))
        if levels.count > 120 { levels.removeFirst(levels.count-120) }
        guard state == .capturing else { return }
        let room = max(rate * 90 - pcm.count,0)
        if room < samples.count { truncated = true }
        pcm.append(contentsOf:samples.prefix(room))
    }
    func finish() {
        state = state == .capturing && !pcm.isEmpty ? .playable : .off
    }
    var clip: PreviewClip? {
        guard state == .playable, !pcm.isEmpty, rate > 0 else { return nil }
        return PreviewClip(rate:rate, samples:pcm)
    }
    func waveData() -> Data? { clip?.waveData(reduceNoise:false) }
}

enum ListeningMode:String,CaseIterable { case original = "原声", gentle = "轻度", strong = "降噪" }

struct PreviewClip {
    let rate: Int
    let samples: [Int16]
    func waveData(reduceNoise: Bool) -> Data {
        waveData(mode:reduceNoise ? .strong : .original)
    }
    func waveData(mode:ListeningMode) -> Data {
        let pcm: [Int16]
        switch mode {
        case .original: pcm = samples
        case .strong: pcm = SpeechFilter.process(samples,rate:rate)
        case .gentle:
            let clean = SpeechFilter.process(samples,rate:rate)
            pcm = zip(samples,clean).map { Int16((Int($0.0)+Int($0.1))/2) }
        }
        var blob = Self.header(rate:rate,byteCount:pcm.count * 2)
        pcm.withUnsafeBytes { blob.append(contentsOf:$0) } // Apple Silicon is little-endian.
        return blob
    }
    static func header(rate:Int,byteCount:Int) -> Data {
        var blob = Data()
        func append<T:FixedWidthInteger>(_ x:T) {
            var value = x.littleEndian
            withUnsafeBytes(of:&value) { blob.append(contentsOf:$0) }
        }
        let size = UInt32(byteCount)
        blob.append(contentsOf:"RIFF".utf8)
        append(size + 36)
        blob.append(contentsOf:"WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(rate))
        append(UInt32(rate * 2))
        append(UInt16(2))
        append(UInt16(16))
        blob.append(contentsOf:"data".utf8)
        append(size)
        return blob
    }
}
