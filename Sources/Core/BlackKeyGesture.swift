import Foundation

/// Source is fixed when the transport accepts START. No timed double-tap routing.
struct BlackKeyGesture {
    enum Route: String { case current, skydive }
    enum End: Equatable { case tap, cancelled, held(Route) }
    static let holdSeconds = 0.35
    private var route:Route?
    private var holding = false
    mutating func reset() { self = Self() }
    mutating func start(_ m:Metrics, preview:Bool, center:Bool = false) -> Route? {
        reset()
        guard !preview else { return nil }
        route = center ? .skydive : .current
        return route
    }
    mutating func progress(_ m:Metrics) -> Route? {
        guard let route, !holding, m.pcm >= Self.holdSeconds else { return nil }
        holding = true
        return route
    }
    mutating func finish(_ reason:String, metrics m:Metrics) -> End {
        defer { reset() }
        guard let route, reason == "release", let stop = m.stop, stop >= m.start else { return .cancelled }
        if holding { return .held(route) }
        if route == .skydive { return .tap } // Focus only; never confirms a draft.
        guard m.frames == m.notifications, m.pcm < Self.holdSeconds,
              m.span < Self.holdSeconds, m.gap < 0.12 else { return .cancelled }
        let elapsed = stop - m.start
        // A rapid click sometimes has no PCM at all. Require the actual
        // remote's button-release STOP in the measured time window.
        if m.frames == 0 {
            guard m.first == nil, m.last == nil, m.samples == 0 else { return .cancelled }
            return (0.04...0.35).contains(elapsed) || (1.24...1.42).contains(elapsed) ? .tap : .cancelled
        }
        guard let first = m.first, let last = m.last, first >= m.start, last >= first, stop >= last,
              m.samples > 0, abs(m.span - m.pcm) < 0.10 else { return .cancelled }
        let immediate = (0.04...0.50).contains(elapsed)
        let delayed = last - m.start <= 0.75 && (0.75...1.15).contains(stop - last)
        return immediate || delayed ? .tap : .cancelled
    }
}

// A0 report 1 has two key slots. The report ID alone is never Power.
enum BottomKey:UInt8 {
    case power=0x01, source=0x11
    var minimum:Double { self == .power ? 3 : 1 }
    var label:String { self == .power ? "电源键" : "信号源键" }
    static func switchesApp(down:Double, up:Double) -> Bool {
        down.isFinite && up.isFinite && up >= down+0.025 && up <= down+0.45
    }
    func accepts(down:Double, up:Double) -> Bool {
        down.isFinite && up.isFinite && up >= down+minimum && up <= down+8
    }
}

/// A0 report 1 maps 0x0C/0x0D to Consumer Volume Increment/Decrement.
enum VolumeZoom:UInt8 {
    case increase = 0x0c, decrease = 0x0d
}

enum GuideButton:Int,CaseIterable {
    case black, white, ring, home, back, mute, netflix, youtube, power, source, volume
    init?(edge:CenterReport.Edge) {
        switch edge {
        case .down: self = .white
        case .ringDown: self = .ring
        case .backDown: self = .back
        case .muteDown: self = .mute
        case .bottomDown(.power): self = .power
        case .bottomDown(.source): self = .source
        case .zoom: self = .volume
        case .homeDown, .shortcut(.home), .shortcutHeld(.home): self = .home
        case .shortcut(.netflix), .netflixHeld: self = .netflix
        case .shortcut(.youtube), .shortcutHeld(.youtube): self = .youtube
        default: return nil
        }
    }
}

/// A preview never emits a remote event. Only an explicit pause stops cycling.
struct GuidePlayback {
    static let interval:Duration = .seconds(4)
    private(set) var playing = true
    private(set) var revision = 0
    private var lesson:GuideButton = .black
    private var pressed:GuideButton?
    var button:GuideButton { pressed ?? lesson }
    var live:Bool { pressed != nil }
    var needsTick:Bool { playing || live }

    mutating func select(_ key:GuideButton, physical:Bool = false) {
        if !physical || playing { lesson = key }
        pressed = physical ? key : nil
        // Repeated presses restart the full display interval.
        revision &+= 1
    }
    mutating func toggle() {
        playing.toggle()
        select(button)
    }
    mutating func move(_ step:Int) {
        let keys = GuideButton.allCases
        select(keys[(button.rawValue + step + keys.count) % keys.count])
    }
    mutating func tick() {
        pressed = nil
        if playing { move(1) }
    }
}

enum RemoteShortcut:UInt8 {
    // A0 report 1 maps array index 0x0A to Consumer AC Home (0x0223).
    case home = 0x0a, youtube = 14, netflix = 15
    var name:String {
        switch self {
        case .home: return "主页键"
        case .youtube: return "YouTube"
        case .netflix: return "Netflix"
        }
    }
}

/// Always wait for release. Leave a gap between undo and minimize so a
/// cancelled hold cannot be interpreted as an edit.
struct BackMinimizeGesture {
    static let tapDuration = 0.04...0.38
    static let minimum:Double = 1
    static let maximum:Double = 8
    enum Mode:Equatable { case off, test, live(pid_t) }
    enum Result:Equatable { case ignored, test(Double), tap(pid_t), request(pid_t) }
    private(set) var start:Double?
    private var mode = Mode.off
    mutating func cancel() { self = Self() }
    mutating func begin(_ mode:Mode, at t:Double) {
        cancel()
        guard t.isFinite, mode != .off else { return }
        self.mode = mode
        start = t
    }
    mutating func finish(_ current:Mode, at t:Double) -> Result {
        defer { cancel() }
        guard let start, t.isFinite, t >= start, mode == current else { return .ignored }
        if mode == .test { return .test(t-start) }
        guard case .live(let pid) = mode, pid > 0 else { return .ignored }
        if t >= start + Self.tapDuration.lowerBound && t <= start + Self.tapDuration.upperBound { return .tap(pid) }
        guard t >= start + Self.minimum, t <= start + Self.maximum else { return .ignored }
        return .request(pid)
    }
}

/// Only receives reports from the matched Chromecast HID device. Repeated
/// key-downs do not reopen the mic. Another key cancels rather than submits.
struct CenterReport {
    enum Edge:Equatable {
        case down, up, quickUp, muteDown, muteUp, cancel, other, shortcut(RemoteShortcut), ignoredShortcut(RemoteShortcut)
        case backDown, backUp, backCancelled
        case homeDown, netflixHeld(since:Double), shortcutHeld(RemoteShortcut)
        case bottomDown(BottomKey), bottomUp(BottomKey)
        case ringDown(RingDirection), ringUp, ringCancelled
        case zoom(VolumeZoom), zoomUp
        var isBottomRelease:Bool { if case .bottomUp = self {return true};return false }
        var isCenterUp:Bool { self == .up || self == .quickUp }
    }
    // Only two full, matching A0 array reports can qualify a very fast click.
    static let quickMinimum = 0.025
    private var arrayStart:Double?
    private var muteReport:UInt32?
    private var activeReport:UInt32?
    private var rawIDs = Set<UInt32>()
    private var elementID:UInt32?
    private var waitForArrayRelease = false
    private var backHeld = false
    private var bottomHeld:BottomKey?
    private var volumeHeld:VolumeZoom?
    private var ringHeld:RingDirection?
    private var menuKeys = Set<UInt32>()
    // Consumer Menu Up...Right are usages 0x42...0x45, not array slot
    // numbers. Decode only binary transitions when raw report 1 is absent.
    mutating func menuElement(_ value:Int,usage:UInt32,id:UInt32) -> Edge? {
        guard id == 1, !rawIDs.contains(id), (0x41...0x45).contains(usage),
              value == 0 || value == 1 else { return nil }
        if value == 0 {
            guard menuKeys.remove(usage) != nil, menuKeys.isEmpty else { return nil }
            if waitForArrayRelease { waitForArrayRelease = false;return nil }
            if usage == 0x41 { return menuPick(0,id:id) }
            guard ringHeld != nil else { return nil }
            ringHeld = nil
            return .ringUp
        }
        guard menuKeys.insert(usage).inserted else { return nil }
        if ringHeld != nil { return cancelRing() }
        if menuKeys.count > 1 || waitForArrayRelease || activeReport != nil || elementID != nil ||
            muteReport != nil || pendingShortcut != nil || bottomHeld != nil || backHeld {
            bottomHeld = nil
            elementID = nil
            activeReport = nil
            muteReport = nil
            pendingShortcut = nil
            if backHeld { return cancelBack() }
            waitForArrayRelease = true
            return .cancel
        }
        if usage == 0x41 { return menuPick(value,id:id) }
        guard let direction = RingDirection(rawValue:UInt8(usage-0x42+3)) else { return nil }
        ringHeld = direction
        return .ringDown(direction)
    }
    private var pendingShortcut:(key:RemoteShortcut, down:Double)?
    private var nextShortcut = 0.0
    private var nextHome = 0.0
    // A few HID stacks only expose the decoded Menu Pick element.
    // Never let an element release complete a raw press or vice versa.
    mutating func menuPick(_ value:Int,id:UInt32 = 2) -> Edge? {
        guard (id == 1 || id == 2), !rawIDs.contains(id), value == 0 || value == 1 else { return nil }
        if value == 1 {
            guard elementID == nil else { return nil }
            if ringHeld != nil { return cancelRing() }
            if backHeld { return cancelBack() }
            if pendingShortcut != nil || bottomHeld != nil || waitForArrayRelease || muteReport != nil {
                bottomHeld = nil
                muteReport = nil
                pendingShortcut = nil
                waitForArrayRelease = true
                return .cancel
            }
            if activeReport != nil { activeReport = nil; return .cancel }
            elementID = id
            return .down
        }
        guard elementID == id else { return nil }
        elementID = nil
        return .up
    }
    static func payload(id:UInt32, data:[UInt8]) -> ArraySlice<UInt8> {
        // The BLE consumer descriptor includes a 16-bit usage and a third
        // button byte. macOS may include the report ID in front of them.
        // 0110 declares two slots, preceded by report ID 1 on macOS.
        let sizes = id == 1 ? [2,3,9] : [3,4]
        if data.first == UInt8(truncatingIfNeeded:id), sizes.contains(data.count) { return data.dropFirst() }
        return data[...]
    }
    private mutating func cancelBack() -> Edge {
        backHeld = false
        waitForArrayRelease = true
        return .backCancelled
    }
    private mutating func cancelRing() -> Edge {
        ringHeld = nil
        waitForArrayRelease = true
        return .ringCancelled
    }
    mutating func accept(id:UInt32, data:[UInt8], at time:Double? = nil) -> Edge? {
        let array = id == 1 && data.count == 3 && data.first == 1
        // Some transports supply the ID separately. Accept a bare two-slot
        // direction, but never reinterpret [1, code] as a direction.
        let bare = id == 1 && data.count == 2 && data.first != 1
        if id == 1 && !menuKeys.isEmpty {
            menuKeys.removeAll()
            rawIDs.insert(1)
        }
        if let held = volumeHeld {
            let keys = array ? data.dropFirst().filter { $0 != 0 } : []
            if array && keys == [held.rawValue] { return nil }
            volumeHeld = nil
            if array && keys.isEmpty { return .zoomUp }
            waitForArrayRelease = true
            return .cancel
        }
        if let key=bottomHeld {
            let slots=data.dropFirst().filter { $0 != 0 }
            if array && slots == [key.rawValue] { return nil }
            bottomHeld=nil
            guard array,slots.isEmpty, time?.isFinite == true else {
                waitForArrayRelease=true
                return .cancel
            }
            return .bottomUp(key)
        }
        if let held = ringHeld {
            // Directions belong to report 1. An all-up message from the
            // separate consumer collection cannot release the ring.
            if id == 2 {
                let consumer = Self.payload(id:id,data:data)
                if (2...3).contains(consumer.count), consumer.allSatisfy({ $0 == 0 }) { return nil }
            }
            guard array || bare else { return cancelRing() }
            let keys = Self.payload(id:id,data:data).filter { $0 != 0 }
            if keys == [held.rawValue] { return nil }
            guard keys.isEmpty else { return cancelRing() }
            ringHeld = nil
            return .ringUp
        }
        if backHeld && (id != 1 || data.count != 3 || data.first != 1) { return cancelBack() }
        guard id == 1 || id == 2, !data.isEmpty else { return nil }
        let body = Self.payload(id:id,data:data)
        guard !body.isEmpty else { return nil }
        rawIDs.insert(id)
        // Only a complete 0110 press/release pair may switch apps. Ignore
        // repeats, and require all-up after any overlapping key.
        let nonzero = body.filter { $0 != 0 }
        if backHeld {
            if nonzero == [0x0b] { return nil }
            guard nonzero.isEmpty else { return cancelBack() }
            backHeld = false
            return .backUp
        }
        let mute = (array && nonzero == [8]) ||
            (id == 2 && [2,3].contains(body.count) && body.first == 0xe2 && body.dropFirst().allSatisfy { $0 == 0 })
        if let pending = muteReport {
            if pending == id && mute { return nil }
            if pending != id && nonzero.isEmpty { return nil }
            muteReport = nil
            if nonzero.isEmpty && (id == 1 ? array : [2,3].contains(body.count)) { return .muteUp }
            waitForArrayRelease = pending == 1 || id == 1
            return .cancel
        }
        if let pending = pendingShortcut {
            if array && nonzero == [pending.key.rawValue] { return nil }
            pendingShortcut = nil
            guard array && nonzero.isEmpty else {
                waitForArrayRelease = true
                return .cancel
            }
            // A hold is distinct from entering or leaving Skydive. Emit only
            // on matching release, retaining the original HID down time.
            if pending.key == .netflix, let time, (2.0...5.0).contains(time-pending.down) {
                nextShortcut = time + 0.35
                nextHome = nextShortcut
                return .netflixHeld(since:pending.down)
            }
            if pending.key != .netflix, let time, (1.15...5.0).contains(time-pending.down) {
                nextShortcut = time + 0.35
                nextHome = nextShortcut
                return .shortcutHeld(pending.key)
            }
            // Allow a slower shortcut tap without relaxing white confirmation timing.
            guard let time, (0.025...1.0).contains(time-pending.down) else { return .ignoredShortcut(pending.key) }
            nextShortcut = time + 0.35
            // Only a fresh Home press may arrive in the shortcut cooldown.
            nextHome = pending.key == .home ? time + 0.04 : nextShortcut
            return .shortcut(pending.key)
        }
        if let elementID, id == elementID || body.contains(where:{ $0 != 0 }) {
            self.elementID = nil
            return .cancel
        }
        guard (id == 1 ? [1,2,8] : [2,3]).contains(body.count) else {
            if activeReport != nil { activeReport = nil; return .cancel }
            return .other
        }
        if body.allSatisfy({ $0 == 0 }) {
            if id == 1 { waitForArrayRelease = false }
            guard activeReport == id else { return nil }
            activeReport = nil
            defer { arrayStart = nil }
            if array, let start = arrayStart, let time, time >= start + Self.quickMinimum,
               time < start + RemoteAudioManager.centerTapSeconds.lowerBound { return .quickUp }
            return .up
        }
        if mute, activeReport == nil, !waitForArrayRelease {
            muteReport = id
            return .muteDown
        }
        let center:Bool
        if id == 1 {
            // Releasing a direction while still holding Select leaves a
            // one-key report. Only a fresh press after all-up can submit.
            if waitForArrayRelease { return nil }
            if (array || bare) && activeReport == nil && nonzero != [7] {
                if nonzero.count == 1, let code = nonzero.first, let direction = RingDirection(rawValue:code) {
                    ringHeld = direction
                    return .ringDown(direction)
                }
                if bare {
                    if nonzero.count > 1 { waitForArrayRelease = true }
                    return .other
                }
                if nonzero.count==1, let code=nonzero.first,let key=BottomKey(rawValue:code),
                   time?.isFinite == true {
                    bottomHeld=key
                    return .bottomDown(key)
                }
                if nonzero.count == 1, let code = nonzero.first, let zoom = VolumeZoom(rawValue:code) {
                    volumeHeld = zoom
                    return .zoom(zoom)
                }
                if nonzero == [0x0b] {
                    backHeld = true
                    return .backDown
                }
                if let time, time.isFinite, nonzero.count == 1,
                   let code = nonzero.first, let key = RemoteShortcut(rawValue:code) {
                    if key == .home && time < nextHome {
                        waitForArrayRelease = true
                        return nil
                    }
                    guard key == .home || time >= nextShortcut else {
                        waitForArrayRelease = true
                        return .other
                    }
                    pendingShortcut = (key,time)
                    return key == .home ? .homeDown : nil
                }
                waitForArrayRelease = true
            }
            // Chromecast button 07, or keyboard Select/Return in its key array.
            let code = body.count <= 2 && nonzero == [7]
            let keys = body.dropFirst(2).filter { $0 != 0 }
            center = code || (body.count == 8 && body.prefix(2).allSatisfy { $0 == 0 }
                              && keys.count == 1 && [0x28,0x58,0x77].contains(keys.first!))
        } else {
            center = body.first == 0x41 && body.dropFirst().allSatisfy { $0 == 0 }
        }
        if let activeReport {
            if center && id == activeReport { return nil }
            if activeReport == 1, id == 1, data.count == 3 { waitForArrayRelease = true }
            self.activeReport = nil
            return .cancel
        }
        guard center else { return .other }
        arrayStart = array ? time : nil
        activeReport = id
        return .down
    }
}
