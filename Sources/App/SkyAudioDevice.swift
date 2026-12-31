import Foundation
import CoreAudio
import AVFoundation

// The device exists only for the lifetime of a voice session. Never change
// the output, or undo a different input selection made by the user.
protocol SkyHAL {
    var current:AudioObjectID? { get }
    var installed:Bool { get }
    var busy:Bool { get }
    func uid(_ id:AudioObjectID) -> String?
    func find(_ uid:String) -> AudioObjectID?
    func selectable(_ id:AudioObjectID) -> Bool
    func select(_ id:AudioObjectID) -> Bool
    func send(_ command:SkyCommand, samples:[Float]) -> Bool
}

enum SkyCommand:UInt64 { case open=1, ping, close, audio, flush }

final class SkyAudioDevice {
    static let uid="local.aivoiceremote.FeiguMic.input.v1"
    enum Failure:String, Error {
        case unavailable="未找到飞咕麦克风插件 · 请在这台 Mac 安装飞咕完整安装包"
        case busy="麦克风正在使用 · 请先结束录音或通话"
        case activation="飞咕麦克风未就绪 · 请检查音频插件"
        case selection="未能切到飞咕麦克风 · 未传声"

        // A first install can precede Core Audio loading the driver. Its
        // presence on disk is a recovery hint, never permission to route audio.
        var message:String {
            guard self == .unavailable else { return rawValue }
            let executable = "/Library/Audio/Plug-Ins/HAL/FeiguMic.driver/Contents/MacOS/FeiguMic"
            guard FileManager.default.isExecutableFile(atPath:executable) else { return rawValue }
            return "飞咕麦克风插件已安装但未就绪 · 请保存工作并重启这台 Mac"
        }
    }
    private let hal:SkyHAL
    private var original:String?
    private var claimed=false
    private(set) var device:AudioObjectID=0
    init(_ hal:SkyHAL) { self.hal=hal }
    var valid:Bool {
        claimed && device != 0 && hal.uid(device)==Self.uid && hal.current==device
    }
    @MainActor func start() async throws {
        guard hal.installed else { throw Failure.unavailable }
        guard !claimed, hal.find(Self.uid)==nil, let previous=hal.current, !hal.busy else { throw Failure.busy }
        if previous != 0 {
            guard let uid=hal.uid(previous), hal.selectable(previous) else { throw Failure.selection }
            original=uid
        } else { original=nil }
        try Task.checkCancellation()
        guard hal.send(.open,samples:[]) else { throw Failure.activation }
        claimed=true
        var complete=false
        defer { if !complete { _ = close() } }
        for _ in 0..<40 {
            try Task.checkCancellation()
            guard claimed else { throw CancellationError() }
            if let id=hal.find(Self.uid), hal.selectable(id) { device=id;break }
            try await Task.sleep(nanoseconds:40_000_000)
        }
        guard device != 0, hal.uid(device)==Self.uid else { throw Failure.activation }
        if hal.current != device {
            guard hal.current==previous, previous==0 || hal.uid(previous)==original, !hal.busy,
                  hal.select(device) else { throw Failure.selection }
        }
        // The setter can return noErr without changing the default. Require
        // stable read-back before allowing even the launcher mic button.
        var matches=0
        for _ in 0..<22 {
            try Task.checkCancellation()
            guard claimed else { throw CancellationError() }
            matches=valid ? matches+1 : 0
            if matches>=2 { complete=true; return }
            try await Task.sleep(nanoseconds:40_000_000)
        }
        throw Failure.selection
    }
    @discardableResult func close() -> Bool {
        guard claimed else { return true }
        claimed=false
        _ = hal.send(.flush,samples:[])
        var restored=true
        if let original, let current=hal.current, hal.uid(current)==Self.uid {
            if let old=hal.find(original), hal.selectable(old), hal.current==current {
                restored=hal.select(old)
                if restored {
                    for _ in 0..<16 {
                        if hal.current != current { break }
                        Thread.sleep(forTimeInterval:0.01)
                    }
                    restored=hal.current==old
                }
            } else { restored=false }
        }
        let closed=hal.send(.close,samples:[])
        device=0
        return closed && restored
    }
    deinit { close() }
}

// Chromium runs its audio service in a child process. Check the actual
// parent and executable location, not just a display name or a bundle prefix.
// This cannot distinguish other tabs sharing the same audio service.
enum VoiceClient {
    static func matches(owner:pid_t, client:String, executable:String, parent:pid_t,
                        bundle:String, helper:String) -> Bool {
        guard owner>0, owner==parent, bundle==client+".helper" else { return false }
        let app:String, framework:String, service:String
        switch client {
        case "com.google.Chrome": (app,framework,service)=("Google Chrome","Google Chrome","Google Chrome Helper")
        case "com.microsoft.edgemac": (app,framework,service)=("Microsoft Edge","Microsoft Edge","Microsoft Edge Helper")
        case "com.openai.codex": (app,framework,service)=("ChatGPT","Codex","Codex (Service)")
        default: return false
        }
        let executableSuffix="/MacOS/"+app
        guard executable.hasSuffix(".app/Contents"+executableSuffix) else { return false }
        let root=String(executable.dropLast(executableSuffix.count))
        let prefix=root+"/Frameworks/\(framework) Framework.framework/Versions/"
        let suffix="/Helpers/\(service).app/Contents/MacOS/\(service)"
        guard helper.hasPrefix(prefix), helper.hasSuffix(suffix) else { return false }
        let version=helper.dropFirst(prefix.count).dropLast(suffix.count)
        return !version.isEmpty && version.split(separator:".",omittingEmptySubsequences:false).allSatisfy {
            !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber }
        }
    }
}

@available(macOS 14.2,*)
final class CoreSkyHAL:SkyHAL {
    static let system=AudioObjectID(kAudioObjectSystemObject)
    private let token=UInt64.random(in:1...UInt64.max)
    // 'fgp1' on the plug-in, available before publishing the input device.
    private let control:UInt32=0x66677031
    private let plugin:AudioObjectID
    init() {
        var bundle:CFString="local.aivoiceremote.FeiguMic" as CFString
        var address=Self.property(kAudioHardwarePropertyTranslateBundleIDToPlugIn)
        var object:AudioObjectID=0, size:UInt32=4
        let status=withUnsafePointer(to:&bundle) { ptr in
            AudioObjectGetPropertyData(Self.system,&address,UInt32(MemoryLayout<CFString>.size),ptr,&size,&object)
        }
        plugin=status==noErr && size==4 ? object : 0
    }
    var installed:Bool {
        var address=Self.property(control)
        return plugin != 0 && AudioObjectHasProperty(plugin,&address)
    }
    var current:AudioObjectID? { Self.scalar(Self.system,kAudioHardwarePropertyDefaultInputDevice) }
    var busy:Bool {
        let processes=Self.ids(Self.system,kAudioHardwarePropertyProcessObjectList)
        return processes.contains { Self.scalar($0,kAudioProcessPropertyIsRunningInput)==1 }
    }
    func uid(_ id:AudioObjectID)->String? { id==0 ? nil : Self.uidOf(id) }
    func find(_ uid:String)->AudioObjectID? {
        Self.ids(Self.system,kAudioHardwarePropertyDevices).first { self.uid($0)==uid }
    }
    func selectable(_ id:AudioObjectID)->Bool {
        id != 0 && Self.scalar(id,kAudioDevicePropertyDeviceIsAlive)==1 &&
        !Self.inputStreams(id).isEmpty && Self.scalar(id,kAudioDevicePropertyDeviceCanBeDefaultDevice,kAudioObjectPropertyScopeInput)==1
    }
    func select(_ id:AudioObjectID)->Bool {
        var address=Self.property(kAudioHardwarePropertyDefaultInputDevice)
        var value=id
        return AudioObjectSetPropertyData(Self.system,&address,0,nil,4,&value)==noErr
    }
    func send(_ command:SkyCommand,samples:[Float])->Bool {
        guard plugin != 0, samples.count<=640, (command == .audio) == !samples.isEmpty else { return false }
        var key=token.littleEndian, op=command.rawValue.littleEndian
        var bytes=withUnsafeBytes(of:&key) { Data($0) }
        withUnsafeBytes(of:&op) { bytes.append(contentsOf:$0) }
        samples.withUnsafeBytes { bytes.append(contentsOf:$0) }
        var payload=bytes as CFData
        var address=Self.property(control)
        return withUnsafePointer(to:&payload) {
            AudioObjectSetPropertyData(plugin,&address,0,nil,UInt32(MemoryLayout<CFData>.size),$0)==noErr
        }
    }
    static func property(_ key:AudioObjectPropertySelector, _ scope:AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector:key,mScope:scope,mElement:kAudioObjectPropertyElementMain)
    }
    static func scalar(_ id:AudioObjectID,_ key:AudioObjectPropertySelector,
                       _ scope:AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var result:UInt32 = 0, size:UInt32 = 4, address = property(key,scope)
        return AudioObjectGetPropertyData(id,&address,0,nil,&size,&result) == noErr && size == 4 ? result : nil
    }
    static func ids(_ id:AudioObjectID,_ key:AudioObjectPropertySelector,
                    _ scope:AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var address = property(key,scope), size:UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id,&address,0,nil,&size) == noErr,
              size > 0, size <= 65536, size % 4 == 0 else { return [] }
        var ids = [AudioObjectID](repeating:0,count:Int(size/4))
        guard AudioObjectGetPropertyData(id,&address,0,nil,&size,&ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size/4)))
    }
    static func process(_ pid:pid_t) -> AudioObjectID? {
        var pid = pid, result:AudioObjectID = 0, size:UInt32 = 4
        var address = property(kAudioHardwarePropertyTranslatePIDToProcessObject)
        guard AudioObjectGetPropertyData(system,&address,4,&pid,&size,&result) == noErr, result != 0,
              scalar(result,kAudioProcessPropertyPID) == UInt32(pid) else { return nil }
        return result
    }
    static func inputStreams(_ id:AudioObjectID) -> [AudioObjectID] {
        ids(id,kAudioDevicePropertyStreams,kAudioObjectPropertyScopeInput)
    }
    static func uidOf(_ device:AudioObjectID) -> String? {
        var address = property(kAudioDevicePropertyDeviceUID)
        var ref:Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue:ref))
        guard AudioObjectGetPropertyData(device,&address,0,nil,&size,&ref) == noErr else { return nil }
        return ref?.takeRetainedValue() as String?
    }
    private static func proxy(_ object:AudioObjectID, owner:pid_t, client:String?) -> SkyInputState {
        guard let raw=scalar(object,kAudioProcessPropertyPID), raw>0, raw<=UInt32(Int32.max) else { return .otherReader }
        let pid=pid_t(raw)
        var address=property(kAudioProcessPropertyBundleID)
        var ref:Unmanaged<CFString>?
        var size=UInt32(MemoryLayout.size(ofValue:ref))
        guard AudioObjectGetPropertyData(object,&address,0,nil,&size,&ref)==noErr,
              let name=ref?.takeRetainedValue() as String? else { return .otherReader }
        var path=[CChar](repeating:0,count:4096)
        guard proc_pidpath(pid,&path,UInt32(path.count))>0 else { return .otherReader }
        if let client {
            var info=proc_bsdinfo()
            let size=Int32(MemoryLayout<proc_bsdinfo>.size)
            var mainPath=[CChar](repeating:0,count:4096)
            guard proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&info,size)==size,
                  proc_pidpath(owner,&mainPath,UInt32(mainPath.count))>0,
                  VoiceClient.matches(owner:owner,client:client,executable:String(cString:mainPath),
                                      parent:pid_t(bitPattern:info.pbi_ppid),bundle:name,helper:String(cString:path)) else { return .otherReader }
            return .listening
        }
        return .reader(pid:pid,bundle:name,path:String(cString:path))
    }
    static func reader(_ device:AudioObjectID, pid:pid_t, client:String?=nil) -> SkyInputState {
        guard device != 0, scalar(system,kAudioHardwarePropertyDefaultInputDevice)==device,
              uidOf(device)==SkyAudioDevice.uid else { return .unavailable }
        let owner=process(pid)
        let processes=ids(system,kAudioHardwarePropertyProcessObjectList)
        guard !processes.isEmpty else { return .unavailable }
        var readers=[SkyInputState]()
        var wrongInput=false
        for process in processes {
            guard let active=scalar(process,kAudioProcessPropertyIsRunningInput) else { return .unavailable }
            guard active==1 else { continue }
            let devices=ids(process,kAudioProcessPropertyDevices,kAudioObjectPropertyScopeInput)
            guard !devices.isEmpty else { return .unavailable }
            if devices.contains(device) {
                readers.append(process==owner ? .listening : proxy(process,owner:pid,client:client))
            } else if process==owner { wrongInput=true }
        }
        let result=SkyInputState.resolve(readers,wrongInput:wrongInput)
        if result != .ready { return result }
        guard AVCaptureDevice.default(for:.audio)?.uniqueID==SkyAudioDevice.uid else { return .otherInput }
        return .ready
    }
}

enum SkyInputState:Equatable {
    case ready, listening, otherReader, otherInput, unavailable
    // Identifies the OS broker only. Its client(s) cannot be inferred from this PID.
    case systemCapture(pid_t)
    static func reader(pid:pid_t,bundle:String,path:String) -> Self {
        guard pid>0, bundle=="com.apple.replayd", path=="/usr/libexec/replayd" else { return .otherReader }
        return .systemCapture(pid)
    }
    static func resolve(_ readers:[Self], wrongInput:Bool) -> Self {
        guard readers.count<=1 else { return .otherReader }
        guard !wrongInput else { return .otherInput }
        return readers.first ?? .ready
    }
    func accepts(_ relay:pid_t?) -> Bool {
        if let relay { return relay > 0 && self == .systemCapture(relay) }
        return self == .listening
    }
}

@MainActor protocol SkyOutput:AnyObject {
    func start() async throws
    func state(pid:pid_t) -> SkyInputState
    @discardableResult func stop() -> Bool
}

#if !DAILY_SIMULATION
// Transfer only the actual BLE samples. The writer is separate from both the
// BLE queue and the HAL render callback. No output mix or microphone capture.
@available(macOS 14.2,*)
private final class SkyWriter {
    private let queue=DispatchQueue(label:"local.aivoiceremote.FeiguMic.writer",qos:.userInitiated)
    private var timer:DispatchSourceTimer?
    private let hal:CoreSkyHAL
    private let stream:SkyStream
    private var lastPing=0.0
    private var lastPress:Double?
    private var failed=false
    private let client:String?
    init(hal:CoreSkyHAL,stream:SkyStream,client:String?) { self.hal=hal;self.stream=stream;self.client=client }
    func run(_ id:AudioObjectID, pid:pid_t) {
        guard timer==nil else { return }
        let source=DispatchSource.makeTimerSource(queue:queue)
        source.schedule(deadline:.now(),repeating:.milliseconds(10),leeway:.milliseconds(1))
        source.setEventHandler { [weak self] in self?.tick(id,pid:pid) }
        timer=source
        source.activate()
    }
    private func tick(_ id:AudioObjectID,pid:pid_t) {
        guard !failed else { return }
        let now=uptime()
        if now-lastPing>=0.45 {
            guard hal.send(.ping,samples:[]) else { failed=true;return }
            lastPing=now
        }
        if let lastPress, !stream.canTransfer(lastPress) {
            guard hal.send(.flush,samples:[]) else { failed=true;return }
            self.lastPress=nil
        }
        guard let (press,pcm)=stream.takePacket() else { return }
        let reader=CoreSkyHAL.reader(id,pid:pid,client:client)
        guard stream.permitsPacket(press, reader.accepts) else {
            _ = hal.send(.flush,samples:[])
            lastPress=nil
            return
        }
        guard hal.send(.audio,samples:pcm) else { failed=true;return }
        lastPress=press
        stream.didTransfer(press)
    }
    func stop() {
        timer?.cancel()
        timer=nil
        queue.sync {}
    }
}

@available(macOS 14.2,*)
@MainActor final class SkyRenderer:SkyOutput {
    private let bridge:SkyAudioDevice
    private let stream:SkyStream
    private let writer:SkyWriter
    private var ready=false
    private let client:String?
    init(stream:SkyStream,client:String?=nil) {
        self.client=client
        let hal=CoreSkyHAL()
        self.stream=stream
        bridge=SkyAudioDevice(hal)
        writer=SkyWriter(hal:hal,stream:stream,client:client)
    }
    func start() async throws { try await bridge.start(); ready=true }
    func state(pid:pid_t) -> SkyInputState {
        guard ready, bridge.valid else { return .unavailable }
        writer.run(bridge.device,pid:pid)
        return CoreSkyHAL.reader(bridge.device,pid:pid,client:client)
    }
    @discardableResult func stop() -> Bool {
        ready=false
        stream.revoke()
        writer.stop()
        return bridge.close()
    }
}
#endif
