import Foundation

// One instance per explicit Skydive session. The BLE producer and packet
// writer share a short queue. A stalled UI loses its authorization.
final class SkyStream {
    enum Event { case began, held, ended }
    let silent:Bool
    init(silent:Bool) { self.silent = silent }
    private let lock = NSLock()
    private var samples = [Float](repeating:0,count:1600) // at most 100 ms, mono 16 kHz
    private var head = 0, count = 0
    private var press:Double?
    private var rate = 0
    private var validUntil = 0.0, lastFrame = 0.0
    private var revoked = false
    private var renderedPress:Double?
    private var relayPID:pid_t?
    private var processor:RecordingVoiceProcessor?
    private func clear() {
        head = 0
        count = 0
        validUntil = 0
        relayPID = nil
        lastFrame = 0
        for i in samples.indices { samples[i] = 0 }
    }
    func begin(_ start:Double,rate:Int) {
        lock.lock(); defer { lock.unlock() }
        clear()
        renderedPress = nil
        guard !revoked else { return }
        self.rate = rate
        press = start
        processor = [8000,16000].contains(rate) ? RecordingVoiceProcessor(rate:rate) : nil
    }
    func matches(_ start:Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return press == start && !revoked && processor != nil
    }
    func renderedAudio(for start:Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return !revoked && !silent && renderedPress == start
    }
    @discardableResult func allow(_ start:Double,relay:pid_t? = nil,now:Double = uptime()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard press == start, !revoked, processor != nil else { return false }
        if now >= validUntil || relay != relayPID { clear() }
        relayPID = relay
        validUntil = now + 0.30
        return true
    }
    // Drop the current lease and buffered samples while keeping this one
    // physical press eligible for a fresh, independently verified reader.
    func pause(_ start:Double) {
        lock.lock(); defer { lock.unlock() }
        guard press == start, !revoked else { return }
        clear()
    }
    func end() {
        lock.lock(); defer { lock.unlock() }
        clear()
        press = nil
        processor = nil
    }
    func revoke() {
        lock.lock(); defer { lock.unlock() }
        revoked = true
        clear()
        press = nil
        processor = nil
    }
    func receive(_ frame:[Int16],now:Double = uptime()) {
        lock.lock(); defer { lock.unlock() }
        guard !silent, !revoked, press != nil, now < validUntil,
              let clean = processor?.process(frame) else { return }
        if now - lastFrame > 0.15 { head = 0; count = 0 }
        lastFrame = now
        for value in clean {
            for _ in 0..<(rate == 8000 ? 2 : 1) {
                if count == samples.count { head = (head + 1) % samples.count; count -= 1 }
                samples[(head + count) % samples.count] = Float(value)/32768
                count += 1
            }
        }
    }
    func canTransfer(_ start:Double,now:Double = uptime()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return !silent && !revoked && press == start && now < validUntil && now-lastFrame < 0.15
    }
    // Compare the reader to the current lease under the same lock as release.
    func permitsPacket(_ start:Double,_ accepts:(pid_t?)->Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now=uptime()
        return !silent && !revoked && press == start && now < validUntil && now-lastFrame < 0.15 && accepts(relayPID)
    }
    func takePacket(now:Double = uptime()) -> (Double,[Float])? {
        lock.lock(); defer { lock.unlock() }
        guard let press, !silent, !revoked, now < validUntil, now-lastFrame < 0.15, count>0 else { return nil }
        let n=min(count,640)
        var pcm=[Float](repeating:0,count:n)
        for i in 0..<n {
            pcm[i]=samples[head]
            samples[head]=0
            head=(head+1)%samples.count
        }
        count-=n
        return (press,pcm)
    }
    func didTransfer(_ start:Double) {
        lock.lock(); defer { lock.unlock() }
        if !revoked && !silent && press == start { renderedPress=start }
    }
}
