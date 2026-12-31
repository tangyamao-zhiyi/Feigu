import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class CaptureModel: NSObject, ObservableObject, AVAudioPlayerDelegate {
    let bluetooth:BluetoothManager
    lazy var sender = VoiceSender(bluetooth:bluetooth)
    @Published var state = CaptureStatus()
    @Published var showDetails = false
    @Published var showTranscript = false
    @Published private(set) var autoConnect = false
    @Published var playing = false
    @Published private(set) var playingFile:URL?
    @Published private(set) var copiedFile:URL?
    private var clearCopy:DispatchWorkItem?
    @Published var feedback = ""
    @Published var effect: ListeningMode = .gentle
    @Published var preparing = false
    private let location:RecordingLocation
    @Published private(set) var rememberedDaily:UUID?
    @Published private(set) var dailyError:String?
    @Published private(set) var dailyFolderTarget:UUID?
    var needsDailyFolder:Bool { dailyFolderTarget != nil }
    private var promptedFolderFor:UUID?
    private var choosingFolder = false
    private var dailyAttempts = 0
    private var nextAttempt = 0.0
    @Published private(set) var saveFolder:URL?
    @Published private(set) var blackFolder:URL?
    private(set) var pausedSending:(sky:Bool,codex:Bool)?
    private let playbackQueue = DispatchQueue(label:"local.aivoice.playback",qos:.userInitiated)
    private var player: AVAudioPlayer?
    private var playbackToken = 0
    init(bluetooth:BluetoothManager = BluetoothManager(), location:RecordingLocation = RecordingLocation()) {
        self.bluetooth = bluetooth
        self.location = location
        super.init()
        saveFolder = location.folder
        autoConnect = bluetooth.launch.enabled
        if #available(macOS 26.0,*), let known = bluetooth.launch.target {
            bluetooth.launch.adoptDailyDefault(known)
        }
        rememberedDaily = bluetooth.launch.dailyRemote
        bluetooth.update = { [weak self] newState in
            guard let self else { return }
            if newState.phase != .idle || newState.savingAudio || newState.centerBusy ||
                (self.state.ready && !newState.ready) ||
                (self.playingFile != nil && self.playingFile != newState.recordingResult?.file) {
                if self.playing || self.preparing || self.playingFile != nil { self.stopPlayback() }
            }
            if self.state.recordingNotice != newState.recordingNotice {
                self.sender.showRecordingNotice(newState.recordingNotice)
            }
            if self.state.readyRemote != newState.readyRemote {
                self.dailyFolderTarget = nil
                self.resetDailyAttempts()
            }
            self.state = newState
            if !newState.ready && self.blackFolder != nil {
                self.blackFolder = nil
                self.pausedSending = nil
            }
            if #available(macOS 26.0,*) { self.restoreDailyIfReady() }
        }
    }
    var dailyRequested:Bool {
        guard let rememberedDaily else { return false }
        return state.readyRemote == nil || state.readyRemote == rememberedDaily
    }
    var canStartDaily:Bool {
        state.readyRemote != nil && state.ready && state.phase == .idle && !state.centerBusy &&
        !state.localMode && blackFolder == nil && state.preview == .off && sender.idleForDaily
    }
    private func resetDailyAttempts() {
        dailyAttempts = 0
        nextAttempt = 0
        dailyError = nil
    }
    func setDaily(_ value:Bool) {
        if !value {
            guard !sender.dailyActive || (state.phase == .idle && !state.centerBusy) else { return }
            sender.stopDaily()
            sender.forgetSkyRelay()
            bluetooth.launch.rememberDaily(nil)
            rememberedDaily = nil
            dailyFolderTarget = nil
            promptedFolderFor = nil
            resetDailyAttempts()
            return
        }
        guard let id = state.readyRemote, canStartDaily, !choosingFolder else { return }
        promptedFolderFor = nil
        resetDailyAttempts()
        guard activateDaily(for:id) else { return }
        bluetooth.launch.rememberDaily(id)
        rememberedDaily = id
    }
    private func activateDaily(for id:UUID) -> Bool {
        guard let folder = saveFolder, RecordingLocation.canSave(to:folder) else {
            if sender.trusted { dailyFolderTarget = id }
            dailyError = saveFolder == nil ? "请先选择录音保存位置" : "录音保存位置不可用，请重新选择。"
            return false
        }
        dailyFolderTarget = nil
        dailyError = sender.startDaily(remote:id,folder:folder)
        if dailyError == nil { feedback = "" }
        return dailyError == nil
    }
    // HID enumeration can trail the BLE handshake. Never arm a different
    // device or silently substitute another folder when reconnecting.
    private func restoreDailyIfReady() {
        if let id = state.readyRemote, state.ready, bluetooth.launch.needsDailyDefault {
            bluetooth.launch.adoptDailyDefault(id)
            rememberedDaily = bluetooth.launch.dailyRemote
        }
        guard let id = state.readyRemote, id == rememberedDaily, !sender.dailyActive, !choosingFolder,
              dailyAttempts < 5, uptime() >= nextAttempt, canStartDaily else { return }
        dailyAttempts += 1
        nextAttempt = uptime() + 1
        if activateDaily(for:id) { resetDailyAttempts() }
        else if !sender.trusted || needsDailyFolder {
            dailyAttempts = 5
        }
    }
    func refreshAuthorization() {
        sender.refreshPermission()
        guard dailyRequested, !sender.dailyActive, sender.trusted else { return }
        resetDailyAttempts()
        restoreDailyIfReady()
    }
    var canChooseFolder:Bool {
        blackFolder == nil && sender.whiteFolder == nil && !state.localMode &&
        !sender.testing && !sender.checkingCenter && !state.centerBusy && state.phase == .idle
    }
    func promptForDailyFolderIfNeeded() {
        guard let id = dailyFolderTarget, id == state.readyRemote, promptedFolderFor != id,
              sender.trusted, canStartDaily else { return }
        selectRecordingFolder()
    }
    func selectRecordingFolder() {
        guard canChooseFolder, !choosingFolder else { return }
        let target = dailyFolderTarget
        if let target { promptedFolderFor = target }
        let panel = NSOpenPanel()
        panel.title = fg("录音保存位置")
        panel.message = fg(target == nil ? "选择保存 WAV 录音的文件夹" : "请选择保存 WAV 录音的文件夹。确认后启用日常模式，不会开始录音。")
        panel.prompt = fg(target == nil ? "选择文件夹" : "确认并启用")
        if let saveFolder, RecordingLocation.isDirectory(saveFolder) { panel.directoryURL = saveFolder }
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        // The system panel runs a nested event loop. Don't reopen it on an
        // activation notification, or apply the choice to a different remote.
        choosingFolder = true
        let result = panel.runModal()
        choosingFolder = false
        guard result == .OK, let url = panel.url, canChooseFolder,
              target == dailyFolderTarget else { return }
        guard location.select(url) else { feedback = "该文件夹不可写，请更换保存位置。"; return }
        if playingFile != nil { stopPlayback() }
        saveFolder = url
        dailyFolderTarget = nil
        promptedFolderFor = nil
        resetDailyAttempts()
        feedback = ""
        if let target, state.readyRemote == target, sender.trusted { setDaily(true) }
    }
    func openRecordings() {
        guard let folder = saveFolder, RecordingLocation.isDirectory(folder), NSWorkspace.shared.open(folder) else {
            feedback = "无法打开文件夹，请检查录音保存位置。"
            return
        }
        feedback = ""
    }
    func enableRecorder(white:Bool) {
        guard canChooseFolder, !sender.centerEnabled, state.preview == .off, state.ready else { return }
        guard let url = saveFolder, RecordingLocation.canSave(to:url) else {
            feedback = "录音保存位置不可用，请重新选择。"
            return
        }
        if white { feedback = ""; sender.whiteRecording(url); return }
        if sender.enabled {
            pausedSending = (sender.sendToSky,sender.sendToCodex)
            sender.setEnabled(false)
        }
        guard bluetooth.enterRecorder(folder:url) else {
            resumeSending()
            feedback = "请等遥控器空闲后再进入录音模式。"
            return
        }
        feedback = ""
        blackFolder = url
    }
    func exitRecording() {
        bluetooth.leaveRecorder()
        blackFolder = nil
        resumeSending()
    }
    private func resumeSending() {
        guard let old = pausedSending else { return }
        pausedSending = nil
        guard state.ready else { return }
        sender.setEnabled(true)
        sender.setSkySending(old.sky)
        sender.setCodexSending(old.codex)
    }
    func setAutoConnect(_ value:Bool) {
        autoConnect = value
        bluetooth.setAutoConnect(value)
        feedback = ""
    }
    var canReleaseRemote:Bool {
        state.readyRemote != nil && state.ready && state.phase == .idle && !state.centerBusy &&
        !state.savingAudio && state.recordingNotice == nil && !state.localMode && state.preview == .off &&
        !playing && !preparing && !choosingFolder && sender.idleForDaily && !sender.skyVoice &&
        sender.unsavedTranscript == nil
    }
    func releaseRemote(_ remote:UUID) -> Bool {
        guard canReleaseRemote, remote == state.readyRemote, bluetooth.releaseForOtherMac(remote) else {
            feedback = "切换已取消，请等遥控器空闲后再试。"
            return false
        }
        autoConnect = false
        feedback = "本机飞咕已断开。若系统蓝牙仍连接，请断开这只遥控器。切回来时点「连接遥控器」。"
        return true
    }
    func restoreConnection() {
        guard let id = bluetooth.launch.target else { return }
        guard bluetooth.canRestore else {
            feedback = "请点击「连接遥控器」并确认系统蓝牙权限。"
            return
        }
        connect(restoring:id)
    }
    func connection() {
        feedback = ""
        stopPlayback()
        if state.running {
            bluetooth.stop()
            autoConnect = false
            feedback = "已断开。若要恢复启动时自动连接，请重新勾选。"
            return
        }
        connect(restoring:nil)
    }
    private func connect(restoring idToRestore:UUID?) {
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier:id).contains(where:{
               !$0.isTerminated && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
           }) {
            feedback = "另一个版本仍在运行。听完旧片段后，请先退出旧版再连接。"
            return
        }
        bluetooth.start(restoring:idToRestore)
    }
    // Keep the original file URL all the way from the writer to the button.
    // Revalidate at click time, including clicks queued while the row changed.
    var savedFile:URL? {
        guard !state.savingAudio, let file=state.recordingResult?.file,
              file.deletingLastPathComponent().standardizedFileURL.path == saveFolder?.standardizedFileURL.path else { return nil }
        return file
    }
    var canPlayFile:Bool {
        state.phase == .idle && !state.savingAudio && !state.centerBusy && state.recordingNotice == nil
    }
    private func available(_ file:URL) -> Bool {
        guard savedFile == file else { return false }
        guard RecordingResult.isAvailable(file) else {
            feedback = "找不到这段录音或无法读取，请检查保存位置。"
            return false
        }
        return true
    }
    func toggleFile(_ file:URL) {
        if playingFile == file { stopPlayback(); return }
        guard canPlayFile, available(file) else { return }
        stopPlayback()
        feedback = ""
        do {
            let audio = try AVAudioPlayer(contentsOf:file)
            audio.delegate = self
            guard audio.play() else {
                feedback = "无法播放，请检查 Mac 输出设备。"
                return
            }
            player = audio
            playingFile = file
        } catch { feedback = "无法播放这段录音，请检查 WAV 文件。" }
    }
    func copyFile(_ file:URL, to pasteboard:NSPasteboard = .general) {
        clearCopy?.cancel()
        copiedFile = nil
        guard available(file) else { return }
        pasteboard.clearContents()
        guard pasteboard.writeObjects([file as NSURL]) else {
            feedback = "无法复制录音文件，请重试。"
            return
        }
        feedback = ""
        copiedFile = file
        let clear = DispatchWorkItem { [weak self] in self?.copiedFile = nil }
        clearCopy = clear
        DispatchQueue.main.asyncAfter(deadline:.now()+2,execute:clear)
    }
    func stopPlayback() {
        playbackToken &+= 1
        if playingFile != nil { playingFile = nil }
        if playing { playing = false }
        if preparing { preparing = false }
        player?.stop()
        player = nil
    }
    func previewSetting(_ enabled:Bool) {
        guard !dailyRequested else { return }
        stopPlayback()
        feedback = ""
        bluetooth.setPreview(enabled)
    }
    func chooseMode(_ filtered:ListeningMode) {
        guard effect != filtered else { return }
        effect = filtered
        if playing || preparing {
            let position = player?.currentTime ?? 0
            stopPlayback()
            play(from:position)
        }
    }
    func play(from position:Double = 0) {
        if playing || preparing { stopPlayback(); return }
        if playingFile != nil { stopPlayback() }
        feedback = ""
        preparing = true
        playbackToken &+= 1
        let token = playbackToken
        let mode = effect
        bluetooth.preview { [weak self] clip in
            guard let self, self.playbackToken == token else { return }
            guard let clip, self.state.preview == .playable else { self.stopPlayback(); return }
            self.playbackQueue.async { [weak self] in
                let data = clip.waveData(mode:mode)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.playbackToken == token, self.state.preview == .playable else { return }
                    self.preparing = false
                    do {
                        let player = try AVAudioPlayer(data:data)
                        player.delegate = self
                        if position < player.duration { player.currentTime = position }
                        self.player = player
                        self.playing = player.play()
                        if !self.playing { self.feedback = "无法播放，请检查 Mac 输出设备。" }
                    } catch { self.feedback = "无法加载本次试听，请重新采集。" }
                }
            }
        }
    }
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag:Bool) {
        guard self.player === player else { return }
        stopPlayback()
        if !flag { feedback = "播放中断，请检查录音文件。" }
    }
    func audioPlayerDecodeErrorDidOccur(_ player:AVAudioPlayer, error:Error?) {
        audioPlayerDidFinishPlaying(player,successfully:false)
    }
    func exportLog() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "AI-Voice-Remote-\(Int(Date().timeIntervalSince1970)).csv"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.bluetooth.export(url) { [weak self] ok in
                self?.feedback = ok ? "已导出时序和统计数据，无语音内容。" : "导出失败，请选择可写目录。"
            }
        }
    }
}
struct Envelope: View {
    var history: [Float]
    var live: Bool
    var body: some View {
        Canvas { ctx, rect in
            let step = rect.width / 120
            for i in 0..<120 {
                let j = i - 120 + history.count
                let level = j >= 0 ? CGFloat(history[j]) : 0
                let height = max(2,rect.height * level)
                let bar = CGRect(x:CGFloat(i)*step,y:(rect.height-height)*0.5,
                                 width:step*0.62,height:height)
                let style = live && j >= 0 ? Color.teal : Color.secondary.opacity(j < 0 ? 0.20 : 0.55)
                ctx.fill(Path(roundedRect:bar,cornerRadius:2),with:.color(style))
            }
        }.accessibilityLabel(fg("最近 120 帧音频峰值波形"))
    }
}
private struct SettingsGroup<Content:View>:View {
    @ViewBuilder var content:Content
    var body:some View {
        VStack(alignment:.leading,spacing:0) { content }
            .padding(.horizontal,15).padding(.vertical,3)
            .background(.background,in:RoundedRectangle(cornerRadius:13))
            .overlay(RoundedRectangle(cornerRadius:13).stroke(.primary.opacity(0.06),lineWidth:1))
    }
}

struct ControlTitle:View {
    let title:String
    let symbol:String
    init(_ title:String,_ symbol:String) { self.title = title; self.symbol = symbol }
    var body:some View {
        HStack(spacing:9) {
            Image(systemName:symbol).frame(width:18).foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text(fg(title)).fontWeight(.medium)
        }.fixedSize()
    }
}

struct DiagnosticsHeader:View {
    @Binding var expanded:Bool
    var body:some View {
        Button { expanded.toggle() } label:{
            HStack(spacing:8) {
                ControlTitle("测试与诊断","waveform.path.ecg")
                Spacer(minLength:4)
                Text(fg(expanded ? "收起" : "展开")).font(.callout).foregroundStyle(Color.accentColor)
                Image(systemName:expanded ? "chevron.up" : "chevron.down")
                    .font(.caption.bold()).foregroundStyle(.secondary)
            }
            .padding(.horizontal,15)
            .frame(maxWidth:.infinity,minHeight:44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(fg("测试与诊断"))
        .accessibilityValue(fg(expanded ? "已展开" : "已收起"))
    }
}

struct CaptureView:View {
    @AppStorage(FeiguLanguage.key) private var language = FeiguLanguage.initial
    private typealias TransferState<Value> = SwiftUI.State<Value>
    @TransferState private var switchingMac = false
    @TransferState private var releaseTarget:UUID?
    @ObservedObject var model:CaptureModel
    @ObservedObject var sender:VoiceSender
    init(model:CaptureModel) {
        self.model = model
        self.sender = model.sender
    }
    private var state:CaptureStatus { model.state }
    private var active:Bool { state.phase != .idle }
    private var busy:Bool { active || state.centerBusy }
    private var blackRecording:Bool { model.blackFolder != nil || state.localMode }
    private var status:String {
        if !state.ready { return state.link }
        if sender.ringOnly { return sender.dailyActive ? sender.label : "仅测滚动 · 不提交" }
        if let notice = state.recordingNotice { return notice }
        if sender.skyVoice { return sender.netflixStatus }
        if state.centerBusy && !state.centerStatus.isEmpty { return state.centerStatus }
        if blackRecording { return active ? "正在录音" : "按住黑键录音，松开保存" }
        if sender.checkingCenter { return "按键测试中 · 不发送，不最小化" }
        switch state.phase {
        case .waiting: return "等待声音"
        case .receiving: return "正在收音"
        case .idle:
            switch state.reason {
            case "release" where state.metrics.frames == 0 && state.gesture != .tap: return "未收到声音"
            case "center_interrupted","packet_gap","remote_timeout","no_first_notification","no_decodable_frame":
                return "收音中断，请重试"
            default: break
            }
            if sender.dailyActive {
                return sender.recentDailyStatus ?? (sender.pointerMode ? "鼠标模式 · 圆环移动 · 白键点击" : "长按黑键听写 · 长按白键录音")
            }
            if sender.trusted && model.needsDailyFolder { return "日常模式未启用 · 等待选择录音保存位置" }
            if model.dailyRequested { return sender.trusted ? (model.dailyError ?? "正在接入遥控器按键") : "等待辅助功能授权 · 已保留日常模式" }
            if sender.whiteFolder != nil { return "长按白键 2 秒开始录音" }
            if state.preview == .armed { return "按住黑键试听 · 不发送" }
            if sender.shortcutsOnly { return "仅切换应用" }
            if sender.enabled { return "按住黑键说话" }
            return state.metrics.frames > 0 ? "仅收音 · 未听写或保存" : "等待按键"
        }
    }
    private var header:some View {
        HStack(spacing:12) {
            Image(nsImage:NSApplication.shared.applicationIconImage)
                .resizable().interpolation(.high).scaledToFit()
                .frame(width:48,height:48).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:5) {
                Text(fg("飞咕")).font(.title2.bold())
                HStack(spacing:6) {
                    Circle().fill(state.ready ? Color.teal : .secondary).frame(width:7,height:7)
                    Text(fg(state.ready ? "Chromecast 已连接 · 语音就绪" : state.linked ? "蓝牙已连接" : "蓝牙未连接"))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Picker("语言 / Language", selection:$language) {
                Text("中文").tag("zh")
                Text("English").tag("en")
            }.labelsHidden().frame(width:98).help("语言 / Language")
            Toggle(fg("自动连接"),isOn:Binding(get:{model.autoConnect},set:model.setAutoConnect))
                .toggleStyle(.checkbox).font(.callout)
                .help(fg("启动时连接上次使用的遥控器。主动断开会取消自动连接。"))
            Button {
                releaseTarget = state.readyRemote
                switchingMac = true
            } label: {
                Label(fg("换台 Mac"),systemImage:"arrow.left.arrow.right")
            }.popover(isPresented:$switchingMac) {
                macTransfer
            }
            Button(fg(state.running ? "断开连接" : "连接遥控器")) { model.connection() }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .help(fg(state.running ? "断开并关闭自动连接" : "连接遥控器"))
        }
    }
    private var macTransfer:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(fg("一只遥控器，轮流用两台 Mac")).font(.headline)
            Text(fg("当前 Mac 先断开飞咕并关闭自动连接。若系统蓝牙仍显示已连接，只断开 Chromecast 遥控器，保留配对。"))
            Text(fg("在另一台 Mac 的蓝牙设置中连接遥控器，再点飞咕的「连接遥控器」。"))
            Text(fg("新 Mac 搜不到遥控器？同时按住返回键和 Home 键约 3 秒，灯闪后松开，在蓝牙中连接 Chromecast Remote。"))
            Divider()
            Label(fg("清除旧配对（可选）"),systemImage:"power").fontWeight(.semibold).foregroundStyle(.orange)
            Text(fg("在旧 Mac 仍连接且日常模式已开启时，长按遥控器左下角电源键 3 秒，松开后在旧 Mac 确认「忽略此设备」。")).font(.callout)
            if let id = releaseTarget {
                if !model.canReleaseRemote || state.readyRemote != id {
                    Text(fg("请先结束录音、语音或测试，处理未写入的听写，再切换。")).foregroundStyle(.orange)
                }
                Button(fg("断开本机飞咕并打开蓝牙设置")) {
                    switchingMac = false
                    if model.releaseRemote(id) { NSWorkspace.shared.open(RemoteBluetoothPanel.settingsURL) }
                }.disabled(!model.canReleaseRemote || state.readyRemote != id)
                    .buttonStyle(.borderedProminent)
            } else {
                Button(fg("打开蓝牙设置")) {
                    switchingMac = false
                    NSWorkspace.shared.open(RemoteBluetoothPanel.settingsURL)
                }.buttonStyle(.borderedProminent)
            }
        }.fixedSize(horizontal:false,vertical:true).frame(width:310,alignment:.leading).padding(18)
    }
    private var waveform:some View {
        VStack(spacing:8) {
            HStack {
                Label(fg(status),systemImage:state.savingAudio ? "record.circle.fill" : active ? "mic.fill" : "mic")
                    .font(.headline).foregroundStyle(state.savingAudio ? Color.red : active ? Color.teal : Color.primary)
                    .fixedSize(horizontal:false,vertical:true)
                Spacer()
                Text(String(format:"%.1f s",state.metrics.span))
                    .font(.system(size:26,weight:.semibold,design:.rounded)).monospacedDigit()
            }
            Envelope(history:state.levels,live:active).frame(height:40)
        }.padding(.horizontal,16).padding(.vertical,12)
            .background(Color.teal.opacity(0.06),in:RoundedRectangle(cornerRadius:13))
    }
    @ViewBuilder private var preview:some View {
        HStack(spacing:10) {
            ControlTitle(state.preview == .playable ? "本地试听" : "试听下一次","headphones")
            Spacer()
            switch state.preview {
            case .playable:
                Picker(fg("试听音效"),selection:Binding(get:{model.effect},set:model.chooseMode)) {
                    ForEach(ListeningMode.allCases,id:\.self) { Text(fg($0.rawValue)).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(width:FeiguLanguage.current == "en" ? 198 : 155)
                Button(fg(model.playing || model.preparing ? "停止" : "播放")) { model.play() }
                    .buttonStyle(.borderedProminent)
                Button(fg("清除")) { model.previewSetting(false) }
            case .capturing:
                Text(fg(state.previewFull ? "已暂存前 90 秒" : String(format:"%.1f / 90 秒",state.previewDuration)))
                    .monospacedDigit().foregroundStyle(.secondary)
            case .armed,.off:
                if state.preview == .armed { Text(fg("仅试听，不发送")).foregroundStyle(.secondary) }
                Toggle(fg("试听下一次"),isOn:Binding(get:{state.preview == .armed},set:model.previewSetting))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .disabled(active || !state.ready || sender.centerEnabled)
                    .help(fg("仅下一次收音可回放，最多 90 秒，不保存、不发送。"))
            }
        }.frame(minHeight:39)
    }
    private func metric(_ name:String,_ value:String)->some View {
        VStack(alignment:.leading,spacing:3) {
            Text(fg(name)).font(.callout).foregroundStyle(.secondary)
            Text(fg(value)).monospacedDigit()
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private var diagnostics:some View {
        let m = state.metrics
        return VStack(alignment:.leading,spacing:9) {
            if !blackRecording && !model.dailyRequested, #available(macOS 26.0,*) {
                SenderTests(sender:sender,ready:state.ready,busy:busy,preview:state.preview != .off)
                Divider()
            } else if sender.dailyActive {
                HStack {
                    Text(fg(sender.label))
                    Spacer()
                    if !sender.checkTapsOnly && !sender.skyVoice {
                        Button(fg("测试短按（不发送）")) { sender.setTapCheck(true) }.disabled(busy)
                    }
                }
                if sender.checkTapsOnly && !sender.ringOnly && !sender.skySilenceTest {
                    Text(fg("普通微信开启白键发送后，请先直接听写一段再短按白键核对。企业微信可用空白消息框。"))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                if let reason = sender.firstTapBlock {
                    Text(fg("首次拦截 · " + reason)).font(.callout).foregroundStyle(.secondary)
                }
                Divider()
            }
            HStack {
                Text(fg(state.hardware.isEmpty ? "收音统计" : state.hardware)).foregroundStyle(.secondary)
                Spacer()
                Button(fg("导出诊断日志…")) { model.exportLog() }
            }
            HStack {
                metric("采样率",m.rate == 0 ? "—" : "\(m.rate) Hz")
                metric("解码时长",String(format:"%.2f s",m.pcm))
                metric("有效帧 / 通知","\(m.frames) / \(m.notifications)")
                metric("最大帧间隔",String(format:"%.1f ms",m.gap*1000))
            }
            if !state.recentGestures.isEmpty { Text(fg("最近按键　" + state.recentGestures.joined(separator:" → "))) }
            if !state.centerStatus.isEmpty { Text(fg(state.centerStatus)) }
            HStack {
                Text(fg(state.long ? "连续 60 秒已达标" : "连续 60 秒待验证"))
                Spacer()
                Text(fg("连续启停 \(state.streak) 次 · 最佳 \(state.best) / 20"))
                Spacer()
                Text(fg("近满幅 \(m.clipped)"))
            }
            if !active && state.ready && state.reason == "release", let issue = m.issue, state.gesture != .tap {
                Text(fg("未计入连续启停，" + issue)).foregroundStyle(.orange)
            }
            if state.dropped > 0 { Text(fg("已覆盖最早的 \(state.dropped) 条事件。")).foregroundStyle(.orange) }
        }.font(.callout).fixedSize(horizontal:false,vertical:true)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            header
            GeometryReader { area in
                HStack(alignment:.top,spacing:GuideLayout.gap) {
                    RemoteGuide(sender:sender)
                        .frame(width:GuideLayout.panelWidth(in:area.size.width))
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment:.leading,spacing:12) {
                                ConnectionGuide(model:model,sender:sender)
                                waveform
                                controls
                            }.padding(.trailing,5).padding(.bottom,8)
                        }
                        .onChange(of:model.showDetails) { expanded in
                            if expanded { proxy.scrollTo("diagnostics",anchor:.bottom) }
                        }
                    }
                }
            }
        }.padding(GuideLayout.inset).frame(minWidth:824,idealWidth:GuideLayout.initial.width,
                            minHeight:654,idealHeight:GuideLayout.initial.height)
        .onAppear(perform:offerFolderWhenActive)
        .onChange(of:model.dailyFolderTarget) { _ in offerFolderWhenActive() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshAuthorization()
            offerFolderWhenActive()
        }
    }
    private func offerFolderWhenActive() {
        // Let SwiftUI finish layout before AppKit starts the modal event loop.
        DispatchQueue.main.async {
            if NSApp.isActive { model.promptForDailyFolderIfNeeded() }
        }
    }
    @ViewBuilder private var controls:some View {
        Group {
            if let text = sender.unsavedTranscript {
                HStack {
                    DisclosureGroup(fg((sender.writeIssue ?? "上次未完整写入") + " · 查看听写（60 秒）"),isExpanded:$model.showTranscript) {
                        ScrollView { Text(text).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }
                            .frame(maxHeight:80)
                    }
                    Button(fg("复制文字")) {
                        guard sender.unsavedTranscript == text else {return}
                        let board = NSPasteboard.general
                        board.clearContents()
                        model.feedback = board.setString(text,forType:.string) ? "听写已复制 · 请核对聊天后粘贴" : "复制失败，请选择文字手动复制"
                    }
                    Button(fg("清除")) { sender.discardTranscript() }
                }.onDisappear { model.showTranscript = false }
            }
            if #available(macOS 26.0,*) {
                DailyControls(model:model,sender:sender)
            }
            if !model.needsDailyFolder || !sender.trusted {
                SettingsGroup {
                    RecordingControls(model:model,sender:sender)
                    if !model.dailyRequested && !blackRecording && sender.whiteFolder == nil {
                        Divider()
                        preview
                    }
                }
            }
            if !model.dailyRequested && !blackRecording && sender.trusted, #available(macOS 26.0,*) {
                SettingsGroup {
                    SendControls(sender:sender,ready:state.ready,busy:busy,preview:state.preview != .off)
                }
            }
            if !model.feedback.isEmpty {
                Text(fg(model.feedback)).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            VStack(spacing:0) {
                DiagnosticsHeader(expanded:$model.showDetails)
                if model.showDetails {
                    Divider().padding(.horizontal,15)
                    diagnostics.foregroundStyle(.secondary)
                        .padding(.horizontal,15).padding(.vertical,12)
                }
            }
            .background(.background,in:RoundedRectangle(cornerRadius:13))
            .overlay(RoundedRectangle(cornerRadius:13).stroke(.primary.opacity(0.07)).allowsHitTesting(false))
            .id("diagnostics")
        }
    }
}

private struct DailyControls:View {
    @ObservedObject var model:CaptureModel
    @ObservedObject var sender:VoiceSender
    private var busy:Bool { model.state.phase != .idle || model.state.centerBusy }
    private func row(_ key:String, _ action:String) -> some View {
        HStack(spacing:8) {
            Text(fg(key)).fontWeight(.medium).frame(width:91,alignment:.leading)
            Text(fg(action)).foregroundStyle(.secondary)
        }.fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
    }
    private typealias VoiceChoiceState<Value> = SwiftUI.State<Value>
    @VoiceChoiceState private var showSkyChoice = false
    @VoiceChoiceState private var proposedRemote:UUID?
    private var skyPreference:some View {
        HStack(spacing:8) {
            ControlTitle("Skydive 实时语音","mic")
            Spacer()
            if let issue = sender.skyPluginIssue, !sender.skyVoice {
                Text(fg(issue)).font(.callout.weight(.medium)).fixedSize(horizontal:false,vertical:true)
                    .padding(.vertical,6)
                if sender.remembersSkyRelay {
                    Button(fg("取消记住")) { sender.forgetSkyRelay() }
                }
            } else if sender.remembersSkyRelay {
                Text(fg("已记住此遥控器")).font(.callout).foregroundStyle(.secondary)
                Button(fg("取消记住")) { sender.forgetSkyRelay() }
                    .help(fg("结束飞咕的 Skydive 麦克风连接，下次重新确认。"))
            } else {
                Text(fg("短按 Netflix 进入")).font(.callout).foregroundStyle(.secondary)
                Button(fg("记住此遥控器…")) {
                    proposedRemote=sender.dailyRemote
                    showSkyChoice=true
                }.disabled(busy || !sender.idleForDaily)
            }
        }.frame(minHeight:38)
        .alert(fg("允许并记住这只遥控器？"),isPresented:$showSkyChoice,presenting:proposedRemote) { remote in
            Button(fg("取消"),role:.cancel) {}
            Button(fg("允许并记住")) { sender.rememberSkyForNextEntry(remote) }
        } message:{ _ in
            Text(fg("下次按 Netflix 进入 Skydive 时，飞咕将自动允许系统代收。只有长按黑键且 Skydive 已开麦才传声。Mac 无法区分共用系统收音的应用，其他应用也可能听到。使用前请在控制中心确认只有 Skydive 用麦克风。现在不会开麦，可随时取消记住。"))
        }
    }
    @ViewBuilder private var skyConsent:some View {
        if sender.skyVoice && sender.skyRelayDetected && !sender.skyRelayAllowed {
            Divider()
            VStack(alignment:.leading,spacing:6) {
                Text(fg(sender.remembersSkyRelay ? "收音状态已变化 · 当前静音" : "Skydive 系统代收 · 当前静音")).fontWeight(.medium)
                Text(fg("请在控制中心确认只有 Skydive 使用麦克风。共用系统收音的其他应用也可能听到。"))
                    .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                HStack {
                    if !sender.remembersSkyRelay {
                        Button(fg("允许并记住")) { sender.allowSkyRelay(remember:true) }
                            .buttonStyle(.borderedProminent)
                        Text(fg("也可长按 Netflix 2 秒")).font(.callout).foregroundStyle(.secondary)
                        Spacer()
                    }
                    Button(fg("仅本次允许")) { sender.allowSkyRelay() }
                        .buttonStyle(.bordered)
                        .help(fg("退出麦克风后失效。"))
                }.disabled(busy)
            }.padding(.vertical,6)
        }
        if sender.remembersSkyRelay || (sender.dailyActive && !sender.skyVoice) {
            Divider()
            skyPreference
        } else if sender.skyVoice && sender.skyRelayDetected && sender.skyRelayAllowed {
            Divider()
            VStack(alignment:.leading,spacing:5) {
                HStack {
                    Text(fg("Skydive 仅本次允许 · 退出后失效")).fontWeight(.medium)
                    Spacer()
                    Button(fg("改为允许并记住")) { sender.allowSkyRelay(remember:true) }
                        .buttonStyle(.borderedProminent).disabled(busy)
                }
                Text(fg("确认只有 Skydive 用麦克风后再记住。共用系统收音的其他应用也可能听到。"))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }.padding(.vertical,6)
        }
    }
    private var weChatHint:String {
        if !sender.weChatDirect { return "当前先预览。开启后写入光标处，飞咕无法确认收件人。" }
        if !sender.weChatWhite { return "先点消息框再听写。开启白键发送后，短按相当于按一次回车。" }
        if sender.checkTapsOnly { return "先直接听写一段，再短按白键核对。测试期间不按回车。" }
        if sender.pointerMode { return "鼠标模式下白键用于点击。请退出鼠标模式，再听写和确认发送。" }
        return "请核对聊天和全部文字。60 秒内短按白键回车，切换或改字后请手动发送。"
    }
    private var weChatPreference:some View {
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:16) {
                ControlTitle("普通微信","message")
                Spacer(minLength:4)
                Toggle(fg("松开黑键直接填入"),isOn:Binding(get:{ sender.weChatDirect },set:{ sender.setWeChatDirect($0) }))
                    .accessibilityLabel(Text(fg("普通微信 · 松开黑键直接填入")))
                Toggle(fg("短按白键发送"),isOn:Binding(get:{ sender.weChatWhite },set:{ sender.setWeChatWhite($0) }))
                    .accessibilityLabel(Text(fg("普通微信 · 短按白键发送")))
                    .disabled(!sender.weChatDirect)
            }.toggleStyle(.switch).controlSize(.small)
            Text(fg(weChatHint)).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal:false,vertical:true).padding(.leading,27)
        }
        .disabled(busy || !sender.idleForDaily)
        .padding(.vertical,8)
    }
    private var commonKeys:some View {
        Grid(alignment:.leading,horizontalSpacing:20,verticalSpacing:10) {
            GridRow {
                row("长按黑键","听写到草稿")
                row("短按白键",sender.pointerMode ? "聊天框发送，其他位置点击" : "确认当前正文")
            }
            GridRow {
                row("短按主页键","四向选窗，白键打开")
                row("双击主页键","复制整屏截图")
                    .help(fg("截取鼠标所在的屏幕，按 ⌘V 粘贴。不会自动发送。"))
            }
            GridRow {
                row("音量 + / −","轻按调音量，长按缩放")
                row("短按静音键","静音 / 恢复声音")
            }
            GridRow {
                row("主页键 1.2 秒",sender.pointerMode ? "退出鼠标模式" : "进入鼠标模式")
                if sender.pointerMode {
                    row("方向圆环","移动指针，按住加速")
                } else {
                    row("白键 2 秒","开始连续录音")
                }
            }
        }.font(.callout).padding(.vertical,12)
    }
    private var moreKeys:some View {
        DisclosureGroup(fg("更多按键")) {
            Grid(alignment:.leading,horizontalSpacing:20,verticalSpacing:9) {
                if !sender.pointerMode {
                    GridRow { row("圆环 ↑ ↓","上下滚动"); row("圆环 ← →","移光标 / 横滚") }
                }
                GridRow {
                    row("PPT 放映",sender.pointerMode ? "退出鼠标模式后左右翻页" : "圆环左右翻页")
                    row("短按返回键","退出放映")
                }
                GridRow { row("普通微信",sender.weChatWhite ? "听写后白键确认" : (sender.weChatDirect ? "松开填入，手动发送" : "点浮窗填入，手动发送")); row("企业微信","核对后白键发送") }
                GridRow { row("YouTube","显示 / 收起飞咕"); row("长按 YouTube","返回已打开的 PPT") }
                GridRow { row("短按信号源","恢复原画面 / 上一应用"); row("信号源 1 秒","暂时隐藏应用 · 短按恢复") }
                GridRow { row("短按返回键","撤听写 / 删一字"); row("返回键 1 秒","松手最小化窗口") }
                GridRow { row("音量键 0.6 秒","松手放大 / 缩小"); row("静音键 2 秒","停止并保存") }
                GridRow {
                    HStack(spacing:8) {
                        Text("Netflix").fontWeight(.medium).frame(width:91,alignment:.leading)
                        Button(fg("进入 Skydive 语音")) { sender.startSkyFromPanel() }
                            .buttonStyle(.link).disabled(busy || !sender.idleForDaily)
                            .help(fg("先显示 Skydive 浮窗。进入后长按黑键，看到「正在听」再说。"))
                    }.fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
                    row("短按黑键","确认纯听写草稿")
                }
                GridRow { row("电源键 3 秒","确认解除配对") }
                    .help(fg("电源键会打开 Mac 的忽略设备确认。信号源长按暂时隐藏当前应用，短按可回到原窗口。"))
            }.padding(.vertical,9)
        }.font(.callout).padding(.vertical,8)
    }
    private var modeKeys:some View {
        Grid(alignment:.leading,horizontalSpacing:20,verticalSpacing:9) {
            if sender.ringOnly {
                GridRow { row("圆环 ↑ ↓","上下滚动"); row("圆环 ← →","横向滚动") }
                GridRow { row("短按","滚动一段"); row("按住","连续滚动") }
            } else {
                GridRow {
                    row("长按黑键",sender.skyConnecting ? "连接中，先松手" : sender.skySilenceTest ? "静音检查" : sender.skyVoice ? "按住说，松开停" : "听写到草稿")
                    row("短按白键",sender.skyConnecting || sender.skySilenceTest ? "不发送" : sender.skyVoice ? "确认本次语音文字" : "仅核对")
                }
                if sender.skySilenceTest {
                    GridRow { row("Netflix",sender.skyVoice ? "退出麦克风" : "进入静音检查"); row("其他快捷键","暂停") }
                } else {
                    GridRow { row("Netflix",sender.skyVoice ? "退出麦克风" : "聚焦 Skydive"); row("YouTube","显示 / 收起飞咕") }
                    GridRow { row("返回键 1 秒","松手最小化窗口"); row("短按返回键","暂停编辑") }
                }
            }
        }.font(.callout).padding(.vertical,11)
    }
    var body:some View {
        SettingsGroup {
            HStack {
                ControlTitle("日常模式","gamecontroller")
                Spacer()
                if sender.dailyActive {
                    if model.state.recordingNotice != nil {
                        Label(fg("正在录音"),systemImage:"record.circle.fill").foregroundStyle(.red)
                    } else if sender.skyVoice {
                        Text(fg(sender.skyConnecting ? "等待 Skydive 就绪" : sender.skySilenceTest ? "Skydive · 全程静音" : "Skydive · 遥控器麦克风")).foregroundStyle(.orange)
                        Button(fg(sender.skyConnecting ? "取消等待" : "退出麦克风")) { sender.stopSkyVoice() }
                    } else if sender.skySilenceTest {
                        Text(fg("静音检查 · 按 Netflix")).foregroundStyle(.orange)
                        Button(fg("结束检查")) { sender.setTapCheck(false) }.disabled(busy)
                    } else if sender.ringOnly {
                        Text(fg("圆环测试 · 不提交")).foregroundStyle(.orange)
                        Button(fg("结束测试")) { sender.setTapCheck(false) }.disabled(busy)
                    } else if sender.checkTapsOnly {
                        Text(fg("短按只核对，不发送")).foregroundStyle(.orange)
                        Button(fg("结束核对")) { sender.setTapCheck(false) }.disabled(busy)
                            .help(fg("结束核对不会提交现有文字。普通微信请清除测试草稿后重新听写。"))
                    } else if sender.pointerMode {
                        Label(fg("鼠标模式"),systemImage:"cursorarrow").foregroundStyle(Color.accentColor)
                    } else {
                        Text(fg("听写已开启")).foregroundStyle(.secondary)
                    }
                } else if !sender.trusted {
                    Text(fg(model.dailyRequested ? "已记住 · 等待授权" : "请先完成上方授权")).foregroundStyle(.secondary)
                } else if model.needsDailyFolder {
                    Button(fg("暂不启用")) { model.setDaily(false) }.buttonStyle(.link)
                } else if model.dailyRequested {
                    if model.dailyError != nil {
                        Button(fg("重试")) { model.setDaily(true) }.disabled(!model.canStartDaily)
                    } else { Text(fg("等待遥控器就绪")).foregroundStyle(.secondary) }
                } else if sender.enabled || sender.centerEnabled || model.blackFolder != nil || sender.mode == .codexTrial {
                    Text(fg("请先退出单独模式")).foregroundStyle(.secondary)
                } else {
                    Text(fg("听写、录音和快捷键一起用")).foregroundStyle(.secondary)
                }
                if !model.needsDailyFolder {
                    Toggle(fg("日常模式"),isOn:Binding(get:{model.dailyRequested},set:model.setDaily))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .disabled(!sender.trusted || (model.dailyRequested ? sender.dailyActive && (busy || sender.checkTapsOnly) : !model.canStartDaily))
                        .help(fg("记住这只遥控器，重连后恢复按键。开启后独占遥控器。关闭后可单独设置。"))
                }
            }.frame(minHeight:40)
            if sender.checkTapsOnly && !sender.dailyActive {
                HStack {
                    Text(fg("短按核对中 · 不发送")).foregroundStyle(.orange)
                    Spacer()
                    Button(fg("结束核对")) { sender.setTapCheck(false) }.disabled(busy || !sender.idleForDaily)
                }.padding(.bottom,6)
            }
            if sender.dailyActive && !sender.skyVoice && !sender.ringOnly && !sender.skySilenceTest &&
               model.state.recordingNotice == nil {
                Divider()
                weChatPreference
            }
            if !sender.checkTapsOnly && model.state.recordingNotice == nil {
                skyConsent
            }
            if sender.dailyActive {
                Divider()
                if model.state.recordingNotice != nil {
                    row("静音键 2 秒","停止并保存").font(.callout).padding(.vertical,12)
                } else if sender.homeAvailable {
                    commonKeys
                    Divider()
                    moreKeys
                } else {
                    modeKeys
                }
            } else if model.needsDailyFolder && sender.trusted {
                HStack(spacing:10) {
                    Image(systemName:"folder.fill").font(.title2).foregroundStyle(.orange)
                    VStack(alignment:.leading,spacing:3) {
                        Text(fg(model.saveFolder == nil ? "请选择录音保存位置" : "原录音文件夹不可用")).font(.headline)
                        if let old = model.saveFolder {
                            Text((old.path as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1).truncationMode(.middle).help(old.path)
                        }
                        Text(fg("确认后启用日常模式，不会开始录音。")).font(.callout)
                    }.fixedSize(horizontal:false,vertical:true)
                    Spacer(minLength:0)
                    Button(fg("选择文件夹并启用…"),action:model.selectRecordingFolder)
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(!model.canStartDaily || !model.canChooseFolder)
                }.padding(12).background(Color.orange.opacity(0.10),in:RoundedRectangle(cornerRadius:10))
                    .padding(.bottom,10)
            } else if let error = model.dailyError {
                Text(fg("未启用 · " + error)).foregroundStyle(.orange).font(.callout).padding(.bottom,8)
            }
        }
    }
}

struct RecordingControls:View {
    @ObservedObject var model:CaptureModel
    @ObservedObject var sender:VoiceSender
    private var state:CaptureStatus { model.state }
    private var folder:URL? { model.blackFolder ?? sender.whiteFolder ?? model.saveFolder }
    private var locked:Bool { model.blackFolder != nil || sender.whiteFolder != nil }
    private var canEnable:Bool {
        model.saveFolder != nil && state.ready && state.phase == .idle && state.preview == .off &&
        !sender.testing && !sender.centerEnabled && !state.centerBusy
    }
    private func displayPath(_ folder:URL) -> String {
        let path = (folder.path as NSString).abbreviatingWithTildeInPath
        return path.hasPrefix("~/Music/") ? "音乐 / " + path.dropFirst(8) : path
    }
    var body:some View {
        HStack(spacing:10) {
            ControlTitle("录音保存位置","folder")
            Spacer(minLength:6)
            if let folder {
                Button(action:model.openRecordings) {
                    HStack(spacing:4) {
                        Text(displayPath(folder)).lineLimit(1).truncationMode(.middle)
                        Image(systemName:"arrow.up.forward").font(.caption)
                    }
                }.buttonStyle(.plain).foregroundStyle(Color.accentColor)
                    .accessibilityLabel(fg("打开录音文件夹")).accessibilityValue(fg(folder.path))
                    .help(fg("在访达中打开 ") + folder.path)
            }
            Button(fg(folder == nil ? "选择文件夹…" : "更改…"),action:model.selectRecordingFolder)
                .disabled(!model.canChooseFolder)
                .help(fg(sender.dailyActive ? "关闭日常模式后可更改位置" : locked ? "停用录音模式后可更改位置" : "只更改保存位置，不启动录音"))
        }.frame(minHeight:40)
        if !model.dailyRequested || state.recordingNotice != nil {
            Divider()
            HStack(spacing:9) {
                ControlTitle("录音模式","waveform")
                Spacer()
                if model.blackFolder != nil {
                    Text(fg("黑键分段 · 不发送")).foregroundStyle(.secondary)
                    Button(fg(model.pausedSending == nil ? "停用录音" : "退出并恢复发送"),action:model.exitRecording)
                        .disabled(state.phase != .idle)
                } else if sender.whiteFolder != nil {
                    if state.recordingNotice != nil {
                        Button(fg("停止并保存")) { model.bluetooth.finishWhiteRecording() }
                            .buttonStyle(.borderedProminent).tint(.red)
                    } else {
                        Text(fg("白键连续")).foregroundStyle(.secondary)
                        Button(fg("停用白键录音")) { sender.toggleCenter() }.disabled(state.phase != .idle || state.centerBusy)
                    }
                } else {
                    Button(fg("白键连续录音")) { model.enableRecorder(white:true) }
                        .disabled(!canEnable || sender.mode == .codexTrial)
                        .help(fg("接管遥控器按键。长按白键 2 秒开始，长按静音键 2 秒保存。"))
                    Button(fg(sender.enabled ? "黑键录音并暂停听写" : "黑键分段录音")) { model.enableRecorder(white:false) }
                        .disabled(!canEnable)
                        .help(fg("暂停 AI 发送，按住黑键录音，每次松手保存一段 WAV。"))
                }
            }.frame(minHeight:40)
        }
        if !state.savingAudio, let result=state.recordingResult {
            if let file=model.savedFile {
                let playing=model.playingFile==file
                let copied=model.copiedFile==file
                HStack(spacing:8) {
                    Text(fg(result.message)).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled).foregroundStyle(.secondary).help(file.lastPathComponent)
                    Spacer(minLength:0)
                    Button { model.toggleFile(file) } label: {
                        Label(fg(playing ? "停止" : "播放"),systemImage:playing ? "stop.fill" : "play.fill")
                    }.disabled(!playing && !model.canPlayFile)
                        .help(fg(playing ? "停止播放" : "播放这段录音"))
                    Button { model.copyFile(file) } label: {
                        Label(fg(copied ? "已复制" : "复制"),systemImage:copied ? "checkmark" : "doc.on.doc")
                            .frame(minWidth:57)
                    }.help(fg("复制 WAV 文件，可用 ⌘V 粘贴")).accessibilityLabel(fg(copied ? "已复制录音文件" : "复制录音文件"))
                }.font(.callout).controlSize(.small).padding(.bottom,8)
            } else if case .failed(let reason)=result {
                Text(fg(reason)).lineLimit(2).textSelection(.enabled)
                    .font(.callout).foregroundStyle(.secondary).padding(.bottom,8)
            }
        }
    }
}
@MainActor final class CaptureDelegate: NSObject, NSApplicationDelegate {
    let model = CaptureModel()
    func applicationDidFinishLaunching(_ notification:Notification) { model.restoreConnection() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool { true }
    func applicationWillTerminate(_ notification:Notification) {
        if #available(macOS 26.0,*) { model.sender.shutdown() }
        model.stopPlayback()
        model.bluetooth.stop("quit")
    }
}
@main
struct AIVoiceRemoteApp: App {
    @AppStorage(FeiguLanguage.key) private var language = FeiguLanguage.initial
    @NSApplicationDelegateAdaptor(CaptureDelegate.self) var delegate
    var body: some Scene {
        let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
        Window(fg("飞咕 · \(version)"),id:"capture") { CaptureView(model:delegate.model).id(language) }
            .defaultSize(width:GuideLayout.initial.width,height:GuideLayout.initial.height)
            .windowResizability(.contentMinSize)
    }
}
