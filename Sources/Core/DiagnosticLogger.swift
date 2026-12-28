import Foundation

func uptime() -> Double { ProcessInfo.processInfo.systemUptime }

// Confined to the BLE queue. Only fixed event names, codes and numeric metadata.
final class DiagnosticLogger {
    struct Entry {
        let time: Double
        let event: String
        let stream: UInt8
        let detail: String
    }
    private var ring = [Entry]()
    private let capacity: Int
    private var head = 0
    private(set) var dropped = 0
    private let origin: Double
    init(capacity: Int = 90000) {
        precondition(capacity > 0)
        self.origin = Date().timeIntervalSince1970 - uptime()
        self.capacity = capacity
    }
    var entries: [Entry] {
        if head == 0 { return ring }
        return Array(ring[head...]) + ring[..<head]
    }
    func record(_ t: Double, _ event: String, _ sid: UInt8 = 0, _ detail: String = "") {
        let item = Entry(time:t, event:event, stream:sid, detail:detail)
        if ring.count < capacity { ring.append(item) }
        else {
            ring[head] = item
            head = (head+1) % capacity
            dropped += 1
        }
    }
    private func line(_ e: Entry) -> String {
        "\(Int64((origin+e.time)*1e6)),\(Int64(e.time*1e6)),\(e.stream),\(e.event),\(e.detail)\n"
    }
    static let header = "unix_us,monotonic_us,stream,event,metadata\n"
    func csv() -> String {
        Self.header + entries.map(line).joined() + ",,0,export,overwritten=\(dropped)\n"
    }
    // Freeze a value snapshot before moving formatting and disk I/O off the BLE queue.
    func snapshot() -> DiagnosticLogger {
        let copy = DiagnosticLogger(capacity:capacity, timeBase:origin)
        copy.ring = ring
        copy.head = head
        copy.dropped = dropped
        return copy
    }
    private init(capacity:Int, timeBase:Double) {
        self.capacity = capacity
        self.origin = timeBase
    }
}
