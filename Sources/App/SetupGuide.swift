import Foundation
import IOKit
import IOKit.hid
import SwiftUI
import CoreBluetooth

enum DeviceProbe {
    static func versions() -> [Int]? {
        let match:[String:Any] = [kIOHIDVendorIDKey:0x18D1,kIOHIDProductIDKey:0x9450,kIOHIDTransportKey:"Bluetooth Low Energy"]
        let query = [kIOProviderClassKey:"IOHIDDevice", kIOPropertyMatchKey:match] as CFDictionary
        var it:io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,query,&it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var values = [Int]()
        while true {
            let item = IOIteratorNext(it)
            guard item != 0 else { return values }
            defer { IOObjectRelease(item) }
            let version = IORegistryEntryCreateCFProperty(item,kIOHIDVersionNumberKey as CFString,nil,0)?.takeRetainedValue()
            values.append((version as? NSNumber)?.intValue ?? 0)
        }
    }
}

// Use the property wrapper on SDKs where @State also names a compiler macro.
private typealias GuideState<Value> = SwiftUI.State<Value>

/// The registry query above is read-only. No HID handle or input callback until daily activation.
struct ConnectionGuide:View {
    @ObservedObject var model:CaptureModel
    @ObservedObject var sender:VoiceSender
    @GuideState private var versions:[Int]?
    @GuideState private var permission = CBManager.authorization
    @GuideState private var expanded = false
    @GuideState private var checks = 0
    @GuideState private var askedAX = false
    private var state:CaptureStatus { model.state }
    private var verified:Bool { state.ready && sender.trusted && sender.dailyActive }
    private var matched:Bool { versions?.count == 1 }
    private var hardware:String {
        let device = state.hardware.isEmpty ? "Chromecast" : state.hardware
        if let versions, versions.count > 1 { return "发现多只同款设备，请只连接一只" }
        if matched, let value = versions?.first, value > 0 {
            let code = String(format:"0x%04X",value)
            if value == 0x011B { return device+" · "+code+" · 普通键待验证" }
            return device+" · HID "+code+(value == 0x0110 ? " · 已匹配" : " · 按键待验证")
        }
        if state.ready { return device + (sender.dailyActive ? " · 按键已接入" : " · 语音已匹配，等待按键") }
        if matched { return "已识别 Chromecast，连接后读取固件" }
        return "请在 Mac 蓝牙中配对 Chromecast Remote"
    }
    private var bluetoothHint:String {
        if state.ready { return "已连接 · 遥控器麦克风就绪" }
        if state.running { return state.link }
        switch permission {
        case .denied,.restricted: return "请在隐私与安全性中允许飞咕使用蓝牙"
        case .allowedAlways: return "已授权 · 连接后检查语音服务"
        default: return "允许飞咕连接遥控器，读取型号和固件"
        }
    }
    private func update() {
        permission = CBManager.authorization
        versions = DeviceProbe.versions()
    }
    private func settings(_ pane:String) {
        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?"+pane) {
            _ = NSWorkspace.shared.open(url)
        }
    }
    private var pairingGuide:some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Label(fg("首次连接或换台 Mac"),systemImage:"arrow.left.arrow.right")
                    .font(.headline).foregroundStyle(Color.accentColor)
                Spacer(minLength:4)
                Button(fg("打开蓝牙设置")) { NSWorkspace.shared.open(RemoteBluetoothPanel.settingsURL) }
                    .buttonStyle(.borderedProminent)
            }
            Text(fg("旧 Mac 先点「换台 Mac」断开，保留配对。"))
            Text(fg("新 Mac 搜不到遥控器？同时按住返回键和 Home 键约 3 秒，灯闪后松开，在蓝牙中连接 Chromecast Remote。"))
            Divider()
            Label(fg("清除旧配对（可选）"),systemImage:"power")
                .fontWeight(.semibold).foregroundStyle(.orange)
            Text(fg("在旧 Mac 仍连接且日常模式已开启时，长按遥控器左下角电源键 3 秒，松开后在旧 Mac 确认「忽略此设备」。"))
        }
        .font(.callout).fixedSize(horizontal:false,vertical:true)
        .padding(12).background(Color.accentColor.opacity(0.07),in:RoundedRectangle(cornerRadius:10))
        .padding(.bottom,8)
    }
    private func step(_ number:Int,_ name:String,_ hint:String,_ ok:Bool,
                      _ action:String?,disabled:Bool = false,perform:@escaping () -> Void) -> some View {
        HStack(spacing:12) {
            ZStack {
                Circle().fill((ok ? Color.teal : .accentColor).opacity(0.12))
                if ok { Image(systemName:"checkmark").font(.system(size:12,weight:.bold)).foregroundStyle(.teal) }
                else { Text(String(number)).font(.system(size:13,weight:.bold,design:.rounded)).foregroundStyle(Color.accentColor) }
            }.frame(width:27,height:27)
            VStack(alignment:.leading,spacing:3) {
                Text(fg(name)).font(.headline)
                Text(fg(hint)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:2)
            if let action { Button(fg(action),action:perform).disabled(disabled).controlSize(.regular) }
        }.padding(.vertical,9)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:0) {
            Button {
                if verified { withAnimation(.easeOut(duration:0.2)) { expanded.toggle() } }
                update()
                model.refreshAuthorization()
            } label:{
                HStack(spacing:8) {
                    Image(systemName:verified ? "checkmark.circle.fill" : "slider.horizontal.3").foregroundStyle(verified ? Color.teal : .accentColor)
                    Text(fg(verified ? "设备和权限已就绪" : "连接与授权")).font(.headline)
                    if verified && !expanded { Text(fg(state.hardware)).font(.callout).foregroundStyle(.secondary) }
                    Spacer()
                    Text(fg(verified ? (expanded ? "收起" : "查看") : "重新检测")).font(.callout).foregroundStyle(Color.accentColor)
                    Image(systemName:verified ? (expanded ? "chevron.up" : "chevron.down") : "arrow.clockwise").font(.caption)
                }.contentShape(Rectangle()).padding(.vertical,12)
            }.buttonStyle(.plain)
            if expanded || !verified {
                Divider()
                step(1,"设备型号",hardware,matched || sender.dailyActive,matched || sender.dailyActive ? nil : "检查型号") { update() }
                Divider()
                let denied = permission == .denied || permission == .restricted
                step(2,"蓝牙",bluetoothHint,state.ready,state.ready ? nil : denied ? "打开设置" : state.running ? "连接中…" : "允许并连接",disabled:state.running && !denied) {
                    if denied { settings("Privacy_Bluetooth") }
                    else if !state.running { model.connection() }
                }
                if state.showPairingGuide(bluetoothAllowed:permission == .allowedAlways,
                                          hidDetected:versions?.isEmpty == false) {
                    pairingGuide
                }
                Divider()
                step(3,"辅助功能",sender.trusted ? "已授权 · 可控制窗口和聊天输入框" : "请在系统设置中只开启「飞咕」，然后回到这里",sender.trusted,sender.trusted ? nil : askedAX ? "打开设置" : "去授权") {
                    if askedAX { settings("Privacy_Accessibility") }
                    else { askedAX = true; sender.requestPermission(); model.refreshAuthorization() }
                }
                if askedAX && !sender.trusted {
                    Text(fg("已开启仍未生效时，请只移除旧版飞咕，再用下方路径添加当前版本。"))
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true).padding(.bottom,6)
                    Button(fg("在访达中显示当前版本")) {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }.buttonStyle(.link).padding(.bottom,10)
                }
            }
        }
        .padding(.horizontal,15)
        .background(.background,in:RoundedRectangle(cornerRadius:14))
        .overlay(RoundedRectangle(cornerRadius:14).stroke(.primary.opacity(0.07)))
        .onAppear { update() }
        .onReceive(model.$state.map(\.ready).removeDuplicates().dropFirst()) { _ in update() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in update() }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds:1_500_000_000) } catch { return }
                if !sender.trusted || !sender.dailyActive {
                    if !sender.trusted { model.refreshAuthorization() }
                    checks += 1
                    if checks % 3 == 0 { update() }
                }
            }
        }
    }
}

private extension GuideButton {
    var title:String {
        switch self {
        case .black: return "黑键 · 语音听写"
        case .white: return "白色中键 · 确认"
        case .ring: return "圆环 · 翻页与滚动"
        case .home: return "主页 · 选窗、截图和鼠标"
        case .back: return "返回 · 撤销与退出放映"
        case .mute: return "静音 · 控制声音与保存录音"
        case .netflix: return "Netflix · Skydive"
        case .youtube: return "YouTube · 显示或收起飞咕"
        case .power: return "电源 · 解除配对"
        case .source: return "信号源 · 切换或隐藏应用"
        case .volume: return "侧边音量键 · 音量与缩放"
        }
    }
    func detail(checkOnly:Bool, skyVoice:Bool, silenceTest:Bool) -> String {
        if silenceTest { return "仅检查 Skydive 的静音连接。不传人声，不发送文字。" }
        if skyVoice {
            switch self {
            case .black: return "长按到「正在听」再说，松开断声。下一句再长按黑键。"
            case .white: return "提示留有本次语音文字时，核对后短按确认。已获回应就不用按。"
            case .netflix: return "已进入语音模式。继续说请长按黑键，再按 Netflix 会退出。"
            case .home,.ring,.back,.power,.source,.volume,.mute: return "实时语音期间暂停此键。退出麦克风后恢复。"
            case .youtube: return "退出 Skydive 语音，打开飞咕主窗口。"
            }
        }
        if checkOnly {
            switch self {
            case .white: return "短按只核对，不发送。结束核对后，普通微信仍需手动发送。"
            case .black: return "按住说话，松开填草稿。普通微信需点浮窗填入。"
            case .netflix: return "核对期间仅聚焦 Skydive 浮窗，不打开麦克风。"
            case .back: return "核对期间短按不撤销。按住 1 秒后松开，最小化窗口。"
            case .mute: return "核对期间不改变音量。录音时长按 2 秒停止并保存。"
            case .ring, .home, .power, .source, .volume: return "核对期间暂停。点「结束核对」后恢复日常操作。"
            default: break
            }
        }
        switch self {
        case .black: return "按住说话。普通微信松开后点「填入微信」，再手动发送。企业微信松开填草稿，核对后短按白键发送。"
        case .white: return "短按确认发送，普通微信请手动发送。鼠标模式下可点击指针位置。停在 PPT 放映键上时短按放映。普通模式按住 2 秒录音。"
        case .ring: return "PowerPoint 或 Codex 全屏放映时左右翻页。聊天时左右移光标，上下滚动。"
        case .home: return "短按打开调度中心，圆环选窗、白键打开。双击复制整屏，按 ⌘V 粘贴。长按 1.2 秒切换鼠标模式。"
        case .back: return "短按退出 PPT 放映。聊天时短按撤听写或删一字，长按 1 秒最小化。"
        case .mute: return "短按切换 Mac 静音。录音时长按 2 秒停止并保存，短按不影响录音和声音。"
        case .netflix: return "先显示 Skydive 浮窗，再轻按一次进入语音。长按黑键，等「正在听」再说。"
        case .youtube: return "短按显示或收起飞咕。长按约 1.2 秒返回已打开的 PPT。"
        case .power: return "日常模式下，长按 3 秒松开，在已连接的 Mac 确认忽略。换机可先点「换台 Mac」保留配对。"
        case .source: return "短按切回上一应用。按满 1 秒松手隐藏当前应用，再短按回到刚才的画面。"
        case .volume: return "轻按调节 Mac 音量。按住 0.6 秒再松手，放大或缩小画面，音量不变。"
        }
    }
}

struct RemoteGuide:View {
    @ObservedObject var sender:VoiceSender
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GuideState private var playback = GuidePlayback()
    private var key:GuideButton { playback.button }
    private let buttons = GuideButton.allCases
    private var checking:Bool { sender.checkTapsOnly && !sender.ringOnly && !sender.skySilenceTest }
    private func detail(_ button:GuideButton) -> String {
        if sender.weChatWhite && !sender.skyVoice && !sender.pointerMode {
            if button == .white {
                return checking ? "先直接听写一段，再短按白键核对。测试期间不按回车。" :
                    "普通微信听写后，请核对聊天和全部文字。60 秒内短按一次相当于回车，改动后请手动发送。"
            }
            if button == .black && !checking { return "先点底部消息框，按住说话，松开填草稿。核对收件人和文字，再短按白键发送。" }
        }
        if button == .black && sender.weChatDirect && !sender.skyVoice {
            return checking ? "普通微信松开直接填草稿。短按只核对，不发送。" :
                "普通微信先点消息框，按住说话，松开填入，手动发送。企业微信核对草稿后短按白键发送。"
        }
        if button == .ring && sender.pointerMode && sender.homeAvailable {
            return "轻按微调指针，按住加速，松手即停。长按主页键 1.2 秒退出鼠标模式。"
        }
        if button == .netflix && sender.skyVoice && !sender.checkTapsOnly &&
           sender.skyRelayDetected && !sender.skyRelayAllowed && !sender.remembersSkyRelay {
            return "确认只有 Skydive 在用麦克风，再长按 Netflix 2 秒松开，记住此遥控器。"
        }
        if button == .netflix && !sender.skyVoice && !sender.checkTapsOnly && sender.remembersSkyRelay {
            return "已记住此遥控器。显示 Skydive 浮窗，轻按 Netflix 接入。按住黑键，等「正在听」再说。"
        }
        return button.detail(checkOnly:checking,skyVoice:sender.skyVoice,silenceTest:sender.skySilenceTest)
    }
    var body:some View {
        GeometryReader { area in
            panel(growth:GuideLayout.panelGrowth(for:area.size.width))
        }
    }
    private func panel(growth:CGFloat) -> some View {
        VStack(spacing:10) {
            HStack {
                Text(fg(playback.live ? "当前按键" : "按键图解"))
                    .font(.system(size:14 + 2*growth,weight:.semibold))
                Spacer()
                Button { playback.toggle() } label:{
                    Image(systemName:playback.playing ? "pause.circle" : "play.circle").font(.title3)
                        .frame(width:28,height:28).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(Color.accentColor)
                    .accessibilityLabel(fg(playback.playing ? "暂停演示" : "播放按键演示"))
                    .help(fg(playback.playing ? "暂停演示" : "每 \(GuidePlayback.interval.components.seconds) 秒切换一个按键"))
            }
            GeometryReader { space in
                let scale = GuideLayout.scale(in:space.size)
                if scale > 0 {
                    RemoteFace(selected:key,scale:scale,animate:!reduceMotion && playback.needsTick,
                               detail:detail) { button in
                        playback.select(button)
                    }
                    .position(x:space.size.width/2,y:space.size.height/2)
                }
            }
            VStack(alignment:.leading,spacing:6) {
                Text(fg(checking && key == .white ? "白色中键 · 仅核对" :
                     sender.skyVoice && key == .black ? "黑键 · 实时语音" : key.title))
                    .font(.system(size:16 + 2*growth,weight:.semibold))
                // Reserve the longest lesson's height so the controls stay still during autoplay.
                ZStack(alignment:.topLeading) {
                    ForEach(buttons,id:\.rawValue) { button in
                        Text(fg(detail(button))).fixedSize(horizontal:false,vertical:true)
                            .opacity(button == key ? 1 : 0)
                            .accessibilityHidden(button != key)
                    }
                }.font(.system(size:13 + 2*growth)).foregroundStyle(.secondary).lineSpacing(3)
            }.frame(maxWidth:.infinity,minHeight:88 - 10*growth,alignment:.topLeading)
            HStack(spacing:6) {
                Button { playback.move(-1) } label:{ Image(systemName:"chevron.left").frame(width:22,height:22) }.accessibilityLabel(fg("上一个按键"))
                Spacer()
                ForEach(buttons,id:\.rawValue) { button in
                    Capsule().fill(button == key ? Color.accentColor : .secondary.opacity(0.23))
                        .frame(width:button == key ? 15 : 5,height:5)
                }
                Spacer()
                Button { playback.move(1) } label:{ Image(systemName:"chevron.right").frame(width:22,height:22) }.accessibilityLabel(fg("下一个按键"))
            }.buttonStyle(.plain).font(.callout)
        }.padding(16)
        .background(LinearGradient(colors:[Color.blue.opacity(0.10),Color.teal.opacity(0.055)],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:18))
        .onReceive(sender.$guidePress.dropFirst()) { value in
            if let value { playback.select(value,physical:true) }
        }
        .task(id:playback.revision) {
            guard playback.needsTick else { return }
            let revision = playback.revision
            do { try await Task.sleep(for:GuidePlayback.interval) } catch { return }
            guard !Task.isCancelled, playback.revision == revision else { return }
            playback.tick()
        }
    }
}

/// These controls only select a lesson. No HID, audio or delivery action is dispatched.
private struct RemoteFace:View {
    let selected:GuideButton
    let scale:CGFloat
    let animate:Bool
    let detail:(GuideButton)->String
    let choose:(GuideButton)->Void
    private var shell:LinearGradient {
        LinearGradient(colors:[.white,Color(white:0.94),Color(red:0.84,green:0.88,blue:0.91)],
                       startPoint:.topLeading,endPoint:.bottomTrailing)
    }
    private func cap(_ key:GuideButton,_ x:CGFloat,_ y:CGFloat,_ size:CGFloat = 37) -> some View {
        let diameter = size * scale
        return Button { choose(key) } label:{
            ZStack {
                Circle().fill(shell)
                    .shadow(color:.black.opacity(0.2),radius:1,y:1.5)
                Circle().inset(by:1).fill(key == .black ? Color(white:0.13) : Color(white:0.985))
                switch key {
                case .ring:
                    ForEach(0..<4,id:\.self) { n in
                        Circle().fill(Color(white:0.75)).frame(width:3*scale,height:3*scale)
                            .offset(y:-diameter*0.405).rotationEffect(.degrees(Double(n)*90))
                    }
                case .black:
                    HStack(spacing:1.5*scale) {
                        Circle().frame(width:9*scale,height:9*scale)
                        VStack(spacing:scale) { Circle().frame(width:5*scale,height:5*scale); Circle().frame(width:5*scale,height:5*scale) }
                        Circle().frame(width:3*scale,height:3*scale).offset(y:-5*scale)
                    }.foregroundStyle(.white)
                case .white: Color.clear
                case .back: Image(systemName:"arrow.left")
                case .home: Image(systemName:"house.fill")
                case .power: Image(systemName:"power")
                case .source: Image(systemName:"rectangle.portrait.and.arrow.forward")
                case .mute: Image(systemName:"speaker.slash.fill")
                case .volume: Image(systemName:"plusminus")
                case .youtube: Text("YouTube").font(.system(size:7*scale,weight:.heavy)).minimumScaleFactor(0.8)
                case .netflix: Text("NETFLIX").font(.system(size:7*scale,weight:.black)).foregroundStyle(Color(red:0.81,green:0.05,blue:0.09))
                }
                if selected == key {
                    Circle().stroke(Color.blue,lineWidth:2.6*scale)
                    if animate {
                        TimelineView(.animation(minimumInterval:0.05)) { now in
                            let v = now.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy:1.6)/1.6
                            Circle().stroke(Color.blue.opacity((1-v)*0.75),lineWidth:2*scale)
                                .scaleEffect(1+CGFloat(v)*16/size)
                        }.allowsHitTesting(false)
                    }
                }
            }.font(.system(size:14*scale,weight:.semibold)).foregroundStyle(Color(white:0.14))
                .frame(width:diameter,height:diameter).contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel(fg(key.title)).help(fg(detail(key))).position(x:x*scale,y:y*scale)
    }
    var body:some View {
        ZStack {
            Capsule().fill(shell).frame(width:9*scale,height:57*scale).position(x:128*scale,y:108*scale)
            Capsule(style:.circular).fill(LinearGradient(colors:[Color(white:0.85),.white,Color(white:0.97),Color(white:0.89)],startPoint:.leading,endPoint:.trailing))
                .overlay(Capsule(style:.circular).strokeBorder(.white.opacity(0.78),lineWidth:scale))
                .shadow(color:Color(red:0.10,green:0.26,blue:0.39).opacity(0.24),radius:12*scale,x:2*scale,y:7*scale)
                .frame(width:120*scale,height:369*scale)
            cap(.ring,70,63,103)
            cap(.white,70,63)
            cap(.back,43,139);cap(.black,97,139)
            cap(.home,43,186);cap(.mute,97,186)
            cap(.youtube,43,233);cap(.netflix,97,233)
            Capsule().fill(Color.black.opacity(0.03)).frame(width:84*scale,height:27*scale).position(x:70*scale,y:279*scale)
            cap(.power,43,279,28);cap(.source,97,279,28)
            cap(.volume,128,108,19)
            Capsule().fill(Color(white:0.39)).frame(width:6*scale,height:3*scale).position(x:70*scale,y:279*scale)
            Circle().fill(Color(white:0.84)).frame(width:4*scale,height:4*scale).position(x:70*scale,y:327*scale)
        }.font(.system(size:12*scale,weight:.semibold)).foregroundStyle(Color(white:0.28))
            .frame(width:GuideLayout.face.width*scale,height:GuideLayout.face.height*scale)
    }
}
