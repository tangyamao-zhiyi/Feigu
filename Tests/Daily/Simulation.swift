import AppKit
import Foundation

private var granted = true
func AXIsProcessTrusted()->Bool { granted }
func CGPreflightPostEventAccess()->Bool { granted }
func AXUIElementGetPid(_ node:AXUIElement,_ pid:inout pid_t)->AXError { pid=1900;return .success }
// Simulate confirming or cancelling the system folder chooser without opening a real window.
@MainActor final class NSOpenPanel {
    static var selection:URL?
    static var presentations=0
    var title:String?, message="", prompt="", directoryURL:URL?
    var canChooseDirectories=false, canChooseFiles=true, allowsMultipleSelection=true, canCreateDirectories=false
    var url:URL? { Self.selection }
    func runModal() -> NSApplication.ModalResponse {
        precondition(canChooseDirectories && !canChooseFiles && !allowsMultipleSelection)
        Self.presentations += 1
        return url == nil ? .cancel : .OK
    }
}
final class CenterKeyHID {
    static var current:CenterKeyHID?
    static var denied = false
    var edge:((CenterReport.Edge,Double)->Void)?
    var removed:(()->Void)?
    var otherButton:((String)->Void)?
    var active = false
    var parser = CenterReport()
    func start(testing:Bool)->String? {
        precondition(!testing)
        if Self.denied { return "模拟无法接入按键" }
        Self.current = self
        active = true
        return nil
    }
    func stop(){ active = false; parser = CenterReport() }
    func key(_ value:UInt8,_ t:Double) {
        report(1,[1,value,0],t)
    }
    func report(_ id:UInt32,_ bytes:[UInt8],_ t:Double) {
        precondition(active)
        if let change = parser.accept(id:id,data:bytes,at:t) { edge?(change,t) }
    }
}
// Replace the floating window at the AppKit boundary. Only the simulated
// user's click may request the insertion, never presentation of the panel.
@MainActor final class WeChatPreviewPanel {
    static var text:String?
    static var fill:(()->Void)?
    static var cancel:(()->Void)?
    func show(_ text:String,fill:@escaping ()->Void,cancel:@escaping ()->Void) {
        Self.text=text;Self.fill=fill;Self.cancel=cancel
    }
    func hide() { Self.text=nil; Self.fill=nil; Self.cancel=nil }
}
@MainActor final class VoiceIndicator {
    func show(_ label:String,temporary:Bool,recording:Bool = false,duration:Double = 4,
              control:GuideButton? = nil){}
    func hide(){}
}
/// Count capture requests without accessing the screen or general clipboard.
@MainActor final class QuickScreenshot {
    static var opened = 0
    func begin(valid:@escaping () -> Bool, finished:@escaping (String)->Void) {
        guard valid() else { return }
        Self.opened += 1
        finished("整屏已复制 · 按 ⌘V 粘贴")
    }
    func cancel() {}
}
final class NSRunningApplication:NSObject {
    static var switches = 0
    static var lastSwitch:pid_t?
    static var sky:NSRunningApplication?
    static func runningApplications(withBundleIdentifier id:String)->[NSRunningApplication] {
        if id == ChatTarget.skyBundle, let sky { return [sky] }
        return id == "com.openai.chat" ? [NSRunningApplication()] : []
    }
    let processIdentifier:pid_t
    init(pid:pid_t = 1900) { processIdentifier = pid }
    var bundleIdentifier:String? = "simulated.nonchat"
    let isActive = true, isFinishedLaunching = true, isTerminated = false
    var isHidden = false
    let activationPolicy:NSApplication.ActivationPolicy = .regular
    let localizedName:String? = "Simulation"
    func activate(options:NSApplication.ActivationOptions)->Bool {
        Self.switches += 1
        Self.lastSwitch = processIdentifier
        return true
    }
    var quitRequests=0
    var hideRequests=0
    func terminate()->Bool {quitRequests+=1;return true}
    func hide()->Bool {hideRequests+=1;isHidden=true;return true}
    func unhide()->Bool {isHidden=false;return true}
}
@MainActor final class RemoteAppOverview {
    static var opensFeigu = 0
    static var feiguIsFrontmost = false
    private(set) var isOpen = false
    private var candidates = [NSRunningApplication]()
    private var selected:Int?
    static func eligible(_ app:NSRunningApplication) -> Bool { !app.isTerminated }
    static func showFeigu() -> Bool { opensFeigu += 1; feiguIsFrontmost = true; return true }
    static func minimizeFeiguIfFrontmost() -> Bool {
        guard feiguIsFrontmost else { return false }
        feiguIsFrontmost = false
        return true
    }
    func open() -> Bool {
        NSWorkspace.shared.overviewRequests += 1
        let candidates = NSWorkspace.shared.runningApplications
        guard NSWorkspace.shared.overviewAvailable, !candidates.isEmpty else { return false }
        self.candidates = candidates
        selected = nil
        isOpen = true
        return true
    }
    func stillRoutesKeys() -> Bool { isOpen }
    func adoptVisibleOverview() -> Bool { isOpen }
    func close() { isOpen = false; candidates.removeAll() }
    func dismiss() -> Bool { close(); return true }
    func move(_ direction:RingDirection) -> String? {
        let points = candidates.indices.map { index in
            CGPoint(x:(index % 2) * 300,y:(index / 2) * 220)
        }
        guard let index = MissionControlNavigation.next(direction,from:selected,in:points) else { return nil }
        selected = index
        return candidates[index].localizedName
    }
    func choose() -> Bool {
        guard let selected, candidates.indices.contains(selected) else { return false }
        let app = candidates[selected]
        close()
        return app.activate(options:[])
    }
}
@MainActor enum MacSoundKey {
    case mute, louder, quieter
    static var sent:[MacSoundKey] = []
    func press() -> Bool { Self.sent.append(self); return true }
}
@MainActor enum RemoteZoomAction {
    static var actions = [VolumeZoom]()
    static func perform(_ direction:VolumeZoom, app:NSRunningApplication) -> Bool {
        actions.append(direction)
        return true
    }
}
@MainActor final class SkyRenderer:SkyOutput {
    static var state = SkyInputState.ready
    static var current:SkyRenderer?
    private let stream:SkyStream
    init(stream:SkyStream, client:String?=nil) { self.stream = stream }
    func start() async throws { Self.current = self }
    func stop() -> Bool { stream.revoke();Self.current = nil;return true }
    var firstRead:SkyInputState?
    func state(pid:pid_t) -> SkyInputState {
        defer { firstRead=nil }
        return firstRead ?? Self.state
    }
    func hasSamples() ->Bool {
        guard let (press,buffer)=stream.takePacket(), stream.permitsPacket(press,Self.state.accepts) else { return false }
        stream.didTransfer(press)
        return buffer.contains { $0 != 0 }
    }
}
@MainActor struct SlideShowWindow {
    static var active=false
    static var sent=[SlideShowCommand]()
    static var restores=0
    let token=FocusedWindow.number
    let bundle:String
    init?(pid:pid_t,bundle:String) {
        guard Self.active && NSWorkspace.shared.processIdentifier == pid else { return nil }
        self.bundle=bundle
    }
    func samePresentation(as other:Self?) -> Bool { other?.token == token && other?.bundle == bundle }
    func rememberingTab() -> Self { self }
    func returnToPresentation() -> Bool { Self.restores+=1; return true }
    static func returnToOpenPowerPoint() -> Bool { false }
    static var playLocations = [pid_t]()
    static var playButton:AXUIElement?
    static func powerPointPlayButton(pid:pid_t, at point:CGPoint) -> AXUIElement? { playButton }
    static func isPowerPoint(_ id:String?) -> Bool { id == "com.microsoft.Powerpoint" }
    static func pointToPowerPointPlay(pid:pid_t) -> Bool { playLocations.append(pid); return true }
    func send(_ command:SlideShowCommand) {
        guard Self.active, granted, token==FocusedWindow.number,NSWorkspace.shared.bundleIdentifier==bundle else { return }
        Self.sent.append(command)
    }
}
@MainActor enum DesktopPointer {
    static let location:CGPoint? = CGPoint(x:80,y:120)
    static var moves = [RingDirection]()
    static var steps = [CGFloat]()
    static var clicks = [CGPoint]()
    static func click(at point:CGPoint) -> Bool { clicks.append(point); return true }
    static func move(_ direction:RingDirection,step:CGFloat) -> Bool {
        moves.append(direction)
        steps.append(step)
        return true
    }
}
@MainActor final class RingWindow {
    static let failure = "模拟窗口校验失败"
    let context = "鼠标位置"
    static var moves:[(RingDirection,Int32)] = []
    let pid:pid_t
    let token = FocusedWindow.number
    let direction:RingDirection
    init?(pid:pid_t,bundle:String,direction:RingDirection) {
        self.pid = pid
        self.direction = direction
    }
    func current() -> Bool {
        FocusedWindow.number == token && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }
    func scroll(_ pixels:Int32) -> Bool {
        guard current() else { return false }
        Self.moves.append((direction,pixels))
        return true
    }
}
@MainActor struct FocusedWindow {
    static var number = 7
    static var minimized = [Int]()
    let pid:pid_t
    let token = number
    init?(pid:pid_t) { self.pid = pid }
    func matches(_ pid:pid_t)->Bool { self.pid == pid && token == Self.number }
    func minimize()->Bool { Self.minimized.append(token); return true }
}
final class NSWorkspace {
    static let shared = NSWorkspace()
    static let didActivateApplicationNotification = Notification.Name("fake")
    static let applicationUserInfoKey = "app"
    var notificationCenter = NotificationCenter()
    var frontmostApplication:NSRunningApplication? = NSRunningApplication()
    var otherApps = [NSRunningApplication]()
    var runningApplications:[NSRunningApplication] { (frontmostApplication.map { [$0] } ?? []) + otherApps }
    var processIdentifier:pid_t { frontmostApplication?.processIdentifier ?? -1 }
    var bundleIdentifier:String? { frontmostApplication?.bundleIdentifier }
    var overviewRequests = 0
    var bluetoothRequests = 0
    var overviewAvailable = true
    func open(_ url:URL)->Bool {
        if url.absoluteString=="x-apple.systempreferences:com.apple.BluetoothSettings" {bluetoothRequests+=1;return true}
        precondition(url.isFileURL && url.path == "/System/Applications/Mission Control.app")
        overviewRequests += 1
        return overviewAvailable
    }
}
func check(_ success:Bool,_ label:String) {
    guard success else { print("FAIL " + label); exit(1) }
    print("PASS " + label)
}
@main struct Simulation {
    static func selectedFolder(_ dir:URL, defaults:UserDefaults) -> RecordingLocation {
        let location = RecordingLocation(defaults:defaults)
        precondition(location.select(dir))
        return location
    }
    @MainActor static func main() async throws {
        let id = UUID(), suite = "DailyFixture-" + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite,isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        defer { prefs.removePersistentDomain(forName:suite); try? FileManager.default.removeItem(at:dir) }
        if CommandLine.arguments.contains("--chat-voice") {
            try await ordinaryDictation(dir:dir)
            return
        }
        if CommandLine.arguments.contains("--sky-rounds") {
            SimulatedChat.codex()
            try await skyRounds(dir:dir)
            return
        }
        if CommandLine.arguments.contains("--sky-only") {
            SimulatedChat.codex() // Initialize the mock AX tree before replacing the editor's parent.
            try await skyVoice(dir:dir)
            return
        }
        if CommandLine.arguments.contains("--ring-only") || CommandLine.arguments.contains("--daily-ring") {
            try await ring(dir:dir)
            return
        }
        let launch = LaunchConnection(defaults:prefs)
        let choosing = CommandLine.arguments.contains("--folder")
        let location = choosing ? RecordingLocation(defaults:prefs) : selectedFolder(dir,defaults:prefs)
        launch.remember(id)
        let bt = BluetoothManager(launch:launch)
        let model = CaptureModel(bluetooth:bt,location:location)
        let sender = model.sender
        func drain() async {
            bt.flush()
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            bt.flush()
        }
        bt.connectFake(id); await drain()
        if CommandLine.arguments.contains("--switch-mac") {
            await drain()
            var firstUse = CaptureStatus()
            firstUse.running = true
            check(firstUse.showPairingGuide(bluetoothAllowed:true,hidDetected:false),
                  "new Mac scanning without a remote shows pairing help")
            check(!firstUse.showPairingGuide(bluetoothAllowed:false,hidDetected:false),
                  "Bluetooth permission takes priority over pairing help")
            check(!firstUse.showPairingGuide(bluetoothAllowed:true,hidDetected:true),
                  "a detected remote is not asked to pair again")
            firstUse.linked = true
            check(!firstUse.showPairingGuide(bluetoothAllowed:true,hidDetected:false),
                  "pairing help hides as soon as Bluetooth connects, even before voice is ready")
            check(!model.state.showPairingGuide(bluetoothAllowed:true,hidDetected:false),
                  "a ready remote does not show the pairing guide")
            check(model.canReleaseRemote && sender.dailyActive && bt.armed,"a paired idle Mac can release the remote")
            check(!model.releaseRemote(UUID()) && launch.enabled && bt.armed,"a stale device cannot release this connection")
            bt.skyStart(1)
            check(!bt.releaseForOtherMac(id) && launch.enabled,"reject release while speech starts before a UI refresh")
            bt.skyRelease(2)
            await drain()
            bt.disconnectFake(); await drain()
            bt.connectFake(id); await drain(); await drain()
            check(model.releaseRemote(id),"explicit handoff accepted")
            await drain()
            check(!model.state.running && !sender.dailyActive && bt.off && !model.autoConnect &&
                  !launch.enabled && launch.target == nil && launch.dailyRemote == id,
                  "handoff stops reconnect and keys, preserves daily profile")
            let relaunch = LaunchConnection(defaults:prefs)
            check(!relaunch.enabled && relaunch.target == nil,"old Mac does not reconnect on relaunch")
            bt.connectFake(id); await drain()
            check(sender.dailyActive && bt.armed && !launch.enabled && !bt.recording,
                  "manual reconnection restores controls without silently enabling reconnect")
            print("PASS switch Mac")
            return
        }
        if choosing {
            model.promptForDailyFolderIfNeeded()
            model.refreshAuthorization()
            model.promptForDailyFolderIfNeeded()
            bt.step(1); await drain()
            model.promptForDailyFolderIfNeeded()
            check(NSOpenPanel.presentations == 1 && model.needsDailyFolder && !sender.dailyActive &&
                  location.folder == nil && bt.off,
                  "first use asks once and cancellation stays off across permission checks and remote updates")
            NSOpenPanel.selection = dir
            model.selectRecordingFolder()
            await drain()
            check(location.folder == dir && sender.dailyActive && sender.whiteFolder == dir && bt.armed && !bt.recording,
                  "confirming a first folder immediately enables daily mode without starting a recording")
            model.setDaily(false); await drain()
            let moved = dir.appendingPathComponent("removed",isDirectory:true)
            try FileManager.default.createDirectory(at:moved,withIntermediateDirectories:false)
            NSOpenPanel.selection = moved
            model.selectRecordingFolder()
            try FileManager.default.removeItem(at:moved)
            NSOpenPanel.selection = nil
            model.setDaily(true)
            model.promptForDailyFolderIfNeeded()
            check(model.needsDailyFolder && location.folder == moved && NSOpenPanel.presentations == 4 &&
                  !sender.dailyActive && bt.off,
                  "an unavailable previous choice asks again and never silently replaces the destination")
            return
        }
        check(sender.dailyActive && sender.enabled && sender.mode == .draftOnly && bt.armed && !bt.recording,
              "remembered remote starts in dictation with manual confirmation and no recording")
        granted = false
        model.refreshAuthorization(); await drain()
        check(!sender.dailyActive && model.dailyRequested && launch.dailyRemote == id,
              "pending authorization preserves the remembered daily remote")
        granted = true
        model.refreshAuthorization(); await drain()
        check(sender.dailyActive && sender.trusted && sender.whiteFolder == dir,
              "permission refresh restores the same device and folder without toggling daily mode")
        model.setDaily(false); await drain()
        check(!sender.dailyActive && bt.off && launch.dailyRemote == nil,"off takes precedence over automatic dictation")
        sender.setBackMinimize(true)
        sender.setEnabled(true)
        sender.setEnabled(false)
        check(sender.backMinimizeEnabled && CenterKeyHID.current?.active == true,"turning off dictation keeps independently enabled back")
        sender.whiteRecording(dir)
        sender.toggleCenter()
        check(sender.backMinimizeEnabled && CenterKeyHID.current?.active == true,"stopping custom white mode keeps independent back")
        sender.setBackMinimize(false)
        CenterKeyHID.denied = true
        model.setDaily(true)
        check(!sender.dailyActive && !sender.enabled && !sender.backMinimizeEnabled && bt.off && launch.dailyRemote == nil,"failed HID acquisition cannot leave black-only or save a partial mode")
        CenterKeyHID.denied = false
        granted = false
        model.setDaily(true)
        check(!sender.enabled && bt.off && launch.dailyRemote == nil,"missing permission blocks the whole profile")
        granted = true
        model.refreshAuthorization()
        let wrongID = sender.startDaily(remote:UUID(),folder:dir)
        check(wrongID != nil && !sender.enabled && bt.off && CenterKeyHID.current?.active == false,"stale device ID during activation rolls back HID and both audio paths")
        let missing = sender.startDaily(remote:id,folder:dir.appendingPathComponent("missing"))
        check(missing != nil && !sender.enabled && bt.off,"unavailable folder never silently redirects a recording")
        sender.setBackMinimize(true)
        model.setDaily(true); await drain()
        let hid = CenterKeyHID.current!
        check(sender.dailyActive && sender.backMinimizeEnabled && sender.centerEnabled && sender.enabled && bt.armed && hid.active,"from back-only to all daily controls together")
        check(launch.dailyRemote == id && model.dailyRequested && sender.whiteFolder == dir,"save the opted-in device and use the existing folder")
        check(sender.mode == .draftOnly && !sender.sendToSky && !sender.sendToCodex,"daily black release is draft only")
        sender.setTapCheck(true)
        check(sender.checkTapsOnly && sender.enabled && sender.mode == .draftOnly,"daily diagnostic keeps draft mode and locks both confirmation keys")
        hid.key(10,0.1);hid.key(0,0.2);hid.key(10,0.27);hid.key(0,0.36)
        check(NSWorkspace.shared.overviewRequests == 0,"tap verification cannot open Mission Control")
        hid.key(8,0.4);hid.key(0,0.55)
        hid.key(12,0.6);hid.key(0,0.74)
        check(QuickScreenshot.opened == 0 && MacSoundKey.sent.isEmpty,"tap verification cannot capture or adjust sound")
        sender.setTapCheck(false)
        check(!sender.checkTapsOnly && bt.armed && !bt.recording,"end tap check without persisting a new mode or starting audio")
        sender.setMode(.normal); sender.setSkySending(true); sender.setCodexSending(true)
        check(sender.mode == .draftOnly && !sender.sendToCodex && !sender.sendToSky,"no silent transition to auto-send")
        var holds = 0, taps = 0
        bt.onPress = { _,_ in }
        bt.onHold = { route in if route == .current { holds += 1 } }
        bt.onRelease = { result,clip,_ in if case .held(.current) = result { precondition(clip != nil) } }
        bt.onCenterTap = { _ in taps += 1 }
        bt.simulateAudio(white:false,at:1); await drain()
        check(try FileManager.default.contentsOfDirectory(atPath:dir.path).isEmpty && holds == 1 && !bt.recording,"black hold delivers a dictation clip, no WAV")
        hid.key(7,2);hid.key(0,2.2);await drain()
        check(taps == 1 && !bt.recording,"white short tap uses confirmation path only")
        hid.key(7,3);bt.step(4.999)
        check(!bt.recording,"no recording before two seconds")
        bt.step(5);hid.key(0,5.1)
        bt.simulateAudio(white:true,at:5.2); await drain()
        check(bt.recording && model.state.savingAudio && holds == 1 && taps == 1,"white at two seconds latches WAV recording with no AI clip or tap")
        model.setDaily(false)
        check(model.dailyRequested && sender.dailyActive && bt.recording,"turning the mode off cannot silently truncate an active recording")
        hid.key(10,5.25);hid.key(0,5.35);hid.key(10,5.45);hid.key(0,5.55)
        check(NSWorkspace.shared.overviewRequests == 0 && QuickScreenshot.opened == 0 && bt.recording,
              "double Home leaves a live recording and clipboard alone")
        hid.key(14,5.9);hid.key(0,6.0)
        check(NSRunningApplication.switches == 0,"shortcuts blocked while recording")
        hid.key(8,6.01);hid.key(0,6.07);await drain()
        check(bt.recording && QuickScreenshot.opened == 0 && MacSoundKey.sent.isEmpty,
              "short Mute during recording leaves playback, recording and clipboard alone")
        hid.key(8,6.1);bt.step(8.1);hid.key(0,8.2);await drain()
        let files = try FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil)
        check(!bt.recording && files.count == 1 && QuickScreenshot.opened == 0 && MacSoundKey.sent.isEmpty,
              "mute at two seconds ends one synthetic WAV without a screenshot or sound change")
        let wave = try Data(contentsOf:files[0])
        check(wave.count == 44+32*512 && wave.prefix(4) == Data("RIFF".utf8),"saved WAV contains only the white microphone stream")
        bt.simulateAudio(white:false,at:9); await drain()
        check(holds == 2 && bt.armed,"black dictation immediately available after white recording")
        hid.key(15,10);hid.key(0,10.2)
        check(sender.netflixStatus.contains("Skydive"),"Netflix routed to Skydive lookup")
        hid.key(14,11);hid.key(0,11.2)
        check(RemoteAppOverview.opensFeigu == 1 && NSRunningApplication.switches == 0,
              "YouTube shows Feigu without switching to another AI")
        let now = uptime()
        hid.key(11,now);hid.key(0,now+0.25)
        check(FocusedWindow.minimized.isEmpty,"short back never minimizes")
        hid.key(11,now+1); FocusedWindow.number += 1; hid.key(0,now+2)
        check(FocusedWindow.minimized.isEmpty,"changing windows in the same app cancels back")
        hid.key(11,now+3);hid.key(0,now+4)
        check(FocusedWindow.minimized == [8],"one second back minimizes only the original window once")
        bt.disconnectFake();await drain()
        check(!sender.dailyActive && !sender.enabled && !hid.active && bt.off,"disconnect releases all routes")
        bt.connectFake(UUID());await drain()
        check(!sender.dailyActive && bt.off && launch.dailyRemote == id,"different remote cannot inherit controls")
        bt.disconnectFake();await drain();bt.connectFake(id);await drain()
        check(sender.dailyRemote == id && sender.mode == .draftOnly && bt.armed && !bt.recording && sender.backMinimizeEnabled,"same device restores every binding, no automatic recording")
        sender.shutdown();bt.flush()
        let fresh = BluetoothManager(launch:LaunchConnection(defaults:prefs))
        let relaunched = CaptureModel(bluetooth:fresh,location:location)
        CenterKeyHID.denied = true
        fresh.connectFake(id);await drain()
        check(!relaunched.sender.dailyActive && relaunched.dailyError != nil && fresh.off,"late HID at launch visibly suspends the whole profile")
        CenterKeyHID.denied = false
        relaunched.refreshAuthorization()
        fresh.step(1);await drain()
        check(relaunched.sender.dailyActive && fresh.armed && !fresh.recording,"relaunch restores daily controls on the same device")
        relaunched.setDaily(false);fresh.flush()
        check(launch.dailyRemote == nil && fresh.off && !relaunched.sender.backMinimizeEnabled,"explicit off forgets the profile and releases HID")
        fresh.disconnectFake();await drain();fresh.connectFake(id);await drain()
        check(!relaunched.sender.dailyActive && fresh.off,"off stays off after reconnect")
        let next = CaptureModel(bluetooth:BluetoothManager(launch:LaunchConnection(defaults:prefs)),location:location)
        check(!next.dailyRequested,"explicit off persists on restart even with a known remote")
        let pairing=BluetoothManager(launch:launch)
        pairing.connectFake(id)
        check(!pairing.expectPairingChange(UUID()) && launch.target==id,"another device cannot arm a pairing change")
        check(pairing.expectPairingChange(id),"idle connected remote can open confirmation")
        pairing.endPairingChange(id)
        check(!pairing.pairingLossFake(id) && launch.target==id,"cancelling keeps the automatic connection")
        check(pairing.expectPairingChange(id) && !pairing.pairingLossFake(UUID()) &&
              pairing.pairingLossFake(id) && launch.target==nil && launch.enabled,
              "confirmed disconnection prevents retry for this target without disabling automatic connections")
        // The ring scenario starts on a regular window with no focused editor.
        let restoreChat = SimulatedChat.preserveEditor()
        let initialBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        try await afterRecording(dir:dir)
        try await skyVoice(dir:dir)
        restoreChat()
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier = initialBundle
        try await ring(dir:dir)
    }
    @MainActor static func ring(dir:URL) async throws {
        let suite = "Ring-" + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let launch = LaunchConnection(defaults:prefs), id = UUID()
        launch.remember(id)
        let bt = BluetoothManager(launch:launch)
        let model = CaptureModel(bluetooth:bt,location:selectedFolder(dir,defaults:prefs))
        let sender = model.sender
        defer { sender.shutdown();bt.flush() }
        bt.connectFake(id)
        for _ in 0..<100 where !sender.dailyActive { try await Task.sleep(nanoseconds:10_000_000) }
        check(sender.dailyActive,"ring uses the remembered daily profile")
        let hid = CenterKeyHID.current!
        let keys = SimulatedChat.keys, clicks = SimulatedChat.clicks, switches = NSRunningApplication.switches
        func key(_ code:UInt8) { hid.key(code,uptime()) }
        for code:UInt8 in [3,4,5,6] { key(code);key(code);key(0) }
        check(RingWindow.moves.map(\.0) == [.up,.down,.left,.right] &&
              RingWindow.moves.allSatisfy { $0.1 == 72 },"repeat reports do not multiply short steps")
        if sender.ringOnly {
            check(sender.label.contains("→") && sender.label.contains("滚轮信号"),"right direction and wheel dispatch are visible in ring-only mode")
            hid.key(4,0);key(0)
            check(sender.label.contains("↓") && sender.label.contains("窗口刚切换") && RingWindow.moves.count == 4,
                  "stale direction reports why it did not scroll")
        }
        key(4)
        try await Task.sleep(nanoseconds:470_000_000)
        key(0)
        let after = RingWindow.moves.count
        check(after > 5 && RingWindow.moves.last?.0 == .down,"holding continues down after initial step")
        try await Task.sleep(nanoseconds:120_000_000)
        check(RingWindow.moves.count == after,"no momentum after release")
        key(5)
        FocusedWindow.number += 1
        try await Task.sleep(nanoseconds:390_000_000)
        key(0)
        check(RingWindow.moves.count == after+1,"same PID different window cancels horizontal hold")
        if !sender.ringOnly {
            sender.setTapCheck(true)
            key(6);key(0)
            check(RingWindow.moves.count == after+1,"diagnostic does not scroll")
            sender.setTapCheck(false)
        }
        key(3);key(7);key(0)
        try await Task.sleep(nanoseconds:370_000_000)
        check(RingWindow.moves.count == after+2 && keys == SimulatedChat.keys && clicks == SimulatedChat.clicks &&
              switches == NSRunningApplication.switches && !bt.recording,"mixed ring and white press cannot submit, switch or record")
        let before = RingWindow.moves.count
        for code:UInt8 in [4,4,3,6,5] { key(code);key(0) }
        check(RingWindow.moves.dropFirst(before).map(\.0) == [.down,.down,.up,.right,.left],
              "all four directions remain wheel-only on repeated presses")
        check(keys == SimulatedChat.keys && clicks == SimulatedChat.clicks &&
              !bt.recording && switches == NSRunningApplication.switches,
              "scrolling never types, clicks, switches apps or records")
        let app=NSWorkspace.shared.frontmostApplication!
        let originalBundle=app.bundleIdentifier
        let minimized=FocusedWindow.minimized
        let scrollCount=RingWindow.moves.count
        let stamp=uptime()
        app.bundleIdentifier="com.microsoft.Powerpoint"
        SlideShowWindow.active=true
        SlideShowWindow.sent=[]
        key(6);key(6)
        try await Task.sleep(nanoseconds:400_000_000)
        key(0);key(5);key(0)
        hid.key(11,stamp+1);hid.key(0,stamp+1.16)
        if sender.ringOnly {
            check(SlideShowWindow.sent.isEmpty && RingWindow.moves.count>scrollCount,
                  "wheel-only tests never advance or exit a slide show")
        } else {
            check(SlideShowWindow.sent == [.next,.previous,.exit] && RingWindow.moves.count==scrollCount,
                  "one slide step per press even on hold, back exits with no wheel or repeat")
            hid.key(11,stamp+2);FocusedWindow.number+=1;hid.key(0,stamp+2.1)
            hid.key(11,stamp+3);hid.key(0,stamp+4.2)
            hid.key(11,stamp+5);SlideShowWindow.active=false;hid.key(0,stamp+5.2)
            SlideShowWindow.active=true
            granted=false;key(6);key(0);hid.key(11,stamp+6);hid.key(0,stamp+6.2);granted=true
            check(SlideShowWindow.sent.count==3 && FocusedWindow.minimized==minimized,
                  "changed window, ended show, long Back and lost permission never exit or minimize")
            app.bundleIdentifier="com.google.Chrome"
            key(6);key(0);hid.key(11,stamp+7);hid.key(0,stamp+7.15)
            check(SlideShowWindow.sent.suffix(2)==[.next,.exit] && RingWindow.moves.count==scrollCount,
                  "web show uses the same remote mapping without scrolling or editing")
            sender.setTapCheck(true)
            key(5);key(0);hid.key(11,stamp+8);hid.key(0,stamp+8.1)
            check(sender.checkTapsOnly && SlideShowWindow.sent.count==5,"tap-check never drives a presentation")
            sender.setTapCheck(false)
            app.bundleIdentifier=ChatTarget.codexBundle
            key(6);key(0);key(5);key(0);hid.key(11,stamp+9);hid.key(0,stamp+9.15)
            check(SlideShowWindow.sent.count==8 && SlideShowWindow.sent.suffix(3)==[.next,.previous,.exit] &&
                  RingWindow.moves.count==scrollCount && FocusedWindow.minimized==minimized,
                  "Codex presentation takes priority over chat caret, scrolling and Back editing")
        }
        SlideShowWindow.active=false
        SimulatedWindow.closeFixture()
        let quits=app.quitRequests
        let hides=app.hideRequests
        let requests=NSWorkspace.shared.bluetoothRequests
        func holdKey(_ code:UInt8,_ t:Double,_ duration:Double) {hid.key(code,t);hid.key(0,t+duration)}
        holdKey(17,stamp+12,0.85)
        holdKey(1,stamp+14,2.85)
        check(app.quitRequests==quits && app.hideRequests==hides && SimulatedWindow.closedWindows==0 && NSWorkspace.shared.bluetoothRequests==requests,
              "short presses leave apps and pairing alone")
        hid.key(17,stamp+18)
        let otherApp=NSRunningApplication()
        NSWorkspace.shared.frontmostApplication=otherApp
        hid.key(0,stamp+19)
        check(app.hideRequests==hides && otherApp.hideRequests==0,"changed front app cancels the hide request")
        NSWorkspace.shared.frontmostApplication=app
        hid.key(17,stamp+20);hid.key(17,stamp+21)
        check(app.hideRequests==hides,"held source key waits for release")
        hid.key(0,stamp+21.2);hid.key(0,stamp+21.3)
        holdKey(1,stamp+22,3.0)
        let count=sender.ringOnly ? 0 : 1
        check(app.quitRequests==quits && app.hideRequests==hides+count &&
              SimulatedWindow.closedWindows==0 && NSWorkspace.shared.bluetoothRequests==requests+count,
              sender.ringOnly ? "bottom actions blocked during ring-only tests" : "one app hide and one Settings request from full holds")
        if !sender.ringOnly {
            NSWorkspace.shared.frontmostApplication=nil
            holdKey(17,stamp+24,0.16)
            check(NSRunningApplication.lastSwitch == app.processIdentifier && !app.isHidden &&
                  app.quitRequests == quits && SimulatedWindow.raisedWindows==1,
                  "a source tap after focus loss raises the exact hidden window")
            NSWorkspace.shared.frontmostApplication=app
            sender.setTapCheck(true)
            holdKey(17,stamp+26,1.2);holdKey(1,stamp+28,3.1)
            check(app.hideRequests==hides+1 && app.quitRequests==quits &&
                  SimulatedWindow.closedWindows==0 && NSWorkspace.shared.bluetoothRequests==requests+1,
                  "bottom actions blocked in tap-check mode")
            sender.setTapCheck(false)
            holdKey(17,stamp+32,1.2)
            NSWorkspace.shared.frontmostApplication=otherApp
            holdKey(11,stamp+34,0.14)
            check(!app.isHidden && NSRunningApplication.lastSwitch == app.processIdentifier &&
                  SimulatedWindow.raisedWindows==2 && sender.label.contains("已请求恢复刚才的应用画面"),
                  "short Back also restores the app hidden by the Input key")
            NSWorkspace.shared.frontmostApplication=app
        }
        SimulatedWindow.closeFixture(false)
        app.bundleIdentifier=originalBundle
        let beforeDisconnect = RingWindow.moves.count
        let workspace = NSWorkspace.shared, initial = workspace.overviewRequests, start = uptime()
        let switchesBeforeOverview = NSRunningApplication.switches
        if !sender.ringOnly {
            let before = QuickScreenshot.opened
            holdKey(10,start-0.98,0.09)
            hid.key(10,start-0.74);hid.key(10,start-0.70)
            check(workspace.overviewRequests == initial && QuickScreenshot.opened == before,
                  "the first Home tap waits without flashing Mission Control")
            hid.key(0,start-0.60);hid.key(0,start-0.59)
            holdKey(10,start-0.48,0.08)
            try await Task.sleep(nanoseconds:420_000_000)
            check(workspace.overviewRequests == initial && QuickScreenshot.opened == before+1 &&
                  !sender.pointerMode && !bt.recording && SimulatedChat.keys == keys,
                  "two Home taps copy one screen and a stray third tap cannot open the overview or send")
        }
        let shots = QuickScreenshot.opened
        hid.key(10,start);hid.key(10,start+0.1)
        check(workspace.overviewRequests == initial,"Home waits until release")
        hid.key(0,start+0.2);hid.key(0,start+0.21)
        if sender.ringOnly {
            check(workspace.overviewRequests == initial,"ring-only mode ignores Home")
        } else {
            try await Task.sleep(nanoseconds:420_000_000)
            check(workspace.overviewRequests == initial+1 && QuickScreenshot.opened == shots,
                  "one Home tap opens native Mission Control after the double-tap window")
            holdKey(10,start+0.5,0.07)
            holdKey(10,start+0.65,0.08)
            check(QuickScreenshot.opened == shots+1 && workspace.overviewRequests == initial+1 &&
                  NSRunningApplication.switches == switchesBeforeOverview,
                  "double Home captures Mission Control without selecting or switching windows")
            hid.key(10,start+1.1);hid.key(0,start+1.2)
            try await Task.sleep(nanoseconds:420_000_000)
            check(workspace.overviewRequests == initial+1,"second discrete Home tap closes the overview")
            workspace.overviewAvailable = false
            hid.key(10,start+2);hid.key(0,start+2.2)
            try await Task.sleep(nanoseconds:420_000_000)
            check(workspace.overviewRequests == initial+2 && sender.label.contains("无法打开调度中心"),
                  "unavailable overview reports that it could not open")
            workspace.overviewAvailable = true
            granted = false
            hid.key(10,start+3);hid.key(0,start+3.2)
            granted = true
            check(workspace.overviewRequests == initial+2,"Home is blocked when accessibility is revoked")
        }
        check(keys == SimulatedChat.keys && clicks == SimulatedChat.clicks && !bt.recording &&
              switchesBeforeOverview == NSRunningApplication.switches && beforeDisconnect == RingWindow.moves.count &&
              sender.dailyActive && sender.whiteFolder == dir,
              "Home never types, confirms, scrolls, records, switches AI or changes the daily profile")
        if !sender.ringOnly {
            let other = NSRunningApplication(pid:1901)
            let below = NSRunningApplication(pid:1902)
            workspace.otherApps = [other,below]
            holdKey(10,start+3.40,0.08)
            holdKey(6,start+3.54,0.08)
            check(workspace.overviewRequests == initial+3 && sender.label.contains("选中窗口") &&
                  RingWindow.moves.count == beforeDisconnect && QuickScreenshot.opened == shots+1,
                  "immediate Home then Right selects a window without scrolling or capturing")
            holdKey(11,start+3.68,0.10)
            holdKey(10,start+4,0.15)
            try await Task.sleep(nanoseconds:420_000_000)
            workspace.notificationCenter.post(name:NSWorkspace.didActivateApplicationNotification,object:nil,
                                              userInfo:[NSWorkspace.applicationUserInfoKey:app])
            try await Task.sleep(nanoseconds:15_000_000)
            holdKey(7,start+4.5,0.16)
            check(NSRunningApplication.switches == switchesBeforeOverview && SimulatedChat.keys == keys,
                  "white confirms nothing before a native thumbnail is selected")
            holdKey(6,start+5,0.10)
            holdKey(6,start+5.5,0.10)
            holdKey(7,start+6,0.16)
            check(NSRunningApplication.switches == switchesBeforeOverview+1 && NSRunningApplication.lastSwitch == other.processIdentifier &&
                  SimulatedChat.keys == keys &&
                  RingWindow.moves.count == beforeDisconnect && !bt.recording,
                  "inside Mission Control Right selects and white activates a thumbnail without sending")
            holdKey(10,start+6.35,0.15)
            holdKey(11,start+6.65,0.12)
            check(sender.label.contains("正在退出调度中心") && SimulatedChat.keys == keys,
                  "short Back exits Mission Control without editing the original window")
            holdKey(10,start+7.0,0.12)
            holdKey(17,start+7.30,0.12)
            check(sender.label.contains("正在退出调度中心") && !app.isHidden,
                  "short Input leaves Mission Control without hiding or switching the underlying app")
            RemoteAppOverview.feiguIsFrontmost = false
            holdKey(14,start+7.65,0.12)
            holdKey(14,start+8.30,0.12)
            check(sender.label.contains("已收起飞咕窗口") && !RemoteAppOverview.feiguIsFrontmost,
                  "a second YouTube tap minimizes Feigu without quitting")
            hid.key(12,start+8.80);hid.key(12,start+8.86)
            check(MacSoundKey.sent.isEmpty && RemoteZoomAction.actions.isEmpty,"holding the volume rocker starts neither action on key-down")
            hid.key(0,start+8.92);hid.key(0,start+8.94)
            holdKey(13,start+9.30,0.12)
            holdKey(8,start+9.52,0.12)
            check(MacSoundKey.sent == [.louder,.quieter,.mute] && RemoteZoomAction.actions.isEmpty &&
                  QuickScreenshot.opened == shots+1 && !bt.recording,
                  "short volume and mute taps control Mac audio once, without zoom, screenshot or recording")
            holdKey(12,start+9.75,0.60)
            holdKey(13,start+10.50,1.10)
            check(RemoteZoomAction.actions == [.increase,.decrease] && MacSoundKey.sent == [.louder,.quieter,.mute],
                  "long volume presses zoom in and out without changing playback volume")
            hid.key(12,start+11.75)
            workspace.frontmostApplication = other
            hid.key(0,start+12.55)
            check(RemoteZoomAction.actions == [.increase,.decrease] && MacSoundKey.sent == [.louder,.quieter,.mute],
                  "a volume hold spanning a focus change cannot zoom the new app or adjust audio")
            workspace.otherApps = [app]
            workspace.notificationCenter.post(name:NSWorkspace.didActivateApplicationNotification,object:nil,
                                              userInfo:[NSWorkspace.applicationUserInfoKey:other])
            try await Task.sleep(nanoseconds:15_000_000)
            holdKey(17,uptime(),0.16)
            check(NSRunningApplication.lastSwitch == app.processIdentifier && other.quitRequests == 0,
                  "a source tap returns from the selected app without quitting it")
            workspace.frontmostApplication = app
            workspace.otherApps = [other]
            workspace.notificationCenter.post(name:NSWorkspace.didActivateApplicationNotification,object:nil,
                                              userInfo:[NSWorkspace.applicationUserInfoKey:app])
            try await Task.sleep(nanoseconds:15_000_000)
            holdKey(17,uptime(),0.16)
            check(NSRunningApplication.lastSwitch == other.processIdentifier && app.quitRequests == quits,
                  "a second source tap switches back without another quit request")
            workspace.frontmostApplication = app
            workspace.otherApps = [other,below]
            let beforeVertical = NSRunningApplication.switches
            let verticalStart = start+12
            holdKey(10,verticalStart,0.15)
            holdKey(6,verticalStart+0.45,0.12)
            holdKey(4,verticalStart+0.85,0.12)
            holdKey(7,verticalStart+1.25,0.12)
            check(NSRunningApplication.switches==beforeVertical+1 &&
                  NSRunningApplication.lastSwitch==below.processIdentifier && RingWindow.moves.count==beforeDisconnect,
                  "Down selects the thumbnail below without scrolling the underlying window")
            holdKey(10,verticalStart+1.75,0.12)
            holdKey(3,verticalStart+2.17,0.12)
            holdKey(3,verticalStart+2.55,0.12)
            holdKey(7,verticalStart+2.95,0.12)
            check(NSRunningApplication.switches==beforeVertical+2 &&
                  NSRunningApplication.lastSwitch==app.processIdentifier && SimulatedChat.keys==keys,
                  "Up moves from the lower thumbnail to the upper one without sending text")
            app.bundleIdentifier="com.apple.finder"
            holdKey(10,start+16.3,1.3)
            holdKey(3,start+18.1,0.1)
            holdKey(6,start+18.5,0.1)
            check(DesktopPointer.moves.suffix(2)==[.up,.right] &&
                  RingWindow.moves.count==beforeDisconnect && SimulatedChat.keys==keys,
                  "holding Home enables pointer movement in Finder without scrolling or typing")
            let pointerClicks = DesktopPointer.clicks.count
            holdKey(7,start+18.65,0.10)
            check(DesktopPointer.clicks.count==pointerClicks+1 &&
                  DesktopPointer.clicks.last==DesktopPointer.location && SimulatedChat.keys==keys && !bt.recording,
                  "White in global pointer mode clicks once without typing or recording")
            let beforeTap = DesktopPointer.moves.count
            let tapDown = uptime()
            holdKey(5,tapDown,0.044)
            for offset in [0.24,1.05,1.142] { hid.key(0,tapDown+offset) }
            try await Task.sleep(nanoseconds:180_000_000)
            check(DesktopPointer.moves.count == beforeTap+1 && DesktopPointer.steps.last == RingDirection.pointerTapStep,
                  "a 44 ms left press with extra all-up reports stays a single fine step without drift")
            for direction in [RingDirection.left,.right] {
                let first = DesktopPointer.moves.count
                key(direction.rawValue)
                try await Task.sleep(nanoseconds:125_000_000)
                key(0)
                check(DesktopPointer.moves.count >= first+2,
                      "pointer \(direction.symbol) starts repeating before the old 140 ms delay")
            }
            for direction in RingDirection.allCases {
                let first = DesktopPointer.moves.count
                key(direction.rawValue)
                try await Task.sleep(nanoseconds:360_000_000)
                key(0)
                let stopped = DesktopPointer.moves.count
                let steps = Array(DesktopPointer.steps[first..<stopped])
                try await Task.sleep(nanoseconds:70_000_000)
                check(steps.count >= 3 && (steps.first ?? 0) == RingDirection.pointerTapStep &&
                      (steps.last ?? 0) > RingDirection.pointerTapStep &&
                      DesktopPointer.moves[first..<stopped].allSatisfy { $0 == direction } &&
                      DesktopPointer.moves.count==stopped,
                      "holding the pointer ring accelerates \(direction.symbol) and release stops it")
            }
            for direction in [RingDirection.left,.right] {
                let first = DesktopPointer.moves.count
                key(direction.rawValue)
                try await Task.sleep(nanoseconds:20_000_000)
                hid.report(2,[2,0,0,0],uptime())
                try await Task.sleep(nanoseconds:200_000_000)
                let mid = DesktopPointer.moves.count
                hid.report(1,[1,0,direction.rawValue],uptime())
                hid.report(2,[0,0],uptime())
                try await Task.sleep(nanoseconds:180_000_000)
                key(0)
                let end = DesktopPointer.moves.count
                try await Task.sleep(nanoseconds:70_000_000)
                check(mid > first+1 && end > mid && DesktopPointer.moves.count == end &&
                      DesktopPointer.steps[end-1] > DesktopPointer.steps[mid-1] &&
                      DesktopPointer.moves[first..<end].allSatisfy { $0 == direction } &&
                      DesktopPointer.clicks.count == pointerClicks+1 && SimulatedChat.keys == keys,
                      "pointer \(direction.symbol) keeps accelerating through neutral consumer reports and stops on ring release")
            }
            let beforeActivate = DesktopPointer.moves.count
            key(5)
            workspace.notificationCenter.post(name:NSWorkspace.didActivateApplicationNotification,object:nil,
                                              userInfo:[NSWorkspace.applicationUserInfoKey:app])
            try await Task.sleep(nanoseconds:280_000_000)
            check(DesktopPointer.moves.count >= beforeActivate+3,
                  "a redundant activation of the same app does not stop a left pointer hold")
            workspace.frontmostApplication = other
            workspace.notificationCenter.post(name:NSWorkspace.didActivateApplicationNotification,object:nil,
                                              userInfo:[NSWorkspace.applicationUserInfoKey:other])
            try await Task.sleep(nanoseconds:50_000_000)
            let afterSwitch = DesktopPointer.moves.count
            try await Task.sleep(nanoseconds:90_000_000)
            key(0)
            check(DesktopPointer.moves.count == afterSwitch,"a real app change still stops a held pointer")
            workspace.frontmostApplication = app
            app.bundleIdentifier="com.microsoft.Powerpoint"
            let pointerCount = DesktopPointer.moves.count
            let slideCount = SlideShowWindow.sent.count
            SlideShowWindow.active = true
            holdKey(10,start+18.8,0.10)
            hid.key(10,start+19.23);hid.key(10,start+19.26)
            try await Task.sleep(nanoseconds:380_000_000)
            check(QuickScreenshot.opened == shots+1 && sender.pointerMode,
                  "a second Home down stops the single timer, repeat reports do not capture early")
            hid.key(0,start+19.35);hid.key(0,start+19.36)
            check(QuickScreenshot.opened == shots+2 &&
                  DesktopPointer.moves.count == pointerCount && SlideShowWindow.sent.count == slideCount &&
                  sender.label == "整屏已复制 · 按 ⌘V 粘贴","one screenshot on release without moving the pointer or changing slides")
            for direction in [RingDirection.right,.left] {
                let first = DesktopPointer.moves.count
                key(direction.rawValue)
                try await Task.sleep(nanoseconds:320_000_000)
                key(0)
                let end = DesktopPointer.moves.count
                try await Task.sleep(nanoseconds:60_000_000)
                check(SlideShowWindow.sent.count == slideCount && end >= first+3 &&
                      DesktopPointer.moves.count == end &&
                      DesktopPointer.moves[first..<end].allSatisfy { $0 == direction },
                      "holding \(direction.symbol) accelerates the pointer over a slideshow without changing slides or coasting")
            }
            holdKey(10,start+19.75,1.3)
            holdKey(6,start+21.1,0.12)
            check(SlideShowWindow.sent.count==slideCount+1 && SlideShowWindow.sent.last == .next,
                  "leaving pointer mode restores slideshow navigation")
            SlideShowWindow.active = false
            workspace.notificationCenter.post(name:NSWorkspace.didActivateApplicationNotification,object:nil,
                                              userInfo:[NSWorkspace.applicationUserInfoKey:app])
            try await Task.sleep(nanoseconds:170_000_000)
            check(SlideShowWindow.playLocations.last==app.processIdentifier,
                  "activating PowerPoint requests positioning on its slide-show control")
            SlideShowWindow.playButton = AXUIElement("AXRadioButton")
            holdKey(7,start+21.4,0.12)
            SlideShowWindow.playButton = nil
            check(DesktopPointer.clicks.count==pointerClicks+2 && SimulatedChat.keys==keys && !bt.recording,
                  "With pointer mode off, White clicks the hovered PowerPoint Slide Show control")
            let shows = RemoteAppOverview.opensFeigu
            holdKey(14,start+21.7,1.3)
            check(SlideShowWindow.restores==1 && RemoteAppOverview.opensFeigu==shows &&
                  SimulatedChat.keys==keys,
                  "holding YouTube returns to the remembered PPT without opening Feigu or typing")
            holdKey(10,start+23.4,1.3)
            app.bundleIdentifier=ChatTarget.codexBundle
            SimulatedChat.codex()
            SimulatedChat.typeDraft("鼠标模式下的测试草稿")
            holdKey(8,start+24.8,1.1)
            check(QuickScreenshot.opened == shots+2 && MacSoundKey.sent == [.louder,.quieter,.mute],
                  "a long idle Mute press neither captures nor changes audio")
            holdKey(10,start+26,0.1)
            hid.key(10,start+26.2)
            workspace.frontmostApplication=other
            hid.key(0,start+26.3)
            workspace.frontmostApplication=app
            check(QuickScreenshot.opened == shots+2,"a changed foreground app cancels an armed screenshot")
            holdKey(10,start+26.5,0.11)
            holdKey(10,start+26.75,0.11)
            check(QuickScreenshot.opened == shots+3 && SimulatedChat.text == "鼠标模式下的测试草稿" &&
                  DesktopPointer.clicks.count==pointerClicks+2 && SimulatedChat.keys==keys && !bt.recording,
                  "double Home captures without sending a focused draft, recording or clicking")
            holdKey(7,uptime(),0.12)
            for _ in 0..<90 where !SimulatedChat.text.isEmpty {
                try await Task.sleep(nanoseconds:10_000_000)
            }
            try await Task.sleep(nanoseconds:500_000_000)
            check(SimulatedChat.text.isEmpty && DesktopPointer.clicks.count==pointerClicks+2 &&
                  SimulatedChat.keys==keys+[true,false],
                  "White confirms a focused Codex draft even with pointer mode on")
            holdKey(10,start+28,1.3)
            app.bundleIdentifier=originalBundle
            workspace.otherApps = []
        }
        key(4)
        bt.disconnectFake()
        try await Task.sleep(nanoseconds:400_000_000)
        check(RingWindow.moves.count == beforeDisconnect+1 && !sender.dailyActive,"link loss interrupts a held ring")
    }
    @MainActor static func ordinaryDictation(dir:URL) async throws {
        let suite = "ChatLive-" + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let launch=LaunchConnection(defaults:prefs), id=UUID()
        launch.remember(id)
        // Simulate an upgrade with both independent preferences previously on.
        prefs.set(id.uuidString,forKey:"preferLiveVoiceRemote")
        launch.rememberDaily(id)
        launch.rememberSkyRelay(id)
        let bt=BluetoothManager(launch:launch)
        let model=CaptureModel(bluetooth:bt,location:selectedFolder(dir,defaults:prefs))
        let sender=model.sender
        defer { sender.shutdown();bt.flush() }
        func wait(_ condition:()->Bool) async throws {
            for _ in 0..<250 {
                if condition() { return }
                try await Task.sleep(nanoseconds:10_000_000)
            }
            check(false,"live chat timed out · \(sender.label)")
        }
        bt.connectFake(id)
        try await wait { sender.dailyActive }
        let keys = SimulatedChat.keys, clicks = SimulatedChat.clicks
        for (app,control,prior) in [("ChatGPT","Start Voice",""), ("ChatGPT","Dictate","保留"),
                                    ("Codex","Start voice",""), ("豆包","语音通话","")] {
            SimulatedChat.chatGPTWeb(prior)
            if app == "Codex" { SimulatedChat.codex() }
            if app == "豆包" { SimulatedChat.doubaoWeb() }
            SimulatedChat.liveButton(control)
            let start=uptime()
            bt.skyStart(start)
            try await Task.sleep(nanoseconds:160_000_000)
            check(SkyRenderer.current==nil && !sender.skyVoice && SimulatedChat.clicks==clicks,
                  app+" never opens live audio on black hold with a legacy preference")
            bt.skyRelease(start)
            try await wait { SimulatedChat.text.contains("模拟听写") }
            try await wait { sender.idleForDaily }
            check(SimulatedChat.text.hasPrefix(prior) && SimulatedChat.keys==keys && SimulatedChat.clicks==clicks &&
                  SkyRenderer.current==nil && launch.skyRelayRemote==id,
                  app+" only inserts a draft on release, preserving the Skydive choice")
        }
        guard let hid=CenterKeyHID.current else { fatalError("No mock daily remote") }
        MessengerFixture.windowOnlyWeChat()
        MessengerFixture.checkingStructure=true
        bt.simulateAudio(white:false,at:uptime())
        try await wait { sender.idleForDaily && sender.unsavedTranscript=="模拟听写" }
        check(WeChatPreviewPanel.text=="模拟听写" && SimulatedChat.text.isEmpty &&
              SimulatedChat.keys==keys && SimulatedChat.clicks==clicks,
              "WeChat with window controls only previews on release, without writing or sending")
        let click=WeChatPreviewPanel.fill
        click?()
        click?()
        try await wait { sender.idleForDaily }
        check(SimulatedChat.text=="模拟听写" && WeChatPreviewPanel.text==nil &&
              SimulatedChat.keys==keys && SimulatedChat.clicks==clicks,
              "a deliberate WeChat preview click types the shown words just once and never presses Return")
        sender.discardTranscript()
        MessengerFixture.checkingStructure=false
        func preview() async throws {
            MessengerFixture.windowOnlyWeChat()
            bt.simulateAudio(white:false,at:uptime())
            try await wait { sender.idleForDaily && WeChatPreviewPanel.text != nil }
        }
        try await preview()
        let oldClick=WeChatPreviewPanel.fill
        let workspace=NSWorkspace.shared
        let wechat=workspace.frontmostApplication
        let other=NSRunningApplication(pid:1902)
        workspace.frontmostApplication=other
        workspace.notificationCenter.post(name:NSWorkspace.didActivateApplicationNotification,
            object:nil,userInfo:[NSWorkspace.applicationUserInfoKey:other])
        try await Task.sleep(nanoseconds:80_000_000)
        workspace.frontmostApplication=wechat
        oldClick?()
        try await Task.sleep(nanoseconds:120_000_000)
        check(WeChatPreviewPanel.text==nil && sender.unsavedTranscript=="模拟听写" &&
              SimulatedChat.text.isEmpty && SimulatedChat.keys==keys,
              "switching apps invalidates a WeChat preview even after returning, copy remains available")
        sender.discardTranscript()
        try await preview()
        let cancelled=WeChatPreviewPanel.fill
        WeChatPreviewPanel.cancel?()
        cancelled?()
        check(sender.unsavedTranscript==nil && WeChatPreviewPanel.text==nil &&
              SimulatedChat.keys==keys && SimulatedChat.text.isEmpty,"cancel discards the preview and invalidates its button")
        try await preview()
        SimulatedWindow.closeFixture()
        WeChatPreviewPanel.fill?()
        try await wait { sender.idleForDaily }
        check(SimulatedChat.text.isEmpty && sender.unsavedTranscript=="模拟听写" && SimulatedChat.keys==keys,
              "opening another window in the same WeChat process cannot retarget a preview")
        SimulatedWindow.closeFixture(false)
        sender.discardTranscript()
        try await preview()
        MessengerFixture.focusSearch()
        WeChatPreviewPanel.fill?()
        try await wait { sender.idleForDaily }
        check(SimulatedChat.text.isEmpty && SimulatedChat.keys==keys && sender.unsavedTranscript=="模拟听写",
              "a known search field blocks WeChat insertion even after the user clicks")
        sender.discardTranscript()
        MessengerFixture.configure(ChatTarget.weChatBundle,body:"保留")
        bt.simulateAudio(white:false,at:uptime())
        try await wait { sender.idleForDaily && WeChatPreviewPanel.text != nil }
        MessengerFixture.selectAll()
        WeChatPreviewPanel.fill?()
        try await wait { sender.idleForDaily }
        check(SimulatedChat.text=="保留" && SimulatedChat.keys==keys,
              "a visible selection is not overwritten by WeChat dictation")
        sender.discardTranscript()
        MessengerFixture.configure(ChatTarget.weChatBundle)
        bt.simulateAudio(white:false,at:uptime())
        try await wait { sender.idleForDaily && WeChatPreviewPanel.text != nil }
        MessengerFixture.changeChatOnNextKey()
        WeChatPreviewPanel.fill?()
        try await wait { sender.idleForDaily }
        check(SimulatedChat.text=="模" && sender.unsavedTranscript=="模拟听写" && SimulatedChat.keys==keys,
              "stop mid-sentence on an exposed conversation change without retrying or submitting")
        sender.discardTranscript()
        MessengerFixture.dictation="下午 3 点在 A 区见。\n请带上材料，\u{2028}到场后给我留言。"
        let expected="下午 3 点在 A 区见。 请带上材料， 到场后给我留言。"
        try await preview()
        let shown=WeChatPreviewPanel.text
        WeChatPreviewPanel.fill?()
        try await wait { sender.idleForDaily }
        check(shown==expected && SimulatedChat.text==expected && SimulatedChat.keys==keys &&
              SimulatedChat.clicks==clicks,"Chinese, numbers, punctuation and line breaks preview and type identically without Return")
        MessengerFixture.dictation="模拟听写"
        sender.discardTranscript()
        // Direct insert is opt-in and must work even without an AX composer.
        sender.setWeChatDirect(true)
        MessengerFixture.windowOnlyWeChat()
        MessengerFixture.checkingStructure=true
        MessengerFixture.dictation="今天下午三点，我们在会议室碰面。请带上材料，到场后给我留言。"
        let black=uptime()
        bt.skyStart(black)
        try await Task.sleep(nanoseconds:150_000_000)
        check(SimulatedChat.text.isEmpty && WeChatPreviewPanel.text==nil,"direct mode waits for Black release")
        bt.skyRelease(black)
        try await wait { sender.idleForDaily }
        check(SimulatedChat.text=="今天下午三点，我们在会议室碰面。请带上材料，到场后给我留言。" &&
              WeChatPreviewPanel.text==nil && SimulatedChat.keys==keys && SimulatedChat.clicks==clicks,
              "remembered WeChat direct mode inserts a sentence on Black release with no click or Return")
        MessengerFixture.checkingStructure=false
        MessengerFixture.dictation="模拟听写"
        for event in [CGEventType.leftMouseDown,.keyDown] {
            MessengerFixture.windowOnlyWeChat()
            let started=uptime()
            bt.skyStart(started)
            try await Task.sleep(nanoseconds:120_000_000)
            CGEventSource.testCounts[event,default:0] += 1
            bt.skyRelease(started)
            try await wait { sender.idleForDaily }
            check(WeChatPreviewPanel.text=="模拟听写" && SimulatedChat.text.isEmpty &&
                  SimulatedChat.keys==keys,"a click or keystroke during Black hold falls back to preview")
            WeChatPreviewPanel.cancel?()
        }
        // A direct-entry preference on its own never authorizes Return.
        MessengerFixture.configure(ChatTarget.weChatBundle,body:"待核对")
        let white=uptime()
        hid.key(7,white);hid.key(0,white+0.14)
        try await Task.sleep(nanoseconds:700_000_000)
        check(SimulatedChat.text=="待核对" && SimulatedChat.keys==keys && sender.label.contains("手动发送"),
              "WeChat direct insertion alone cannot send even with an accessible composer")
        // Only the physical remote can confirm a fresh direct-entry draft.
        func dictateWeChat() async throws {
            MessengerFixture.windowOnlyWeChat()
            bt.simulateAudio(white:false,at:uptime())
            try await wait { sender.idleForDaily && SimulatedChat.text=="模拟听写" }
        }
        func tapWeChat() async throws {
            let down=uptime()
            hid.key(7,down)
            hid.key(0,down+0.14)
            try await Task.sleep(nanoseconds:680_000_000)
        }
        MessengerFixture.checkingStructure=true
        sender.setWeChatWhite(true)
        try await dictateWeChat()
        check(SimulatedChat.keys==keys && SimulatedChat.clicks==clicks,
              "WeChat opt-in never posts Return on Black release")
        try await tapWeChat()
        check(SimulatedChat.keys==keys+[true,false] && SimulatedChat.text.isEmpty && SimulatedChat.clicks==clicks,
              "opted-in WeChat posts one plain Return pair only on a fresh physical White tap")
        try await tapWeChat()
        check(SimulatedChat.keys==keys+[true,false] && SimulatedChat.clicks==clicks,
              "a second White tap cannot reuse the WeChat draft")
        let afterReturn=SimulatedChat.keys
        sender.setTapCheck(true)
        try await dictateWeChat()
        try await tapWeChat()
        check(sender.label.contains("核对通过") && sender.label.contains("未发送") &&
              SimulatedChat.keys==afterReturn && SimulatedChat.text=="模拟听写",
              "WeChat dry check verifies the route without inspecting text or posting Return")
        try await dictateWeChat()
        sender.setTapCheck(false)
        try await tapWeChat()
        check(SimulatedChat.keys==afterReturn,"leaving check mode cannot submit the test draft")
        for event in [CGEventType.leftMouseDown,.keyDown,.flagsChanged] {
            try await dictateWeChat()
            CGEventSource.testCounts[event,default:0] += 1
            try await tapWeChat()
            check(SimulatedChat.keys==afterReturn && SimulatedChat.text=="模拟听写",
                  "an intervening click, key or shortcut invalidates White in window-only WeChat")
        }
        try await dictateWeChat()
        let held=uptime()
        hid.key(7,held)
        CGEventSource.testCounts[.leftMouseDown,default:0] += 1
        hid.key(0,held+0.14)
        try await Task.sleep(nanoseconds:680_000_000)
        check(SimulatedChat.keys==afterReturn,"a click while White is down blocks the matching release")
        try await dictateWeChat()
        workspace.frontmostApplication=other
        workspace.notificationCenter.post(name:NSWorkspace.didActivateApplicationNotification,
            object:nil,userInfo:[NSWorkspace.applicationUserInfoKey:other])
        try await Task.sleep(nanoseconds:80_000_000)
        workspace.frontmostApplication=wechat
        try await tapWeChat()
        check(SimulatedChat.keys==afterReturn,"switching away and back cancels WeChat confirmation")
        try await dictateWeChat()
        SimulatedWindow.closeFixture()
        try await tapWeChat()
        SimulatedWindow.closeFixture(false)
        check(SimulatedChat.keys==afterReturn,"another window of the same WeChat PID cannot receive Return")
        MessengerFixture.checkingStructure=false
        MessengerFixture.configure(ChatTarget.weChatBundle)
        bt.simulateAudio(white:false,at:uptime())
        try await wait { sender.idleForDaily && SimulatedChat.text=="模拟听写" }
        MessengerFixture.select(AXUIElement("AXRow"))
        try await tapWeChat()
        check(SimulatedChat.keys==afterReturn,"a visible WeChat conversation change invalidates confirmation")
        for bundle in [ChatTarget.weComBundle] {
            let startCount=SimulatedChat.keys.count
            MessengerFixture.configure(bundle)
            bt.simulateAudio(white:false,at:uptime())
            try await wait { sender.idleForDaily && SimulatedChat.text == "模拟听写" }
            check(SimulatedChat.keys.count==startCount && SimulatedChat.clicks==clicks && !sender.skyVoice,
                  "native chat release never sends or activates a microphone session")
            bt.blackTap(uptime())
            try await wait { sender.idleForDaily && sender.label.contains("黑键只听写") }
            check(SimulatedChat.keys.count==startCount && SimulatedChat.text=="模拟听写",
                  "black tap cannot send personal messages")
            sender.setTapCheck(true)
            MessengerFixture.checkingStructure=true
            let dry=uptime()
            hid.key(7,dry);hid.key(0,dry+0.14)
            try await wait { sender.idleForDaily && sender.label.contains("核对通过") }
            MessengerFixture.checkingStructure=false
            check(SimulatedChat.keys.count==startCount && SimulatedChat.text=="模拟听写",
                  "test mode checks chat controls without reading a draft or sending")
            sender.setTapCheck(false)
            // A 140 ms tap starts a 500 ms lockout at release. Exercise actual
            // confirmation, not the transport's shorter-interval rejection.
            try await Task.sleep(nanoseconds:680_000_000)
            let old=uptime()
            hid.key(7,old)
            MessengerFixture.select(AXUIElement("AXRow"))
            hid.key(0,old+0.14)
            try await wait { sender.idleForDaily && sender.label.contains("未发送") }
            check(SimulatedChat.keys.count==startCount && SimulatedChat.text=="模拟听写",
                  "recipient changed across a white press blocks sending")
            try await Task.sleep(nanoseconds:680_000_000)
            MessengerFixture.configure(bundle,body:"确认后的正文")
            let fresh=uptime()
            hid.key(7,fresh);hid.key(0,fresh+0.14)
            try await wait { sender.idleForDaily && SimulatedChat.text.isEmpty }
            check(SimulatedChat.keys.count==startCount+2 && SimulatedChat.clicks==clicks,
                  "fresh white tap submits the reviewed text once")
            MessengerFixture.configure(bundle)
            MessengerFixture.select(nil)
            bt.simulateAudio(white:false,at:uptime())
            try await wait { sender.unsavedTranscript=="模拟听写" && sender.idleForDaily }
            check(SimulatedChat.text.isEmpty && SimulatedChat.keys.count==startCount+2 &&
                  SimulatedChat.clicks==clicks && !model.canReleaseRemote,
                  "without a selected conversation the transcript stays in Feigu only")
            sender.discardTranscript()
        }
        sender.shutdown()
        bt.flush()
        func relaunch(_ device:UUID,expectDirect:Bool,expectWhite:Bool?=nil) async throws {
            let saved=LaunchConnection(defaults:prefs)
            saved.remember(device)
            saved.rememberDaily(device)
            let transport=BluetoothManager(launch:saved)
            let app=CaptureModel(bluetooth:transport,location:selectedFolder(dir,defaults:prefs))
            defer { app.sender.shutdown();transport.flush() }
            transport.connectFake(device)
            try await wait { app.sender.dailyActive }
            check(app.sender.weChatDirect==expectDirect,"WeChat direct setting survives launch for the opted-in remote only")
            check(app.sender.weChatWhite==(expectWhite ?? expectDirect),"WeChat White survives restart for the opted-in remote only")
            if expectDirect {
                app.sender.setWeChatDirect(false)
                check(!app.sender.weChatWhite,"turning off WeChat direct input revokes White")
            }
        }
        try await relaunch(id,expectDirect:true)
        try await relaunch(id,expectDirect:false)
        // Re-enabling direct entry alone must not restore an older White opt-in.
        launch.rememberWeChatDirect(id)
        try await relaunch(id,expectDirect:true,expectWhite:false)
        // Enrolling another remote must not transfer either choice.
        launch.rememberWeChatDirect(id)
        launch.rememberWeChatWhite(id)
        try await relaunch(UUID(),expectDirect:false)
    }
    @MainActor static func skyRounds(dir:URL) async throws {
        let suite = "SkyVoice-" + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite); NSRunningApplication.sky = nil }
        let launch = LaunchConnection(defaults:prefs), id = UUID()
        launch.remember(id)
        let bt = BluetoothManager(launch:launch)
        let model = CaptureModel(bluetooth:bt,location:selectedFolder(dir,defaults:prefs))
        let sender = model.sender
        defer { sender.shutdown();bt.flush() }
        func wait(_ condition:()->Bool) async throws {
            for _ in 0..<200 {
                if condition() { return }
                try await Task.sleep(nanoseconds:10_000_000)
            }
            check(false,"sky voice transition timed out · \(sender.label)")
        }
        bt.connectFake(id)
        try await wait { sender.dailyActive }
        SimulatedChat.sky()
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier = "com.apple.weather"
        let sky = NSRunningApplication()
        sky.bundleIdentifier = ChatTarget.skyBundle
        NSRunningApplication.sky = sky
        let hid = CenterKeyHID.current!
        let keys = SimulatedChat.keys, clicks = SimulatedChat.clicks
        var time=uptime()
        func netflix() { hid.key(15,time);hid.key(0,time+0.2);time+=1 }
        let replay=SkyInputState.systemCapture(757)
        SkyRenderer.state=replay
        func listening() { SimulatedChat.skyBubble("Listening","Listening") }
        func working() { SimulatedChat.skyBubble("Working","Working") }
        func settle(_ ms:UInt64) async throws { try await Task.sleep(nanoseconds:ms*1_000_000) }
        SimulatedChat.sky()
        SimulatedChat.skyAction("Mute microphone")
        netflix()
        try await wait { sender.skyRelayDetected }
        sender.allowSkyRelay()
        let renderer=SkyRenderer.current!
        func speak(_ name:String) async throws {
            let press=uptime()
            bt.skyStart(press)
            try await wait { sender.label.hasPrefix("Skydive 正在听") }
            bt.skyFrame(press)
            check(renderer.hasSamples(),name)
            bt.skyRelease(press)
            try await wait { sender.label.contains("已松开") }
        }
        try await speak("first turn starts on the expanded editor")
        SimulatedChat.skyTaskBubble()
        let follow=uptime()
        bt.skyStart(follow)
        try await settle(430)
        bt.skyFrame(follow)
        let forwarded=renderer.hasSamples()
        bt.skyRelease(follow)
        try await settle(120)
        check(forwarded && SimulatedChat.clicks==clicks && SimulatedChat.keys==keys,
              "collapsed follow-up with task caption keeps the original reader without clicks · "+sender.label)
        SimulatedChat.skyTaskBubble(image:true)
        try await speak("an unrelated image-only overlay cannot obscure compact listening")
        SimulatedChat.skyTaskBubble("Working",caption:"Listening")
        check(AXRead.skyBadge(AXUIElementCreateApplication(1900))?.state == .working,
              "a task called Listening cannot overrule a Working orb")
        SimulatedChat.skyTaskBubble("Muted",caption:"Listening")
        check(AXRead.skyBadge(AXUIElementCreateApplication(1900)) == nil,"lower caption alone cannot permit transmission")
        SimulatedChat.skyTaskBubble(caption:"Connecting…")
        check(AXRead.skyBadge(AXUIElementCreateApplication(1900)) == nil,"mixed connection hints still block transfer")
        SimulatedChat.skyTaskBubble(caption:"Muted")
        check(AXRead.skyBadge(AXUIElementCreateApplication(1900)) == nil,"a mute warning remains silent")
        SimulatedChat.skyTaskBubble(shift:160)
        check(AXRead.skyBadge(AXUIElementCreateApplication(1900)) == nil,"unrelated controls cannot act as a compact task row")
        SimulatedChat.skyTaskBubble(duplicate:true)
        check(AXRead.skyBadge(AXUIElementCreateApplication(1900)) == nil,"two native launchers stay ambiguous")
        SimulatedChat.skyTaskBubble(image:true)
        try await speak("same hold path still works when the caption persists")
        listening()
        try await speak("first compact turn has audio")
        let app=AXUIElementCreateApplication(1900)
        for i in 0..<4 {
            listening()
            SimulatedChat.skyCover(focused:i==0,modal:i==1,small:i==2,editor:i==3)
            check(AXRead.skyBadge(app)==nil,"focused, modal, small or nonempty extra dialogs still block compact voice [\(i)]")
        }
        for i in 0..<2 {
            if i==0 { listening() } else { SimulatedChat.skyTaskBubble(image:true) }
            SimulatedChat.skyCover()
            let hold=uptime()
            bt.skyStart(hold)
            try await settle(380)
            bt.skyFrame(hold)
            let voice=renderer.hasSamples()
            bt.skyRelease(hold)
            try await settle(115)
            check(voice && SimulatedChat.clicks==clicks && SimulatedChat.keys==keys,
                  "empty passive screen cover coexists with the only listening launcher [\(i)] · "+sender.label)
        }
        listening()
        renderer.firstRead = .ready
        let race=uptime()
        bt.skyStart(race)
        try await settle(410)
        bt.skyFrame(race)
        check(renderer.hasSamples() && SimulatedChat.clicks==clicks && SimulatedChat.keys==keys,
              "a reader that arrives during preflight is rechecked without another click · "+sender.label)
        bt.skyRelease(race)
        try await settle(130)
        working()
        try await settle(3200)
        check(sender.skyVoice && SkyRenderer.current === renderer && !renderer.hasSamples(),
              "a Working reply longer than the old missing-window timeout retains the same silent device")
        listening()
        try await speak("a second turn after Working needs no Netflix toggle")
        working()
        let pending=uptime()
        bt.skyStart(pending)
        try await settle(600)
        bt.skyFrame(pending,preroll:true)
        check(!renderer.hasSamples() && sender.label.contains("处理"),"Working cannot authorize audio even with an active relay")
        listening()
        try await wait { sender.label.hasPrefix("Skydive 正在听") }
        check(!renderer.hasSamples(),"no waiting-room samples replay on Listening")
        bt.skyFrame(pending)
        check(renderer.hasSamples(),"a fresh hold during Working may continue only on the original Listening launcher")
        bt.skyRelease(pending)
        try await settle(140)
        working()
        let cancelled=uptime()
        bt.skyStart(cancelled)
        try await settle(150)
        bt.skyRelease(cancelled)
        try await settle(120)
        listening()
        try await settle(550)
        bt.skyFrame(cancelled)
        check(!renderer.hasSamples() && !sender.label.hasPrefix("Skydive 正在听"),"release while busy permanently cancels the hold")
        SkyRenderer.state = .ready
        let gap=uptime()
        bt.skyStart(gap)
        try await settle(350)
        bt.skyFrame(gap,preroll:true)
        check(!renderer.hasSamples(),"Listening without a reader remains silent")
        bt.skyRelease(gap)
        try await settle(100)
        check(sender.label.contains("麦克风") && sender.label.contains("未传声"),"early release distinguishes a missing audio reader from a closed panel")
        SkyRenderer.state = replay
        try await wait { sender.label.contains("已接通") }
        check(!renderer.hasSamples(),"returning reader prompts a fresh hold without resuming a released key")
        try await speak("confirmed reader supports another compact turn")
        SkyRenderer.state = .listening
        working()
        let direct=uptime()
        bt.skyStart(direct)
        try await settle(250)
        bt.skyFrame(direct)
        check(!renderer.hasSamples(),"a direct reader cannot bypass Working")
        SimulatedChat.skyBubble("Listening","Listening",duplicate:true)
        try await settle(200)
        listening()
        try await settle(220)
        bt.skyFrame(direct)
        check(!renderer.hasSamples(),"ambiguous launchers cancel the waiting hold even if Listening later returns")
        bt.skyRelease(direct)
        try await settle(100)
        netflix()
        check(!sender.skyVoice && SkyRenderer.current==nil,"Netflix withdraws the original input")
        working()
        netflix()
        try await settle(900)
        check(sender.skyConnecting && sender.label.contains("处理") && SkyRenderer.current==nil,"Netflix during Working only waits and shows the busy state")
        listening()
        try await wait { sender.skyVoice && !sender.skyConnecting }
        check(SkyRenderer.current?.hasSamples()==false,"pending entry is silent even after Listening returns")
        netflix()
        working()
        netflix()
        try await settle(180)
        netflix()
        listening()
        try await settle(400)
        check(!sender.skyVoice && SkyRenderer.current==nil && SimulatedChat.keys==keys && SimulatedChat.clicks==clicks,
              "cancel while Working never reopens a device, submits or clicks Stop")
        SimulatedChat.skyPause()
        netflix()
        try await settle(420)
        check(!sender.skyVoice && SkyRenderer.current==nil && sender.label.contains("暂停") &&
              SimulatedChat.keys==keys && SimulatedChat.clicks==clicks,
              "a paused task prompts manual review without opening a mic or pressing Continue")
    }
    @MainActor static func skyVoice(dir:URL) async throws {
        let suite = "SkyVoice-" + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite); NSRunningApplication.sky = nil }
        let launch = LaunchConnection(defaults:prefs), id = UUID()
        launch.remember(id)
        let bt = BluetoothManager(launch:launch)
        let model = CaptureModel(bluetooth:bt,location:selectedFolder(dir,defaults:prefs))
        let sender = model.sender
        defer { sender.shutdown();bt.flush() }
        func wait(_ condition:()->Bool) async throws {
            for _ in 0..<200 {
                if condition() { return }
                try await Task.sleep(nanoseconds:10_000_000)
            }
            check(false,"sky voice transition timed out · \(sender.label)")
        }
        bt.connectFake(id)
        try await wait { sender.dailyActive }
        SimulatedChat.sky()
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier = "com.apple.weather"
        let sky = NSRunningApplication()
        sky.bundleIdentifier = ChatTarget.skyBundle
        NSRunningApplication.sky = sky
        let hid = CenterKeyHID.current!, n = uptime()
        let keys = SimulatedChat.keys, clicks = SimulatedChat.clicks
        hid.key(15,n);hid.key(0,n+0.18)
        try await wait { sender.skyVoice && sender.netflixStatus.contains("长按黑键") }
        let renderer = SkyRenderer.current!
        check(!renderer.hasSamples() && SimulatedChat.clicks == clicks,"Netflix arms a silent input without opening the mic")
        if CommandLine.arguments.contains("--sky-silence") {
            check(sender.skySilenceTest && sender.checkTapsOnly,"silence test guard active")
            for turn in 0..<2 {
                let down=uptime()
                bt.skyStart(down)
                if turn==0 {
                    try await wait { SimulatedChat.clicks==clicks+1 }
                    SimulatedChat.skyAction("Mute microphone")
                    SkyRenderer.state = .systemCapture(757)
                }
                try await wait {sender.label.contains("已识别系统代收")}
                sender.allowSkyRelay(remember:true)
                hid.edge?(.netflixHeld(since:uptime()-2.1),uptime())
                check(launch.skyRelayRemote == nil,"silent checks cannot enroll a relay device")
                bt.skyFrame(down)
                check(!sender.skyRelayAllowed && !renderer.hasSamples() && SimulatedChat.keys == keys && SimulatedChat.clicks==clicks+1,
                      "system capture checks with only silence, no simulated key input or second mic click")
                bt.skyRelease(down)
                try await wait {sender.label.contains("连接检查通过")}
                check(!renderer.hasSamples(),"no samples after release")
            }
            sender.stopSkyVoice()
            check(!sender.skyVoice && !sender.skyRelayAllowed && sender.checkTapsOnly && sender.skySilenceTest,"exit still locks sending")
            var lastNetflix=n
            func netflix() {
                lastNetflix=max(lastNetflix+1,uptime())
                hid.key(15,lastNetflix);hid.key(0,lastNetflix+0.18)
            }
            let before=SimulatedChat.clicks
            SkyRenderer.state = .ready
            SimulatedChat.skyConnecting()
            netflix()
            try await Task.sleep(nanoseconds:3_000_000_000)
            check(sender.skyConnecting && SkyRenderer.current == nil && SimulatedChat.clicks==before &&
                  sender.netflixStatus.contains("等待 Skydive"),"Connecting longer than 2.4 s waits silently without publishing input or clicking Stop")
            let early=uptime()
            bt.skyStart(early)
            try await Task.sleep(nanoseconds:120_000_000)
            bt.skyRelease(early)
            try await Task.sleep(nanoseconds:70_000_000)
            SimulatedChat.sky()
            try await wait { sender.netflixStatus.contains("长按黑键") && SkyRenderer.current != nil }
            check(!sender.skyConnecting && SimulatedChat.clicks==before && SimulatedChat.keys==keys && SkyRenderer.current?.hasSamples()==false,
                  "delayed launcher binds without a second Netflix press or replaying an early hold")
            sender.stopSkyVoice()
            SimulatedChat.skyConnecting()
            netflix()
            try await Task.sleep(nanoseconds:100_000_000)
            netflix()
            SimulatedChat.sky()
            try await Task.sleep(nanoseconds:400_000_000)
            check(!sender.skyVoice && SkyRenderer.current==nil && SimulatedChat.clicks==before,
                  "cancelling during connection never publishes a late microphone")
            SimulatedChat.skyFollowUp()
            SimulatedChat.skyReadOnly(true)
            SimulatedChat.skyAction("Mute microphone")
            SkyRenderer.state = .systemCapture(757)
            netflix()
            try await wait { sender.netflixStatus.contains("长按黑键") && SkyRenderer.current != nil }
            let readOnly=uptime()
            bt.skyStart(readOnly)
            try await wait { sender.label.contains("已识别系统代收") }
            bt.skyRelease(readOnly)
            try await wait { sender.label.contains("连接检查通过") }
            check(SimulatedChat.clicks==before && SimulatedChat.keys==keys && SkyRenderer.current?.hasSamples()==false,
                  "already-on Talk or type with disabled editor permits a voice check only")
            sender.stopSkyVoice()
            SimulatedChat.skyAction("Speak to Skydive")
            netflix()
            try await Task.sleep(nanoseconds:400_000_000)
            check(sender.skyVoice && SkyRenderer.current==nil && SimulatedChat.clicks==before,
                  "a disabled editor cannot start an inactive mic")
            sender.stopSkyVoice()
            SimulatedChat.skyReadOnly(false)
            for variant in 0..<3 {
                if variant==0 { SimulatedChat.skyBubble(stop:"Stop task") }
                if variant==1 { SimulatedChat.skyBubble("Listening","Connecting…") }
                if variant==2 { SimulatedChat.skyBubble(duplicate:true) }
                netflix()
                try await Task.sleep(nanoseconds:180_000_000)
                check(SkyRenderer.current==nil && SimulatedChat.clicks==before,
                      "unknown, contradictory or nonunique launchers cannot publish a device")
                sender.stopSkyVoice()
            }
            SimulatedChat.skyBubble()
            netflix()
            try await Task.sleep(nanoseconds:320_000_000)
            check(sender.skyConnecting && SkyRenderer.current != nil && !sender.skyRelayDetected,
                  "a verified starting bubble without a field receives silent input before Listening")
            let bridge=SkyRenderer.current
            let down=uptime()
            bt.skyStart(down)
            try await Task.sleep(nanoseconds:180_000_000)
            bt.skyFrame(down)
            check(bridge?.hasSamples()==false && SimulatedChat.clicks==before && !sender.skyRelayAllowed,
                  "a hold before Listening cannot open voice, queue sound or activate Stop")
            bt.skyRelease(down)
            try await Task.sleep(nanoseconds:100_000_000)
            SimulatedChat.skyBubble("Listening","Listening")
            try await wait { !sender.skyConnecting && sender.skyRelayDetected }
            check(bridge === SkyRenderer.current && !sender.skyRelayAllowed,
                  "the same device survives the compact transition without granting consent")
            for _ in 0..<2 {
                let press=uptime()
                bt.skyStart(press)
                try await wait { sender.label.contains("已识别系统代收") }
                bt.skyFrame(press)
                check(bridge?.hasSamples()==false && SimulatedChat.clicks==before && SimulatedChat.keys==keys,
                      "compact silent diagnostic never clicks, submits or emits sound")
                bt.skyRelease(press)
                try await wait { sender.label.contains("连接检查通过") }
            }
            sender.stopSkyVoice()
            SimulatedChat.skyBubble()
            netflix()
            try await wait { SkyRenderer.current != nil }
            netflix()
            SimulatedChat.skyBubble("Listening","Listening")
            try await Task.sleep(nanoseconds:350_000_000)
            check(!sender.skyVoice && SkyRenderer.current==nil && !sender.skyRelayDetected,
                  "Netflix during silent preparation withdraws input and late Listening cannot arm it")
            SimulatedChat.sky()
            return
        }
        let beforeHome = NSWorkspace.shared.overviewRequests
        hid.key(10,n+1);hid.key(0,n+1.2)
        check(sender.skyVoice && NSWorkspace.shared.overviewRequests == beforeHome,"Home leaves Skydive voice mode alone")
        bt.blackTap(uptime());bt.flush()
        try await Task.sleep(nanoseconds:60_000_000)
        check(!renderer.hasSamples() && SimulatedChat.clicks == clicks && SimulatedChat.keys == keys,"short black cannot submit or open voice")
        let t = uptime()
        bt.skyStart(t)
        try await wait { SimulatedChat.clicks == clicks+1 }
        check(!renderer.hasSamples(),"one exact mic click, no voice before Skydive reads the input")
        SkyRenderer.state = .listening
        try await wait { sender.label.hasPrefix("Skydive 正在听 ·") }
        bt.skyFrame(t)
        check(renderer.hasSamples(),"held black feeds synthetic PCM with Weather in front and Skydive floating")
        bt.skyRelease(t)
        check(!renderer.hasSamples(),"release clears the stream immediately, before main-thread notification")
        try await wait { sender.label.contains("已松开") }
        let t2 = uptime()
        bt.skyStart(t2)
        try await wait { sender.label.hasPrefix("Skydive 正在听 ·") }
        bt.skyFrame(t2)
        check(renderer.hasSamples() && SimulatedChat.clicks == clicks+1,"a second hold reuses an active mic without toggling it")
        SkyRenderer.state = .otherReader
        try await wait { sender.label.contains("其他应用") }
        bt.skyRelease(t2)
        check(!renderer.hasSamples(),"another reader mutes the live path")
        SkyRenderer.state = .ready
        for name in ["Stop", "停止任务", "Send", "麦克风"] {
            SimulatedChat.skyAction(name)
            let down = uptime()
            bt.skyStart(down)
            try await Task.sleep(nanoseconds:90_000_000)
            bt.skyRelease(down)
            check(!renderer.hasSamples() && SimulatedChat.clicks == clicks+1,"never presses ambiguous or unrelated button " + name)
        }
        SkyRenderer.state = .otherInput
        SimulatedChat.skyAction("Speak to Skydive")
        let other = uptime()
        bt.skyStart(other)
        try await wait { sender.label.contains("未选中") }
        bt.skyRelease(other)
        check(SimulatedChat.clicks == clicks+1 && SimulatedChat.keys == keys && SimulatedChat.text.isEmpty,
              "wrong device never opens the microphone or falls back to dictation")
        SkyRenderer.state = .ready
        SimulatedChat.skyFollowUp()
        SimulatedChat.skyAction("Stop")
        let next = uptime()
        bt.skyStart(next)
        try await Task.sleep(nanoseconds:180_000_000)
        check(SimulatedChat.clicks == clicks+1 && !renderer.hasSamples(),"follow-up stays silent during the Skydive control transition")
        SimulatedChat.skyAction("Speak to Skydive")
        try await wait { SimulatedChat.clicks == clicks+2 }
        try await Task.sleep(nanoseconds:200_000_000)
        check(SimulatedChat.clicks == clicks+2 && !renderer.hasSamples(),"a new hold requests the follow-up mic only once")
        SkyRenderer.state = .listening
        try await wait { sender.label.hasPrefix("Skydive 正在听 ·") }
        bt.skyFrame(next)
        check(renderer.hasSamples(),"Talk or type accepts a fresh synthetic voice segment")
        bt.skyRelease(next)
        try await wait { sender.label.contains("已松开") }
        check(!renderer.hasSamples() && SimulatedChat.keys == keys,"follow-up voice release is immediate with no text or typing fallback")
        SkyRenderer.state = .ready
        SimulatedChat.skyAction("Stop")
        let early = uptime()
        bt.skyStart(early)
        try await Task.sleep(nanoseconds:90_000_000)
        bt.skyRelease(early)
        SimulatedChat.skyAction("Speak to Skydive")
        try await Task.sleep(nanoseconds:250_000_000)
        check(SimulatedChat.clicks == clicks+2 && !renderer.hasSamples(),"early release cancels the waiting mic before it reappears")
        SimulatedChat.skyTitle("Skydive composer backdrop")
        try await Task.sleep(nanoseconds:650_000_000)
        SimulatedChat.skyTitle("Skydive Composer")
        SimulatedChat.skyAction("Mute microphone · ⌘D")
        SimulatedChat.typeDraft("你现在能听得到吗？")
        check(sender.skyVoice,"transient disappearance between turns does not cancel the Netflix session")
        let active = uptime()
        bt.skyStart(active)
        try await wait { sender.label.contains("等待 Skydive") }
        check(!sender.label.contains("正在听") && sender.label.contains("暂未传声"),
              "an active mic icon alone never promises live voice")
        bt.skyFrame(active,preroll:true)
        check(SimulatedChat.clicks == clicks+2 && !renderer.hasSamples(),"Mute microphone never clicked, no samples without a verified reader")
        SkyRenderer.state = .listening
        try await wait { sender.label.hasPrefix("Skydive 正在听 ·") }
        bt.skyFrame(active)
        check(SimulatedChat.text == "你现在能听得到吗？","an active mic never alters the Skydive composer")
        check(renderer.hasSamples(),"already active follow-up streams only after reader verification")
        SkyRenderer.state = .ready
        try await wait { sender.label.contains("等待重新接入") }
        bt.skyFrame(active)
        check(!renderer.hasSamples() && SimulatedChat.clicks == clicks+2,
              "a gap in reader ownership mutes immediately without toggling the mic")
        SkyRenderer.state = .listening
        try await wait { sender.label.hasPrefix("Skydive 正在听 ·") }
        check(!renderer.hasSamples(),"frames received before the reader returned are not replayed")
        bt.skyFrame(active)
        check(renderer.hasSamples() && SimulatedChat.keys == keys && SimulatedChat.clicks == clicks+2,
              "the same held key resumes fresh audio on the verified Skydive reader without typing")
        SimulatedChat.skyAction("Unmute microphone · ⌘D")
        try await wait { sender.label.contains("已静音") }
        bt.skyFrame(active)
        check(!renderer.hasSamples() && SimulatedChat.clicks == clicks+2,"manual mute stops the stream and never reopens it on the same hold")
        bt.skyRelease(active)
        let blocked = uptime()
        bt.skyStart(blocked)
        try await wait { sender.label.contains("有文字") }
        bt.skyFrame(blocked)
        check(SimulatedChat.clicks == clicks+2 && !renderer.hasSamples(),"existing text prevents an automatic unmute")
        bt.skyRelease(blocked)
        SimulatedChat.typeDraft("")
        let muted = uptime()
        bt.skyStart(muted)
        try await wait { SimulatedChat.clicks == clicks+3 }
        try await Task.sleep(nanoseconds:190_000_000)
        bt.skyFrame(muted,preroll:true)
        check(SimulatedChat.clicks == clicks+3 && !renderer.hasSamples(),"a new black hold requests unmute once and waits for state feedback")
        SimulatedChat.skyAction("Mute microphone")
        try await wait { sender.label.hasPrefix("Skydive 正在听 ·") }
        bt.skyFrame(muted)
        check(renderer.hasSamples() && SimulatedChat.keys == keys,"verified unmute allows voice without keyboard events")
        bt.skyRelease(muted)
        try await wait { sender.label.contains("已松开") }
        SimulatedChat.sky()
        SimulatedChat.skyAction("Mute microphone")
        try await Task.sleep(nanoseconds:560_000_000)
        func say(_ body:String,existing:String = "") async throws {
            SimulatedChat.typeDraft(existing)
            let t = uptime()
            bt.skyStart(t)
            try await wait { sender.label.hasPrefix("Skydive 正在听 ·") }
            bt.skyFrame(t)
            check(renderer.hasSamples(),"Skydive receives synthetic audio for the current hold")
            SimulatedChat.typeDraft(body)
            bt.skyRelease(t)
            try await wait { sender.label.contains("已松开") || sender.label.contains("留有本次") }
        }
        func confirmSky() async throws {
            let down = uptime()
            hid.key(7,down); hid.key(0,down+0.15)
            try await Task.sleep(nanoseconds:750_000_000)
        }
        let noAudio = uptime()
        bt.skyStart(noAudio)
        try await wait { sender.label.hasPrefix("Skydive 正在听 ·") }
        SimulatedChat.typeDraft("没有实际音频")
        bt.skyRelease(noAudio)
        try await wait { sender.label.contains("已松开") }
        try await confirmSky()
        check(SimulatedChat.keys == keys && SimulatedChat.text == "没有实际音频" &&
              sender.label.contains("没有本次"),"without rendered audio the same empty-to-text transition cannot arm white")
        try await say("旧指令",existing:"旧指令")
        try await confirmSky()
        check(SimulatedChat.text == "旧指令" && SimulatedChat.keys == keys &&
              sender.label.contains("没有本次"),"Sky white cannot submit a preexisting instruction")
        try await say("新指令")
        check(sender.label.contains("留有本次") && SimulatedChat.keys == keys &&
              SimulatedChat.text == "新指令","release only offers confirmation of a new Skydive transcript")
        SimulatedChat.typeDraft("改指令")
        try await confirmSky()
        check(SimulatedChat.text == "改指令" && SimulatedChat.keys == keys &&
              sender.label.contains("未发送"),"edited Skydive text blocks white confirmation")
        try await say("按下时的指令")
        let change = uptime()
        hid.key(7,change)
        SimulatedChat.typeDraft("松开时已改")
        hid.key(0,change+0.15)
        try await Task.sleep(nanoseconds:750_000_000)
        check(SimulatedChat.keys == keys && SimulatedChat.text == "松开时已改",
              "a change while holding white prevents a Sky submission")
        try await say("原来的指令")
        SimulatedChat.sky()
        SimulatedChat.typeDraft("原来的指令")
        SimulatedChat.skyAction("Stop task")
        try await confirmSky()
        check(SimulatedChat.keys == keys && SimulatedChat.clicks == clicks+3,
              "a busy Skydive task cannot be submitted or stopped by white")
        SimulatedChat.skyAction("Mute microphone")
        try await say("确认这句")
        try await confirmSky()
        let afterSky = keys + [true,false]
        check(sender.skyVoice && SimulatedChat.text.isEmpty && SimulatedChat.keys == afterSky &&
              SimulatedChat.clicks == clicks+3,"one white press confirms current Sky text once and keeps live voice mode")
        try await confirmSky()
        check(SimulatedChat.keys == afterSky,"a second Sky tap cannot replay the instruction")
        let leave = uptime()
        hid.key(15,leave);hid.key(0,leave+0.18)
        check(!sender.skyVoice && SkyRenderer.current == nil && sender.enabled && bt.armed,"second Netflix removes the device and returns to dictation")
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier = "com.google.Chrome"
        SimulatedChat.typeDraft("保留这个指令")
        bt.simulateAudio(white:false,at:uptime())
        try await wait { sender.label.contains("按一次 Netflix") }
        check(!sender.skyVoice && SkyRenderer.current == nil && SimulatedChat.keys == afterSky &&
              SimulatedChat.text == "保留这个指令" && SimulatedChat.clicks == clicks+3,
              "focused Sky after Netflix exit never falls through to the underlying browser or silently opens a mic")
        sender.startSkyFromPanel()
        try await wait { sender.skyVoice && sender.netflixStatus.contains("长按黑键") }
        let restarted = SkyRenderer.current
        sender.startSkyFromPanel()
        check(sender.skyVoice && restarted != nil && restarted === SkyRenderer.current &&
              SimulatedChat.text == "保留这个指令" && SimulatedChat.keys == afterSky &&
              SimulatedChat.clicks == clicks+3 && restarted?.hasSamples() == false,
              "an explicit panel start enters voice once, never toggles it off, types or opens the mic")
        let replay = SkyInputState.systemCapture(757)
        SkyRenderer.state = .ready
        SimulatedChat.typeDraft("")
        SimulatedChat.skyAction("Speak to Skydive")
        let locked = uptime()
        bt.skyStart(locked)
        try await wait { SimulatedChat.clicks == clicks+4 }
        SimulatedChat.skyAction("Mute microphone")
        SkyRenderer.state = replay
        try await wait { sender.label.contains("长按 Netflix") }
        bt.skyFrame(locked)
        sender.allowSkyRelay(remember:true)
        check(launch.skyRelayRemote == nil,"no enrollment during an active hold")
        check(!sender.skyRelayAllowed && restarted?.hasSamples() == false,
              "system capture alone stays silent and cannot be approved mid-press")
        bt.skyRelease(locked)
        try await Task.sleep(nanoseconds:90_000_000)
        sender.allowSkyRelay()
        check(sender.skyRelayAllowed && restarted?.hasSamples() == false,"session approval alone never transfers audio")
        hid.edge?(.netflixHeld(since:uptime()),uptime()+2.1)
        check(launch.skyRelayRemote==nil,"a one-time choice cancels the pending remote approval")
        for _ in 0..<2 {
            let held = uptime()
            bt.skyStart(held)
            try await wait { sender.label.hasPrefix("Skydive 正在听 ·") }
            bt.skyFrame(held)
            check(restarted?.hasSamples() == true && SimulatedChat.keys == afterSky && SimulatedChat.clicks == clicks+4,
                  "verified relay and active Sky control permit a fresh synthetic hold without typing or clicking")
            bt.skyRelease(held)
            try await wait { sender.label.contains("已松开") }
            check(restarted?.hasSamples() == false,"release immediately stops proxy audio")
        }
        // The same Launcher can be temporarily without a composer while it
        // works on the previous turn. A late active mic is not a new click.
        SimulatedChat.skyConnecting()
        let slow = uptime()
        bt.skyStart(slow)
        try await Task.sleep(nanoseconds:1_500_000_000)
        bt.skyFrame(slow,preroll:true)
        check(restarted?.hasSamples()==false && SimulatedChat.clicks==clicks+4 &&
              sender.label.contains("暂未传声") && !sender.label.contains("正在听"),
              "missing follow-up controls stay silent and never signal Listening while waiting")
        SimulatedChat.sky()
        SimulatedChat.skyAction("Mute microphone")
        try await Task.sleep(nanoseconds:300_000_000)
        check(restarted?.hasSamples()==false, "slow recovery does not replay speech from before Listening")
        bt.skyFrame(slow)
        check(sender.label.hasPrefix("Skydive 正在听") && restarted?.hasSamples()==true &&
              SimulatedChat.keys==afterSky && SimulatedChat.clicks==clicks+4,
              "a late active mic on the same window accepts new samples on the original hold")
        bt.skyRelease(slow)
        try await wait { sender.label.contains("已松开") }
        SimulatedChat.skyConnecting()
        let lateStart=uptime()
        bt.skyStart(lateStart)
        try await Task.sleep(nanoseconds:1_500_000_000)
        SimulatedChat.sky()
        try await Task.sleep(nanoseconds:240_000_000)
        bt.skyFrame(lateStart)
        check(restarted?.hasSamples()==false && SimulatedChat.clicks==clicks+4,
              "a late Start control is never clicked during the passive wait")
        SkyRenderer.state = .listening
        try await Task.sleep(nanoseconds:160_000_000)
        bt.skyFrame(lateStart)
        check(restarted?.hasSamples()==false && SimulatedChat.clicks==clicks+4,
              "late reader with no positive mic indicator cannot transfer")
        SkyRenderer.state = replay
        bt.skyRelease(lateStart)
        try await Task.sleep(nanoseconds:100_000_000)
        SimulatedChat.skyAction("Stop")
        let unknown = uptime()
        bt.skyStart(unknown)
        try await Task.sleep(nanoseconds:190_000_000)
        bt.skyFrame(unknown)
        check(restarted?.hasSamples() == false && !sender.label.contains("正在听"),
              "shared capture with an unknown or stop control stays silent")
        bt.skyRelease(unknown)
        try await Task.sleep(nanoseconds:90_000_000)
        SimulatedChat.skyAction("Mute microphone")
        let gap = uptime()
        bt.skyStart(gap)
        try await wait { sender.label.hasPrefix("Skydive 正在听 ·") }
        SkyRenderer.state = .ready
        try await wait { sender.label.contains("等待重新接入") }
        bt.skyFrame(gap,preroll:true)
        SkyRenderer.state = replay
        try await wait { sender.label.hasPrefix("Skydive 正在听 ·") }
        check(restarted?.hasSamples() == false,"a system service gap never replays buffered speech")
        bt.skyFrame(gap)
        check(restarted?.hasSamples() == true,"same relay reads new samples after the gap")
        SimulatedChat.skyAction("Unmute microphone")
        try await wait { sender.label.contains("已静音") }
        check(restarted?.hasSamples() == false && SimulatedChat.clicks == clicks+4,"manual mute stops relay without another click")
        bt.skyRelease(gap)
        try await Task.sleep(nanoseconds:90_000_000)
        SimulatedChat.skyAction("Mute microphone")
        let swapped = uptime()
        bt.skyStart(swapped)
        try await wait { sender.label.hasPrefix("Skydive 正在听 ·") }
        SkyRenderer.state = .systemCapture(758)
        bt.skyFrame(swapped)
        check(restarted?.hasSamples() == false,"writer refuses a different relay between UI checks")
        try await wait { !sender.skyRelayAllowed }
        bt.skyRelease(swapped)
        try await Task.sleep(nanoseconds:90_000_000)
        sender.allowSkyRelay()
        check(sender.skyRelayAllowed, "a new service needs separate approval after release")
        let conflict = uptime()
        bt.skyStart(conflict)
        try await wait { sender.label.hasPrefix("Skydive 正在听 ·") }
        SkyRenderer.state = .otherReader
        bt.skyFrame(conflict)
        check(restarted?.hasSamples() == false,"unrelated reader stops a proxy packet immediately")
        try await wait { sender.label.contains("其他应用") }
        bt.skyRelease(conflict)
        check(!sender.skyRelayAllowed,"unrelated reader invalidates relay approval")
        SkyRenderer.state = replay
        try await wait { sender.skyRelayDetected }
        sender.allowSkyRelay()
        check(sender.skyRelayAllowed, "idle relay can be explicitly allowed again")
        sender.stopSkyVoice()
        check(!sender.skyRelayAllowed && !sender.skyRelayDetected,"exiting clears approval and reader")
        SimulatedChat.skyBubble()
        sender.startSkyFromPanel()
        try await wait { SkyRenderer.current != nil }
        sender.allowSkyRelay()
        check(!sender.skyRelayAllowed && sender.skyConnecting,"permission unavailable before compact Listening")
        SimulatedChat.skyBubble("Listening","Listening")
        try await wait { sender.skyRelayDetected }
        let compact=SkyRenderer.current
        let unapproved=uptime()
        bt.skyStart(unapproved)
        try await wait { sender.label.contains("长按 Netflix") }
        bt.skyFrame(unapproved)
        check(compact?.hasSamples()==false && !sender.skyRelayAllowed,"Listening alone cannot authorize relay audio")
        bt.skyRelease(unapproved)
        try await Task.sleep(nanoseconds:100_000_000)
        sender.allowSkyRelay()
        for _ in 0..<2 {
            let press=uptime()
            bt.skyStart(press)
            try await wait { sender.label.hasPrefix("Skydive 正在听 ·") }
            bt.skyFrame(press)
            check(compact?.hasSamples()==true && SimulatedChat.clicks==clicks+4 && SimulatedChat.keys==afterSky,
                  "two approved compact holds deliver synthetic samples without UI actions")
            bt.skyRelease(press)
            try await wait { sender.label.contains("已松开") }
            check(compact?.hasSamples()==false,"compact release stops synthetic samples")
        }
        let interrupted=uptime()
        bt.skyStart(interrupted)
        try await wait { sender.label.hasPrefix("Skydive 正在听 ·") }
        SimulatedChat.skyBubble()
        try await Task.sleep(nanoseconds:230_000_000)
        bt.skyFrame(interrupted)
        check(compact?.hasSamples()==false && sender.label.contains("静音"),
              "a return to Connecting while held ends audio even if the reader PID stays unchanged")
        bt.skyRelease(interrupted)
        try await Task.sleep(nanoseconds:100_000_000)
        sender.stopSkyVoice()
        SimulatedChat.sky()
        SkyRenderer.state = .ready
        sender.setTapCheck(true)
        sender.startSkyFromPanel()
        check(!sender.skyVoice && SkyRenderer.current == nil && SimulatedChat.clicks == clicks+4,
              "the live microphone entry stays disabled in tap-check mode")
        sender.setTapCheck(false)
        check(!sender.remembersSkyRelay && launch.skyRelayRemote == nil,"one-session consent never enrolls a device")
        SimulatedChat.skyBubble("Listening","Listening")
        SkyRenderer.state = replay
        sender.startSkyFromPanel()
        try await wait { sender.skyRelayDetected }
        sender.allowSkyRelay()
        check(sender.skyRelayAllowed && launch.skyRelayRemote == nil && !sender.remembersSkyRelay,
              "this session only does not opt into future sessions")
        SkyRenderer.state = .ready
        sender.allowSkyRelay(remember:true)
        check(sender.skyRelayAllowed && !sender.remembersSkyRelay && launch.skyRelayRemote == nil,
              "a paused reader cannot upgrade session-only consent")
        SkyRenderer.state = replay
        sender.allowSkyRelay(remember:true)
        check(sender.remembersSkyRelay && launch.skyRelayRemote == id && sender.skyRelayAllowed,
              "explicitly upgrading this session saves the exact remote without reconnecting")
        check(SkyRenderer.current?.hasSamples()==false && SimulatedChat.clicks == clicks+4 &&
              SimulatedChat.keys == afterSky,"upgrading a session never transfers, presses or submits")
        sender.stopSkyVoice()
        check(!sender.skyRelayAllowed && sender.remembersSkyRelay && SkyRenderer.current == nil,
              "exit retains the choice but disconnects the temporary input")
        let again=uptime()
        hid.key(15,again);hid.key(0,again+0.18)
        try await wait { sender.skyRelayDetected }
        let automatic = SkyRenderer.current
        check(sender.skyRelayAllowed && sender.netflixStatus.contains("长按黑键") && automatic?.hasSamples()==false,
              "one Netflix press arms the remembered relay without audio")
        for _ in 0..<2 {
            let press=uptime()
            bt.skyStart(press)
            try await wait { sender.label.hasPrefix("Skydive 正在听") }
            bt.skyFrame(press)
            check(automatic?.hasSamples()==true && SimulatedChat.clicks==clicks+4 && SimulatedChat.keys==afterSky,
                  "remembered compact hold needs no additional UI or keyboard actions")
            bt.skyRelease(press)
            try await wait { sender.label.contains("已松开") }
            check(automatic?.hasSamples()==false,"remembered compact release stops immediately")
        }
        SkyRenderer.state = .systemCapture(759)
        try await wait { !sender.skyRelayAllowed }
        check(sender.skyRelayDetected && sender.remembersSkyRelay,"changed relay requires a new check in the same session")
        sender.stopSkyVoice()
        SimulatedChat.sky()
        SkyRenderer.state = .ready
        sender.startSkyFromPanel()
        try await wait { !sender.skyConnecting && sender.skyVoice }
        let later=uptime()
        bt.skyStart(later)
        try await wait { SimulatedChat.clicks == clicks+5 }
        SimulatedChat.skyAction("Mute microphone")
        SkyRenderer.state = replay
        try await wait { sender.label.hasPrefix("Skydive 正在听") }
        bt.skyFrame(later)
        check(sender.skyRelayAllowed && SkyRenderer.current?.hasSamples()==true,
              "relay appearing after a deliberate hold requires no second press")
        SkyRenderer.state = .otherReader
        bt.skyFrame(later)
        check(SkyRenderer.current?.hasSamples()==false,"another reader blocks audio immediately despite enrollment")
        try await wait { !sender.skyRelayAllowed }
        bt.skyRelease(later)
        SkyRenderer.state = replay
        try await wait { sender.skyRelayDetected }
        check(!sender.skyRelayAllowed,"a reader conflict disables reuse for this session")
        sender.stopSkyVoice()
        sender.startSkyFromPanel()
        try await wait { sender.skyRelayAllowed }
        sender.forgetSkyRelay()
        check(!sender.skyVoice && SkyRenderer.current == nil && !sender.remembersSkyRelay && launch.skyRelayRemote == nil,
              "forget disconnects Sky, removes consent and leaves everyday controls available")
        sender.startSkyFromPanel()
        try await wait { sender.skyRelayDetected }
        check(!sender.skyRelayAllowed && sender.dailyActive && SimulatedChat.keys==afterSky,
              "next entry stays silent after revocation without sending anything")
        sender.rememberSkyForNextEntry(id)
        check(!sender.skyRelayAllowed && launch.skyRelayRemote==nil,
              "a stale preferences confirmation cannot authorize a live session")
        sender.stopSkyVoice()
        sender.setTapCheck(true)
        sender.rememberSkyForNextEntry(id)
        check(launch.skyRelayRemote==nil,"no Sky consent via a tap-check session")
        sender.setTapCheck(false)
        sender.rememberSkyForNextEntry(UUID())
        check(!sender.remembersSkyRelay && launch.skyRelayRemote==nil,
              "a confirmation from another remote cannot authorize the active one")
        sender.rememberSkyForNextEntry(id)
        check(sender.remembersSkyRelay && LaunchConnection(defaults:prefs).skyRelayRemote==id &&
              !sender.skyRelayAllowed && !sender.skyVoice && SkyRenderer.current==nil &&
              SimulatedChat.keys==afterSky,
              "explicit preference survives relaunch and stays isolated from ordinary dictation")
        sender.startSkyFromPanel()
        try await wait { sender.skyRelayAllowed }
        check(SkyRenderer.current?.hasSamples()==false,"remembered entry alone stays silent")
        sender.stopSkyVoice()
        sender.forgetSkyRelay()
        check(!sender.remembersSkyRelay && launch.skyRelayRemote == nil && sender.dailyActive,
              "idle revoke leaves daily mode active")
        SimulatedChat.skyBubble("Listening","Listening")
        SkyRenderer.state = replay
        var remoteTime=uptime()+0.6
        hid.key(15,remoteTime);hid.key(0,remoteTime+0.18)
        try await wait { sender.skyRelayDetected && sender.label.contains("长按 Netflix") }
        let priorClicks=SimulatedChat.clicks
        hid.edge?(.netflixHeld(since:uptime()-2.2),uptime())
        check(!sender.skyRelayAllowed && launch.skyRelayRemote==nil,
              "holding Netflix before the offer cannot count as consent")
        hid.edge?(.netflixHeld(since:uptime()+31),uptime()+33.1)
        check(launch.skyRelayRemote==nil && sender.label.contains("长按 Netflix"),
              "an expired offer requires a fresh confirmation")
        remoteTime += 1
        hid.key(15,remoteTime);hid.key(15,remoteTime+1)
        check(!sender.skyRelayAllowed && launch.skyRelayRemote==nil,"Netflix repeat reports grant nothing")
        hid.key(0,remoteTime+2.15)
        check(sender.skyRelayAllowed && sender.remembersSkyRelay && LaunchConnection(defaults:prefs).skyRelayRemote==id &&
              sender.skyVoice && SkyRenderer.current?.hasSamples()==false && SimulatedChat.clicks==priorClicks,
              "deliberate remote-only confirmation saves the remote without clicking or transmitting")
        remoteTime += 3
        hid.key(15,remoteTime);hid.key(0,remoteTime+0.2)
        check(!sender.skyVoice && SkyRenderer.current==nil,"short Netflix still exits after remote confirmation")
        remoteTime += 1
        hid.key(15,remoteTime);hid.key(0,remoteTime+0.2)
        try await wait { sender.skyRelayAllowed }
        for _ in 0..<2 {
            let press=uptime()
            bt.skyStart(press)
            try await wait { sender.label.hasPrefix("Skydive 正在听") }
            bt.skyFrame(press)
            check(SkyRenderer.current?.hasSamples()==true && SimulatedChat.keys==afterSky && SimulatedChat.clicks==priorClicks,
                  "remote-only reentry allows a verified black hold without window clicks")
            bt.skyRelease(press)
            try await wait { sender.label.contains("已松开") }
            check(SkyRenderer.current?.hasSamples()==false,"remote-only release ends this turn")
        }
        sender.forgetSkyRelay()
        remoteTime += 1
        hid.key(15,remoteTime);hid.key(0,remoteTime+2.2)
        check(!sender.skyVoice && launch.skyRelayRemote==nil,"long Netflix outside Skydive cannot re-enroll or start audio")
        SimulatedChat.sky()
        SkyRenderer.state = .ready
        let quiet = SkyStream(silent:true)
        quiet.begin(1,rate:16000)
        quiet.allow(1,now:1)
        quiet.receive([1000,2000,-2000],now:1.01)
        check(quiet.takePacket(now:1.03)==nil,"silent diagnostic cannot forward even explicitly authorized samples")
        let stale = SkyStream(silent:false)
        stale.begin(1,rate:8000)
        stale.allow(1,now:1)
        stale.receive([1000,2000,-2000],now:1.26)
        check(stale.takePacket(now:1.31)==nil,"expired main thread authorization forces silence")
        stale.end()
        stale.begin(2,rate:16000)
        check(!stale.allow(1,now:2),"a delayed callback cannot open a newer hold")
    }
    @MainActor static func afterRecording(dir:URL) async throws {
        let suite = "AfterRecording-" + UUID().uuidString
        let prefs = UserDefaults(suiteName:suite)!
        defer { prefs.removePersistentDomain(forName:suite) }
        let id = UUID()
        let launch = LaunchConnection(defaults:prefs)
        launch.remember(id)
        let bt = BluetoothManager(launch:launch)
        let model = CaptureModel(bluetooth:bt,location:selectedFolder(dir,defaults:prefs))
        let sender = model.sender
        defer { sender.shutdown();bt.flush() }
        func wait(_ condition:()->Bool) async throws {
            for _ in 0..<300 {
                if condition() { return }
                try await Task.sleep(nanoseconds:10_000_000)
            }
            print("FAIL Timed out in simulated Codex. Last status: \(sender.label)")
            exit(1)
        }
        SimulatedChat.codex()
        bt.connectFake(id)
        try await wait { sender.dailyActive }
        let hid = CenterKeyHID.current!
        let t = uptime() - 10
        hid.key(7,t);bt.step(t+2.01);hid.key(0,t+2.2)
        bt.simulateAudio(white:true,at:t+2.3)
        try await wait { model.state.savingAudio }
        hid.key(8,t+3);bt.step(t+5.01);hid.key(0,t+5.2)
        try await wait { !model.state.savingAudio && model.state.recordingNotice == nil }
        bt.flush()
        check(bt.armed && !bt.recording && SimulatedChat.keys.isEmpty,"recording ends, dictation still armed with no submission")
        try await wait { model.savedFile != nil }
        check(model.canPlayFile && model.savedFile.map(RecordingResult.isAvailable) == true,
              "daily recording publishes the finished WAV for playback and file copy")
        SimulatedChat.busy(true)
        bt.simulateAudio(white:false,at:uptime())
        try await wait { SimulatedChat.text == "模拟听写" && sender.idleForDaily }
        check(sender.label.contains("正忙") && !sender.label.contains("短按白键确认发送"),
              "while Codex is generating, a new draft after recording does not promise immediate submission")
        let down = uptime()
        hid.key(7,down);hid.key(0,down+0.18)
        try await wait { sender.firstTapBlock != nil && model.state.centerStatus.contains("已识别") && sender.idleForDaily }
        check(SimulatedChat.keys.isEmpty && SimulatedChat.clicks == 0,"white tap while busy sends nothing")
        SimulatedChat.busy(false)
        try await wait { sender.label.contains("短按白键确认发送") }
        check(SimulatedChat.keys.isEmpty && SimulatedChat.clicks == 0,"ready reminder does not replay the blocked tap")
        check(sender.firstTapBlock?.contains("对话忙") == true,"first blocked reason survives the ready reminder")
        let fresh = uptime()
        hid.key(7,fresh);hid.key(0,fresh+0.18)
        try await wait { SimulatedChat.text.isEmpty && sender.idleForDaily }
        check(SimulatedChat.keys == [true,false] && SimulatedChat.clicks == 0,"fresh white tap after recording and a busy response confirms exactly once")
        check(sender.firstTapBlock == nil,"successful submit clears temporary feedback")
        bt.simulateAudio(white:false,at:uptime())
        try await wait { SimulatedChat.text == "模拟听写" && !sender.idleForDaily }
        let early = uptime()
        hid.key(7,early);hid.key(0,early+0.08)
        try await wait { sender.idleForDaily }
        check(sender.firstTapBlock == "听写尚未完成" && SimulatedChat.keys.count == 2,"tap just after text appears cannot authorize a future draft")
        SimulatedChat.busy(true)
        bt.blackTap(uptime())
        try await wait { sender.label.contains("正忙") && sender.idleForDaily }
        check(sender.firstTapBlock == "听写尚未完成" && SimulatedChat.keys.count == 2,"black tap while busy preserves the first reason")
        SimulatedChat.busy(false)
        try await wait { sender.label.contains("已就绪") }
        bt.blackTap(uptime())
        try await wait { SimulatedChat.text.isEmpty && sender.idleForDaily }
        check(SimulatedChat.keys == [true,false,true,false] && SimulatedChat.clicks == 0,"new black tap confirms once when ready")
        let priorMinimizes = FocusedWindow.minimized
        SimulatedChat.graySuggestion()
        bt.simulateAudio(white:false,at:uptime())
        try await wait { sender.idleForDaily && SimulatedChat.text == "模拟听写" }
        bt.simulateAudio(white:false,at:uptime())
        try await wait { sender.idleForDaily && SimulatedChat.text == "模拟听写 模拟听写" }
        let back = uptime()
        hid.key(11,back);hid.key(0,back+0.18)
        try await wait { sender.idleForDaily && SimulatedChat.text == "模拟听写" }
        check(sender.label.contains("撤销一段听写"),"daily back tap removes exactly the last of two segments")
        let again = uptime()
        hid.key(11,again);hid.key(0,again+0.18)
        try await wait { sender.idleForDaily && SimulatedChat.text.isEmpty }
        check(sender.label.contains("已撤销"),"undoing the first segment does not insert the Codex gray suggestion as text")
        let extra = uptime()
        hid.key(11,extra);hid.key(0,extra+0.18)
        check(SimulatedChat.keys.count == 4 && SimulatedChat.clicks == 0 && FocusedWindow.minimized == priorMinimizes &&
              sender.label.contains("未撤销"),"two back taps restore empty input and an extra tap never submits or minimizes")
        sender.setTapCheck(true)
        bt.simulateAudio(white:false,at:uptime())
        try await wait { sender.idleForDaily && SimulatedChat.text == "模拟听写" }
        let dry = uptime()
        hid.key(11,dry);hid.key(0,dry+0.18)
        try await wait { sender.idleForDaily }
        check(SimulatedChat.text == "模拟听写" && SimulatedChat.keys.count == 4,"tap check mode never deletes an actual draft")
        sender.setTapCheck(false)
        SimulatedChat.codex()
        SimulatedChat.busy(true)
        bt.simulateAudio(white:false,at:uptime())
        try await wait { sender.label.contains("正忙") && sender.idleForDaily }
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier = "simulated.nonchat"
        NSWorkspace.shared.notificationCenter.post(name:NSWorkspace.didActivateApplicationNotification,object:nil,
            userInfo:[NSWorkspace.applicationUserInfoKey:NSWorkspace.shared.frontmostApplication!])
        SimulatedChat.busy(false)
        try await Task.sleep(nanoseconds:1_000_000_000)
        check(!sender.label.contains("已就绪") && SimulatedChat.keys.count == 4 && SimulatedChat.clicks == 0,"switching apps cancels the reminder without a late action")
        SimulatedChat.codex()
        SimulatedChat.typeDraft("改过的草稿")
        sender.setTapCheck(true)
        let first = uptime()
        hid.key(7,first); hid.key(0,first+0.16)
        try await wait { sender.label.contains("白键核对通过") && sender.idleForDaily }
        check(sender.guidePress == .white && SimulatedChat.keys.count == 4 && SimulatedChat.text == "改过的草稿",
              "physical white tap highlights diagram and checks manual text without dispatch")
        check(sender.label.contains("未发送") && sender.label.contains("结束核对"),"check-only result explains how to leave the test")
        sender.setTapCheck(false)
        try await Task.sleep(nanoseconds:600_000_000)
        check(sender.label.contains("短按白键可发送当前正文") && SimulatedChat.keys.count == 4 && SimulatedChat.text == "改过的草稿",
              "ending checks never sends the current text or requires a new dictation")
        let second = uptime()
        hid.key(7,second); hid.key(0,second+0.16)
        try await wait { SimulatedChat.text.isEmpty && sender.idleForDaily }
        check(SimulatedChat.keys.count == 6 && SimulatedChat.clicks == 0,
              "one fresh white tap sends the current manual Codex draft after returning")
        let old = "保留，"
        SimulatedChat.chatGPTWeb(old)
        let originalKeys = SimulatedChat.keys
        bt.simulateAudio(white:false,at:uptime())
        try await wait { sender.idleForDaily && SimulatedChat.text == old+"模拟听写" }
        bt.simulateAudio(white:false,at:uptime())
        try await wait { SimulatedChat.text == old+"模拟听写 模拟听写" }
        SimulatedChat.webClick(1,paragraph:true)
        try await wait { sender.idleForDaily }
        func tapBack() {
            let t = uptime()
            hid.key(11,t); hid.key(0,t+0.15)
        }
        tapBack()
        try await wait { sender.idleForDaily }
        check(SimulatedChat.text == old+"模拟听写" && sender.label.contains("还可撤销 1 段"),
              "clicking a ChatGPT paragraph as soon as the text appears retains both undo offsets")
        SimulatedChat.webClick(0,length:1)
        tapBack()
        check(SimulatedChat.text == old+"模拟听写" && sender.label.contains("选区"),
              "a selected range blocks web Back without consuming the next undo")
        SimulatedChat.webClick(2)
        tapBack()
        try await wait { sender.idleForDaily }
        check(SimulatedChat.text == old && sender.label.contains("本次已撤完"),
              "clicking inside the prefix then pressing Back leaves the previous draft intact")
        func direction(_ code:UInt8) {
            let t = uptime()
            hid.key(code,t); hid.key(0,t+0.12)
        }
        SimulatedChat.webClick(3,paragraph:true)
        direction(5)
        check(SimulatedChat.cursor == 2,"left ring moves the caret by one character in a real draft")
        direction(6)
        check(SimulatedChat.cursor == 3,"right ring moves the caret back to the end")
        hid.key(5,uptime())
        try await wait { SimulatedChat.cursor <= 1 }
        hid.key(0,uptime())
        let stoppedAt = SimulatedChat.cursor
        try await Task.sleep(nanoseconds:230_000_000)
        check(SimulatedChat.cursor == stoppedAt,"hold repeats at the clicked ChatGPT paragraph and release stops movement")
        SimulatedChat.webClick(3,paragraph:true)
        direction(5); direction(5)
        check(SimulatedChat.cursor == 1,"repeated left taps reach the middle")
        bt.simulateAudio(white:false,at:uptime())
        try await Task.sleep(nanoseconds:100_000_000)
        try await wait { sender.idleForDaily }
        check(SimulatedChat.text == "保模拟听写留，","dictation at the moved caret preserves the right-hand text")
        tapBack()
        try await wait { sender.idleForDaily }
        check(SimulatedChat.text == old && SimulatedChat.cursor == 1,"voice undo restores the middle insertion point")
        tapBack()
        try await wait { sender.idleForDaily }
        check(SimulatedChat.text == "留，" && SimulatedChat.cursor == 0,"manual Back removes one character after all voice segments are gone")
        tapBack()
        try await wait { sender.idleForDaily }
        check(SimulatedChat.text == "留，","manual Back stops at start")
        SimulatedChat.webClick(0,length:1)
        tapBack()
        try await wait { sender.idleForDaily }
        check(SimulatedChat.text == "留，" && SimulatedChat.keys == originalKeys && SimulatedChat.clicks == 0 && FocusedWindow.minimized == priorMinimizes,
              "manual Back never deletes a selection, minimizes, submits or clicks")
        let restore = SimulatedChat.preserveEditor()
        defer { restore() }
        SimulatedChat.restoredWebDraft("手打内容")
        for bundle in ["simulated.nonchat","com.google.Chrome"] {
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier = bundle
            NSWorkspace.shared.notificationCenter.post(name:NSWorkspace.didActivateApplicationNotification,object:nil,
                userInfo:[NSWorkspace.applicationUserInfoKey:NSWorkspace.shared.frontmostApplication!])
            try await Task.sleep(nanoseconds:30_000_000)
        }
        SimulatedChat.busy(true)
        bt.simulateAudio(white:false,at:uptime())
        try await wait { sender.idleForDaily && SimulatedChat.text.hasSuffix("模拟听写") }
        check(SimulatedChat.text.hasPrefix("手打内容") && sender.label.contains("可继续听写") &&
              SimulatedChat.keys == originalKeys && SimulatedChat.clicks == 0,
              "after switching back, a typed ChatGPT draft accepts dictation while the answer is streaming")
        SimulatedChat.restoredWebDraft(SimulatedChat.text)
        SimulatedChat.busy(true)
        let blocked = uptime()
        hid.key(7,blocked); hid.key(0,blocked+0.15)
        try await wait { sender.idleForDaily && sender.label.contains("未发送") }
        SimulatedChat.busy(false)
        try await wait { sender.label.contains("已就绪") }
        check(SimulatedChat.keys == originalKeys && SimulatedChat.clicks == 0 && SimulatedChat.text.hasPrefix("手打内容"),
              "a blocked white tap on mixed text is not replayed when the response ends")
        SimulatedChat.restoredWebDraft("甲乙丙")
        direction(5); direction(5)
        check(SimulatedChat.cursor == 1,"two taps reposition the caret after typing")
        bt.simulateAudio(white:false,at:uptime())
        try await wait { sender.idleForDaily && SimulatedChat.text.contains("模拟听写") }
        check(SimulatedChat.text == "甲模拟听写乙丙" && SimulatedChat.keys == originalKeys && SimulatedChat.clicks == 0,
              "dictation at the ring caret leaves both sides of the manually typed text intact")
    }
}
