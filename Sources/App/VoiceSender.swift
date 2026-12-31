import AppKit
import ApplicationServices
import SwiftUI

private extension GuideButton {
    var feedback:(symbol:String,name:String) {
        switch self {
        case .black: return ("mic.fill","黑色语音键")
        case .white: return ("circle.circle","白色中键")
        case .ring: return ("arrow.left.and.right","方向圆环")
        case .home: return ("house.fill","主页键")
        case .back: return ("arrow.uturn.backward","返回键")
        case .mute: return ("speaker.slash.fill","静音键")
        case .netflix: return ("waveform","Netflix")
        case .youtube: return ("play.rectangle.fill","YouTube")
        case .power: return ("power","电源键")
        case .source: return ("rectangle.portrait.and.arrow.forward","信号源键")
        case .volume: return ("plusminus","侧边音量键")
        }
    }
}

/// A non-activating panel gives feedback without moving focus away from the composer.
@MainActor
private final class VoiceIndicator {
    private let panel = NSPanel(contentRect:NSRect(x:0,y:0,width:380,height:46),
                                styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:true)
    private var hideWork: DispatchWorkItem?
    func hide() { hideWork?.cancel(); panel.orderOut(nil) }
    func show(_ label:String, temporary:Bool, recording:Bool = false, duration:Double = 4,
              control:GuideButton? = nil) {
        hideWork?.cancel()
        let expanded = !recording
        let size = expanded ? NSSize(width:440,height:76) : NSSize(width:380,height:46)
        let content = HStack(spacing:12) {
            Image(systemName:recording ? "record.circle.fill" : control?.feedback.symbol ?? "info.circle")
                .font(.system(size:expanded ? 20 : 15,weight:.semibold))
                .foregroundStyle(recording ? Color.red : Color.blue)
                .frame(width:expanded ? 38 : 20,height:expanded ? 38 : 20)
                .background(Color.blue.opacity(expanded ? 0.12 : 0),in:RoundedRectangle(cornerRadius:10))
            VStack(alignment:.leading,spacing:3) {
                if let control, expanded {
                    Text(fg(control.feedback.name)).font(.system(size:12,weight:.semibold)).foregroundStyle(.secondary)
                }
                Text(fg(label)).font(.system(size:expanded ? 16 : 14,weight:.semibold)).lineLimit(2)
            }.frame(maxWidth:.infinity,alignment:.leading)
        }.padding(.horizontal,15).frame(width:size.width,height:size.height)
            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:15))
        panel.contentView = NSHostingView(rootView:content)
        panel.setContentSize(size)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.stationary,.ignoresCycle]
        if let screen=NSScreen.main {
            let sky = !recording && NSRunningApplication.runningApplications(withBundleIdentifier:ChatTarget.skyBundle)
                .contains { !$0.isHidden && !$0.isTerminated }
            panel.setFrameOrigin(IndicatorPlacement.origin(screen:screen.frame,visible:screen.visibleFrame,
                                                          size:panel.frame.size,sky:sky,recording:recording))
        }
        panel.orderFrontRegardless()
        if temporary {
            let hide = DispatchWorkItem { [weak self] in self?.hide() }
            hideWork = hide
            DispatchQueue.main.asyncAfter(deadline:.now()+duration,execute:hide)
        }
    }
}

/// Capture a window identity, not only a process. Re-check just before AXMinimized.
@MainActor private struct FocusedWindow {
    let pid:pid_t
    private let window:AXUIElement
    init?(pid:pid_t) {
        guard AXIsProcessTrusted(), pid > 0 else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.25)
        guard let current = AXRead.node(app,kAXFocusedWindowAttribute),
              AXRead.str(current,kAXRoleAttribute) == kAXWindowRole,
              AXRead.str(current,kAXSubroleAttribute) == kAXStandardWindowSubrole,
              AXRead.value(current,kAXMinimizedAttribute) as? Bool == false,
              AXRead.value(current,kAXModalAttribute) as? Bool != true,
              AXRead.value(current,"AXFullScreen") as? Bool != true,
              !AXRead.children(current).contains(where:{ AXRead.str($0,kAXRoleAttribute) == kAXSheetRole }) else { return nil }
        self.pid = pid
        window = current
    }
    func matches(_ current:pid_t)->Bool {
        current == pid && AXRead.same(Self(pid:pid)?.window,window)
    }
    func minimize()->Bool {
        guard matches(pid), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        return AXUIElementSetAttributeValue(window,kAXMinimizedAttribute as CFString,kCFBooleanTrue) == .success
    }
}

@MainActor
final class VoiceSender: ObservableObject {
    enum Mode:String, CaseIterable {
        case normal = "按原设置"
        case draftOnly = "短按确认"
        case codexTrial = "仅测 Codex"
    }
    @Published private(set) var mode = Mode.draftOnly
    @Published private(set) var skySilenceTest = CommandLine.arguments.contains("--sky-silence")
    @Published private(set) var ringOnly = CommandLine.arguments.contains("--ring-only")
    @Published private(set) var checkTapsOnly = CommandLine.arguments.contains("--check-taps") ||
        CommandLine.arguments.contains("--sky-silence") || CommandLine.arguments.contains("--ring-only")
    @Published private(set) var skyVoice = false
    @Published private(set) var skyPluginIssue:String?
    private var skyStream:SkyStream?
    private var skyOutput:SkyOutput?
    private var skyPanel:ChatDelivery.SkyPanel?
    private var skyPID:pid_t?
    private var skyWatch:Task<Void,Never>?
    private var skyHold:Task<Void,Never>?
    private var skyLastUsed = 0.0
    @Published private var skyReadyAt:Double?
    var skyConnecting:Bool { skyVoice && skyReadyAt == nil }
    private var skyLastFlow = false
    private enum SkyWait { case panel, processing, reader, interrupted }
    private var skyWait:SkyWait?
    private var notifyWhenListening = false
    private var skyHeld = false
    @Published private var skyRelayPID:pid_t?
    @Published private(set) var skyRelayAllowed = false
    var skyRelayDetected:Bool { skyRelayPID != nil }
    @Published private(set) var remembersSkyRelay = false
    // This flag belongs to a deliberate Netflix / panel entry. A reader
    // conflict invalidates it until the user starts another session.
    private var mayReuseSkyRelay = false
    private var skyRelayOfferedAt:Double?
    private var hasSkyGrant:Bool {
        guard let remote = dailyRemote, !skySilenceTest, !checkTapsOnly else { return false }
        return remembersSkyRelay && bluetooth.launch.skyRelayRemote == remote
    }
    private var relayPrompt:String {
        if skyRelayAllowed { return "Skydive 已接入 · 长按黑键，看到「正在听」再说" }
        if remembersSkyRelay { return "收音已变化 · 请松手，确认仅 Skydive 用麦后退出并重新接入" }
        return "系统代收已静音 · 共用收音的应用也可能听到\n仅 Skydive 用麦时长按 Netflix 2 秒允许并记住"
    }
    private var skyEmptyAtPress:AXUIElement?
    private var skySpoken:ChatDelivery.SkyPanel.SpokenText?
    private var skyWhiteDown:Double?
    func setTapCheck(_ value:Bool) {
        guard !skyVoice, value != checkTapsOnly, mode == .draftOnly, idleForDaily,
              dailyActive ? bluetooth.canSwitchApp : !value else { return }
        stopRing()
        overview.close()
        screenshot.cancel()
        cancelHome()
        soundPress = nil
        releases.cancel()
        firstTapBlock = nil
        messageBoxTap = nil
        bottomPress=nil
        hideWeChatPreview()
        weChatDraft=nil
        checkTapsOnly = value
        if !value { skySilenceTest = false; ringOnly = false }
        if value { status("短按只核对，不发送") }
        else if dailyActive {
            status(weChatWhite ? "已结束核对 · 普通微信请清除测试草稿后重新听写" :
                "已结束核对 · 短按白键可发送当前正文，普通微信除外")
        }
        else { status("已结束核对 · 从空框重新听写后可短按发送") }
    }
    @Published private(set) var enabled = false
    @Published private(set) var trusted = AXIsProcessTrusted()
    @Published private(set) var testing = false
    @Published private(set) var checkingCenter = false
    @Published private(set) var centerEnabled = false
    @Published private(set) var shortcutsOnly = false
    @Published private(set) var backMinimizeEnabled = false
    @Published private(set) var dailyRemote:UUID?
    @Published private(set) var guidePress:GuideButton?
    var dailyActive:Bool { dailyRemote != nil }
    private var lastFeedbackUntil = 0.0
    var recentDailyStatus:String? { dailyActive && uptime() < lastFeedbackUntil ? label : nil }
    var idleForDaily:Bool {
        !testing && !checkingCenter && !shortcutsOnly && mode != .codexTrial &&
        task == nil && releases.count == 0 && intendedPID == nil && gestureRoute == nil &&
        backGesture.start == nil && (dailyActive || (!enabled && !centerEnabled))
    }
    private var backGesture = BackMinimizeGesture()
    private var backBlock:UndoIssue? = .noneAvailable
    private var manualBack:ChatDelivery?
    private var minimizeTarget:FocusedWindow?
    private var showAtBackDown:SlideShowWindow?
    private var ringRepeat:Task<Void,Never>?
    private var pointerHoldPID:pid_t?
    @Published private(set) var pointerMode = false
    private let screenshot = QuickScreenshot()
    private struct HomePress {
        let id:UUID
        let pid:pid_t
        let down:Double
        var released:Double?
        var secondDown:Double?
    }
    private static let doubleTapGap = 0.34
    private var homePress:HomePress?
    private var homeWait:Task<Void,Never>?
    private var homeBlockedUntil = 0.0
    private var pointerPress:(id:UUID,time:Double,pid:pid_t,point:CGPoint,playButton:AXUIElement?)?
    private var lastPresentation:SlideShowWindow?
    private var lastActivation = uptime()
    private var bottomPress:(key:BottomKey,time:Double,id:UUID,front:pid_t?,app:RemoteQuitApplication?)?
    private var temporarilyHidden:RemoteQuitApplication?
    private var soundPress:(key:MacSoundKey,time:Double,id:UUID,pid:pid_t)?
    private lazy var overview = RemoteAppOverview()
    private var overviewWhiteDown:Double?
    private var overviewBackDown:Double?
    private var overviewSourceDown:Double?
    private var hiddenReturnBackDown:Double?
    private var physicalFeedback:(control:GuideButton,time:Double)?
    private var recentApps = [NSRunningApplication]()
    private var pairingTask:Task<Void,Never>?
    @Published private(set) var whiteFolder:URL?
    private let center = CenterKeyHID()
    private weak var testWindow:NSWindow?
    private var localGuard:Any?
    private var focusObserver:NSObjectProtocol?
    @Published private(set) var testResults = [String]()
    @Published private(set) var netflixStatus = ""
    private func showNetflixState() {
        netflixStatus = skyApp == nil ? "Skydive 未运行，请先打开浮窗" : "已找到 Skydive 进程，等待 Netflix 键"
    }
    private func noteTest(_ result:String) {
        guard checkingCenter, !enabled else { return }
        // Retain an outcome for each control even if a later key is repeated.
        let group = result.split(separator:" ").first
        testResults = Array((testResults.filter { $0.split(separator:" ").first != group } + [result]).suffix(5))
        lastButton = result
        label = "前台测试中 · 不输入、不发送、不保存"
    }
    private var lastButton = ""
    private let releases = DictationQueue { audio in
        guard #available(macOS 26.0,*) else { throw DictationError.unavailable }
        return try await LocalSpeech.transcribe(audio)
    }
    @Published private(set) var sendToCodex = false
    @Published private(set) var sendToSky = false
    private var preparingSky = false
    private var focusOnly = false
    private var gestureRoute:BlackKeyGesture.Route?
    private var blackDown:Double?
    private var messageBoxTap:(down:Double,pid:pid_t,bundle:String)?
    private var preflightError:Error?
    // Direct entry and physical White confirmation are separate choices.
    private var weChatDraft:WeChatWindow.WhiteConfirmation?
    @Published private(set) var weChatWhite=false
    func setWeChatWhite(_ value:Bool) {
        guard let remote=dailyRemote,weChatDirect,enabled,idleForDaily,!skyVoice,!ringOnly,!skySilenceTest else { return }
        weChatDraft=nil
        bluetooth.launch.rememberWeChatWhite(value ? remote : nil)
        weChatWhite=bluetooth.launch.weChatWhiteRemote==remote
    }
    @Published private(set) var weChatDirect=false
    func setWeChatDirect(_ value:Bool) {
        guard let remote=dailyRemote,enabled,idleForDaily,!skyVoice,!ringOnly,!skySilenceTest else { return }
        hideWeChatPreview()
        weChatDraft=nil
        if !value { weChatWhite=false }
        bluetooth.launch.rememberWeChatDirect(value ? remote : nil)
        weChatDirect=bluetooth.launch.weChatDirectRemote==remote
    }
    private var localChatOnly = false
    private var weChatOrigin:WeChatWindow?
    private var weChatPreview:WeChatPreviewPanel?
    private var codexLookup:ChatDelivery.CodexLookup?
    private var focusingFromHelper = false
    @Published private(set) var label = "已关闭 · 目前只收音，松开不会发送。"
    // One fixed reason for the current draft. Never retain text, audio or key history.
    @Published private(set) var firstTapBlock:String?
    private func noteBlock(_ reason:String) {
        if dailyActive && firstTapBlock == nil { firstTapBlock = reason }
    }
    @Published private(set) var unsavedTranscript:String?
    @Published private(set) var writeIssue:String?
    private var clearTranscript:Task<Void,Never>?
    private var previewWatch:Task<Void,Never>?
    private func hideWeChatPreview() {
        guard let panel=weChatPreview else { return }
        previewWatch?.cancel()
        previewWatch=nil
        weChatPreview=nil
        panel.hide()
    }
    func discardTranscript() {
        hideWeChatPreview()
        clearTranscript?.cancel()
        clearTranscript = nil
        unsavedTranscript = nil
        writeIssue = nil
    }
    private func keepTranscript(_ text:String, reason:String? = nil) {
        discardTranscript()
        writeIssue = reason ?? releases.lastCaretIssue
        unsavedTranscript = text
        clearTranscript = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(60),clock:.continuous) } catch { return }
            guard let self,!Task.isCancelled else {return}
            if self.weChatPreview != nil { self.label="预览已过期，未填入微信" }
            self.discardTranscript()
        }
    }
    private func typeWeChatDraft(_ draft:String,in origin:WeChatWindow,direct:Bool) async {
        let current=generation
        let posted=await origin.typeDraft(draft,direct:direct)
        guard generation==current,!Task.isCancelled else { return }
        guard posted else {
            cancel("填入已停止 · 请检查微信草稿，不会自动重试")
            return
        }
        discardTranscript()
        reset()
        if direct,weChatWhite,dailyActive,!pointerMode,let draft=origin.whiteConfirmation() {
            weChatDraft=draft
            status(checkTapsOnly ? "微信草稿 · 短按白键只核对，不发送" : "请核对聊天和全部文字 · 60 秒内短按白键发送")
        } else { status("请检查微信草稿并手动发送") }
    }
    private func presentWeChat(_ text:String,in origin:WeChatWindow) {
        reset()
        indicator.hide()
        label="请核对文字和光标，再点「填入微信」"
        let panel=WeChatPreviewPanel()
        weChatPreview=panel
        let deadline=ContinuousClock.now.advanced(by:.seconds(60))
        previewWatch=Task { [weak self,weak panel] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds:400_000_000) } catch { return }
                guard let self,let panel,self.weChatPreview===panel else { return }
                if !origin.isFrontWindow {
                    self.hideWeChatPreview()
                    self.label="未填入 · 请回飞咕复制文字"
                    return
                }
            }
        }
        panel.show(text,fill:{ [weak self,weak panel] in
            guard let self,let panel,self.weChatPreview===panel else { return }
            if ContinuousClock.now>=deadline {
                self.discardTranscript()
                self.status("预览已过期，未填入微信")
                return
            }
            self.hideWeChatPreview()
            guard self.enabled,!self.testing,!self.skyVoice,self.task==nil,self.gestureRoute==nil,
                  self.releases.count==0,let draft=self.unsavedTranscript,origin.current else {
                self.status("未填入 · 请回飞咕复制文字")
                return
            }
            self.intendedPID=origin.pid
            self.task=Task { [weak self] in
                await self?.typeWeChatDraft(draft,in:origin,direct:false)
            }
        },cancel:{ [weak self,weak panel] in
            guard let self,let panel,self.weChatPreview===panel else { return }
            self.discardTranscript()
            self.status("已取消填入微信")
        })
    }
    private let browser = BrowserAccessibility()
    private let bluetooth:BluetoothManager
    private lazy var indicator = VoiceIndicator()
    private lazy var recordingIndicator = VoiceIndicator()
    func showRecordingNotice(_ notice:String?) {
        if notice != nil && dailyActive {
            screenshot.cancel()
            cancelHome()
            soundPress = nil
            overview.close()
            stopSkyVoice()
            cancelReminder()
            firstTapBlock = nil
            releases.cancel()
        }
        if let notice { recordingIndicator.show(notice,temporary:false,recording:true) }
        else { recordingIndicator.hide() }
    }
    private var destination:ChatDelivery?
    private var task:Task<Void,Never>?
    private var reminderTask:Task<Void,Never>?
    private var check:Timer?
    private var generation = 0
    private var observer:NSObjectProtocol?
    private var intendedPID:pid_t?
    init(bluetooth:BluetoothManager) {
        self.bluetooth = bluetooth
        remembersSkyRelay = bluetooth.launch.skyRelayRemote != nil
        center.edge = { [weak self] edge,down in
            guard let self else { return }
            self.stopRing()
            if edge != .down && !edge.isCenterUp { self.weChatDraft=nil }
            if !edge.isBottomRelease { self.bottomPress=nil }
            if edge != .zoomUp && edge != .muteUp { self.soundPress=nil }
            if let button = GuideButton(edge:edge) {
                self.guidePress = button
                self.physicalFeedback = (button,uptime())
            }
            if self.skySilenceTest {
                if case .shortcut(.netflix) = edge { self.runShortcut(.netflix) }
                return
            }
            if self.checkingCenter && !self.frontTest {
                self.cancelForegroundTest()
                return
            }
            if self.ringOnly {
                switch edge {
                case .ringDown(let direction): self.startRing(direction,at:down)
                case .ringCancelled: self.status("方向键冲突 · 请完全松手")
                case .cancel: self.status("按键冲突或信号延迟 · 已忽略")
                case .other: self.status("收到其他遥控器按键 · 未识别为方向键")
                case .down: self.status("仅测试滚动 · 白键已暂停")
                default: break
                }
                return
            }
            if self.routeHome(edge,at:down) { return }
            if edge != .down, self.routePointerClick(edge,at:down) { return }
            if self.routeOverview(edge, at:down) { return }
            if edge == .down, self.routePointerClick(edge,at:down) { return }
            switch edge {
            case .ringDown(let direction):
                self.cancelBack()
                self.releases.disarmTap()
                if self.checkingCenter && !self.enabled && self.frontTest {
                    self.noteTest("圆环\(direction.symbol) 已识别 · 未滚动")
                } else {
                    self.startRing(direction,at:down)
                }
                return
            case .ringUp, .ringCancelled: return
            case .bottomDown(let key): self.beginBottom(key,at:down);return
            case .bottomUp(let key): self.endBottom(key,at:down);return
            case .muteDown where self.beginSound(.mute,at:down):
                return
            case .muteUp where self.soundPress?.key == .mute:
                self.endSound(at:down)
                return
            case .zoom(let direction):
                self.cancelBack()
                self.releases.disarmTap()
                if self.checkingCenter && !self.enabled && self.frontTest {
                    self.noteTest(direction == .increase ? "音量加 已识别 · 仅测试" : "音量减 已识别 · 仅测试")
                } else {
                    _ = self.beginSound(direction == .increase ? .louder : .quieter,at:down)
                }
                return
            case .zoomUp:
                self.endSound(at:down)
                return
            case .backDown: self.beginBack(at:down); return
            case .backUp: self.endBack(at:down); return
            case .backCancelled:
                self.hiddenReturnBackDown=nil
                if self.checkingCenter { self.noteTest("返回键 按键冲突 · 未最小化") }
                self.cancelBack()
                return
            default:
                self.hiddenReturnBackDown=nil
                self.cancelBack()
            }
            // The independent back-key switch alone never arms the other keys.
            guard self.centerEnabled else { return }
            if self.checkingCenter {
                switch edge {
                case .down: self.lastButton = "已收到中键按下"
                case .up, .quickUp: self.lastButton = "已收到中键按下和松开"
                case .muteDown: self.lastButton = "已收到静音键按下"
                case .muteUp: self.noteTest("静音键按下和松开 ✓")
                case .cancel: self.lastButton = "收到按键冲突"
                case .other, .homeDown, .shortcut, .shortcutHeld, .ignoredShortcut, .netflixHeld, .backDown, .backUp, .backCancelled,
                     .ringDown, .ringUp, .ringCancelled, .bottomDown, .bottomUp, .zoom, .zoomUp: break
                }
            }
            if case .netflixHeld(let began) = edge {
                // A key held before the offer (including during setup) cannot
                // authorize it. Revalidate the live reader on release as well.
                guard self.centerEnabled, self.center.active, self.trusted, !self.checkingCenter,
                      !self.testing, !self.checkTapsOnly, self.skyVoice, !self.skyConnecting,
                      !self.skyRelayAllowed, !self.remembersSkyRelay, let offered=self.skyRelayOfferedAt,
                      began >= offered, (2.0...5.0).contains(down-began) else { return }
                guard began-offered <= 30 else {
                    self.showRelayPrompt()
                    return
                }
                self.allowSkyRelay(remember:true)
                return
            }
            if case .ignoredShortcut(let key) = edge {
                let info = key.name + " 按键时长不符，请轻按后松开"
                if self.checkingCenter { self.noteTest(info) }
                else if key == .home && !self.homeAvailable { return }
                else if self.shortcutsOnly || self.enabled {
                    if key == .netflix { self.netflixStatus = info }
                    self.status(info)
                }
                return
            }
            if case .shortcutHeld(let key) = edge {
                self.runHeldShortcut(key,since:down)
                return
            }
            if case .shortcut(let key) = edge {
                self.runShortcut(key)
                return
            }
            if self.shortcutsOnly { return }
            if edge == .down { self.cancelReminder() }
            if self.dailyActive && edge == .down &&
               (self.releases.count > 0 || self.task != nil || self.gestureRoute != nil) {
                self.releases.disarmTap()
                if self.task != nil {
                    self.status("正在核对上一次操作，请勿重复按键")
                } else {
                    self.noteBlock("听写尚未完成")
                    self.status("听写处理中，请等提示后再按白键")
                }
                return
            }
            self.bluetooth.centerEdge(edge,at:down)
            if !edge.isCenterUp {
                self.releases.disarmTap()
                self.skyWhiteDown = nil
                self.messageBoxTap = nil
            }
            if edge == .down && self.skyVoice {
                guard self.canConfirmSky, let spoken = self.skySpoken,
                      self.releases.armDailyWhite(at:down,skyPID:self.skyPID,spoken:spoken) else { return }
                self.skyWhiteDown = down
            } else if edge == .down && self.acceptsTap {
                if let front=NSWorkspace.shared.frontmostApplication,
                   let bundle=front.bundleIdentifier,
                   bundle == ChatTarget.weChatBundle ||
                    (self.dailyActive && self.checkTapsOnly && bundle == ChatTarget.weComBundle) {
                    // No draft reads. A WeChat tap needs a fresh direct-entry
                    // confirmation both here and at the matching physical release.
                    if bundle == ChatTarget.weChatBundle,self.weChatDraft?.valid(since:down) != true {
                        self.weChatDraft=nil
                    }
                    self.messageBoxTap = (down,front.processIdentifier,bundle)
                } else if self.dailyActive {
                    self.releases.armDailyWhite(at:down,skyPID:self.skyApp?.processIdentifier)
                } else { self.releases.armTap(at:down) }
            }
        }
        bluetooth.onCenterTap = { [weak self] down in self?.centerTapped(down) }
        bluetooth.onCenterTestEnd = { [weak self] result in self?.noteTest(result) }
        bluetooth.onCenterHeld = { [weak self] in
            guard let self, self.centerEnabled, !self.testing else { return }
            self.releases.disarmTap()
            if self.checkingCenter && !self.enabled && self.frontTest {
                self.lastButton = "已按满 3 秒"
                self.status("已按满 3 秒 · 测试收音，不保存",temporary:false)
            } else if self.enabled && !self.checkingCenter {
                // Launch at the physical threshold. PCM is still mandatory
                // for a transcript, but is never a prerequisite for focusing.
                self.press(.skydive)
                self.hold(.skydive)
            }
        }
        bluetooth.onCenterNoAudio = { [weak self] in self?.finishFocusOnly() }
        center.otherButton = { [weak self] code in
            guard let self, self.checkingCenter, !self.enabled, self.frontTest else { return }
            self.noteTest(code)
        }
        center.removed = { [weak self] in
            self?.stopCenter()
            self?.status("遥控器按键连接已断开，中键已停用")
        }
        releases.onUnwritten = { [weak self] text in self?.keepTranscript(text) }
        releases.onResult = { [weak self] result in
            guard let self, self.enabled, !self.testing, self.gestureRoute == nil else { return }
            if self.releases.count > 0 {
                self.status("正在依次处理 · 还剩 \(self.releases.count) 段",temporary:false)
                return
            }
            switch result {
            case .success(let (destination,outcome)):
                if destination.target.isMessenger && outcome == .draft {
                    let hint = self.acceptsTap ? self.tapHint : "请在聊天窗口手动发送"
                    self.status("已填入 \(destination.target.rawValue) 草稿 · \(hint)")
                    return
                }
                if outcome == .draft, self.dailyActive, destination.insertedInside {
                    self.status("已插入 \(destination.target.rawValue) 草稿 · 发送前请把光标移到末尾")
                    return
                }
                if outcome == .draft, self.dailyActive, self.releases.canCheckChat {
                    self.showChatStatus()
                    return
                }
                let hint:String
                if self.mode == .codexTrial {
                    hint = "仅测 Codex，不发送"
                } else if self.releases.canPromptForTap && self.acceptsTap {
                    hint = self.tapHint
                } else if self.mode == .draftOnly && !self.releases.canPromptForTap {
                    hint = self.dailyActive ? self.tapHint : "含原有文字，只能追加"
                } else {
                    hint = "未发送"
                }
                self.status(outcome == .draft ? "已填入 \(destination.target.rawValue) 草稿 · \(hint)" :
                    "已提交给\(destination.displayName) · 输入框已清空")
            case .failure(let error): self.report(error)
            }
        }
        bluetooth.onSkyEvent = { [weak self] stream,start,event in
            self?.skyEvent(event,start:start,stream:stream)
        }
        bluetooth.onPress = { [weak self] route,start in
            self?.stopRing()
            self?.cancelHome()
            self?.screenshot.cancel()
            self?.overview.close()
            self?.soundPress=nil
            self?.bottomPress=nil
            if route == .current {
                self?.guidePress = .black
                self?.physicalFeedback = (.black,uptime())
            }
            self?.press(route,startedAt:start)
        }
        bluetooth.onHold = { [weak self] route in self?.hold(route) }
        bluetooth.onRelease = { [weak self] result,clip,frames in self?.release(result,clip:clip,frames:frames) }
        bluetooth.onLinkLoss = { [weak self] in
            guard let self else { return }
            self.discardTranscript()
            let busy = self.intendedPID != nil || self.releases.count > 0 || self.checkingCenter
            self.stopCenter()
            if self.enabled { self.setEnabled(false) }
            self.releases.cancel()
            if busy { self.cancel("连接中断，未继续发送") }
        }
        if let front = NSWorkspace.shared.frontmostApplication, RemoteAppOverview.eligible(front) {
            recentApps = [front]
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName:NSWorkspace.didActivateApplicationNotification,object:nil,queue:.main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lastActivation = uptime()
                self.weChatDraft=nil
                if self.weChatPreview != nil {
                    self.hideWeChatPreview()
                    self.label="未填入 · 请回飞咕复制文字"
                }
                self.cancelHome()
                self.screenshot.cancel()
                if self.temporarilyHidden == nil || self.bottomPress?.key != .source {
                    self.bottomPress=nil
                }
                self.soundPress=nil
                // The Mission Control watcher tracks the native surface. An
                // app activation can arrive while WindowManager is still open.
                if RemoteAppOverview.eligible(app) {
                    self.recentApps.removeAll { $0.isTerminated || $0.processIdentifier == pid }
                    self.recentApps.insert(app,at:0)
                    self.recentApps = Array(self.recentApps.prefix(64))
                }
                // A delayed notification about the app we started moving in
                // should neither interrupt pointer motion nor reposition it.
                let samePointerApp = self.pointerHoldPID == pid &&
                    NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
                if !samePointerApp { self.stopRing() }
                self.cancelReminder()
                self.cancelBack()
                self.browser.prepare(active:self.enabled || self.testing)
                let pending = self.releases.count
                self.releases.frontChanged(to:pid)
                if !samePointerApp, SlideShowWindow.isPowerPoint(app.bundleIdentifier) {
                    self.pointToPowerPointPlay(after:self.lastActivation,pid:pid)
                }
                if pending > 0 && self.releases.count == 0 && self.intendedPID == nil {
                    self.status("前台应用已改变，已停止后续录入")
                }
                guard let intended = self.intendedPID, pid != intended else { return }
                if self.focusingFromHelper && pid == ProcessInfo.processInfo.processIdentifier { return }
                self.cancel("前台应用已改变，已取消")
            }
        }
    }
    // One exclusive HID handle supplies all of the everyday buttons. Never
    // fall back to release-to-send when acquisition or restoration fails.
    func startDaily(remote:UUID, folder:URL) -> String? {
        guard !dailyActive, idleForDaily, bluetooth.canSwitchApp else { return "请先结束其他模式，等待遥控器空闲" }
        refreshPermissionIfNeeded()
        guard trusted else { return "请先授权辅助功能" }
        guard RecordingLocation.canSave(to:folder) else { return "请重新选择录音保存位置" }
        if let error = center.start(testing:false) { return error }
        guard bluetooth.enableWhiteRecording(folder,dailyRemote:remote) else {
            if !backMinimizeEnabled { center.stop() }
            return "请等待同一只遥控器就绪后重试"
        }
        reset()
        releases.cancel()
        mode = .draftOnly
        sendToSky = false
        sendToCodex = false
        whiteFolder = folder
        centerEnabled = true
        backMinimizeEnabled = true
        enabled = true
        dailyRemote = remote
        weChatDirect = bluetooth.launch.weChatDirectRemote == remote
        weChatWhite = bluetooth.launch.weChatWhiteRemote == remote
        remembersSkyRelay = bluetooth.launch.skyRelayRemote == remote
        lastFeedbackUntil = 0
        browser.prepare(active:true)
        label = ringOnly ? "等待方向键 · 不提交" : checkTapsOnly ? "短按只核对，不发送" : "日常模式已就绪 · 松开只填草稿"
        return nil
    }
    func stopDaily() {
        guard dailyActive else { return }
        stopCenter()
        label = "日常模式已关闭"
    }
    func setBackMinimize(_ value:Bool) {
        guard !dailyActive, backMinimizeEnabled != value else { return }
        cancelBack()
        if value {
            guard !checkingCenter, !shortcutsOnly, !testing, mode != .codexTrial,
                  task == nil, releases.count == 0, bluetooth.canSwitchApp else { return }
            if let error = center.start(testing:false) { status(error); return }
        } else if !centerEnabled {
            center.stop()
        }
        backMinimizeEnabled = value
        status(value ? "返回键已启用 · 长按 1 秒，松开最小化当前窗口" : "返回键最小化已关闭")
    }
    private func cancelBack() {
        if minimizeTarget != nil && backGesture.start != nil {
            indicator.hide()
            label = "已取消最小化"
        }
        backGesture.cancel()
        backBlock = .noneAvailable
        manualBack = nil
        showAtBackDown = nil
        minimizeTarget = nil
    }
    private func stopRing() {
        ringRepeat?.cancel()
        ringRepeat = nil
        pointerHoldPID = nil
    }
    private func ringBlock(_ down:Double) -> String? {
        guard dailyActive, center.active, centerEnabled, enabled else { return "圆环未接入" }
        guard trusted, AXIsProcessTrusted() else { return "需要辅助功能授权" }
        guard !checkTapsOnly || ringOnly, !skyVoice, !skySilenceTest, idleForDaily else { return "正在执行其他操作" }
        guard pointerMode || down >= lastActivation else { return "窗口刚切换，请重按" }
        guard bluetooth.idleSince(down) else { return "遥控器语音通道忙" }
        return nil
    }
    private func ringReady(_ down:Double) -> Bool { ringBlock(down) == nil }
    private func beginSound(_ key:MacSoundKey, at time:Double) -> Bool {
        // During a recording the original Mute edges must reach the recorder.
        guard let id = dailyRemote, bottomReady(id,since:time),
              let front = NSWorkspace.shared.frontmostApplication else { return false }
        releases.disarmTap()
        soundPress = (key,time,id,front.processIdentifier)
        return true
    }
    private func endSound(at time:Double) {
        defer { soundPress = nil }
        guard let press = soundPress, time >= press.time + 0.025, time <= press.time + 8,
              bottomReady(press.id,since:press.time),
              let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == press.pid else { return }
        // Decide only at release, so a zoom hold never emits a volume step.
        if time < press.time + 0.6 {
            if !press.key.press() {
                status("未能控制 Mac 音量，请检查辅助功能",control:press.key == .mute ? .mute : .volume)
            }
            return
        }
        guard press.key != .mute, ringReady(press.time) else { return }
        let direction:VolumeZoom = press.key == .louder ? .increase : .decrease
        if RemoteZoomAction.perform(direction,app:app) {
            status(direction == .increase ? "已请求放大" : "已请求缩小",control:.volume)
        } else {
            status("当前应用没有可用的缩放菜单 · 可开启 Mac 辅助功能缩放",control:.volume)
        }
    }
    private func cancelHome() {
        homeWait?.cancel()
        homeWait = nil
        homePress = nil
    }
    private func currentHome(_ press:HomePress) -> Bool {
        bottomReady(press.id,since:press.down) &&
            NSWorkspace.shared.frontmostApplication?.processIdentifier == press.pid
    }
    private func finishSingleHome() {
        defer { cancelHome() }
        guard let press = homePress, let release = press.released, press.secondDown == nil,
              currentHome(press) else { return }
        if !routeOverview(.shortcut(.home),at:release) { runShortcut(.home) }
    }
    private func routeHome(_ edge:CenterReport.Edge, at time:Double) -> Bool {
        switch edge {
        case .homeDown:
            releases.disarmTap()
            if var press = homePress, let first = press.released {
                if (0...Self.doubleTapGap).contains(time-first) {
                    // Stop the single-tap timer on the second down, even
                    // when the second release will fall outside the gap.
                    homeWait?.cancel()
                    homeWait = nil
                    press.secondDown = time
                    homePress = press
                    return true
                }
                finishSingleHome()
            }
            guard time >= homeBlockedUntil, let id = dailyRemote, bottomReady(id,since:time),
                  let front = NSWorkspace.shared.frontmostApplication else { return true }
            homePress = HomePress(id:id,pid:front.processIdentifier,down:time)
            return true
        case .shortcut(.home):
            guard dailyActive else { return false }
            guard var press = homePress, currentHome(press) else { cancelHome();return true }
            if let second = press.secondDown {
                cancelHome()
                guard BottomKey.switchesApp(down:second,up:time) else { return true }
                homeBlockedUntil = time + Self.doubleTapGap
                cancelReminder()
                indicator.hide()
                screenshot.begin(valid:{ [weak self] in self?.currentHome(press) == true }) { [weak self] message in
                    self?.status(message,control:.home)
                }
            } else {
                press.released = time
                homePress = press
                guard BottomKey.switchesApp(down:press.down,up:time) else { finishSingleHome();return true }
                homeWait = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for:.seconds(Self.doubleTapGap)) } catch { return }
                    guard !Task.isCancelled else { return }
                    self?.finishSingleHome()
                }
            }
            return true
        case .ringDown,.backDown,.bottomDown(.source),.down:
            guard homeWait != nil else { return false }
            // A navigation key resolves the single tap immediately. Never
            // let a failed opening send White into the underlying editor.
            finishSingleHome()
            return !overview.isOpen
        case .shortcutHeld(.home):
            let armed = homePress.map(currentHome) == true
            cancelHome()
            return !armed
        default:
            if homePress != nil { cancelHome() }
            return false
        }
    }
    private func startRing(_ direction:RingDirection, at down:Double) {
        func stop(_ reason:String) {
            if ringOnly { status("圆环 \(direction.symbol) · " + reason) }
        }
        if let reason = ringBlock(down) { return stop(reason) }
        if pointerMode, !ringOnly {
            guard DesktopPointer.move(direction,step:RingDirection.pointerTapStep) else { return }
            pointerHoldPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            ringRepeat = Task { @MainActor [weak self] in
                // stopRing clears ownership on cancellation. A cancelled
                // task must never clear the next physical press.
                defer { if !Task.isCancelled { self?.pointerHoldPID = nil } }
                do { try await Task.sleep(nanoseconds:direction.pointerRepeatDelay) } catch { return }
                let repeatStart = uptime()
                while !Task.isCancelled, uptime()-repeatStart < RingDirection.holdLimit,
                      self?.ringReady(down) == true {
                    let step = direction.pointerRepeatStep(elapsed:uptime()-repeatStart)
                    guard DesktopPointer.move(direction,step:step) else { return }
                    do { try await Task.sleep(nanoseconds:RingDirection.pointerRepeatInterval) } catch { return }
                }
            }
            return
        }
        let current = NSWorkspace.shared.frontmostApplication
        // One physical press advances exactly one step. There is no repeat timer
        // or scroll fallback if focus changes while the event is being prepared.
        if !ringOnly, let front = current, let bundle = front.bundleIdentifier,
           let show = SlideShowWindow(pid:front.processIdentifier,bundle:bundle) {
            if !show.samePresentation(as:lastPresentation) { lastPresentation = show.rememberingTab() }
            if !direction.vertical {
                guard ringReady(down) else { return }
                show.send(direction == .left ? .previous : .next)
                return
            }
        }
        guard let front = current, front.isActive, !front.isTerminated,
              let bundle = front.bundleIdentifier else { return stop("没有可用的前台应用") }
        if !ringOnly, !direction.vertical,
           let text = ChatDelivery.focusedText(front.processIdentifier,skyPID:skyApp?.processIdentifier) {
            cancelReminder()
            guard text.moveCaret(direction) else { return }
            ringRepeat = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds:UInt64(RingDirection.caretRepeatDelay*1e9)) } catch { return }
                while !Task.isCancelled, uptime()-down < RingDirection.holdLimit,
                      self?.ringReady(down) == true, text.moveCaret(direction) {
                    do { try await Task.sleep(nanoseconds:UInt64(RingDirection.caretRepeatInterval*1e9)) } catch { return }
                }
            }
            return
        }
        guard front.activationPolicy == .regular else { return }
        guard let target = RingWindow(pid:front.processIdentifier,bundle:bundle,direction:direction) else {
            return stop(RingWindow.failure)
        }
        guard target.scroll(RingDirection.tapPixels) else { return stop(RingWindow.failure) }
        if ringOnly { status("圆环 \(direction.symbol) · \(target.context) · 已发出滚轮信号") }
        ringRepeat = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds:UInt64(RingDirection.repeatDelay*1e9)) } catch { return }
            while !Task.isCancelled, let pixels = RingDirection.step(after:uptime()-down),
                  self?.ringReady(down) == true, target.scroll(pixels) {
                do { try await Task.sleep(nanoseconds:25_000_000) } catch { return }
            }
        }
    }
    private func bottomReady(_ id:UUID, since time:Double) -> Bool {
        dailyRemote==id && center.active && centerEnabled && enabled && idleForDaily &&
        trusted && AXIsProcessTrusted() && !checkTapsOnly && !skyVoice && !skySilenceTest &&
        bluetooth.idleSince(time,remote:id)
    }
    private func routePointerClick(_ edge:CenterReport.Edge, at time:Double) -> Bool {
        if edge == .down {
            pointerPress = nil
            guard let id = dailyRemote, bottomReady(id,since:time),
                  let front = NSWorkspace.shared.frontmostApplication,
                  pointerMode || SlideShowWindow.isPowerPoint(front.bundleIdentifier),
                  let point = DesktopPointer.location else { return false }
            let playButton = SlideShowWindow.isPowerPoint(front.bundleIdentifier) ?
                SlideShowWindow.powerPointPlayButton(pid:front.processIdentifier,at:point) : nil
            guard weChatPreview == nil,pointerMode || playButton != nil else { return false }
            if playButton == nil,
               ChatDelivery.hasFocusedComposer(pid:front.processIdentifier) { return false }
            pointerPress = (id,time,front.processIdentifier,point,playButton)
            cancelReminder()
            releases.disarmTap()
            return true
        }
        guard let press = pointerPress else { return false }
        if edge == .cancel { pointerPress = nil; return true }
        guard edge.isCenterUp else { return false }
        pointerPress = nil
        guard BottomKey.switchesApp(down:press.time,up:time), bottomReady(press.id,since:press.time),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == press.pid,
              let point = DesktopPointer.location, point == press.point else { return true }
        if let button = press.playButton {
            guard AXRead.same(SlideShowWindow.powerPointPlayButton(pid:press.pid,at:point),button) else { return true }
        } else {
            guard pointerMode else { return true }
        }
        if DesktopPointer.click(at:point), press.playButton != nil {
            status("已点击 PowerPoint 放映",control:.white)
        }
        return true
    }

    private var overviewReady:Bool {
        dailyActive && center.active && centerEnabled && enabled &&
        trusted && AXIsProcessTrusted() && !checkTapsOnly && !checkingCenter &&
        !testing && !skyVoice && !skySilenceTest
    }
    private func routeOverview(_ edge:CenterReport.Edge, at time:Double) -> Bool {
        // A release captured by the overview must not become a chat send
        // if the panel closed before that release reached the HID handler.
        if edge.isCenterUp, let down = overviewWhiteDown {
            overviewWhiteDown = nil
            guard overviewReady, BottomKey.switchesApp(down:down,up:time) else { return true }
            if overview.choose() { status("已选定窗口",control:.white) }
            else { status("请先用圆环方向键选中窗口",control:.white) }
            return true
        }
        if edge == .backUp, let down = overviewBackDown {
            overviewBackDown = nil
            if overviewReady, (0.025...0.65).contains(time-down), overview.dismiss() {
                status("正在退出调度中心",control:.back)
            }
            return true
        }
        if edge == .bottomUp(.source), let down = overviewSourceDown {
            overviewSourceDown = nil
            if overviewReady, (0.025...0.65).contains(time-down), overview.dismiss() {
                status("正在退出调度中心",control:.source)
            }
            return true
        }
        if edge == .cancel || edge == .backCancelled { overviewBackDown = nil }
        if edge == .cancel { overviewSourceDown = nil }
        if edge == .cancel { overviewWhiteDown = nil }
        guard overviewReady else { return false }
        if !overview.stillRoutesKeys() {
            // Reacquire the live macOS surface after Space or focus changes.
            switch edge {
            case .ringDown, .backDown, .bottomDown(.source), .down:
                guard overview.adoptVisibleOverview() else { return false }
            default: return false
            }
        }
        switch edge {
        case .shortcut(.home):
            _ = overview.dismiss()
        case .backDown:
            overviewBackDown = time
        case .bottomDown(.source):
            overviewSourceDown = time
        case .ringDown(let direction):
            if let name = overview.move(direction) {
                status("选中窗口 · "+name,control:.ring)
            } else { status("正在等待调度中心显示窗口",control:.ring) }
        case .down:
            overviewWhiteDown = time
        case .cancel, .ringCancelled:
            break
        default: break
        }
        return true
    }
    private func activateRemoteApp(_ app:NSRunningApplication) {
        guard RemoteAppOverview.eligible(app) else { return }
        releases.cancel()
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            showFeigu()
        } else {
            status(app.activate(options:[]) ? "已请求切换应用" : "未能切换应用")
        }
    }
    private func showFeigu() {
        if !RemoteAppOverview.showFeigu() { status("未找到飞咕主窗口") }
    }
    private func beginBottom(_ key:BottomKey, at down:Double) {
        cancelBack()
        releases.disarmTap()
        if checkingCenter && !enabled && frontTest {
            noteTest(key.label+" 已识别 · 仅测试")
            return
        }
        guard let id=dailyRemote, pairingTask==nil else { return }
        let checkTime = key == .source ? 0 : down
        guard bottomReady(id,since:checkTime) else {
            if key == .source && overviewReady { status("信号源键暂不可用 · 请等当前操作结束",control:.source) }
            return
        }
        guard key == .source || down >= lastActivation else { return }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let app:RemoteQuitApplication?
        switch key {
        case .source:
            app=RemoteQuitApplication()
            if temporarilyHidden == nil {
                status(app == nil ? "松手切回上一应用" : "短按切换应用 · 长按 1 秒暂时隐藏当前画面",control:.source)
            }
        case .power:
            app=nil
            status("按满 3 秒松开 · 在 Mac 确认忽略此遥控器",control:.power)
        }
        bottomPress=(key,down,id,front,app)
    }
    private func endBottom(_ key:BottomKey, at up:Double) {
        defer {bottomPress=nil}
        guard let hold=bottomPress,hold.key==key,
              bottomReady(hold.id,since:key == .source ? 0 : hold.time) else {return}
        let sourceTap = key == .source && BottomKey.switchesApp(down:hold.time,up:up)
        if sourceTap, restoreHiddenApplication(control:.source) { return }
        guard key == .source || hold.time>=lastActivation else { return }
        if sourceTap {
            guard let front = hold.front, NSWorkspace.shared.frontmostApplication?.processIdentifier == front else { return }
            let previous = recentApps.first {
                $0.processIdentifier != front && RemoteAppOverview.eligible($0)
            }
            if let previous { activateRemoteApp(previous) }
            else { status("还没有可切回的应用 · 请先切换一次",control:.source) }
            return
        }
        guard key.accepts(down:hold.time,up:up) else {
            status(key.label+" · 时长不符，未操作",control:key == .source ? .source : .power)
            return
        }
        switch key {
        case .source:
            if let target=hold.app, target.hideTemporarily() {
                temporarilyHidden = target
                releases.cancel()
                status("已暂时隐藏「\(target.name)」· 短按返回原画面",control:.source)
            } else {status("当前应用无法隐藏 · 请检查前台窗口",control:.source)}
        case .power:
            openForgetPanel(remote:hold.id,since:hold.time)
        }
    }
    private func restoreHiddenApplication(control:GuideButton) -> Bool {
        guard let hidden = temporarilyHidden else { return false }
        if hidden.restoreHidden() {
            temporarilyHidden = nil
            releases.cancel()
            status("已请求恢复刚才的应用画面",control:control)
        } else {
            status("未能恢复刚才的窗口 · 可再短按重试",control:control)
        }
        return true
    }
    private func openForgetPanel(remote id:UUID,since down:Double) {
        let name=bluetooth.connectedName(for:id)
        guard NSWorkspace.shared.open(RemoteBluetoothPanel.settingsURL) else {
            status("请打开系统设置 → 蓝牙，选择已连接的遥控器",control:.power)
            return
        }
        guard let name else {status("请在蓝牙中核对已连接的遥控器 · 未操作",control:.power);return}
        let bt=bluetooth
        pairingTask=Task { @MainActor [weak self] in
            defer {
                bt.endPairingChange(id)
                if !Task.isCancelled { self?.pairingTask=nil }
            }
            let opened=await RemoteBluetoothPanel.request(name:name,
                valid:{ self?.bottomReady(id,since:down)==true && !Task.isCancelled },
                arm:{ bt.expectPairingChange(id) })
            guard !Task.isCancelled else {return}
            guard opened else {
                self?.status("请核对已连接的遥控器，在「显示细节」里选「忽略此设备」",duration:6,control:.power)
                return
            }
            self?.status("请在 Mac 确认忽略此遥控器 · 再次使用需重新配对",duration:6,control:.power)
            // Cancellation leaves reconnection policy and all saved choices intact.
            for _ in 0..<120 {
                do { try await Task.sleep(nanoseconds:1_000_000_000) } catch {return}
                guard let win=RemoteBluetoothPanel.focused(),
                      AXRead.str(win,kAXRoleAttribute)==kAXSheetRole else {return}
            }
        }
    }
    private func frontForBack(since down:Double) -> NSRunningApplication? {
        guard backMinimizeEnabled, center.active, !testing, !checkingCenter, !shortcutsOnly,
              mode != .codexTrial, intendedPID == nil, gestureRoute == nil,
              task == nil, releases.count == 0, down >= lastActivation, bluetooth.idleSince(down),
              let app = NSWorkspace.shared.frontmostApplication, app.isActive, app.isFinishedLaunching,
              !app.isTerminated, app.activationPolicy == .regular ||
              (dailyActive && app.activationPolicy == .accessory) else { return nil }
        return app
    }
    private func beginBack(at down:Double) {
        cancelBack()
        releases.disarmTap()
        if checkingCenter && !enabled && frontTest {
            backGesture.begin(.test,at:down)
            noteTest("返回键 已按下 · 只测时长")
            return
        }
        if temporarilyHidden != nil, let id = dailyRemote, bottomReady(id,since:0) {
            hiddenReturnBackDown = down
            return
        }
        hiddenReturnBackDown = nil
        guard let app = frontForBack(since:down) else {
            if dailyActive && enabled && !checkTapsOnly && releases.count > 0 { status(UndoIssue.busy.rawValue) }
            return
        }
        let dailyBack = dailyActive && enabled && !checkTapsOnly && !skyVoice && !skySilenceTest
        if dailyBack, let bundle = app.bundleIdentifier {
            showAtBackDown = SlideShowWindow(pid:app.processIdentifier,bundle:bundle)
        }
        if dailyBack && showAtBackDown == nil {
            backBlock = releases.undoIssue(at:down)
            // Choose the edit at key-down. A failed voice deletion never
            // falls through to Backspace on release.
            switch backBlock {
            case .noneAvailable, .edited, .expired, .focus:
                manualBack = ChatDelivery.focusedText(app.processIdentifier,skyPID:skyApp?.processIdentifier)
                if manualBack != nil { backBlock = nil }
            default: break
            }
        }
        if showAtBackDown == nil && app.activationPolicy == .regular {
            minimizeTarget = FocusedWindow(pid:app.processIdentifier)
        }
        guard showAtBackDown != nil || minimizeTarget != nil || backBlock == nil else { return }
        backGesture.begin(.live(app.processIdentifier),at:down)
        DispatchQueue.main.asyncAfter(deadline:.now()+BackMinimizeGesture.maximum+0.5) { [weak self] in
            guard let self, self.backGesture.start == down else { return }
            self.cancelBack()
        }
        guard let target = minimizeTarget else { return }
        let name = app.localizedName ?? "前台应用"
        for delay in [0.4,BackMinimizeGesture.minimum] {
            DispatchQueue.main.asyncAfter(deadline:.now()+max(0,down+delay-uptime())) { [weak self] in
                guard let self, self.backGesture.start == down else { return }
                guard self.frontForBack(since:down) == app, app.activationPolicy == .regular,
                      target.matches(app.processIdentifier) else { self.cancelBack(); return }
                self.status(delay < BackMinimizeGesture.minimum ? "即将最小化「\(name)」· 提前松开可取消" :
                    "已按满 1 秒 · 松开最小化「\(name)」")
            }
        }
    }
    private func endBack(at up:Double) {
        defer { cancelBack() }
        if let down = hiddenReturnBackDown {
            hiddenReturnBackDown = nil
            if let id = dailyRemote, (0.025...0.65).contains(up-down), bottomReady(id,since:0) {
                _ = restoreHiddenApplication(control:.back)
            }
            return
        }
        guard let down = backGesture.start else { return }
        if checkingCenter && !enabled && frontTest {
            if case .test(let duration) = backGesture.finish(.test,at:up) {
                let matched = (BackMinimizeGesture.minimum...BackMinimizeGesture.maximum).contains(duration)
                let seconds = String(format:"%.2f",duration)
                let kind = matched ? "长按 ✓" : (BackMinimizeGesture.tapDuration.contains(duration) ? "短按 ✓" : "时长未匹配")
                noteTest("返回键 \(kind) · \(seconds) 秒 · 未撤销或最小化")
            }
            return
        }
        guard let app = frontForBack(since:down),
              minimizeTarget?.matches(app.processIdentifier) != false else { return }
        let result = backGesture.finish(.live(app.processIdentifier),at:up)
        if let show = showAtBackDown {
            // Never change a failed Escape into a text edit or minimization.
            guard case .tap = result, dailyActive, enabled, !checkTapsOnly,
                  !skyVoice, !skySilenceTest, trusted else { return }
            show.send(.exit)
            return
        }
        if case .tap = result {
            guard dailyActive, enabled, !checkTapsOnly, !skyVoice, !skySilenceTest else { return }
            if let backBlock { status(backBlock.rawValue); return }
            editBack(at:down,manual:manualBack)
            return
        }
        guard case .request(let pid) = result, app.activationPolicy == .regular,
              let target = minimizeTarget, pid == target.pid else {
            status("返回键未按满 1 秒或已超时")
            return
        }
        if target.minimize() {
            releases.cancel()
            status("已最小化「\(app.localizedName ?? "前台应用")」窗口")
        } else { status("当前窗口无法最小化") }
    }
    private func editBack(at down:Double,manual:ChatDelivery?) {
        cancelReminder()
        let current = generation
        task = Task { [weak self] in
            guard let self, self.generation == current, !Task.isCancelled else { return }
            defer { if self.generation == current { self.task = nil } }
            guard self.dailyActive, self.enabled, !self.checkTapsOnly, !self.skyVoice,
                  down >= self.lastActivation, self.bluetooth.idleSince(down) else { return }
            do {
                if let manual {
                    self.releases.cancel()
                    try await manual.eraseCharacter()
                    guard self.generation == current, !Task.isCancelled else { return }
                    self.firstTapBlock = nil
                    self.status("已删除光标前一个字")
                    return
                }
                try await self.releases.undoLast(at:down)
                guard self.generation == current, !Task.isCancelled else { return }
                self.firstTapBlock = nil
                let left = self.releases.remainingUndoCount
                self.status(left > 0 ? "已撤销一段听写 · 还可撤销 \(left) 段" : "已撤销一段听写 · 本次已撤完")
            } catch {
                guard self.generation == current, !Task.isCancelled else { return }
                self.status((error as? UndoIssue ?? .unconfirmed).rawValue)
            }
        }
    }
    var homeAvailable:Bool { dailyActive && !checkTapsOnly && !skyVoice }
    // Unlike the physical toggle, a second click on a stale Start button
    // must never disconnect a session that just finished starting.
    func startSkyFromPanel() {
        guard dailyActive, !skyVoice, !checkTapsOnly, !skySilenceTest, !ringOnly,
              enabled, idleForDaily, bluetooth.canSwitchApp else { return }
        runShortcut(.netflix)
    }
    private func pointToPowerPointPlay(after activation:Double,pid:pid_t) {
        guard dailyActive, !checkTapsOnly, !ringOnly, let initial = DesktopPointer.location else { return }
        Task { @MainActor [weak self] in
            for _ in 0..<3 {
                do { try await Task.sleep(nanoseconds:110_000_000) } catch { return }
                guard let self, self.lastActivation == activation, let id = self.dailyRemote,
                      self.bottomReady(id,since:0),
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      let cursor = DesktopPointer.location,
                      hypot(cursor.x-initial.x,cursor.y-initial.y) < 8 else { return }
                if SlideShowWindow.pointToPowerPointPlay(pid:pid) { return }
            }
        }
    }
    private func runHeldShortcut(_ key:RemoteShortcut,since release:Double) {
        guard let id=dailyRemote, bottomReady(id,since:release) else { return }
        switch key {
        case .home:
            pointerMode.toggle()
            status(pointerMode ? "鼠标模式 · 圆环移动 · 白键点击" : "鼠标模式已关闭 · 圆环恢复原操作",control:.home)
        case .youtube:
            let returned = lastPresentation?.returnToPresentation() == true || SlideShowWindow.returnToOpenPowerPoint()
            status(returned ? "已请求返回 PPT" : "没有找到可返回的已打开 PPT",control:.youtube)
        case .netflix: break
        }
    }
    private func runShortcut(_ key:RemoteShortcut) {
        if checkingCenter {
            if frontTest && !enabled { noteTest(key.name + " 短按 ✓") }
            return
        }
        guard centerEnabled, center.active, enabled || shortcutsOnly, trusted, AXIsProcessTrusted(),
              !testing, mode != .codexTrial, intendedPID == nil, gestureRoute == nil,
              task == nil, releases.count == 0, bluetooth.canSwitchApp else {
            if key == .netflix && centerEnabled && !skyVoice {
                skyNotice("Netflix 已识别 · 请等当前操作结束后再按")
            }
            return
        }
        if key == .home {
            guard homeAvailable, idleForDaily else { return }
            guard overview.open() else { status("无法打开调度中心",control:.home); return }
            cancelReminder()
            releases.cancel()
            status("调度中心 · 圆环四向选窗口，白键打开",control:.home)
            return
        }
        if skyVoice {
            stopSkyVoice()
            if key == .netflix {
                status(skySilenceTest ? "已退出麦克风 · 仍在静音检查" : "已退出 Skydive 语音 · 再按 Netflix 可重新进入")
                return
            }
        }
        if key == .netflix { netflixStatus = "Netflix 已识别，正在定位 Skydive" }
        releases.cancel()
        if key == .youtube {
            if RemoteAppOverview.minimizeFeiguIfFrontmost() { status("已收起飞咕窗口",control:.youtube) }
            else if RemoteAppOverview.showFeigu() { status("已请求打开飞咕",control:.youtube) }
            else { status("未找到飞咕主窗口",control:.youtube) }
            return
        }
        guard let app = runningAI(ChatTarget.skyBundle) else {
            let reason = "未找到正在运行的 Skydive，请先打开浮窗"
            netflixStatus = reason
            status(reason)
            return
        }
        if dailyActive && (!checkTapsOnly || skySilenceTest) {
            enterSkyVoice(app)
        } else {
            let token = generation
            task = Task { [weak self] in
                guard let self, self.generation == token, !Task.isCancelled else { return }
                do {
                    _ = try await self.prepareSky(allowDraft:true, shortcut:true)
                    if token == self.generation {
                        self.netflixStatus = "Netflix 已聚焦 Skydive"
                        self.cancel("已聚焦 Skydive · 未输入")
                    }
                } catch {
                    if token == self.generation {
                        let reason:String
                        switch error as? DictationError {
                        case .skyUnavailable: reason = "Skydive 已运行，未找到浮窗，请先显示指令框"
                        case .ambiguousEditor: reason = "找到多个 Skydive 输入框，未切换"
                        case .draft, .unsafeTarget: reason = "切换时窗口或草稿已改变，已停止"
                        default: reason = "Skydive 浮窗未获得焦点，请确认输入框未被遮挡"
                        }
                        self.netflixStatus = reason
                        self.cancel(reason)
                    }
                }
            }
        }
    }
    private func runningAI(_ bundle:String) -> NSRunningApplication? {
        let found = NSRunningApplication.runningApplications(withBundleIdentifier:bundle).filter { !$0.isTerminated }
        return found.count == 1 ? found.first : nil
    }
    private var acceptsTap:Bool {
        !skyVoice && enabled && centerEnabled && (whiteFolder == nil || mode == .draftOnly) && !checkingCenter && !testing && mode != .codexTrial &&
            intendedPID == nil && gestureRoute == nil && releases.count == 0 && task == nil
    }
    private func cancelReminder() {
        reminderTask?.cancel()
        reminderTask = nil
    }
    private var tapHint:String { checkTapsOnly ? "白键仅核对，不发送" : "短按白键确认发送" }
    private func showChatStatus(afterTap:Bool = false) {
        switch releases.reminder() {
        case .ready(let target):
            status((afterTap ? "刚才未发送 · " : "已填入 \(target.rawValue) 草稿 · ") + tapHint)
        case .unavailable:
            status("草稿已保留 · 请检查对话和末尾光标，未发送")
        case .waiting(let target):
            let prefix = afterTap ? "未发送" : "已填入草稿"
            let detail = checkTapsOnly ? "可继续听写，不发送" : "可继续听写，回复后再按白键"
            status("\(prefix) · \(target.rawValue) 正忙 · \(detail)")
            // Never reuse a blocked tap. Only this exact, unmodified draft is
            // watched, only until its original expiry, without a queued action.
            reminderTask = Task { [weak self] in
                for attempt in 0..<32 {
                    do { try await Task.sleep(nanoseconds:attempt < 3 ? 750_000_000 : 2_000_000_000) }
                    catch { return }
                    guard let self, !Task.isCancelled, self.dailyActive, self.acceptsTap,
                          self.bluetooth.canSwitchApp else { return }
                    switch self.releases.reminder() {
                    case .waiting: continue
                    case .unavailable:
                        self.label = "等待已结束 · 未自动发送"
                        return
                    case .ready(let ready):
                        self.status("\(ready.rawValue) 已就绪 · " + self.tapHint)
                        return
                    }
                }
            }
        }
    }
    private func reportUnavailableButton() {
        noteBlock("对话忙或发送按钮暂不可用")
        if dailyActive && releases.canCheckChat { showChatStatus(afterTap:true) }
        else { status("对话忙或发送按钮暂不可用，未发送") }
    }
    private func tapFailure(_ error:Error) -> String {
        let reason:TapIssue
        if let issue = error as? TapIssue { reason = issue }
        else {
            switch error as? DictationError {
            case .focusChanged, .unsafeTarget: reason = .focus
            case .failedWrite, .unreadableEditor: reason = .edited
            default: reason = releases.tapIssue ?? .cancelled
            }
        }
        if reason != .attempted && reason != .consumed { noteBlock(reason.rawValue) }
        return reason == .attempted ? reason.rawValue : "未发送 · " + reason.rawValue
    }
    private var canConfirmSky:Bool {
        guard skyVoice, dailyActive, !skySilenceTest, !checkTapsOnly, !skyHeld,
              enabled, centerEnabled, center.active, idleForDaily, !checkingCenter,
              let pid = skyPID, let app = skyApp, app.processIdentifier == pid, !app.isHidden,
              skyPanel?.present() == true, let spoken = skySpoken else { return false }
        return !spoken.expired
    }
    private func confirmWeChat(_ down:Double) {
        guard weChatPreview==nil else { return }
        let draft=weChatDraft
        weChatDraft=nil
        guard weChatWhite && weChatDirect else {
            status("普通微信请长按黑键听写，填入后手动发送")
            return
        }
        guard let draft,let remote=dailyRemote,!pointerMode,center.active,
              down>=lastActivation,bluetooth.idleSince(down,remote:remote),
              draft.confirm(since:down,checkOnly:checkTapsOnly) else {
            status("未发送 · 需要刚直接填入且未改动的微信草稿")
            return
        }
        status(checkTapsOnly ? "微信白键核对通过 · 未发送" : "已按一次回车 · 请在微信确认发送结果")
    }
    private func centerTapped(_ down:Double) {
        if let tap=messageBoxTap, tap.down == down {
            messageBoxTap=nil
            guard acceptsTap,AXIsProcessTrusted(),
                  let front=NSWorkspace.shared.frontmostApplication,front.processIdentifier==tap.pid,
                  front.bundleIdentifier==tap.bundle else { return }
            if tap.bundle == ChatTarget.weChatBundle {
                confirmWeChat(down)
                return
            }
            guard dailyActive,checkTapsOnly,tap.bundle==ChatTarget.weComBundle else { return }
            let app=AXUIElementCreateApplication(tap.pid)
            AXUIElementSetMessagingTimeout(app,0.25)
            let result=AXRead.checkMessageBox(in:app)
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier==tap.pid else { return }
            firstTapBlock=nil
            status(result.rawValue,duration:6)
            return
        }
        if skyVoice {
            guard !skyHeld, !skySilenceTest, !checkTapsOnly else { return }
            guard skyWhiteDown == down, canConfirmSky, let stream = skyStream else {
                releases.disarmTap()
                skyNotice(skySpoken == nil ? "未发送 · 没有本次语音留下的新指令" :
                    "未发送 · 请核对原指令和末尾光标，等 Skydive 空闲")
                return
            }
            skyWhiteDown = nil
            task = Task { [weak self] in
                guard let self else { return }
                defer { if self.skyStream === stream { self.task = nil } }
                guard !Task.isCancelled, self.skyStream === stream, self.skySpoken?.expired == false,
                      self.skyPanel?.present() == true, self.bluetooth.idleSince(down) else { return }
                self.skySpoken = nil
                do {
                    _ = try await self.releases.submitTap(startedAt:down)
                    if self.skyStream === stream && !self.skyHeld {
                        self.skyNotice("已确认 Skydive 指令 · 长按黑键继续说")
                    }
                } catch {
                    if self.skyStream === stream && !self.skyHeld {
                        self.skyNotice("请检查 Skydive 指令状态 · 不会重复提交")
                    }
                }
            }
            return
        }
        guard acceptsTap else { return }
        let current = generation
        task = Task { [weak self] in
            guard let self, current == self.generation, !Task.isCancelled else { return }
            defer { if current == self.generation { self.task = nil } }
            guard self.centerEnabled, self.enabled, !self.checkingCenter,
                  self.mode != .codexTrial, !self.testing else { return }
            do {
                // Any competing press disarms the exact draft during this
                // settling interval. Never retry a failed confirmation.
                try await Task.sleep(nanoseconds:120_000_000)
                guard current == self.generation, !Task.isCancelled, self.enabled,
                      self.centerEnabled, !self.checkingCenter, !self.testing else { return }
                if self.dailyActive && self.releases.tapIssue == .generating {
                    self.reportUnavailableButton()
                    return
                }
                if self.checkTapsOnly {
                    try self.releases.checkTap(startedAt:down,key:.white)
                    self.firstTapBlock = nil
                    self.status("白键核对通过 · 未发送，点「结束核对」后再按可发送")
                    return
                }
                let target = try await self.releases.submitTap(startedAt:down)
                guard current == self.generation else { return }
                self.firstTapBlock = nil
                self.status("白色中键 · 已提交给 \(target.rawValue)，输入框已清空")
            } catch {
                guard current == self.generation, !Task.isCancelled else { return }
                switch error as? DictationError {
                case .noManualSendButton: self.reportUnavailableButton()
                case .unconfirmed: self.report(error)
                default: self.status(self.tapFailure(error))
                }
            }
        }
    }
    func setMode(_ value:Mode) {
        guard !dailyActive, !checkTapsOnly, !testing, !checkingCenter, value != mode else { return }
        if value == .codexTrial { stopCenter() }
        reset()
        releases.cancel()
        mode = value
        switch value {
        case .normal: label = "已恢复原有发送规则。"
        case .draftOnly: label = "按住黑键说话，松开只填入。短按黑键或已启用的白键确认。"
        case .codexTrial: label = "仅在 Codex 输入文字。已锁定不发送，中键停用。"
        }
    }
    func refreshPermission() {
        let wasTrusted = trusted
        let granted = AXIsProcessTrusted()
        if granted != trusted { trusted = granted }
        if !trusted && (enabled || shortcutsOnly) { setEnabled(false) }
        if !wasTrusted && trusted { label = "已授权 · 可使用语音听写。" }
    }
    func requestPermission() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        refreshPermission()
        label = trusted ? "已授权 · 可使用语音听写。" : "请在辅助功能中允许飞咕。"
    }
    func setEnabled(_ value:Bool) {
        refreshPermissionIfNeeded()
        if dailyActive {
            if !value { stopDaily() }
            return
        }
        if value && (!trusted || checkingCenter || testing || shortcutsOnly) { return }
        if !value && whiteFolder == nil { stopCenter(keepBack:true) }
        releases.cancel()
        reset()
        enabled = value
        if !value { sendToCodex = false; sendToSky = false }
        browser.prepare(active:value)
        bluetooth.setSending(value)
        indicator.hide()
        label = !value ? "已关闭 · 目前只收音，松开不会发送。" :
            mode == .codexTrial ? "仅测 Codex · 不发送，中键停用。" :
            mode == .draftOnly ? "松开只填入，短按黑键或已启用的白键确认发送。" : "长按黑键跟随当前 AI，白色中键需单独启用。"
    }
    func setSkySending(_ value:Bool) {
        guard !dailyActive, enabled, !testing, value != sendToSky else { return }
        releases.cancel()
        if intendedPID != nil { cancel("发送方式已更改，本次操作已停止") }
        sendToSky = value
        label = value ? "Skydive 空框时松开发送，已有文字时只追加。" : "Skydive 松开后只填入草稿。"
    }
    func setCodexSending(_ value:Bool) {
        guard !dailyActive, enabled, !testing, value != sendToCodex else { return }
        releases.cancel()
        if intendedPID != nil { cancel("发送方式已更改，本次操作已停止") }
        sendToCodex = value
        label = value ? "Codex 空框时使用发送按钮提交，已有文字时只追加。" : "Codex 松开后只填入草稿。"
    }
    func shutdown() { stopCenter();releases.cancel();reset();browser.stop() }
    private func refreshPermissionIfNeeded() { trusted = AXIsProcessTrusted() }
    private func reset() {
        weChatDraft=nil
        hideWeChatPreview()
        cancelReminder()
        cancelBack()
        releases.disarmTap()
        blackDown = nil
        messageBoxTap = nil
        generation &+= 1
        if testing && !enabled { browser.stop() }
        testing = false
        task?.cancel()
        task = nil
        destination = nil
        intendedPID = nil
        preparingSky = false
        focusOnly = false
        gestureRoute = nil
        preflightError = nil
        localChatOnly = false
        weChatOrigin = nil
        codexLookup = nil
        focusingFromHelper = false
        check?.invalidate()
        check = nil
    }
    private func status(_ text:String, temporary:Bool = true, duration:Double = 4, control:GuideButton? = nil) {
        cancelReminder()
        if dailyActive { lastFeedbackUntil = uptime() + 3.6 }
        label = text
        let recent = physicalFeedback.flatMap { uptime()-$0.time < 2 ? $0.control : nil }
        indicator.show(text,temporary:temporary,duration:duration,control:control ?? recent)
    }
    private func cancel(_ reason:String) { reset(); status(reason) }
    // The ordinary check is read-only. The separate sample cannot call deliver().
    func testEditor(sample:SampleTarget? = nil) {
        guard !dailyActive, mode != .codexTrial, intendedPID == nil, !testing, !checkingCenter, !shortcutsOnly, releases.count == 0 else { return }
        releases.cancel()
        reset()
        let current = generation
        testing = true
        task = Task { [weak self] in
            guard let self else { return }
            do {
                for second in (1...5).reversed() {
                    self.browser.prepare(active:true)
                    let instruction = sample.map { $0 == .skydive ? "准备 Skydive · \(second) 秒后试填不发送" : "切到\($0.rawValue) · \(second) 秒后试填不发送" }
                    self.status(instruction ?? "请切到聊天页 · \(second) 秒后只检查，不发送",temporary:false)
                    try await Task.sleep(nanoseconds:1_000_000_000)
                }
                try Task.checkCancellation()
                guard let front = NSWorkspace.shared.frontmostApplication else { throw DictationError.unsupportedApp }
                let result:ChatDelivery
                if sample == .skydive {
                    result = try await self.prepareSky()
                } else {
                    if let sample, front.bundleIdentifier != sample.bundle { throw DictationError.wrongSampleTarget }
                    result = try ChatDelivery(expected:front.processIdentifier,allowDraft:sample == nil || sample == .chatGPT)
                }
                if let sample {
                    if sample == .chatGPT, result.hasDraft, let detail = result.webCheck {
                        self.cancel("ChatGPT · \(detail) · 未写入")
                        return
                    }
                    if sample != .skydive { self.intendedPID = front.processIdentifier }
                    try await result.trySample(sample)
                    self.cancel("\(result.displayName)已核对「遥控器测试」，未发送，请清除")
                } else {
                    let detail = result.webCheck.map { " · " + $0 } ?? ""
                    self.cancel("已找到\(result.displayName)输入框\(detail) · 未写入")
                }
            } catch is CancellationError {
                return
            } catch { if self.generation == current { self.report(error) } }
        }
    }
    private var skyApp:NSRunningApplication? {
        runningAI(ChatTarget.skyBundle)
    }
    private var frontTest:Bool {
        NSApp.isActive && testWindow?.isKeyWindow == true && localGuard != nil
    }
    private func clearLocalGuard() {
        if let localGuard { NSEvent.removeMonitor(localGuard) }
        if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
        localGuard = nil
        focusObserver = nil
        testWindow = nil
    }
    private func cancelForegroundTest() {
        guard checkingCenter else { return }
        stopCenter()
        cancel("前台测试已停止 · \(lastButton) · 未发送")
    }
    private func beginForegroundTest() -> Bool {
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "capture" || $0.title.hasPrefix("飞咕 ·") }),
              window.isVisible, window.attachedSheet == nil else { return false }
        NSApp.activate(ignoringOtherApps:true)
        window.makeKeyAndOrderFront(nil)
        testWindow = window
        // This runs only inside this application's own foreground window.
        // Keep Return, Space and Escape from acting on controls during this test.
        testResults = []
        lastButton = "未收到遥控器按键报告"
        localGuard = NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.keyUp]) { [weak self,weak window] e in
            guard let window, window.isKeyWindow, [36,49,53,76].contains(e.keyCode) else { return e }
            if e.keyCode != 53 && self?.lastButton == "未收到遥控器按键报告" {
                self?.lastButton = "窗口收到确认键，未确认来源"
            }
            return nil
        }
        focusObserver = NotificationCenter.default.addObserver(forName:NSWindow.didResignKeyNotification,
            object:window,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancelForegroundTest() }
            }
        guard frontTest else { clearLocalGuard(); return false }
        return true
    }
    private func stopCenter(keepBack:Bool = false) {
        hideWeChatPreview()
        cancelHome()
        homeBlockedUntil = 0
        screenshot.cancel()
        bottomPress=nil
        pointerPress=nil
        temporarilyHidden=nil
        soundPress=nil
        overview.close()
        overviewWhiteDown=nil
        overviewBackDown=nil
        overviewSourceDown=nil
        hiddenReturnBackDown=nil
        pairingTask?.cancel()
        pairingTask=nil
        stopRing()
        stopSkyVoice()
        releases.disarmTap()
        guard centerEnabled || checkingCenter || backMinimizeEnabled else { return }
        cancelBack()
        let preserveBack = keepBack && backMinimizeEnabled && !dailyActive && center.active
        if dailyActive {
            releases.cancel()
            firstTapBlock = nil
            reset()
            enabled = false
            dailyRemote = nil
            weChatDirect = false
            weChatWhite = false
            pointerMode = false
            lastPresentation = nil
            bluetooth.setSending(false)
            browser.stop()
            indicator.hide()
        }
        backMinimizeEnabled = preserveBack
        clearLocalGuard()
        if !preserveBack { center.stop() }
        bluetooth.setCenterCheck(false)
        if shortcutsOnly { reset() }
        shortcutsOnly = false
        checkingCenter = false
        centerEnabled = false
        whiteFolder = nil
    }
    // Exercise real app switching without arming any dictation, recording
    // or confirmation path. Live shortcuts still require an exclusive handle.
    func startShortcutsOnly() {
        guard !centerEnabled, !backMinimizeEnabled, !enabled, !testing, !checkingCenter, mode != .codexTrial,
              trusted, AXIsProcessTrusted(), bluetooth.canSwitchApp, task == nil, releases.count == 0 else { return }
        if let error = center.start(testing:false) { status(error); return }
        releases.cancel()
        shortcutsOnly = true
        centerEnabled = true
        showNetflixState()
        status("仅切换应用 · 已独占遥控器，听写与发送已锁定")
    }
    func whiteRecording(_ folder:URL) {
        guard !centerEnabled, !testing, mode != .codexTrial, intendedPID == nil, releases.count == 0 else { return }
        if let error = center.start(testing:false) {
            status(error + " 可切换录音模式长按黑键。")
            return
        }
        guard bluetooth.enableWhiteRecording(folder) else {
            if !backMinimizeEnabled { center.stop() }
            status("请等语音服务就绪、遥控器空闲后再试")
            return
        }
        releases.cancel()
        reset()
        whiteFolder = folder
        centerEnabled = true
        status("白键按满 2 秒开始，长按静音键 2 秒保存")
    }
    func toggleCenter() {
        guard !dailyActive else { return }
        if centerEnabled {
            let wasTest = checkingCenter
            let wasShortcuts = shortcutsOnly
            stopCenter(keepBack:true)
            if wasTest || gestureRoute == .skydive { reset() }
            status(wasTest ? "测试结束 · \(lastButton) · 未发送" :
                    wasShortcuts ? "已停用快捷键，已释放遥控器" : "白色中键已停用")
            return
        }
        guard mode != .codexTrial, !enabled || (trusted && AXIsProcessTrusted()), !testing, intendedPID == nil, releases.count == 0 else { return }
        if !enabled && backMinimizeEnabled { setBackMinimize(false) }
        if !enabled && !beginForegroundTest() { status("请先将遥控器窗口切到前台，再点测试。");return }
        if let error = center.start(testing:!enabled) { clearLocalGuard();status(error);return }
        centerEnabled = true
        checkingCenter = !enabled
        bluetooth.setCenterCheck(checkingCenter)
        status(checkingCenter ? "前台测试中 · 短按测按键，长按测收音，不发送" : "白色中键 · 短按发送纯语音草稿，按满 3 秒启动 Skydive",temporary:!checkingCenter)
    }
    private func showRelayPrompt() {
        skyWait = nil
        if skyRelayDetected, !skyRelayAllowed, !remembersSkyRelay, !skySilenceTest {
            skyRelayOfferedAt = uptime()
            netflixStatus = relayPrompt
            status(netflixStatus,duration:12)
        } else {
            skyNotice(relayPrompt)
        }
    }
    private func skyNotice(_ message:String,temporary:Bool = true, waiting:SkyWait? = nil) {
        skyWait = waiting
        netflixStatus = message
        status(message,temporary:temporary)
    }
    // A system capture service can act for more than one client. Never infer
    // user consent from a service ID or from an active microphone icon.
    private func trackSkyReader(_ state:SkyInputState) {
        switch state {
        case .systemCapture(let pid):
            if skyRelayPID != pid {
                if skyRelayPID != nil { mayReuseSkyRelay = false }
                skyRelayAllowed = false
                skyRelayPID = pid
                skyRelayOfferedAt = nil
            }
            // Restoring the choice never opens the mic. An actual hold,
            // an active mic on this panel and a fresh packet lease are still required.
            if mayReuseSkyRelay, !skyRelayAllowed, hasSkyGrant, skyVoice, !skyConnecting, enabled,
               let sky=skyApp, sky.processIdentifier==skyPID, !sky.isHidden,
               AXIsProcessTrusted(), skyPanel?.present()==true {
                skyRelayAllowed = true
                mayReuseSkyRelay = false
            }
        case .otherReader, .otherInput, .unavailable:
            mayReuseSkyRelay = false
            skyRelayAllowed = false
            skyRelayPID = nil
            skyRelayOfferedAt = nil
        case .ready, .listening:
            skyRelayOfferedAt = nil
        }
    }
    // Only an explicit user choice for this connected remote can persist.
    // Setting it while idle does not grant access to the current reader,
    // publish a microphone or change the foreground chat preference.
    private func saveSkyChoice(_ remote:UUID) -> Bool {
        guard dailyRemote == remote, bluetooth.launch.dailyRemote == remote,
              bluetooth.idleSince(0,remote:remote) else { return false }
        bluetooth.launch.rememberSkyRelay(remote)
        remembersSkyRelay = bluetooth.launch.skyRelayRemote == remote
        return remembersSkyRelay
    }
    func rememberSkyForNextEntry(_ expected:UUID) {
        guard !skyVoice, !checkTapsOnly, !skySilenceTest, !ringOnly, idleForDaily,
              enabled, trusted, AXIsProcessTrusted(), !remembersSkyRelay else { return }
        guard saveSkyChoice(expected) else {
            status("未记住 · 请确认原遥控器已连接并空闲")
            return
        }
        status("已记住此遥控器 · 按 Netflix 才进入 Skydive 语音")
    }
    func allowSkyRelay(remember:Bool = false) {
        guard !skyHeld, bluetooth.canSwitchApp, skyVoice, !skyConnecting, dailyActive, enabled, !checkTapsOnly,
              !skySilenceTest, (!skyRelayAllowed || (remember && !remembersSkyRelay)),
              let expected=skyRelayPID,
              let pid=skyPID, let sky=skyApp, sky.processIdentifier==pid,
              AXIsProcessTrusted(), !sky.isHidden, skyPanel?.present()==true, let output=skyOutput else { return }
        let current=output.state(pid:pid)
        trackSkyReader(current)
        guard current == .systemCapture(expected) || (!remember && current == .ready) else {
            skyNotice("收音状态已变化 · 请重新核对")
            return
        }
        if remember {
            guard skyPanel?.micAction == .alreadyOn else {
                skyNotice("未记住 · 请等 Skydive 正在听，再长按 Netflix 2 秒")
                return
            }
            guard let remote=dailyRemote, saveSkyChoice(remote) else {
                skyNotice("未记住 · 请确认原遥控器已连接并空闲")
                return
            }
        }
        mayReuseSkyRelay = false
        skyRelayAllowed = true
        skyRelayOfferedAt = nil
        skyLastUsed = uptime()
        skyNotice(remember && remembersSkyRelay ? "已记住此遥控器 · 长按黑键，看到「正在听」再说" :
                  "仅本次允许 · 请长按黑键，等接通后说话")
    }
    func forgetSkyRelay() {
        guard remembersSkyRelay else { return }
        mayReuseSkyRelay = false
        bluetooth.launch.rememberSkyRelay(nil)
        remembersSkyRelay = false
        if skyVoice {
            stopSkyVoice()
            if netflixStatus.contains("检查系统声音输入") { return }
        }
        skyNotice("已取消记住 · 下次系统代收需重新确认")
    }
    func stopSkyVoice() {
        guard skyVoice else { return }
        indicator.hide()
        skyEmptyAtPress = nil
        skySpoken = nil
        skyWhiteDown = nil
        task?.cancel()
        task = nil
        skyStream?.revoke()
        skyHold?.cancel()
        skyHold = nil
        skyWatch?.cancel()
        skyWatch = nil
        _ = bluetooth.routeSky(nil)
        let closed = skyOutput?.stop() ?? true
        skyOutput = nil
        skyReadyAt = nil
        skyStream = nil
        skyPanel = nil
        skyHeld = false
        skyLastFlow = false
        skyWait = nil
        notifyWhenListening = false
        skyPID = nil
        mayReuseSkyRelay = false
        skyRelayAllowed = false
        skyRelayPID = nil
        skyRelayOfferedAt = nil
        skyVoice = false
        releases.cancel()
        if !closed { skyNotice("已断开声音 · 请检查系统声音输入是否恢复") }
    }
    private func stopIfSkyPaused(_ pid:pid_t) -> Bool {
        guard ChatDelivery.SkyPanel.needsContinue(pid:pid) else { return false }
        stopSkyVoice()
        skyNotice("Skydive 已暂停 · 核对原任务，确定要继续才点 Continue，再按 Netflix")
        return true
    }
    private func enterSkyVoice(_ sky:NSRunningApplication) {
        guard #available(macOS 14.2,*) else { status("系统版本不支持临时麦克风");return }
        let pid = sky.processIdentifier
        let stream = SkyStream(silent:skySilenceTest)
        guard bluetooth.routeSky(stream) else { status("请等收音结束再按 Netflix");return }
        skyPluginIssue = nil
        skyStream = stream
        skyPID = pid
        mayReuseSkyRelay = hasSkyGrant
        skyVoice = true
        skyLastUsed = uptime()
        skyNotice("正在准备 Skydive 麦克风")
        if sky.isHidden { sky.unhide() }
        _ = sky.activate(options:[])
        // Bind one existing launcher. While it is visible, the black key is
        // independent of the foreground app controlled by Skydive.
        skyWatch = Task { [weak self] in
            guard let self, self.skyStream === stream, !Task.isCancelled else { return }
            // A Mac without another input can remain at Starting voice
            // until a device appears. Only a verified compact launcher can
            // bootstrap without an editor. No hold is valid until skyReadyAt.
            let began=uptime()
            var notified=false, ambiguous=false, processing=false
            var startupDeadline=began+20
            while uptime() < startupDeadline {
                guard !Task.isCancelled, self.skyStream === stream else { return }
                if sky.isTerminated || !self.dailyActive || !self.enabled ||
                    self.skyApp?.processIdentifier != pid || (sky.isHidden && uptime()-began>1) { break }
                if self.stopIfSkyPaused(pid) { return }
                let panel:ChatDelivery.SkyPanel?
                do { panel = try ChatDelivery.SkyPanel(pid:pid) }
                catch DictationError.ambiguousEditor { ambiguous = true; break }
                catch DictationError.permission { break }
                catch { panel=nil }
                if let panel, self.skyOutput != nil, panel.present() {
                    self.skyPanel=panel
                    break
                }
                let badge = panel == nil ? ChatDelivery.SkyPanel.compactState(pid:pid) : nil
                if badge == .working {
                    // Processing a prior instruction is not a missing launcher.
                    // Defer publishing a new input until normal startup resumes.
                    startupDeadline = min(began+120,uptime()+20)
                    if !processing {
                        processing=true
                        notified=true
                        self.skyNotice("Skydive 正在处理上一句 · 将自动接入，短按 Netflix 可取消",temporary:false)
                    }
                } else if processing {
                    processing=false
                    self.skyNotice("正在等待 Skydive 接通麦克风 · 无需再按 Netflix",temporary:false)
                }
                if self.skyOutput == nil, !sky.isHidden,
                   panel?.present()==true || badge == .starting {
                    let renderer=SkyRenderer(stream:stream)
                    do { try await renderer.start() } catch {
                        guard !Task.isCancelled, self.skyStream === stream else { return }
                        self.stopSkyVoice()
                        let failure = error as? SkyAudioDevice.Failure
                        let message = failure?.message ?? "飞咕麦克风创建失败 · 未传送声音"
                        if failure == .unavailable { self.skyPluginIssue = message }
                        self.skyNotice(message)
                        return
                    }
                    guard !Task.isCancelled, self.skyStream === stream else { _ = renderer.stop();return }
                    self.skyOutput=renderer
                    // Start the keepalive immediately, but do not bind a
                    // reader or enable transfer until a fresh panel check.
                    _ = renderer.state(pid:pid)
                    if panel == nil {
                        self.skyNotice("已接入静音麦克风 · 等待 Skydive 显示 Listening",temporary:false)
                        notified=true
                    }
                    continue
                }
                if let output=self.skyOutput {
                    let state=output.state(pid:pid)
                    if state == .otherReader || state == .unavailable {
                        self.stopSkyVoice()
                        self.skyNotice(state == .otherReader ? "其他应用占用飞咕麦克风 · 已断开" : "输入设备已变化 · 已断开")
                        return
                    }
                }
                if !notified && uptime()-began>=0.8 {
                    notified=true
                    self.skyNotice("等待 Skydive 浮窗就绪 · 按 Netflix 可取消",temporary:false)
                }
                do { try await Task.sleep(nanoseconds:notified ? 250_000_000 : 75_000_000) } catch { return }
            }
            guard self.skyStream === stream, !Task.isCancelled else { return }
            guard let renderer=self.skyOutput, self.skyPanel?.present()==true, !sky.isTerminated, !sky.isHidden,
                  self.dailyActive, self.enabled, self.skyApp?.processIdentifier == pid else {
                let prepared=self.skyOutput != nil
                self.stopSkyVoice()
                if !AXIsProcessTrusted() { self.skyNotice("请先授权飞咕辅助功能，再按 Netflix") }
                else if ambiguous { self.skyNotice("Skydive 指令框不唯一 · 只保留一个浮窗后重试") }
                else if processing { self.skyNotice("Skydive 仍在处理 · 等待已结束，完成后短按 Netflix 接入") }
                else if prepared { self.skyNotice("Skydive 语音未就绪 · 已撤下静音输入，请展开浮窗检查连接") }
                else { self.skyNotice("Skydive 浮窗尚未就绪 · 请展开语音浮窗后再按 Netflix") }
                return
            }
            for _ in 0..<20 {
                do { try await Task.sleep(nanoseconds:100_000_000) } catch { return }
                guard self.skyStream === stream else { return }
                let state=renderer.state(pid:pid)
                if state == .otherReader || state == .otherInput || state == .unavailable {
                    self.mayReuseSkyRelay=false
                }
                if state == .listening || state == .ready { break }
                if case .systemCapture = state { break }
            }
            guard !Task.isCancelled, self.skyStream === stream else { return }
            guard self.skyPanel?.present()==true, !sky.isHidden, !sky.isTerminated,
                  self.dailyActive, self.enabled, self.skyApp?.processIdentifier == pid else {
                self.stopSkyVoice()
                self.skyNotice("Skydive 语音状态已变化 · 已断开")
                return
            }
            self.skyReadyAt=uptime()
            if !self.skyHeld {
                let state=renderer.state(pid:pid)
                self.trackSkyReader(state)
                switch state {
                case .systemCapture:
                    if stream.silent { self.skyNotice("系统代收 · 长按黑键，仅静音检查") }
                    else { self.showRelayPrompt() }
                case .ready,.listening:
                    self.skyNotice(stream.silent ? "Skydive 静音检查 · 长按黑键，不用说话" : "Skydive · 长按黑键自动开麦，看到「正在听」再说")
                case .otherReader: self.skyNotice("其他应用占用飞咕麦克风 · 已静音")
                case .otherInput: self.skyNotice("请在 Skydive 选择「飞咕 · 遥控器麦克风」")
                case .unavailable:
                    self.stopSkyVoice()
                    self.skyNotice("无法核实临时麦克风 · 未传送声音")
                    return
                }
            }
            var missingSince:Double?
            var betweenTurns:ChatDelivery.SkyPanel.Presence?
            while !Task.isCancelled && self.skyStream === stream {
                do { try await Task.sleep(nanoseconds:500_000_000) } catch { return }
                let state=renderer.state(pid:pid)
                let presence = self.skyHeld ? .missing : self.skyPanel?.presence() ?? .missing
                if !self.skyHeld {
                    let previous=self.skyRelayPID, allowed=self.skyRelayAllowed
                    self.trackSkyReader(state)
                    if case .systemCapture = state, !stream.silent, presence == .available,
                       previous != self.skyRelayPID || allowed != self.skyRelayAllowed ||
                       (!self.skyRelayAllowed && !self.remembersSkyRelay && self.skyRelayOfferedAt == nil) {
                        self.showRelayPrompt()
                    }
                }
                if state == .unavailable {
                    self.stopSkyVoice()
                    self.skyNotice("麦克风连接或默认输入已变化 · 已结束传声")
                    return
                }
                guard !sky.isTerminated, !sky.isHidden, AXIsProcessTrusted(),
                      self.skyHeld || uptime()-self.skyLastUsed < 120 else {
                    self.stopSkyVoice()
                    self.skyNotice("已退出 Skydive 语音 · 按 Netflix 重新进入")
                    return
                }
                // The native launcher can be recreated between turns. Never
                // transfer an active hold to a replacement window.
                if self.skySpoken?.expired == true { self.skySpoken = nil }
                if self.skyHeld { continue }
                if self.stopIfSkyPaused(pid) { return }
                switch presence {
                case .working, .starting:
                    missingSince = nil
                    self.skyRelayOfferedAt = nil
                    self.skySpoken = nil
                    if betweenTurns != presence {
                        betweenTurns = presence
                        self.notifyWhenListening = true
                        self.skyNotice(presence == .working ? "Skydive 正在处理 · 已保留连接，无需再按 Netflix" :
                                       "Skydive 正在重连 · 已静音，无需再按 Netflix")
                    }
                case .available:
                    missingSince = nil
                    betweenTurns = nil
                    if self.notifyWhenListening, self.skyPanel?.micAction == .alreadyOn {
                        let ready:Bool
                        switch state {
                        case .listening: ready=true
                        case .systemCapture: ready=stream.silent || self.skyRelayAllowed
                        default: ready=false
                        }
                        if ready {
                            self.notifyWhenListening = false
                            self.skyNotice(stream.silent ? "麦克风已接通 · 长按黑键，仅静音检查" :
                                           "Skydive 麦克风已接通 · 长按黑键继续说")
                        }
                    }
                case .missing:
                    self.skyRelayOfferedAt = nil
                    self.skySpoken = nil
                    if let panel = try? ChatDelivery.SkyPanel(pid:pid) {
                        self.skyPanel = panel
                        missingSince = nil
                    } else if let missingSince, uptime()-missingSince >= 2 {
                        self.stopSkyVoice()
                        self.skyNotice("Skydive 浮窗已关闭 · 显示后按 Netflix 重新进入")
                        return
                    } else if missingSince == nil { missingSince = uptime() }
                }
            }
        }
    }
    private func skyEvent(_ event:SkyStream.Event,start:Double,stream:SkyStream) {
        guard skyVoice, skyStream === stream else { return }
        skyLastUsed = uptime()
        skyHold?.cancel()
        skyHold = nil
        switch event {
        case .began:
            skyWait = nil
            notifyWhenListening = false
            guidePress = .black
            releases.disarmTap()
            skyWhiteDown = nil
            skySpoken = nil
            skyEmptyAtPress = stream.silent || checkTapsOnly ? nil : skyPanel?.emptyInput()
            skyHeld = false
            skyLastFlow = false
        case .ended:
            if skyLastFlow, stream.renderedAudio(for:start), !checkTapsOnly, let origin = skyEmptyAtPress,
               let spoken = skyPanel?.spokenText(from:origin) {
                skySpoken = spoken
                skyNotice("Skydive 留有本次语音文字 · 核对后短按白键确认")
            } else if skyLastFlow {
                skyNotice(stream.silent ? "麦克风连接检查通过 · 全程静音" : "已松开 · 再长按黑键继续说")
            } else if skyReadyAt == nil { skyNotice("等待 Skydive 浮窗就绪 · 无需重复按键，按 Netflix 可取消") }
            else if !skyHeld { skyNotice("Skydive 模式 · 请长按黑键") }
            else if let waiting = skyWait {
                notifyWhenListening = true
                switch waiting {
                case .reader: skyNotice("未传声 · 麦克风尚未接通，接通后会提示")
                case .processing: skyNotice("未传声 · Skydive 仍在处理，已保留连接")
                case .panel: skyNotice("未传声 · 等浮窗恢复后再长按黑键")
                case .interrupted: skyNotice("已松开 · 传声中断，麦克风恢复后再长按黑键")
                }
            }
            skyEmptyAtPress = nil
            skyHeld = false
        case .held:
            skyHeld = true
            guard let ready=skyReadyAt, start >= ready, let pid = skyPID, let output = skyOutput else {
                stream.end()
                skyNotice("等待 Skydive 接入 · 请松手，就绪后再按")
                return
            }
            if stopIfSkyPaused(pid) { return }
            if skyPanel?.presence() == .missing || skyPanel == nil,
               let panel = try? ChatDelivery.SkyPanel(pid:pid) {
                skyRelayOfferedAt = nil
                skyPanel = panel
            }
            guard let panel = skyPanel, panel.presence() != .missing else {
                skyNotice("Skydive 正在切换浮窗 · 松开后再长按黑键");return
            }
            skyHold = Task { [weak self] in
                guard let self, self.skyStream === stream, stream.matches(start), !Task.isCancelled else { return }
                var requested = false
                var firstConnection = true
                var waitingForUnmute = false
                var rejoinDeadline:Double?
                var nextMicCheck = 0.0
                // After the short interaction window, only observe an
                // already-open mic. Never click a late control or rebind a hold.
                let controlsDeadline = uptime() + 1.2
                var waitingForPanel = false
                var waitingForTurn = false
                while !Task.isCancelled, self.skyStream === stream, stream.matches(start) {
                    let presence=panel.presence()
                    guard let sky = self.skyApp, sky.processIdentifier == pid, !sky.isHidden,
                          AXIsProcessTrusted(), presence != .missing, self.dailyActive, self.enabled else {
                        stream.end()
                        self.skyLastFlow = false
                        self.skyNotice("Skydive 浮窗已改变 · 已静音")
                        return
                    }
                    let actual = output.state(pid:pid)
                    self.trackSkyReader(actual)
                    // Only a NEW hold may wait across Working. A turn that
                    // was already flowing must end. Never reopen a control.
                    if presence == .working || presence == .starting {
                        stream.pause(start)
                        guard firstConnection, uptime()-start < 8, actual != .otherReader,
                              actual != .otherInput, actual != .unavailable else {
                            stream.end()
                            self.skyLastFlow = false
                            self.skyNotice("Skydive 状态已变化 · 已静音，松开后再按")
                            return
                        }
                        if !waitingForTurn {
                            waitingForTurn = true
                            self.skyNotice("Skydive 正在处理或重连 · 等「正在听」再说",temporary:false,waiting:.processing)
                        }
                        do { try await Task.sleep(nanoseconds:80_000_000) } catch { return }
                        continue
                    }
                    if waitingForTurn && firstConnection {
                        guard uptime()-start < 8, panel.micAction == .alreadyOn else {
                            stream.end()
                            self.skyNotice("Skydive 尚未恢复收音 · 松开后再长按黑键")
                            return
                        }
                        if actual == .ready && self.skyWait != .reader {
                            self.skyNotice("等待 Skydive 读取麦克风 · 暂未传声",temporary:false,waiting:.reader)
                        }
                    }
                    var input=actual
                    var relay:pid_t?
                    if case .systemCapture(let reader) = actual {
                        guard stream.silent || self.skyRelayAllowed else {
                            stream.end()
                            self.skyLastFlow=false
                            self.showRelayPrompt()
                            return
                        }
                        // Unlike a direct reader, replayd does not tell us the
                        // client. Require positive feedback on this exact panel
                        // on *every* lease renewal, even after the user opts in.
                        if panel.micAction == .alreadyOn {
                            input = .listening
                            relay = reader
                        } else if self.skyLastFlow {
                            stream.end()
                            self.skyLastFlow=false
                            self.skyNotice("Skydive 未确认开麦 · 已静音")
                            return
                        } else {
                            input = .ready
                        }
                    }
                    // Skydive can briefly release its reader between turns.
                    // Never buffer across that gap, toggle the mic or send text.
                    if input == .ready && self.skyLastFlow {
                        stream.pause(start)
                        self.skyLastFlow = false
                        rejoinDeadline = uptime()+1.5
                        self.skyNotice("Skydive 暂停收音 · 等待重新接入",temporary:false,waiting:.interrupted)
                    }
                    if let deadline = rejoinDeadline, input == .ready || input == .listening {
                        guard uptime() < deadline, panel.micAction == .alreadyOn else {
                            stream.end()
                            self.skyNotice("Skydive 传声中断 · 松开后再长按黑键")
                            return
                        }
                        if input == .ready {
                            do { try await Task.sleep(nanoseconds:80_000_000) } catch { return }
                            continue
                        }
                        rejoinDeadline = nil
                    }
                    // Audio ownership is verified on every renewal. Limit AX
                    // traversal once streaming to avoid starving the audio lease.
                    var action:AXRead.MicAction?
                    if input == .listening && (!self.skyLastFlow || uptime() >= nextMicCheck) {
                        action = relay == nil ? panel.micAction : .alreadyOn
                        nextMicCheck = uptime()+0.2
                        if waitingForUnmute && action == .alreadyOn { waitingForUnmute = false }
                    }
                    let passiveWait = firstConnection && (waitingForTurn || (waitingForPanel && !requested && uptime() >= controlsDeadline))
                    let blocked = waitingForUnmute || action == .unmute || (passiveWait && action != .alreadyOn)
                    if self.skyLastFlow && blocked {
                        stream.end()
                        self.skyLastFlow = false
                        self.skyNotice("Skydive 已静音 · 已断开声音")
                        return
                    }
                    switch input {
                    case .listening where !blocked:
                        if firstConnection {
                            firstConnection = false
                            if let origin = self.skyEmptyAtPress, !AXRead.same(panel.emptyInput(),origin) {
                                self.skyEmptyAtPress = nil
                            }
                        }
                        guard stream.allow(start,relay:relay) else { return }
                        if !self.skyLastFlow {
                            self.skyLastFlow = true
                            let live = relay == nil ? "Skydive 正在听 · 请说话" : "Skydive 正在听 · 系统代收，松手停止"
                            let muted = relay == nil ? "Skydive 已接入 · 仅传静音" : "已识别系统代收和 Skydive 开麦 · 全程静音"
                            self.skyNotice(stream.silent ? muted : live,temporary:false)
                        }
                    case .ready where !waitingForTurn && !requested && !self.skyLastFlow && uptime() < controlsDeadline,
                         .listening where !waitingForTurn && !requested && uptime() < controlsDeadline:
                        // A reader can attach between sampling HAL and the final
                        // check before a click. Never click in response to that race.
                        var readerArrived=false
                        let result = panel.requestMic(unmuteOnly:input == .listening) {
                            guard stream.matches(start), !Task.isCancelled, uptime() < controlsDeadline else { return false }
                            let current=output.state(pid:pid)
                            if actual == .ready {
                                switch current {
                                case .listening, .systemCapture: readerArrived=true
                                default: break
                                }
                            }
                            return current == actual && uptime() < controlsDeadline
                        }
                        guard stream.matches(start), !Task.isCancelled else { return }
                        switch result {
                        case .opened, .unmuting:
                            requested = true
                            waitingForUnmute = result == .unmuting
                            self.skyNotice("等待 Skydive 接入 · 暂未传声",temporary:false,waiting:.reader)
                        case .alreadyOn:
                            requested = true
                            self.skyNotice("等待 Skydive 读取麦克风 · 暂未传声",temporary:false,waiting:.reader)
                        case .waiting, .unknownButton:
                            if !waitingForPanel {
                                waitingForPanel = true
                                self.skyNotice("等待 Skydive 恢复收音 · 暂未传声",temporary:false,waiting:.panel)
                            }
                        case .draft:
                            self.skyNotice("Skydive 指令框有文字或无法确认空框 · 未开麦")
                            return
                        case .interrupted where readerArrived && firstConnection:
                            // Next iteration must verify the original panel, mic
                            // state, reader and consent again. Only observe now.
                            waitingForTurn=true
                            self.skyNotice("正在核对 Skydive 麦克风 · 暂未传声",temporary:false,waiting:.reader)
                        case .interrupted:
                            self.skyNotice("Skydive 浮窗或按键已变化 · 未开麦")
                            return
                        case .failed:
                            self.skyNotice("Skydive 未确认开麦 · 请查看麦克风状态")
                            return
                        }
                    case .ready where !self.skyLastFlow && uptime()-start < 8,
                         .listening where blocked && uptime()-start < 8:
                        break
                    case let reason:
                        stream.end()
                        self.skyLastFlow = false
                        switch reason {
                        case .otherInput: self.skyNotice("Skydive 未选中飞咕麦克风 · 未传声")
                        case .listening: self.skyNotice("未确认 Skydive 已取消静音 · 未传声")
                        case .ready where waitingForPanel && !requested:
                            self.skyNotice("Skydive 还没准备好 · 等浮窗就绪后再长按黑键")
                        case .ready:
                            self.notifyWhenListening = true
                            self.skyNotice("Skydive 未接入 · 请检查是否使用「飞咕 · 遥控器麦克风」")
                        case .otherReader: self.skyNotice("其他应用正在读取飞咕麦克风 · 已静音")
                        default: self.skyNotice("Skydive 未在收音 · 已断开声音")
                        }
                        return
                    }
                    do { try await Task.sleep(nanoseconds:80_000_000) } catch { return }
                }
            }
        }
    }
    private func prepareSky(allowDraft:Bool = false, shortcut:Bool = false) async throws -> ChatDelivery {
        guard let sky = skyApp else { throw DictationError.skyUnavailable }
        let pid = sky.processIdentifier
        let initial = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let helper = ProcessInfo.processInfo.processIdentifier
        intendedPID = pid
        if !ChatDelivery.skyFocused(pid) {
            if sky.isHidden { sky.unhide() }
            _ = sky.activate(options:[])
        }
        try Task.checkCancellation()
        // Activation is asynchronous. A running but hidden launcher may not
        // expose its window until several run-loop passes after unhide.
        var candidate: ChatDelivery.SkyFocus?
        for attempt in 0...(shortcut ? 12 : 0) {
            try Task.checkCancellation()
            let current = NSWorkspace.shared.frontmostApplication?.processIdentifier
            guard !sky.isTerminated, current == initial || current == pid else { throw DictationError.unsafeTarget }
            do {
                candidate = try ChatDelivery.focusSky(pid,allowDraft:allowDraft)
                break
            } catch DictationError.skyUnavailable where shortcut && attempt < 12 {
                try await Task.sleep(nanoseconds:60_000_000)
            }
        }
        guard let focus = candidate else { throw DictationError.skyUnavailable }
        defer { focusingFromHelper = false }
        for attempt in 0..<22 {
            try Task.checkCancellation()
            let current = NSWorkspace.shared.frontmostApplication?.processIdentifier
            guard !sky.isTerminated, current == initial || current == pid ||
                  (focusingFromHelper && current == helper) else { throw DictationError.unsafeTarget }
            if focus.isFocused() {
                let editor = try ChatDelivery(expected:pid,skyPanel:true,allowDraft:allowDraft,atCaret:dailyActive && !checkTapsOnly && !shortcut)
                guard focus.matches(editor) else { throw DictationError.draft }
                return editor
            }
            // Some floating panels reject focus from a background app. Bring
            // only this helper forward before the single guarded focus click.
            if attempt == 3, current != helper, current != pid {
                focusingFromHelper = true
                NSApp.activate(ignoringOtherApps:true)
            }
            if shortcut && attempt == 5 {
                try focus.retryFocus()
            }
            if attempt == (shortcut ? 9 : 5) { try focus.requestInsertionPoint() }
            try await Task.sleep(nanoseconds:50_000_000)
        }
        throw DictationError.skyNotReady
    }
    private func press(_ route:BlackKeyGesture.Route,startedAt:Double? = nil) {
        guard enabled, !testing, !skyVoice, !skySilenceTest, !ringOnly else { return }
        reset()
        guard let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier else {
            cancel("未找到前台应用");return
        }
        if mode == .codexTrial && (route != .current || bundle != ChatTarget.codexBundle) {
            cancel("仅测 Codex · 当前应用不接收输入");return
        }
        // A floating Skydive editor can own AX focus while the browser
        // underneath is still the foreground app. Don't type into that page.
        if route == .current, dailyActive, !checkTapsOnly,
           bundle == ChatTarget.skyBundle || skyApp.map({ !$0.isHidden && ChatDelivery.skyFocused($0.processIdentifier) }) == true {
            cancel(skyPluginIssue ?? "Skydive 语音未开启 · 按一次 Netflix，再长按黑键")
            return
        }
        gestureRoute = route
        if route == .current, bundle == ChatTarget.weChatBundle {
            intendedPID = app.processIdentifier
            weChatOrigin = WeChatWindow(pid:app.processIdentifier,direct:weChatDirect && dailyActive)
            localChatOnly = true
            let hint=weChatWhite && !pointerMode ? "正在听 · 松开只填微信草稿" : "正在听 · 松开填入微信，手动发送"
            status(weChatDirect ? hint : "按住黑键说话 · 松开预览，点击后才填入微信",temporary:false)
            return
        }
        if route == .current, let startedAt, mode != .normal, !checkingCenter,
           releases.armTap(at:startedAt,key:mode == .codexTrial ? .rehearsal : .black) {
            blackDown = startedAt
        }
        let pid = app.processIdentifier
        intendedPID = pid
        status(route == .skydive ? "已按满 3 秒 · 正在启动 Skydive" : "已按下 · 按住说话",temporary:false)
        // Snapshot a normal destination without focusing it. A short press must
        // not open a panel, write a draft, or consume a previous utterance.
        if ChatTarget.useSkydive(bundle:bundle,route:route) { return }
        browser.prepare(active:true)
        do {
            if dailyActive && !checkTapsOnly {
                destination = try releases.queuedEditor(for:pid) ?? ChatDelivery(expected:pid,allowDraft:true,atCaret:true)
            } else {
                destination = try releases.continuation(for:pid) ?? ChatDelivery(expected:pid,allowDraft:true)
            }
        } catch {
            preflightError = error
            if (error as? DictationError) == .noEditor && bundle == ChatTarget.codexBundle {
                codexLookup = ChatDelivery.CodexLookup(pid)
            }
        }
    }
    private func hold(_ route:BlackKeyGesture.Route) {
        guard enabled, !testing, gestureRoute == route, let origin = intendedPID else { return }
        firstTapBlock = nil
        releases.disarmTap()
        blackDown = nil
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == origin else {
            cancel("前台应用已改变，已取消");return
        }
        if localChatOnly {
            guard releases.count == 0 else { cancel("听写处理中，请稍后再试");return }
            releases.cancel()
            return
        }
        if let codexLookup {
            do {
                destination = try codexLookup.resolve(atCaret:dailyActive && !checkTapsOnly)
                preflightError = nil
            } catch { report(error);return }
        }
        if let preflightError {
            if route == .current, dailyActive, releases.count == 0,
               NSWorkspace.shared.frontmostApplication?.bundleIdentifier == ChatTarget.weComBundle,
               let failure=preflightError as? DictationError,
               [.noEditor,.chatIdentity,.unreadableEditor].contains(failure) {
                releases.cancel()
                localChatOnly = true
                status("未确认微信输入框 · 松开只在飞咕保留文字",temporary:false)
                return
            }
            report(preflightError); return
        }
        if let destination {
            guard route == .current, destination.stillFront() else { cancel("对话窗口已变化，已取消");return }
            bind(destination)
            return
        }
        preparingSky = true
        status(route == .skydive ? "白色中键 · 正在定位 Skydive" : "正在收音 · 正在定位 Skydive",temporary:false)
        let current = generation
        task = Task { [weak self] in
            guard let self, current == self.generation, !Task.isCancelled else { return }
            do {
                let dest = try await self.prepareSky(allowDraft:true)
                guard current == self.generation, !Task.isCancelled else { return }
                self.preparingSky = false
                if self.focusOnly {
                    self.cancel("已聚焦 Skydive · 未收到有效语音，未发送")
                    return
                }
                self.bind(dest)
            } catch {
                if current == self.generation { self.report(error) }
            }
        }
    }
    private func bind(_ dest:ChatDelivery) {
        destination = dest
        let draft = dest.target.isMessenger || dest.recoveredWebBlank || mode != .normal || (dest.target == .codex && !sendToCodex) || (dest.target == .skydive && !sendToSky)
        let action = dest.hasDraft ? (dest.followsCaret ? "按光标位置填入" : "松开追加到") : draft ? "松开只填入" : "松开发送给"
        status("正在收音 · \(action)\(dest.displayName)",temporary:false)
        check = Timer.scheduledTimer(withTimeInterval:0.35,repeats:true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let target = self.destination, !target.stillFront() else { return }
                self.cancel("对话窗口已变化，已取消")
            }
        }
    }
    private func finishFocusOnly() {
        guard enabled, !testing, gestureRoute == .skydive else { return }
        if preparingSky { focusOnly = true; return }
        cancel(destination?.stillFront() == true ? "已聚焦 Skydive · 未收到有效语音，未发送" : "中键无有效语音，未发送")
    }
    private func confirmBlackTap() {
        if localChatOnly {
            cancel(weChatWhite ? "黑键只听写 · 请长按说话，松开后核对草稿" : "普通微信请长按黑键听写，填入后手动发送")
            return
        }
        if destination?.target.isMessenger == true {
            cancel("黑键只听写 · 核对微信对话和正文后短按白键")
            return
        }
        guard mode != .normal else { cancel("黑键短按未发送 · 需要确认发送请选「短按确认」");return }
        if dailyActive, gestureRoute == .current, releases.tapIssue == .generating {
            reset()
            reportUnavailableButton()
            return
        }
        guard let down = blackDown, gestureRoute == .current, releases.count == 0,
              !checkingCenter, preflightError == nil, task == nil else {
            if releases.tapIssue == .busy { noteBlock("听写尚未完成") }
            cancel(tapFailure(DictationError.draft));return
        }
        let current = generation
        // A second START, switch, disconnect or hold cancels this pending
        // confirmation. Never borrow a draft written after the press.
        task = Task { [weak self] in
            do { try await Task.sleep(nanoseconds:300_000_000) } catch { return }
            guard let self, current == self.generation, self.enabled, !self.testing, !self.checkingCenter,
                  self.blackDown == down, !Task.isCancelled else { return }
            do {
                if self.mode == .codexTrial {
                    try self.releases.checkBlackTap(startedAt:down)
                    self.cancel("已识别黑键短按 · 草稿与发送按钮已核对，未发送")
                    return
                }
                guard self.mode == .draftOnly else { self.cancel("已取消短按");return }
                if self.checkTapsOnly {
                    try self.releases.checkTap(startedAt:down,key:.black)
                    self.firstTapBlock = nil
                    self.cancel("黑键核对通过 · 测试模式未发送")
                    return
                }
                let target = try await self.releases.submitTap(startedAt:down,key:.black)
                guard current == self.generation else { return }
                self.firstTapBlock = nil
                self.cancel("黑键已确认 · \(target.rawValue) 输入框已清空")
            } catch {
                guard current == self.generation, !Task.isCancelled else { return }
                switch error as? DictationError {
                case .noManualSendButton: self.reset(); self.reportUnavailableButton()
                case .unconfirmed: self.report(error)
                default: self.cancel(self.tapFailure(error))
                }
            }
        }
    }
    private func release(_ result:BlackKeyGesture.End,clip:PreviewClip?,frames:Int) {
        guard enabled, !testing, let route = gestureRoute else { return }
        if route == .skydive, result == .tap { finishFocusOnly(); return }
        switch result {
        case .tap: confirmBlackTap()
        case .cancelled: cancel("按键或收音不完整，未发送")
        case .held(let held):
            guard held == route, route != .skydive || preparingSky || destination?.target == .skydive else {
                cancel("Skydive 未就绪，未发送");return
            }
            finish(clip,frames:frames)
        }
    }
    private func finish(_ audio:PreviewClip?,frames:Int) {
        if preparingSky { cancel("Skydive 还未就绪，未发送。请等目标出现后再松开"); return }
        guard enabled else { return }
        if frames == 0 { cancel("已找到输入框，但未收到有效音频。请按住黑键说话两秒再松开");return }
        guard let audio else { cancel("收音不完整或没有语音，未发送");return }
        guard #available(macOS 26.0,*) else { cancel("本机听写需要 macOS 26 或更高版本");return }
        if localChatOnly {
            guard let pid=intendedPID,NSWorkspace.shared.frontmostApplication?.processIdentifier==pid
            else { cancel("前台应用已改变，已取消"); return }
            let current=generation
            status(weChatDirect && weChatOrigin != nil ? "正在识别 · 请保持微信光标不动" : "正在本机识别 · 不写入微信",temporary:false)
            task = Task { [weak self] in
                do {
                    let transcript = try ChatTarget.message(try await LocalSpeech.transcribe(audio))
                    guard let self, self.generation==current, !Task.isCancelled else {return}
                    // The preview and the eventual keystrokes share the same single-line text.
                    let text=self.weChatOrigin == nil ? transcript :
                        transcript.components(separatedBy:.newlines).joined(separator:" ")
                    self.keepTranscript(text,reason:"未写入微信")
                    if let origin=self.weChatOrigin,origin.current {
                        if self.weChatDirect,self.dailyActive,origin.canInsertOnRelease {
                            await self.typeWeChatDraft(text,in:origin,direct:true)
                        } else {
                            self.presentWeChat(text,in:origin)
                        }
                    } else {
                        self.cancel("未写入微信 · 可在飞咕复制听写，保留 60 秒")
                    }
                } catch {
                    guard let self, self.generation==current, !Task.isCancelled else {return}
                    self.report(error)
                }
            }
            return
        }
        guard let destination else { return }
        guard destination.stillFront() else { cancel("对话窗口已变化，已取消");return }
        reset()
        guard releases.enqueue(audio,for:destination,sendCodex:sendToCodex,sendSky:sendToSky,
                               codexTrial:mode == .codexTrial,draftOnly:mode == .draftOnly) else {
            status("有 8 段正在处理，本段未加入，请稍后重试");return
        }
        status("本机识别中 · 共 \(releases.count) 段，可继续按住说话",temporary:false)
    }
    private func report(_ error:Error) {
        switch error as? DictationError {
        case .missing: cancel("本机中文听写模型不可用，未发送")
        case .empty: cancel("没有识别出有效文字，未发送")
        case .permission: refreshPermission(); cancel("请允许飞咕使用辅助功能")
        case .unsupportedApp: cancel("请点进微信、企业微信或支持的 AI 聊天框")
        case .noWindow: cancel("无法读取前台窗口，请先关闭弹窗再试")
        case .noWebArea: cancel("浏览器还没提供网页控件，请停留 3 秒后重试")
        case .noAddress: cancel("已找到网页，但浏览器没有提供网址，未发送")
        case .noPage: cancel("当前页面不支持，请切回 ChatGPT、豆包或 Codex 对话")
        case .noEditor: cancel("未找到聊天输入框，请点一下任务或消息输入框再试")
        case .chatIdentity: cancel("未确认当前会话 · 请在微信主窗口选中聊天，再点底部输入框")
        case .ambiguousEditor: cancel("找到多个输入框，请先选中要使用的聊天框")
        case .unreadableEditor: cancel("已找到输入框，无法读取草稿内容，已停止")
        case .focusChanged: cancel("聊天框未获得焦点，已停止，请检查草稿")
        case .unsafeTarget: cancel("对话窗口或页面已变化，已停止")
        case .draft: cancel("输入内容已变化，已保留原文。试填需要空框。")
        case .caret:
            let reason = dailyActive && !checkTapsOnly ? "请单击输入位置并保持光标不动" : (releases.lastCaretIssue ?? "未确认文字末尾")
            cancel(unsavedTranscript == nil ? "未写入 · " + reason : reason + " · 听写在飞咕保留 60 秒")
        case .wrongSampleTarget: cancel("前台与所选试填目标不同，未写入")
        case .noCodexSendButton: cancel("未找到可用的 Codex 发送按钮，已保留草稿")
        case .skyUnavailable: cancel("请先显示 Skydive 输入浮窗，未写入")
        case .skyNotReady: cancel("Skydive 输入框未获得焦点，已停止")
        case .noInput: cancel("输入框仍为空，未发送。请确认当前聊天框可输入")
        case .partialInput: cancel("只读回了部分文字，未发送，请检查草稿")
        case .codexFirstMismatch: cancel("Codex 首字与读回内容不符，已停止，未发送")
        case .codexTailMismatch: cancel("Codex 首字已核对，后续文字不符，未发送")
        case .failedWrite: cancel("写入失败或文字不一致，未发送，请检查草稿")
        case .unconfirmed: cancel("未确认提交结果，请检查对话。不会自动重试")
        default: cancel("本机听写失败，未发送")
        }
    }
}

struct SendControls:View {
    @ObservedObject var sender:VoiceSender
    let ready:Bool
    let busy:Bool
    let preview:Bool

    private var modeTitle:String {
        switch sender.mode {
        case .normal: return "松开发送"
        case .draftOnly: return "短按确认"
        case .codexTrial: return "仅测 Codex"
        }
    }
    private var canToggleCenter:Bool {
        sender.mode != .codexTrial && (sender.centerEnabled || (ready && !busy && !preview && !sender.testing))
    }
    var body:some View {
        HStack(spacing:10) {
            ControlTitle("语音听写","paperplane")
            Spacer()
            if sender.trusted {
                Picker(fg("听写模式"),selection:Binding(get:{sender.mode},set:sender.setMode)) {
                    Text(fg("松开发送")).tag(VoiceSender.Mode.normal)
                    Text(fg("短按确认")).tag(VoiceSender.Mode.draftOnly)
                    Text(fg("仅测 Codex")).tag(VoiceSender.Mode.codexTrial)
                }.pickerStyle(.menu).labelsHidden().fixedSize()
                    .disabled(sender.testing || sender.checkingCenter || sender.shortcutsOnly || busy)
                    .help(fg("松开发送仅适用于空框。短按确认模式先填入草稿，短按黑键再提交。"))
                Toggle(fg(modeTitle),isOn:Binding(get:{sender.enabled},set:sender.setEnabled))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .disabled(sender.checkingCenter || sender.shortcutsOnly || sender.testing || (busy && (!sender.enabled || sender.whiteFolder != nil)))
            } else {
                Button(fg("授权辅助功能…")) { sender.requestPermission() }.disabled(sender.checkingCenter)
            }
        }.frame(minHeight:40)
        if sender.enabled && sender.mode == .normal {
            HStack(spacing:12) {
                Text(fg("直接发送"))
                Toggle(fg("Skydive"),isOn:Binding(get:{sender.sendToSky},set:sender.setSkySending))
                Toggle(fg("Codex"),isOn:Binding(get:{sender.sendToCodex},set:sender.setCodexSending))
                Spacer()
                Text(fg("有草稿时只追加")).foregroundStyle(.secondary)
            }.toggleStyle(.checkbox).font(.callout).disabled(sender.testing).padding(.bottom,9)
        }
        if sender.checkingCenter {
            Divider()
            HStack {
                Text(fg("只测按键，不最小化窗口")).foregroundStyle(.secondary)
                Spacer()
                Button(fg("结束按键测试")) { sender.toggleCenter() }
            }.frame(minHeight:40)
        } else if sender.mode != .codexTrial && !sender.shortcutsOnly {
            Divider()
            HStack {
                ControlTitle("返回键长按 1 秒最小化","arrow.left")
                Spacer()
                Toggle(fg("返回键长按 1 秒最小化当前窗口"),isOn:Binding(get:{sender.backMinimizeEnabled},set:sender.setBackMinimize))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .disabled(!sender.backMinimizeEnabled && (!ready || busy || preview || sender.testing))
                    .help(fg("独占遥控器，其他普通键暂停。按满 1 秒再松开，只最小化当前窗口。"))
            }.frame(minHeight:40)
        }
        if sender.trusted && !sender.checkingCenter && sender.mode != .codexTrial && sender.whiteFolder == nil &&
            (sender.enabled || sender.shortcutsOnly || !sender.backMinimizeEnabled) {
            Divider()
            HStack {
                ControlTitle("快捷键","keyboard")
                Spacer()
                if sender.enabled || sender.shortcutsOnly {
                    if sender.centerEnabled {
                        Text(fg("Netflix 聚焦 Skydive · YouTube 打开飞咕")).font(.callout).foregroundStyle(.secondary)
                    }
                    Button(fg(sender.shortcutsOnly ? "停用快捷键" : sender.centerEnabled ? "停用中键" : "启用白色中键")) {
                        sender.toggleCenter()
                    }.disabled(!canToggleCenter)
                     .help(fg(sender.shortcutsOnly ? "停用应用切换并释放遥控器。" : "启用后短按白键可确认纯语音草稿，长按 3 秒启动 Skydive。"))
                } else {
                    Button(fg("仅启用切换")) { sender.startShortcutsOnly() }
                        .disabled(!ready || busy || preview || sender.testing)
                        .help(fg("Netflix 聚焦 Skydive，YouTube 打开飞咕，其他普通键暂停。"))
                }
            }.frame(minHeight:40)
        }
    }
}

struct SenderTests:View {
    @ObservedObject var sender:VoiceSender
    let ready:Bool
    let busy:Bool
    let preview:Bool
    var body:some View {
        VStack(alignment:.leading,spacing:7) {
            HStack {
                if sender.trusted {
                    Button(fg(sender.testing ? "检查中…" : "检查输入框")) { sender.testEditor() }
                        .disabled(sender.testing || sender.checkingCenter || sender.shortcutsOnly || sender.mode == .codexTrial)
                        .help(fg("点击后在 5 秒内切到聊天页，只检查能否识别输入框。"))
                    Menu("试填不发送") {
                        ForEach(SampleTarget.allCases,id:\.self) { sample in
                            Button(fg(sample.rawValue)) { sender.testEditor(sample:sample) }
                        }
                    }.fixedSize().disabled(sender.testing || sender.checkingCenter || sender.shortcutsOnly || sender.mode == .codexTrial)
                        .help(fg("只在所选目标试填「遥控器测试」，不会发送。"))
                }
                if !sender.checkingCenter {
                    Button(fg("测试按键（不发送）")) { sender.toggleCenter() }
                        .disabled(sender.enabled || sender.mode == .codexTrial || sender.centerEnabled ||
                                  !ready || busy || preview || sender.testing)
                        .help(fg("先关闭听写、试听和白键。仅在前台测试，进入测试会关闭返回键最小化功能。"))
                }
            }
            Text(fg(sender.label))
            if !sender.testResults.isEmpty && !sender.enabled {
                Text(fg(sender.testResults.joined(separator:"　"))).textSelection(.enabled)
            }
            if sender.centerEnabled && !sender.checkingCenter && !sender.netflixStatus.isEmpty {
                Text(fg(sender.netflixStatus))
            }
        }
    }
}
