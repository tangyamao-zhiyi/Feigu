import Darwin
import Foundation

/// The destination is a preference, independent of which recorder is active.
/// Do not redirect recordings when a chosen volume is missing.
struct RecordingLocation {
    private let defaults:UserDefaults
    private let suggested:URL?
    private let key = "recordingFolderPath"

    init(defaults:UserDefaults = .standard, suggested:URL? = FileManager.default
        .urls(for:.musicDirectory,in:.userDomainMask).first?.appendingPathComponent("遥控器录音",isDirectory:true)) {
        self.defaults = defaults
        self.suggested = suggested
    }

    var folder:URL? {
        if let path = defaults.string(forKey:key), path.hasPrefix("/") {
            return URL(fileURLWithPath:path,isDirectory:true)
        }
        guard let suggested, Self.isDirectory(suggested) else { return nil }
        return suggested
    }

    static func isDirectory(_ url:URL) -> Bool {
        var directory:ObjCBool = false
        return url.isFileURL && FileManager.default.fileExists(atPath:url.path,isDirectory:&directory) && directory.boolValue
    }
    static func canSave(to url:URL) -> Bool {
        isDirectory(url) && FileManager.default.isWritableFile(atPath:url.path)
    }
    func select(_ url:URL) -> Bool {
        guard Self.canSave(to:url) else { return false }
        defaults.set(url.path,forKey:key)
        return true
    }
}

/// Only a completed recording can be offered for playback or file copy.
enum RecordingResult:Equatable {
    case saved(URL,interrupted:Bool)
    case failed(String)

    var file:URL? {
        if case let .saved(url,_) = self { return url }
        return nil
    }
    var message:String {
        switch self {
        case let .saved(url,interrupted):
            return (interrupted ? "已保存中断前的录音" : "已保存") + " · " + url.lastPathComponent
        case .failed(let reason): return reason
        }
    }

    static func isAvailable(_ url:URL) -> Bool {
        guard url.isFileURL, url.pathExtension.lowercased()=="wav",
              let attrs=try? FileManager.default.attributesOfItem(atPath:url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let size=attrs[.size] as? NSNumber, size.int64Value>44 else { return false }
        return FileManager.default.isReadableFile(atPath:url.path)
    }
}

/// Streaming WAV only. Keep dictation, preview and raw BLE metrics unaltered.
struct RecordingVoiceProcessor {
    private struct Butterworth {
        let b:Double, a1:Double, a2:Double
        var y1 = 0.0, y2 = 0.0
        init(rate:Int, cutoff:Double, high:Bool) {
            let k = tan(.pi * cutoff / Double(rate))
            let norm = 1 / (1 + sqrt(2.0)*k + k*k)
            b = (high ? 1 : k*k) * norm
            a1 = 2 * (k*k - 1) * norm
            a2 = (1 - sqrt(2.0)*k + k*k) * norm
        }
        mutating func apply(_ numerator:Double) -> Double {
            let y = b*numerator - a1*y1 - a2*y2
            y2 = y1
            y1 = y
            return y
        }
    }
    private var hp:Butterworth, lp:Butterworth
    private var previous:Double?, reset = false
    private var delta1 = 0.0, x1 = 0.0, x2 = 0.0
    private var slope = 0.0, power = 0.0, gain = 1.0, nearPower = 0.0
    private let fast:Double, slow:Double, level:Double, near:Double, opening:Double
    init(rate:Int) {
        hp = Butterworth(rate:rate,cutoff:85,high:true)
        lp = Butterworth(rate:rate,cutoff:min(5600,Double(rate)*0.42),high:false)
        fast = 1 - exp(-1 / (0.004 * Double(rate)))
        slow = 1 - exp(-1 / (0.055 * Double(rate)))
        level = 1 - exp(-1 / (0.024 * Double(rate)))
        near = 1 - exp(-1 / (0.007 * Double(rate)))
        opening = 1 - exp(-1 / (0.018 * Double(rate)))
    }
    mutating func markSync() { reset = true }
    mutating func process(_ samples:[Int16]) -> [Int16] {
        var result = [Int16]()
        result.reserveCapacity(samples.count)
        for sample in samples {
            let raw = Double(sample)
            var delta = raw - (previous ?? raw)
            previous = raw
            // Only a decoder sync or a reopened mic may remove one outlier
            // step. The high-pass numerator uses two successive differences.
            if reset && abs(delta) > max(100,6*slope) { delta = 0 }
            reset = false
            slope += fast * (abs(delta) - slope)
            let high = hp.apply(delta - delta1)
            delta1 = delta
            let x = lp.apply(high + 2*x1 + x2)
            x2 = x1
            x1 = high
            power += level * (x*x - power)
            nearPower += near * (x*x - nearPower)
            let nearRMS = sqrt(max(0,nearPower))
            // Ease in above the noise floor and follow loud onsets more
            // quickly than the decay between syllables.
            let focus = min(1,max(0,(nearRMS - 38) / 42))
            let presence = focus * focus * (3 - 2*focus)
            let rms = max(nearRMS, sqrt(max(0,power)))
            let compressed = min(13.0, 2850 / max(1,rms))
            let target = 1 + presence * (compressed - 1)
            gain += (target < gain ? fast : gain < 2 ? opening : slow) * (target - gain)
            let y = x*gain
            let amplitude = abs(y)
            let limited = amplitude <= 16000 ? amplitude : 16000 + 13900*tanh((amplitude - 16000)/13900)
            result.append(Int16((y < 0 ? -limited : limited).rounded()))
        }
        return result
    }
}

/// A single user-initiated take, written in bounded blocks. No retained audio
/// between takes. A file is created only at the first non-empty PCM block.
final class WaveTake {
    enum Failure:Error { case create, size, closed }
    let url:URL
    let rate:Int
    private var file:FileHandle?
    private var bytes = 0
    private var closed = false
    init(folder:URL, rate:Int, date:Date = Date()) {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier:"en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        url = folder.appendingPathComponent("录音-\(stamp.string(from:date))-\(UUID().uuidString.prefix(8)).wav")
        self.rate = rate
    }
    func append(_ samples:[Int16]) throws {
        guard !closed else { throw Failure.closed }
        guard !samples.isEmpty else { return }
        guard bytes + samples.count*2 <= Int(UInt32.max)-36 else { throw Failure.size }
        if file == nil {
            let fd = url.withUnsafeFileSystemRepresentation { p in
                p.map { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600) } ?? -1
            }
            guard fd >= 0 else { throw Failure.create }
            let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
            file = handle
            try handle.write(contentsOf:PreviewClip.header(rate:rate,byteCount:0))
        }
        let block = samples.withUnsafeBytes { Data($0) }
        try file?.write(contentsOf:block)
        bytes += block.count
    }
    func finish() throws -> URL? {
        guard !closed else { return nil }
        closed = true
        guard let handle = file else { return nil }
        file = nil
        defer { try? handle.close() }
        try handle.truncate(atOffset:UInt64(44 + bytes))
        try handle.seek(toOffset:0)
        try handle.write(contentsOf:PreviewClip.header(rate:rate,byteCount:bytes))
        try handle.synchronize()
        return bytes == 0 ? nil : url
    }
}

/// Used on the capture queue. The audio writer uses its own serial queue,
/// so starting a second take never waits for the first file's fsync.
final class LocalRecorder {
    let folder:URL
    private let io:DispatchQueue
    private let hostOnly:Bool
    private var take:WaveTake?
    private var prefix = [Int16]()
    private var waitingForHold = false
    private let notify:(URL,RecordingResult)->Void
    private var failed = false // accessed only on io
    private var processor:RecordingVoiceProcessor? // accessed only on io
    var onFailure:((WaveTake) -> Void)?
    func owns(_ file:WaveTake) -> Bool { take === file }
    init(folder:URL,io:DispatchQueue,hostOnly:Bool = false,notify:@escaping(URL,RecordingResult)->Void) {
        self.folder = folder
        self.io = io
        self.hostOnly = hostOnly
        self.notify = notify
    }
    func start(rate:Int,hostStream:Bool) {
        guard take == nil, hostStream == hostOnly, [8000,16000].contains(rate) else { return }
        waitingForHold = !hostOnly // white already satisfied its two-second hold
        prefix.removeAll(keepingCapacity:true)
        take = WaveTake(folder:folder,rate:rate)
        io.async {
            self.failed = false
            self.processor = RecordingVoiceProcessor(rate:rate)
        }
    }
    func markSync() {
        guard take != nil, hostOnly else { return }
        io.async { self.processor?.markSync() }
    }
    var active:Bool { take != nil }
    var activeURL:URL? { take?.url }
    func receive(_ samples:[Int16]) {
        guard let take, !samples.isEmpty else { return }
        let block:[Int16]
        if waitingForHold {
            prefix.append(contentsOf:samples)
            guard Double(prefix.count) >= BlackKeyGesture.holdSeconds * Double(take.rate) else { return }
            waitingForHold = false
            block = prefix
            prefix = []
        } else {
            block = samples
        }
        io.async {
            guard !self.failed else { return }
            do { try take.append(self.processor?.process(block) ?? block) }
            catch {
                self.failed = true
                self.notify(take.url,.failed("录音写入失败，请检查目录和剩余空间。"))
                self.onFailure?(take)
            }
        }
    }
    func end(_ reason:String) {
        guard let take else { return }
        self.take = nil
        let short = !prefix.isEmpty
        prefix = []
        io.async {
            self.processor = nil
            do {
                let url = try take.finish()
                guard !self.failed else { return }
                guard let url else {
                    self.notify(take.url,.failed(short ? "按键时间太短，未生成录音。" : "未收到声音，未生成录音。"))
                    return
                }
                self.notify(take.url,.saved(url,interrupted:reason != "release"))
            } catch { self.notify(take.url,.failed("录音未能完整保存，请检查目录和剩余空间。")) }
        }
    }
}
