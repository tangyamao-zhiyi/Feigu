import Foundation

/// Only a successful voice handshake can supply a startup target.
/// The identifier is local to CoreBluetooth and never goes into diagnostic logs.
struct LaunchConnection {
    private let defaults: UserDefaults
    private let enabledKey = "connectOnLaunch"
    private let remoteKey = "lastReadyRemote"
    // Pin the first known voice remote once. Explicit off must survive
    // subsequent handshakes, which also update lastReadyRemote.
    private let dailyKey = "dailyModeRemote"
    private let dailyOptOutKey = "dailyModeDisabled"
    private let skyRelayKey = "skydiveRelayRemote"
    private let weChatKey = "weChatDirectRemote"
    private let weChatWhiteKey = "weChatWhiteRemote"

    init(defaults:UserDefaults = .standard) { self.defaults = defaults }

    var enabled: Bool { (defaults.object(forKey:enabledKey) as? Bool) ?? true }
    var target: UUID? {
        guard enabled, let raw = defaults.string(forKey:remoteKey) else { return nil }
        return UUID(uuidString:raw)
    }

    func setEnabled(_ value:Bool, readyRemote:UUID?) {
        defaults.set(value,forKey:enabledKey)
        if !value { defaults.removeObject(forKey:remoteKey) }
        else if let id = readyRemote { remember(id) }
    }

    func clearStartupTarget(_ id:UUID) {
        if target==id { defaults.removeObject(forKey:remoteKey) }
    }

    func remember(_ id:UUID) {
        if enabled { defaults.set(id.uuidString,forKey:remoteKey) }
    }

    var dailyRemote:UUID? {
        guard !defaults.bool(forKey:dailyOptOutKey) else { return nil }
        return defaults.string(forKey:dailyKey).flatMap { UUID(uuidString:$0) }
    }
    var needsDailyDefault:Bool {
        !defaults.bool(forKey:dailyOptOutKey) && defaults.object(forKey:dailyKey) == nil
    }
    func adoptDailyDefault(_ id:UUID) {
        guard needsDailyDefault else { return }
        rememberDaily(id)
    }
    // A separate, explicit choice. Pairing, restoring daily mode or allowing
    // one session cannot enroll a remote in automatic relay reuse.
    var skyRelayRemote:UUID? {
        guard let id = dailyRemote, defaults.string(forKey:skyRelayKey) == id.uuidString else { return nil }
        return id
    }
    func rememberSkyRelay(_ id:UUID?) {
        if let id {
            guard dailyRemote == id else { return }
            defaults.set(id.uuidString,forKey:skyRelayKey)
        } else {
            defaults.removeObject(forKey:skyRelayKey)
        }
    }
    // Direct draft entry is a separate local choice, never implied by pairing.
    var weChatDirectRemote:UUID? {
        guard let id=dailyRemote,defaults.string(forKey:weChatKey)==id.uuidString else { return nil }
        return id
    }
    func rememberWeChatDirect(_ id:UUID?) {
        if let id,id != dailyRemote { return }
        if id == nil || id != weChatDirectRemote { rememberWeChatWhite(nil) }
        if let id { defaults.set(id.uuidString,forKey:weChatKey) }
        else { defaults.removeObject(forKey:weChatKey) }
    }
    // A 0.3.88 user opted in to typing only. Never infer consent to send.
    var weChatWhiteRemote:UUID? {
        guard let id=weChatDirectRemote,defaults.string(forKey:weChatWhiteKey)==id.uuidString else { return nil }
        return id
    }
    func rememberWeChatWhite(_ id:UUID?) {
        if let id {
            guard id==weChatDirectRemote else { return }
            defaults.set(id.uuidString,forKey:weChatWhiteKey)
        } else { defaults.removeObject(forKey:weChatWhiteKey) }
    }
    func rememberDaily(_ id:UUID?) {
        if id == nil || id != dailyRemote {
            rememberWeChatDirect(nil)
            rememberSkyRelay(nil)
        }
        if let id { defaults.set(id.uuidString,forKey:dailyKey) }
        else { defaults.removeObject(forKey:dailyKey) }
        defaults.set(id == nil,forKey:dailyOptOutKey)
    }

    static func infoLabel(_ data:Data) -> String? {
        let bytes = data.prefix { $0 != 0 }
        guard (1...32).contains(bytes.count), bytes.allSatisfy({ (32...126).contains($0) }) else { return nil }
        let value = String(decoding:bytes,as:UTF8.self).trimmingCharacters(in:.whitespaces)
        return value.isEmpty ? nil : value
    }
    static func matches(_ candidate:UUID, name:String?, target:UUID?) -> Bool {
        if let target { return candidate == target }
        guard let name else { return false }
        return name.localizedCaseInsensitiveContains("Chromecast Remote") ||
               name.localizedCaseInsensitiveContains("Chromecast Voice Remote")
    }
}
