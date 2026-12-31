import CoreBluetooth
import Foundation

struct CaptureStatus {
    var link = "尚未连接"
    var readyRemote:UUID?
    var hardware = ""
    var linked = false
    var ready = false
    var running = false
    var phase = RemoteAudioManager.Phase.idle
    var metrics = Metrics()
    var reason = ""
    var gesture:BlackKeyGesture.End?
    var recentGestures = [String]()
    var centerStatus = ""
    var centerBusy = false
    var localMode = false
    var savingAudio = false
    var recordingNotice:String?
    var recordingResult:RecordingResult?
    var streak = 0
    var best = 0
    var long = false
    var dropped = 0
    var levels: [Float] = []
    var preview: AudioBufferManager.PreviewState = .off
    var previewDuration = 0.0
    var previewFull = false

    func showPairingGuide(bluetoothAllowed:Bool,hidDetected:Bool) -> Bool {
        bluetoothAllowed && !hidDetected && !linked && !ready
    }
}

// One serial queue owns the peripheral, its protocol state, and the watchdog.
final class BluetoothManager: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let queue = DispatchQueue(label:"local.aivoice.capture.ble",qos:.userInitiated)
    private let writer = DispatchQueue(label:"local.aivoice.capture.metadata",qos:.utility)
    private let service = CBUUID(string:ATVVProtocol.serviceUUID)
    private let command = CBUUID(string:ATVVProtocol.txUUID)
    private let control = CBUUID(string:ATVVProtocol.controlUUID)
    private let audio = CBUUID(string:ATVVProtocol.rxUUID)
    // Optional Device Information fields. A failed read must never block ATVV.
    private let deviceInfo = CBUUID(string:"180A")
    private let modelID = CBUUID(string:"2A24")
    private let firmwareID = CBUUID(string:"2A26")
    private var modelName = ""
    private var firmware = ""
    private let log = DiagnosticLogger()
    private let buffer = AudioBufferManager()
    private let utterance = Utterance()
    private var gesture = BlackKeyGesture()
    private var lastGesture:BlackKeyGesture.End?
    private var recentGestures = [String]()
    let launch:LaunchConnection
    private var targetID:UUID?
    // Apple's confirmation, not the remote press, removes the system pairing.
    // Do not immediately reconnect while macOS is dropping that connection.
    private var forgetWindow:(id:UUID,until:Double)?
    func connectedName(for id:UUID) -> String? {
        queue.sync {
            guard running,linked,targetID==id,session.ready,remote?.identifier==id else {return nil}
            return remote?.name
        }
    }
    func expectPairingChange(_ id:UUID) -> Bool {
        queue.sync {
            guard running, linked, targetID==id,session.ready, session.phase == .idle,
                  !session.centerBusy,skyMode==nil,!capturingWhite,recorder==nil else {return false}
            forgetWindow=(id,uptime()+120)
            return true
        }
    }
    func endPairingChange(_ id:UUID) {
        queue.sync { if forgetWindow?.id == id {forgetWindow=nil} }
    }
    private var failures = 0
    var canRestore:Bool { CBManager.authorization == .allowedAlways }
    func setAutoConnect(_ enabled:Bool) {
        queue.async { [self] in
            launch.setEnabled(enabled,readyRemote:session.ready ? remote?.identifier : nil)
        }
    }
    var onPress:(@MainActor (BlackKeyGesture.Route,Double) ->Void)?
    var onHold:(@MainActor (BlackKeyGesture.Route) ->Void)?
    var onRelease:(@MainActor (BlackKeyGesture.End,PreviewClip?,Int) ->Void)?
    var onSkyEvent:(@MainActor (SkyStream,Double,SkyStream.Event) -> Void)?
    private var skyMode:SkyStream?
    // Pin the route until this physical release, even if the panel disappears.
    private var skyPress:SkyStream?
    func routeSky(_ stream:SkyStream?) -> Bool {
        queue.sync {
            if stream != nil {
                guard running, session.ready, session.phase == .idle, !session.centerBusy,
                      !centerCheck, !buffer.enabled, utterance.enabled, whiteRecorder != nil,
                      recorder == nil, skyPress == nil else { return false }
            }
            skyMode?.revoke()
            skyMode = stream
            return true
        }
    }
    private func skyEvent(_ event:SkyStream.Event,stream:SkyStream) {
        let start = session.metrics.start
        DispatchQueue.main.async { [weak self] in self?.onSkyEvent?(stream,start,event) }
    }
    var onLinkLoss:(@MainActor () ->Void)?
    var onCenterTestEnd:(@MainActor (String) -> Void)?
    var onCenterHeld:(@MainActor () -> Void)?
    var onCenterTap:(@MainActor (Double) -> Void)?
    var onCenterNoAudio:(@MainActor () -> Void)?
    private var testHeld = false
    private var testReleased = false
    private var centerCheck = false
    private var recorder:LocalRecorder?
    private var whiteRecorder:LocalRecorder?
    private var capturingWhite = false
    private var recordingResult:RecordingResult?
    // A previous file can finish syncing after another recording has started.
    private var pendingRecording:URL?
    private let audioWriter = DispatchQueue(label:"local.aivoice.recordings",qos:.utility)
    private func makeRecorder(folder:URL,hostOnly:Bool) -> LocalRecorder {
        LocalRecorder(folder:folder,io:audioWriter,hostOnly:hostOnly) { [weak self] file,result in
            self?.queue.async { [weak self] in
                guard let self, self.pendingRecording == file else { return }
                self.pendingRecording = nil
                self.recordingResult = result
                self.refresh()
            }
        }
    }
    func enableWhiteRecording(_ folder:URL, dailyRemote:UUID? = nil) -> Bool {
        queue.sync { [self] in
            guard recorder == nil, whiteRecorder == nil, !centerCheck, session.ready,
                  session.phase == .idle, !session.centerBusy, buffer.state == .off else { return false }
            if let dailyRemote {
                // Arm both routes in the same queue turn and only for this connection.
                guard running, targetID == dailyRemote, !utterance.enabled else { return false }
                gesture.reset()
                lastGesture = nil
                recentGestures = []
                utterance.enable(true)
            }
            let local = makeRecorder(folder:folder,hostOnly:true)
            local.onFailure = { [weak self] file in
                self?.queue.async { [weak self] in
                    guard let self, self.whiteRecorder?.owns(file) == true else { return }
                    self.session.abortCenter(at:uptime(),reason:"写入失败，已停止录音")
                    self.refresh()
                }
            }
            whiteRecorder = local
            session.centerRecords = true
            refresh()
            return true
        }
    }
    func finishWhiteRecording() {
        queue.async { [self] in
            guard whiteRecorder != nil else { return }
            session.stopWhiteRecording(at:uptime())
            refresh()
        }
    }
    func enterRecorder(folder:URL) -> Bool {
        queue.sync { [self] in
            guard recorder == nil, whiteRecorder == nil, !utterance.enabled, !centerCheck, session.ready,
                  session.phase == .idle, !session.centerBusy, buffer.state == .off else { return false }
            gesture.reset()
            lastGesture = nil
            recentGestures = []
            recorder = makeRecorder(folder:folder,hostOnly:false)
            refresh()
            return true
        }
    }
    func leaveRecorder() {
        queue.sync { [self] in
            guard recorder != nil else { return }
            session.abortCenter(at:uptime(),reason:"已退出录音")
            session.finish("stop_recording",uptime(),close:linked)
            recorder = nil
            refresh()
        }
    }
    var canSwitchApp:Bool { idleSince(0) }
    func idleSince(_ time:Double, remote:UUID? = nil) -> Bool {
        queue.sync {
            running && (remote == nil || targetID == remote) &&
            session.ready && session.phase == .idle && !session.centerBusy &&
            (time == 0 || session.metrics.start < time) &&
            !centerCheck && !buffer.enabled && recorder == nil && !capturingWhite
        }
    }
    func setCenterCheck(_ active:Bool) {
        queue.async { [self] in
            guard !active || recorder == nil else { return }
            centerCheck = active
            session.centerTest = active
            testHeld = false
            testReleased = false
            if !active {
                session.abortCenter(at:uptime(),reason:"白色中键已停用")
                session.centerRecords = false
                whiteRecorder = nil
            }
            refresh()
        }
    }
    func centerEdge(_ value:CenterReport.Edge,at time:Double) {
        queue.async { [self] in
            guard running, session.ready, recorder == nil else { return }
            if value == .down && ((!utterance.enabled && !centerCheck && whiteRecorder == nil) || buffer.enabled) { return }
            if value == .cancel || value == .down {
                testHeld = false
                testReleased = false
            }
            session.center(value,at:time)
            if centerCheck, !utterance.enabled, let result = session.lastTapCheck {
                DispatchQueue.main.async { [weak self] in self?.onCenterTestEnd?(result) }
            }
            if value.isCenterUp && testHeld { testReleased = true }
            completeCenterTestIfReady()
            refresh()
        }
    }
    private func completeCenterTestIfReady() {
        guard testReleased, testHeld, centerCheck, !session.centerBusy, !utterance.enabled,
              session.ready, session.phase == .idle, recorder == nil, !buffer.enabled else { return }
        testReleased = false
        testHeld = false
        let summary = session.centerTestSummary
        DispatchQueue.main.async { [weak self] in self?.onCenterTestEnd?(summary) }
    }
    func setSending(_ enabled:Bool) {
        queue.async {
            guard !enabled || self.recorder == nil else { return }
            self.centerCheck = false
            self.session.centerTest = false
            self.session.abortCenter(at:uptime(),reason:"已切换发送设置")
            self.gesture.reset()
            self.lastGesture = nil
            self.recentGestures = []
            self.utterance.enable(enabled)
            self.refresh()
        }
    }
    func setPreview(_ enabled:Bool) {
        queue.async { [self] in
            guard recorder == nil, whiteRecorder == nil, !centerCheck, !session.centerBusy else { return }
            guard session.phase == .idle || !enabled else { refresh(); return }
            gesture.reset()
            lastGesture = nil
            buffer.setPreview(enabled)
            refresh()
        }
    }
    func preview(_ result:@escaping (PreviewClip?)->Void) {
        queue.async { [self] in
            let audio = session.phase == .idle ? buffer.clip : nil
            DispatchQueue.main.async { result(audio) }
        }
    }
    private lazy var session = RemoteAudioManager(log:log)
    private var central: CBCentralManager?
    private var remote: CBPeripheral?
    private var tx: CBCharacteristic?
    private var required = Set<CBUUID>()
    private var pending = [String]()
    private var timer: DispatchSourceTimer?
    private var running = false
    private var link = "尚未连接"
    private var deadline = 0.0
    private var attempts = 0
    private var lastRefresh = 0.0
    private var nextLookup = 0.0
    private var nextCaps = 0.0
    private var negotiating = false
    private var linked = false
    var update: ((CaptureStatus)->Void)?

    init(launch:LaunchConnection = LaunchConnection()) {
        self.launch = launch
        super.init()
        session.onCenterTap = { [weak self] down in
            guard let self, self.recorder == nil, !self.buffer.enabled,
                  !self.centerCheck, self.utterance.enabled else { return }
            DispatchQueue.main.async { [weak self] in self?.onCenterTap?(down) }
        }
        session.onCenterHold = { [weak self] in
            guard let self, self.recorder == nil, self.whiteRecorder == nil, !self.buffer.enabled else { return }
            self.testHeld = self.centerCheck && !self.utterance.enabled
            DispatchQueue.main.async { [weak self] in self?.onCenterHeld?() }
        }
        session.onCenterNoAudio = { [weak self] in
            guard let self, self.whiteRecorder == nil, self.utterance.enabled else { return }
            DispatchQueue.main.async { [weak self] in self?.onCenterNoAudio?() }
        }
        session.onStart = { [weak self] rate in
            guard let self else { return }
            self.buffer.begin(rate:rate)
            self.lastGesture = nil
            self.capturingWhite = self.session.centerStream && self.whiteRecorder != nil
            if self.capturingWhite {
                self.recordingResult = nil
                self.utterance.clear()
                self.gesture.reset()
                self.whiteRecorder?.start(rate:rate,hostStream:true)
                self.pendingRecording = self.whiteRecorder?.activeURL
                return
            }
            if let recorder = self.recorder {
                self.recordingResult = nil
                recorder.start(rate:rate,hostStream:self.session.centerStream)
                self.pendingRecording = recorder.activeURL
                return
            }
            let m = self.session.metrics
            let route = self.gesture.start(m,preview:self.buffer.enabled,center:self.session.centerStream)
            if let sky = self.skyMode, route == .current {
                self.utterance.clear()
                self.skyPress = sky
                sky.begin(m.start,rate:rate)
                self.skyEvent(.began,stream:sky)
                return
            }
            if self.utterance.start(rate:rate,preview:self.buffer.enabled), let route, route != .skydive {
                DispatchQueue.main.async { [weak self] in self?.onPress?(route,m.start) }
            }
        }
        session.onRecordingSync = { [weak self] in self?.whiteRecorder?.markSync() }
        session.onPCM = { [weak self] samples in
            guard let self else { return }
            self.buffer.receive(samples)
            if self.capturingWhite { self.whiteRecorder?.receive(samples);return }
            if let recorder = self.recorder { recorder.receive(samples);return }
            if let sky = self.skyPress {
                if self.gesture.progress(self.session.metrics) == .current {
                    self.skyEvent(.held,stream:sky)
                }
                sky.receive(samples)
                return
            }
            self.utterance.append(samples)
            // In the foreground check only frame statistics and key
            // outcomes are shown. No dictation clip is retained.
            if let route = self.gesture.progress(self.session.metrics), route != .skydive {
                DispatchQueue.main.async { [weak self] in self?.onHold?(route) }
            }
        }
        session.onEnd = { [weak self] why in
            guard let self else { return }
            let preview = self.buffer.enabled
            self.buffer.finish()
            if let sky = self.skyPress {
                sky.end()
                self.skyPress = nil
                self.gesture.reset()
                self.skyEvent(.ended,stream:sky)
                return
            }
            if self.capturingWhite {
                self.capturingWhite = false
                self.whiteRecorder?.end(why)
                return
            }
            if let recorder = self.recorder { recorder.end(why);return }
            let m = self.session.metrics
            let result = self.gesture.finish(why,metrics:m)
            if !preview {
                self.lastGesture = result
                let kind:String
                switch result {
                case .tap: kind = "tap"
                case .cancelled: kind = "cancelled"
                case .held(let route): kind = "hold_" + route.rawValue
                }
                self.log.record(m.stop ?? uptime(),"gesture",m.sid,"kind=" + kind)
                if !self.utterance.enabled {
                    let names = ["tap":"轻按","hold_current":"黑键长按","hold_skydive":"白色中键长按"]
                    self.recentGestures = Array((self.recentGestures + [names[kind] ?? "中止"]).suffix(5))
                }
            }
            if self.utterance.live {
                let clip:PreviewClip?
                if case .held = result {
                    clip = self.utterance.finish(why,metrics:m)
                } else {
                    self.utterance.clear()
                    clip = nil
                }
                DispatchQueue.main.async { [weak self] in self?.onRelease?(result,clip,m.frames) }
            }
        }
        log.record(uptime(),"app_ready")
        session.send = { [weak self] data, tag in self?.write(data,tag) ?? false }
    }
    func start(restoring id:UUID? = nil) {
        queue.async { [self] in
            guard !self.running else { return }
            self.targetID = id
            self.failures = 0
            self.nextLookup = 0
            self.running = true
            self.link = id == nil ? "等待蓝牙授权" : "自动连接上次的遥控器"
            self.log.record(uptime(),id == nil ? "connect_clicked" : "connect_on_launch")
            self.refresh()
            let clock = DispatchSource.makeTimerSource(queue:self.queue)
            clock.schedule(deadline:.now(),repeating:.milliseconds(50),leeway:.milliseconds(5))
            clock.setEventHandler { [weak self] in self?.tick() }
            self.timer = clock
            clock.resume()
            self.central = CBCentralManager(delegate:self,queue:self.queue,
                options:[CBCentralManagerOptionShowPowerAlertKey:false])
        }
    }
    func stop(_ reason: String = "manual") {
        queue.sync {
            if reason == "manual" { launch.setEnabled(false,readyRemote:nil) }
            shutDown(reason, "已断开")
        }
        if reason == "quit" { audioWriter.sync {} }
    }
    // Check and stop on the BLE queue together. A newly started recording or
    // another device must not be interrupted by a stale confirmation.
    func releaseForOtherMac(_ id:UUID) -> Bool {
        queue.sync {
            guard running, linked, targetID == id, session.ready, session.phase == .idle,
                  !session.centerBusy, !session.recordingLatched, !centerCheck, !buffer.enabled,
                  recorder == nil, !capturingWhite, skyMode == nil, forgetWindow == nil else { return false }
            launch.setEnabled(false,readyRemote:nil)
            shutDown("switch_mac","本机飞咕已断开 · 自动连接已关闭")
            return true
        }
    }
    func export(_ url: URL, done: @escaping (Bool)->Void) {
        queue.async {
            let snapshot = self.log.snapshot()
            self.writer.async {
                let ok = (try? snapshot.csv().write(to:url,atomically:true,encoding:.utf8)) != nil
                DispatchQueue.main.async { done(ok) }
            }
        }
    }
    private func refresh() {
        lastRefresh = uptime()
        let hardware = [modelName, firmware.isEmpty ? "" : "固件 " + firmware].filter { !$0.isEmpty }.joined(separator:" · ")
        let status = CaptureStatus(link:link,readyRemote:session.ready ? targetID : nil,
            hardware:hardware,linked:linked,ready:session.ready,running:running,
            phase:session.phase,metrics:session.metrics,reason:session.lastReason,gesture:lastGesture,
            recentGestures:recentGestures,
            centerStatus:session.centerStatus,centerBusy:session.centerBusy,
            localMode:recorder != nil,savingAudio:recorder?.active == true || capturingWhite,
            recordingNotice:session.recordingNotice,recordingResult:recordingResult,
            streak:session.streak,best:session.bestStreak,long:session.passedLong,dropped:log.dropped,
            levels:buffer.levels,preview:buffer.state,previewDuration:buffer.duration,previewFull:buffer.truncated)
        DispatchQueue.main.async { [weak self] in self?.update?(status) }
    }
    private func shutDown(_ reason: String, _ message: String) {
        let t = uptime()
        session.abortCenter(at:t,reason:"已停止")
        session.finish(reason,t,close:linked)
        running = false
        link = message
        log.record(t,reason)
        timer?.cancel()
        timer = nil
        if central?.state == .poweredOn {
            central?.stopScan()
            if let p = remote { central?.cancelPeripheralConnection(p) }
        }
        resetPeripheral()
        central?.delegate = nil
        central = nil
        refresh()
    }
    private func resetPeripheral() {
        forgetWindow=nil
        skyMode?.revoke()
        skyMode = nil
        skyPress?.end()
        skyPress = nil
        remote?.delegate = nil
        remote = nil
        modelName = ""
        firmware = ""
        tx = nil
        required.removeAll()
        pending.removeAll()
        negotiating = false
        attempts = 0
        deadline = 0
        linked = false
        session.disconnected(at:uptime())
        whiteRecorder = nil
        session.centerRecords = false
        capturingWhite = false
        recorder = nil
        centerCheck = false
        buffer.setPreview(false)
        gesture.reset()
        lastGesture = nil
        recentGestures = []
        utterance.enable(false)
        DispatchQueue.main.async { [weak self] in self?.onLinkLoss?() }
    }
    private func retryKnownRemote(_ reason:String,_ message:String) {
        guard running, targetID != nil else { shutDown(reason,message); return }
        if let p = remote, central?.state == .poweredOn { central?.cancelPeripheralConnection(p) }
        resetPeripheral()
        failures = min(failures+1,4)
        let delay = 1 << failures
        nextLookup = uptime()+Double(delay)
        link = "等待上次的遥控器，轻按方向键唤醒"
        log.record(uptime(),reason,0,"retry_seconds=\(delay)")
        refresh()
    }
    private func tick() {
        let t = uptime()
        session.tick(at:t)
        completeCenterTestIfReady()
        if let c = central, c.state == .poweredOn {
            if remote == nil && t >= nextLookup { lookup(c) }
            if deadline > 0 && t >= deadline && !session.ready {
                retryKnownRemote("setup_timeout","握手超时，请唤醒遥控器后重试")
                return
            }
            if negotiating && !session.ready && t >= nextCaps {
                guard attempts < 3 else { retryKnownRemote("caps_timeout","未收到按住说话能力，请重新连接"); return }
                attempts += 1
                nextCaps = t + 2
                let sent = write(session.capabilitiesRequest,"caps")
                log.record(t,"caps_request",0,"attempt=\(attempts) queued=\(sent)")
            }
        }
        if t - lastRefresh >= 0.1 { refresh() }
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === self.central, running else { return }
        log.record(uptime(),"bluetooth",0,"state=\(central.state.rawValue)")
        switch central.state {
        case .poweredOn: lookup(central)
        case .unauthorized: shutDown("unauthorized","未获蓝牙权限，请在系统设置中确认")
        case .unsupported: shutDown("unsupported","当前 Mac 无法使用蓝牙低功耗连接")
        default:
            resetPeripheral()
            link = "等待系统蓝牙就绪"
        }
        refresh()
    }
    private func matches(_ p: CBPeripheral) -> Bool {
        LaunchConnection.matches(p.identifier,name:p.name,target:targetID)
    }
    private func lookup(_ central: CBCentralManager) {
        guard running,remote == nil else { return }
        nextLookup = uptime()+2
        if let id = targetID, let p = central.retrievePeripherals(withIdentifiers:[id]).first(where:matches) {
            connect(p,central)
        } else if let p = central.retrieveConnectedPeripherals(withServices:[service]).first(where:matches) {
            connect(p,central)
        } else if !central.isScanning {
            link = targetID == nil ? "搜索中，请轻按方向键唤醒" : "正在找上次的遥控器，轻按方向键唤醒"
            log.record(uptime(),"scan")
            central.scanForPeripherals(withServices:nil,options:nil)
        }
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String:Any], rssi RSSI: NSNumber) {
        guard central === self.central, running, remote == nil, matches(peripheral) else { return }
        connect(peripheral,central)
    }
    private func connect(_ p: CBPeripheral,_ c: CBCentralManager) {
        c.stopScan()
        remote = p
        p.delegate = self
        link = targetID == nil ? "连接 Chromecast Remote" : "正在重连，休眠时请轻按方向键唤醒"
        deadline = uptime()+12
        log.record(uptime(),"connecting")
        c.connect(p)
    }
    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        guard central === self.central, p === remote else { return }
        linked = true
        link = "蓝牙已连接，正在协商语音"
        log.record(uptime(),"connected")
        deadline = uptime()+10
        p.discoverServices([service,deviceInfo])
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        guard central === self.central,p === remote else { return }
        log.record(uptime(),"connection_error",0,"code=\((error as NSError?)?.code ?? 0)")
        retryKnownRemote("connect_failed","连接失败，请唤醒后重试")
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        guard central === self.central,p === remote else { return }
        log.record(uptime(),"disconnect",0,"code=\((error as NSError?)?.code ?? 0)")
        if stopAfterPairingChange(p.identifier) { return }
        resetPeripheral()
        link = "连接中断，正在重新查找"
        nextLookup = uptime()+1
        refresh()
    }
    private func stopAfterPairingChange(_ id:UUID) -> Bool {
        guard let pending=forgetWindow,pending.id==id, targetID==id, uptime()<=pending.until else {return false}
        launch.clearStartupTarget(id)
        shutDown("pairing_change","已断开 · 配对状态请查看 Mac 蓝牙")
        return true
    }
    func peripheral(_ p: CBPeripheral,didDiscoverServices error: Error?) {
        guard p === remote else { return }
        guard error == nil, let s = p.services?.first(where:{$0.uuid == service}) else {
            shutDown("service_missing","未发现 ATVV 语音服务"); return
        }
        p.discoverCharacteristics([command,audio,control],for:s)
        if let info = p.services?.first(where:{$0.uuid == deviceInfo}) {
            p.discoverCharacteristics([modelID,firmwareID],for:info)
        }
    }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard p === remote else { return }
        if s.uuid == deviceInfo {
            if error == nil {
                for c in s.characteristics ?? [] where (c.uuid == modelID || c.uuid == firmwareID) && c.properties.contains(.read) {
                    p.readValue(for:c)
                }
            }
            return
        }
        guard s.uuid == service else { return }
        guard error == nil, let chars = s.characteristics,
              let writeChar = chars.first(where:{$0.uuid == command}),
              let data = chars.first(where:{$0.uuid == audio}),
              let events = chars.first(where:{$0.uuid == control}) else {
            shutDown("characteristic_missing","语音通道不完整"); return
        }
        tx = writeChar
        required = [audio,control]
        p.setNotifyValue(true,for:data)
        p.setNotifyValue(true,for:events)
    }
    func peripheral(_ p: CBPeripheral,didUpdateNotificationStateFor c: CBCharacteristic,error: Error?) {
        guard p === remote else { return }
        guard error == nil && c.isNotifying else {
            shutDown("notify_error","语音通知订阅中断"); return
        }
        log.record(uptime(),c.uuid == audio ? "audio_subscribed" : "control_subscribed")
        required.remove(c.uuid)
        if required.isEmpty && !negotiating && !session.ready {
            negotiating = true
            nextCaps = 0
        }
    }
    private func write(_ data:Data,_ tag:String) -> Bool {
        guard let p = remote, let tx, p.state == .connected else { return false }
        if tx.properties.contains(.write) {
            pending.append(tag)
            p.writeValue(data,for:tx,type:.withResponse)
        } else if tx.properties.contains(.writeWithoutResponse) && p.canSendWriteWithoutResponse {
            p.writeValue(data,for:tx,type:.withoutResponse)
            log.record(uptime(),"write_no_ack",0,"cmd=\(tag)")
        } else { return false }
        return true
    }
    func peripheral(_ p:CBPeripheral,didWriteValueFor c:CBCharacteristic,error:Error?) {
        guard p === remote,c.uuid == command else { return }
        let tag = pending.isEmpty ? "unknown" : pending.removeFirst()
        if error != nil, tag == "center_open" || tag == "center_close" {
            session.abortCenter(at:uptime(),reason:"中键蓝牙指令失败")
        }
        log.record(uptime(),error == nil ? "write_ack" : "write_error",0,
                   "cmd=\(tag) code=\((error as NSError?)?.code ?? 0)")
    }
    func peripheral(_ p:CBPeripheral,didUpdateValueFor c:CBCharacteristic,error:Error?) {
        let now = uptime()
        guard p === remote else { return }
        if c.uuid == modelID || c.uuid == firmwareID {
            guard error == nil, let data = c.value, let value = LaunchConnection.infoLabel(data) else { return }
            if c.uuid == modelID { modelName = value } else { firmware = value }
            refresh()
            return
        }
        guard error == nil,let data = c.value else {
            log.record(now,c.uuid == audio ? "audio_error" : "control_error",0,"code=\((error as NSError?)?.code ?? 0)")
            return
        }
        if c.uuid == audio { session.audio(data,at:now) }
        if c.uuid == control || c.uuid == command {
            let wasReady = session.ready
            session.control(data,at:now)
            if !wasReady && session.ready {
                failures = 0
                targetID = p.identifier
                launch.remember(p.identifier)
            }
            if session.ready {
                negotiating = false
                deadline = 0
                link = "Chromecast Remote"
            }
            refresh()
        }
    }
}
