import Foundation
import IOKit.hid

private func testGuideLayout() {
    let normal=GuideLayout.initial
    let widths:[CGFloat]=[824,836,normal.width,960,1120,1280,1440,1864,3200]
    let panels=widths.map { GuideLayout.panelWidth(in:$0-40) }
    check(panels.first==221 && panels[2]==252 && normal.width>836,
          "guide keeps the small window and gives the default window more room")
    check(panels==panels.sorted() && panels[3]>panels[2] && panels[6]>panels[3] && panels[7]==368 && panels[8]==368,
          "guide grows on resize without stretching across an ultrawide screen")
    check(zip(widths,panels).allSatisfy { $0-40-$1-GuideLayout.gap>=545 },
          "guide never takes the original minimum width of the control column")
    let growth=panels.map { GuideLayout.panelGrowth(for:$0) }
    check(growth.first==0 && growth[2]>0 && growth[2]<1 && growth.last==1 && growth==growth.sorted(),
          "guide typography grows with the sidebar and stays bounded")
    let regular=GuideLayout.scale(in:CGSize(width:220,height:422))
    let large=GuideLayout.scale(in:CGSize(width:336,height:556))
    check(regular>1 && large>regular && large<1.6,"remote grows proportionally in available height")
    let face=GuideLayout.face
    check([CGSize.zero,CGSize(width:189,height:330),CGSize(width:189,height:900),
           CGSize(width:336,height:560),CGSize(width:600,height:1500)].allSatisfy { space in
        let scale=GuideLayout.scale(in:space)
        return scale>=0 && scale<=1.85 && scale*face.width<=space.width+0.001 && scale*face.height<=space.height+0.001
    },"face and button coordinates fit narrow, short, large and transient empty proposals")
}

private func testGuidePlayback() {
    var guide = GuidePlayback()
    check(guide.playing && guide.needsTick && GuidePlayback.interval == .seconds(4),
          "guide starts playing at four seconds per key")
    let sequence = GuideButton.allCases.map { _ in
        defer { guide.tick() }
        return guide.button
    }
    check(sequence == GuideButton.allCases && guide.button == .black,"guide covers all ten keys and loops")
    check(GuidePlayback.interval * sequence.count == .seconds(40),"ten guide screens take 40 seconds")
    guide.move(-1)
    check(guide.button == .source && guide.playing,"back arrow wraps without pausing playback")
    guide.select(.home)
    guide.tick()
    check(guide.button == .back && guide.playing,"manual preview continues automatically")
    guide.select(.mute,physical:true)
    let before = guide.revision
    guide.select(.mute,physical:true)
    check(guide.revision != before && guide.live && guide.button == .mute,"repeated key restarts its full preview interval")
    guide.tick()
    check(!guide.live && guide.button == .netflix,"physical key resumes at the following lesson")
    guide.toggle()
    guide.select(.ring)
    guide.tick()
    check(!guide.needsTick && guide.button == .ring,"explicit pause keeps a selected lesson")
    guide.select(.white,physical:true)
    check(guide.needsTick && !guide.playing && guide.button == .white,"physical key temporarily highlights while paused")
    guide.tick()
    check(!guide.needsTick && guide.button == .ring,"physical highlight returns to the paused lesson")
    guide.toggle()
    guide.tick()
    check(guide.playing && guide.button == .home,"resume continues from the displayed lesson")
}

func testBlackKey() {
    testRing()
    testGuideLayout()
    testGuidePlayback()
    testBottomKeys()
    var flags = [IOOptionBits]()
    let unprivilegedOpen:(IOOptionBits) -> IOReturn = { options in
        flags.append(options)
        return options == 0 ? kIOReturnSuccess : kIOReturnNotPrivileged
    }
    check(CenterKeyHID.openDevice(testing:true,using:unprivilegedOpen) == kIOReturnSuccess && flags == [0],
          "foreground no-send test works when exclusive HID open returns E00002C1")
    flags.removeAll()
    check(CenterKeyHID.openDevice(testing:false,using:unprivilegedOpen) == kIOReturnNotPrivileged &&
          flags == [IOOptionBits(kIOHIDOptionsTypeSeizeDevice)],"live sending never falls back to shared input")
    var hid = CenterReport()
    var full = CenterReport()
    check(full.accept(id:1,data:[1,7,0]) == .down, "0110 full report with leading ID and center in first slot")
    check(full.accept(id:1,data:[1,7,0]) == nil && full.accept(id:1,data:[1,0,0]) == .up,
          "0110 repeated down and full release are paired once")
    check(full.accept(id:1,data:[1,0,7]) == .down && full.accept(id:1,data:[1,0,0]) == .up,
          "0110 lone center can occupy the second slot")
    check(full.accept(id:1,data:[1,7,5]) == .other && full.accept(id:1,data:[1,0,0]) == nil &&
          full.accept(id:1,data:[1,7,7]) == .other,
          "mixed and duplicate array keys cannot open a microphone")
    check(full.accept(id:1,data:[1,7,0]) == nil && full.accept(id:1,data:[1,0,0]) == nil,
          "lifting one key of a chord cannot create a confirmation tap")
    check(full.accept(id:1,data:[1,7,0]) == .down && full.accept(id:1,data:[1,4,0]) == .cancel &&
          full.accept(id:1,data:[1,0,0]) == nil,"a direction interrupt never submits a center tap")
    check(hid.accept(id:3,data:[7]) == nil,"mouse ignored")
    check(hid.accept(id:1,data:[1,3]) == .other, "direction key cannot open microphone")
    check(hid.accept(id:1,data:[1,7]) == .down,"Chromecast center report")
    check(hid.accept(id:1,data:[1,7]) == nil,"no repeated key-down")
    check(hid.accept(id:2,data:[2,0,0]) == nil,"other collection cannot release")
    check(hid.accept(id:1,data:[1,0]) == .up,"center-up pairs with its own report")
    check(hid.accept(id:1,data:[1,0]) == nil,"stray up ignored")
    check(hid.accept(id:1,data:[1,0,0,40,0,0,0,0,0]) == .down,"keyboard report with id")
    check(hid.accept(id:1,data:[0,0,0,0,0,0,0,0]) == .up,"keyboard up without report prefix")
    check(hid.accept(id:2,data:[2,65,0]) == .down,"consumer selection")
    check(hid.accept(id:1,data:[1,5]) == .cancel,"pressing another key cancels")
    check(hid.accept(id:2,data:[2,65,0,0]) == .down,"full BLE consumer selection with report ID and trailing button")
    check(hid.accept(id:2,data:[2,0,0,0]) == .up,"full BLE consumer release including report ID")
    check(hid.accept(id:2,data:[2,65,0,1]) == .other,"mixed consumer button does not open microphone")
    check(hid.accept(id:1,data:[1,15]) == .other,"Netflix cannot invoke Skydive")
    check(hid.accept(id:1,data:[0,0,40,4,0,0,0,0]) == .other,"mixed keys cannot open mic")
    check(hid.accept(id:1,data:[]) == nil,"empty report ignored")
    check(hid.menuPick(1) == nil && hid.menuPick(0) == nil,"decoded duplicate cannot replay a raw consumer input")
    var element = CenterReport()
    check(full.menuPick(1,id:1) == nil && full.menuPick(0,id:1) == nil,"0110 decoded element never replays a raw report")
    check(element.menuPick(1,id:1) == .down && element.menuPick(0,id:2) == nil &&
          element.menuPick(0,id:1) == .up,"Menu Pick fallback requires matching report collection")
    check(element.menuPick(0) == nil && element.menuPick(9) == nil,"orphan releases and non-binary values ignored")
    check(element.menuPick(1) == .down && element.menuPick(1) == nil && element.menuPick(0) == .up,
          "decoded Menu Pick fallback pairs its own down and up")
    check(element.menuPick(1) == .down && element.accept(id:2,data:[0,0]) == .cancel && element.menuPick(0) == nil,
          "raw and decoded callbacks cannot complete each other's tap")
    check(LaunchConnection.infoLabel(Data("A0\u{0}X".utf8)) == "A0" &&
          LaunchConnection.infoLabel(Data(" 26.2 ".utf8)) == "26.2","optional device facts are trimmed at NUL")
    check(LaunchConnection.infoLabel(Data([1,2])) == nil && LaunchConnection.infoLabel(Data(repeating:65,count:33)) == nil,
          "ignore non-printable or overlong device labels")
    testCenter0110()
    testWhiteShortPress()
    testWhiteReleaseOrder()
    testAppKeys()
    testBackMinimize()

    typealias End = BlackKeyGesture.End
    let receiver = RemoteAudioManager(log:DiagnosticLogger())
    var gesture = BlackKeyGesture()
    let utterance = Utterance()
    var ends:[End] = []
    var routes:[BlackKeyGesture.Route] = []
    var clips:[PreviewClip] = []
    var tx:[Data] = []
    var preview = false
    var writeOK = true
    receiver.send = { cmd,_ in tx.append(cmd);return writeOK }
    receiver.onStart = { rate in
        _ = gesture.start(receiver.metrics,preview:preview,center:receiver.centerStream)
        _ = utterance.start(rate:rate,preview:preview)
    }
    receiver.onPCM = { data in
        utterance.append(data)
        if let route = gesture.progress(receiver.metrics) { routes.append(route) }
    }
    receiver.onEnd = { why in
        let result = gesture.finish(why,metrics:receiver.metrics)
        ends.append(result)
        if case .held = result, let clip = utterance.finish(why,metrics:receiver.metrics) { clips.append(clip) }
        else { utterance.clear() }
    }
    func audio(_ time:Double,_ n:Int = 40) {
        for i in 0..<n {receiver.audio(packet,at:time+0.016*Double(i))}
    }
    let host = Data([4,0,2,0])
    let close = Data([0,0])
    let closeCmd = Data([13,0])
    let open = Data([12,0])
    var activations = 0
    var taps = [Double]()
    receiver.onCenterTap = { taps.append($0) }
    receiver.onCenterHold = { activations += 1 }
    func down(_ time:Double) {
        receiver.center(.down,at:time)
        receiver.tick(at:time+3)
    }
    func centerStream(_ time:Double) {
        down(time)
        receiver.control(host,at:time+3.1)
        audio(time+3.2)
    }
    down(0)
    check(tx.isEmpty && !receiver.centerBusy && activations == 0,"no center without handshake")
    receiver.control(caps,at:4)
    receiver.center(.down,at:4.01)
    check(taps.isEmpty,"a center down alone cannot submit")
    receiver.center(.up,at:4.19); receiver.center(.up,at:4.20)
    check(taps == [4.01] && tx.isEmpty && !receiver.centerBusy,"a single tap fires only on matching up, no MIC_OPEN")
    receiver.center(.down,at:4.3); receiver.center(.up,at:4.47)
    receiver.center(.down,at:4.7); receiver.center(.up,at:4.72)
    receiver.center(.down,at:4.8); receiver.center(.cancel,at:4.83); receiver.center(.up,at:4.96)
    check(taps == [4.01],"center bounce, accidental double taps and cancelled presses do not submit")
    receiver.center(.down,at:5);receiver.tick(at:7.998);receiver.center(.up,at:7.999)
    check(tx.isEmpty && !receiver.centerBusy && activations == 0,"2.999 seconds cannot open the microphone or invoke Skydive")
    receiver.center(.down,at:8);receiver.center(.down,at:9.29)
    receiver.tick(at:10.999)
    check(tx.isEmpty && activations == 0,"key repeat preserves original hold and never fires early")
    receiver.tick(at:11)
    check(tx == [open] && receiver.centerBusy && activations == 1,"Skydive activation and MIC_OPEN at three seconds, before audio")
    receiver.tick(at:11.05)
    check(tx == [open] && activations == 1,"one activation per hold")
    receiver.control(host,at:11.1)
    receiver.control(host,at:11.105)
    audio(11.2)
    check(routes == [.skydive] && receiver.centerStream,"only host START selects Skydive once")
    receiver.center(.up,at:11.9)
    receiver.audio(packet,at:11.91)
    check(receiver.metrics.frames == 40 && tx.last == closeCmd && ends.isEmpty,"stop acquiring on key-up, await close confirmation")
    receiver.control(close,at:12)
    check(ends == [.held(.skydive)] && !receiver.centerBusy && clips.isEmpty,"test mode classifies center, never produces dictation audio")
    tx = []
    receiver.center(.down,at:13);receiver.tick(at:15.99);receiver.center(.up,at:16)
    check(tx.isEmpty && !receiver.centerBusy && activations == 2,"exact threshold release between ticks focuses without opening a late microphone")
    receiver.center(.down,at:17);receiver.center(.cancel,at:19.99);receiver.tick(at:20.1)
    check(tx.isEmpty && activations == 2,"cancel before deadline disarms timer")
    utterance.enable(true)
    tx = []
    centerStream(21)
    receiver.center(.up,at:25.1)
    receiver.control(close,at:25.2)
    receiver.control(close,at:25.3)
    check(tx == [open,closeCmd] && clips.count == 1 && clips[0].samples.count == 40*256,"one center hold and matching STOP create one clip")
    receiver.control(start(89),at:26);receiver.control(release,at:27.321)
    receiver.control(start(90),at:27.322);audio(27.65);receiver.control(release,at:29.31)
    check(ends.suffix(2) == [.tap,.held(.current)] && clips.count == 2,"old delayed tap then hold stays with current AI")
    receiver.control(start(91),at:30);audio(30.1,5);receiver.control(release,at:30.2)
    receiver.control(start(92),at:30.24);audio(30.3);receiver.control(release,at:31.01)
    check(ends.suffix(2) == [.tap,.held(.current)],"regular tap and hold cannot select Skydive")
    receiver.control(start(93),at:31.02)
    receiver.audio(Data(),at:31.06)
    receiver.control(release,at:31.18)
    check(ends.last == .cancelled,"an undecodable short stream cannot confirm a draft")
    receiver.control(start(94),at:31.2)
    receiver.control(release,at:31.95)
    check(ends.last == .cancelled,"a silent ambiguous release is not a confirmation")
    let firstCount = clips.count
    for i in 0..<20 {
        let t = 32 + Double(i)*0.89
        receiver.control(start(UInt8(i+1)),at:t)
        audio(t+0.08,44)
        receiver.control(release,at:t+0.80)
    }
    check(clips.count == firstCount+20 && ends.suffix(20).allSatisfy{$0 == .held(.current)},"twenty independent black-key releases 90ms apart")
    let baseline = clips.count
    tx = []
    receiver.control(host,at:50)
    check(receiver.phase == .idle && tx == [closeCmd],"unexpected host stream is closed, never bound")
    down(51);receiver.center(.up,at:54.05);receiver.control(host,at:54.1)
    check(!receiver.centerBusy && receiver.phase == .idle && tx.last == closeCmd,"release before START closes late microphone")
    down(56);receiver.tick(at:61)
    check(!receiver.centerBusy && tx.last == closeCmd,"no START timeout cancels pending open")
    down(63);receiver.control(Data([12,15,2]),at:66.2)
    check(receiver.centerStatus.contains("0F02") && !receiver.centerBusy,"remote rejection is visible and cannot submit")
    centerStream(68);receiver.control(close,at:72.2)
    check(ends.last == .cancelled,"unrequested STOP cannot submit")
    centerStream(74);receiver.center(.up,at:78.2);receiver.tick(at:79.8)
    check(ends.last == .cancelled && !receiver.centerBusy,"missing close confirmation discards recording")
    centerStream(82);receiver.center(.up,at:86.2);receiver.control(release,at:86.3)
    check(ends.last == .cancelled,"a black button release cannot acknowledge center")
    centerStream(88);receiver.center(.cancel,at:92.2)
    check(ends.last == .cancelled && tx.last == closeCmd,"loss of HID closes stream and cancels")
    centerStream(94);receiver.control(start(12),at:98.2)
    check(!receiver.centerBusy && receiver.phase == .idle && ends.last == .cancelled,"overlapping black and center presses cancel")
    centerStream(100);receiver.disconnected(at:104.2)
    check(ends.last == .cancelled && !receiver.centerBusy,"link loss clears pending center")
    receiver.control(caps,at:105)
    writeOK = false
    down(106)
    check(!receiver.centerBusy,"failed write cannot leave center armed")
    writeOK = true
    preview = true
    centerStream(110);receiver.center(.up,at:114.2);receiver.control(close,at:114.3)
    check(ends.last == .cancelled && clips.count == baseline,"preview and all failure paths produce no new clips")
    preview = false
    tx = []
    let beforeOverlap = activations
    receiver.control(start(99),at:115);audio(115.1)
    receiver.center(.down,at:115.8)
    audio(115.82,186)
    receiver.tick(at:118.8)
    receiver.center(.up,at:118.85)
    receiver.control(release,at:118.9)
    check(activations == beforeOverlap && tx.isEmpty && ends.last == .held(.current),"center cannot take over a live black-key stream")
    check(taps == [4.01],"no short tap on long hold, timeout, link loss or black-key overlap")
    receiver.center(.down,at:120); receiver.center(.up,at:120.6)
    receiver.center(.down,at:122); receiver.center(.up,at:122.601)
    receiver.center(.down,at:124); receiver.disconnected(at:124.05); receiver.center(.up,at:124.1)
    check(taps == [4.01,120],"600 ms is the last tap time and disconnect disarms the button")
    receiver.control(caps,at:125)
    receiver.control(start(107),at:126);audio(126.3,6);receiver.control(release,at:127.4)
    check(ends.last == .tap,"short black release with the measured one-second tail")
    receiver.control(start(108),at:128);audio(128.1,5);receiver.control(release,at:130.15)
    check(ends.last == .cancelled,"truncated hold cannot become a tap after long silence")
    receiver.control(start(109),at:131);receiver.control(release,at:132.305)
    check(ends.last == .tap,"normal zero-frame release at 1.305 seconds as observed on the remote")
    receiver.control(start(110),at:133);receiver.control(Data([0,8]),at:134.305)
    check(ends.last == .cancelled,"remote timeout is never a tap, even at a known tap duration")
    var m = Metrics(sid:7,rate:8000,start:0)
    _ = gesture.start(m,preview:false)
    m.samples = 2799
    check(gesture.progress(m) == nil,"8 kHz waits for 350 ms")
    m.samples += 1
    check(gesture.progress(m) == .current && gesture.progress(m) == nil,"8 kHz hold threshold fires once")
}

private func testRing() {
    let codes:[UInt8] = [3,4,5,6]
    for (index,direction) in [RingDirection.up,.down,.left,.right].enumerated() {
        var parser = CenterReport()
        let code = codes[index]
        var bare = CenterReport()
        check(bare.accept(id:1,data:[code,0]) == .ringDown(direction) &&
              bare.accept(id:1,data:[0,code]) == nil &&
              bare.accept(id:1,data:[0,0]) == .ringUp,"two-slot BLE ring \(direction) without repeated ID")
        let usage = UInt32(index+0x42)
        var element = CenterReport()
        check(element.menuElement(1,usage:usage,id:2) == nil &&
              element.menuElement(1,usage:usage,id:1) == .ringDown(direction) &&
              element.menuElement(1,usage:usage,id:1) == nil &&
              element.menuElement(0,usage:usage,id:1) == .ringUp,"decoded-only Consumer \(direction) produces one edge pair")
        check(parser.accept(id:1,data:[1,code,0]) == .ringDown(direction) &&
              parser.accept(id:1,data:[1,0,code]) == nil &&
              parser.accept(id:1,data:[1,0,0]) == .ringUp &&
              parser.accept(id:1,data:[1,0,0]) == nil,"A0 ring \(direction) is one press and one release")
        check(parser.menuElement(1,usage:usage,id:1) == nil &&
              parser.menuElement(0,usage:usage,id:1) == nil,"decoded \(direction) cannot replay raw events")
        let wheel = direction.wheel(72)
        check(wheel.vertical == [72,-72,0,0][index] && wheel.horizontal == [0,0,72,-72][index],
              "ring \(direction) posts just one scroll axis")
        check(parser.accept(id:1,data:[1,0,code]) == .ringDown(direction) &&
              parser.accept(id:1,data:[1,7,code]) == .ringCancelled &&
              parser.accept(id:1,data:[1,7,0]) == nil &&
              parser.accept(id:1,data:[1,0,0]) == nil &&
              parser.accept(id:1,data:[1,7,0]) == .down &&
              parser.accept(id:1,data:[1,0,0]) == .up,"chord with \(direction) requires a fresh white press")
    }
    var parser = CenterReport()
    var elements = CenterReport()
    check(elements.menuElement(1,usage:0x42,id:1) == .ringDown(.up) &&
          elements.menuElement(1,usage:0x41,id:1) == .ringCancelled &&
          elements.menuElement(0,usage:0x42,id:1) == nil &&
          elements.menuElement(0,usage:0x41,id:1) == nil &&
          elements.menuElement(1,usage:0x41,id:1) == .down &&
          elements.menuElement(1,usage:0x43,id:1) == .cancel &&
          elements.menuElement(0,usage:0x41,id:1) == nil &&
          elements.menuElement(0,usage:0x43,id:1) == nil,"decoded chords in either order never submit")
    check(elements.menuElement(1,usage:0x41,id:1) == .down &&
          elements.menuElement(0,usage:0x41,id:1) == .up,"independent white press works after all elements released")
    check(elements.menuElement(1,usage:0x44,id:1) == .ringDown(.left) &&
          elements.accept(id:1,data:[1,5,0]) == nil &&
          elements.accept(id:1,data:[1,0,0]) == .ringUp &&
          elements.menuElement(0,usage:0x44,id:1) == nil,"late raw takeover produces no second movement")
    check(parser.accept(id:1,data:[1,4,0]) == .ringDown(.down) &&
          parser.accept(id:1,data:[1,3,0]) == .ringCancelled &&
          parser.accept(id:1,data:[1,0,0]) == nil,"require a release to reverse direction")
    check(RingDirection.step(after:0.31) == nil && RingDirection.step(after:0.33) == 10 &&
          RingDirection.step(after:2) == 25 && RingDirection.step(after:8) == nil,
          "a held ring ramps after the tap and fails closed if release goes missing")
    let w = CGRect(x:-1200,y:0,width:1200,height:800)
    let pointer = CGPoint(x:-1160,y:310)
    let area = RingArea(window:w,chat:true,composer:CGRect(x:-940,y:600,width:480,height:120))
    let center = CGPoint(x:-700,y:330)
    check(area.anchor(for:.up,pointer:pointer) == center && area.anchor(for:.right,pointer:pointer) == center,
          "Codex split chat uses composer column even with pointer in sidebar")
    let table = CGPoint(x:-820,y:240)
    check(area.anchor(for:.right,pointer:table) == table && area.anchor(for:.up,pointer:table) == center,
          "horizontal scroll prefers a hovered table inside the conversation")
    let ordinary = RingArea(window:w,chat:false,composer:nil)
    check(ordinary.anchor(for:.down,pointer:pointer) == pointer &&
          ordinary.anchor(for:.left,pointer:CGPoint(x:100,y:50)) == nil,
          "ordinary app follows pointer in foreground window only")
}

private func testWhiteReleaseOrder() {
    let unit = RemoteAudioManager(log:DiagnosticLogger())
    unit.control(Data([0x0b,1,0,2,3,0,160]),at:0)
    unit.centerTest = true
    var commands:[String] = []
    unit.send = { _,tag in commands.append(tag);return true }
    var results:[String] = []
    unit.onEnd = { results.append($0) }
    func hold(_ t:Double) {
        unit.center(.down,at:t)
        unit.tick(at:t+3.04)
        unit.control(Data([4,0,2,0]),at:t+3.494)
        for i in 0..<175 { unit.audio(Data(repeating:0x19,count:160),at:t+3.659+Double(i)*0.020) }
    }
    hold(1)
    unit.control(release,at:8.154)
    unit.audio(packet,at:8.16)
    check(unit.centerBusy && results.isEmpty && unit.metrics.frames == 175,
          "A0 host STOP 02 freezes 175 frames and waits for the independent HID release")
    unit.center(.up,at:8.17)
    check(!unit.centerBusy && commands == ["center_open"] && results == ["release"] &&
          unit.centerTestSummary.contains("已关麦"),"A0 stop before key up finalizes once without redundant MIC_CLOSE")
    hold(10); unit.center(.up,at:17.15);unit.control(release,at:17.22)
    check(results == ["release","release"] && commands.last == "center_close",
          "A0 foreground diagnostic also accepts a matched release after the HID edge")
    hold(20);unit.control(release,at:27.15);unit.tick(at:27.7);unit.center(.up,at:27.8)
    check(results.last == "center_interrupted" && !unit.centerBusy,"STOP alone cannot confirm a center release")
    hold(30);unit.control(release,at:37.15);unit.center(.cancel,at:37.2);unit.center(.up,at:37.21)
    check(results.last == "center_cancelled" && !unit.centerBusy,"HID conflict cancels an early remote stop")
    unit.centerTest = false
    hold(40);unit.control(release,at:47.15);unit.center(.up,at:47.16)
    check(results.last == "center_interrupted" && results.count == 5,"button STOP 02 never authorizes delivery to an AI")
}

private func testAppKeys() {
    var p = CenterReport()
    func key(_ code:UInt8,_ t:Double,_ second:UInt8 = 0) -> CenterReport.Edge? {
        p.accept(id:1,data:[1,code,second],at:t)
    }
    var holds = CenterReport()
    func netflix(_ code:UInt8,_ t:Double,_ other:UInt8 = 0) -> CenterReport.Edge? {
        holds.accept(id:1,data:[1,code,other],at:t)
    }
    check(netflix(15,1)==nil && netflix(0,2.99) == .ignoredShortcut(.netflix),
          "a Netflix press shorter than two seconds cannot save a relay choice")
    check(netflix(15,4)==nil && netflix(15,5)==nil && netflix(15,6)==nil &&
          netflix(0,6) == .netflixHeld(since:4) && netflix(0,6.1)==nil,
          "a two-second Netflix hold fires exactly on release with original timestamp")
    check(netflix(15,7)==nil && netflix(0,12.1) == .ignoredShortcut(.netflix),
          "stale Netflix releases cannot authorize a relay")
    check(netflix(15,14)==nil && netflix(15,16,7) == .cancel && netflix(0,16.5)==nil,
          "overlapping center and Netflix presses cannot authorize or submit")
    check(key(15,1) == nil && key(15,1.1) == nil && key(0,1.2) == .shortcut(.netflix) &&
          key(0,1.21) == nil, "Netflix activates only once after an isolated short press")
    check(key(14,1.3) != .shortcut(.youtube) && key(0,1.45) == nil &&
          key(0,2,14) == nil && key(0,2.2) == .shortcut(.youtube), "YouTube cooldown and second array slot")
    check(key(14,3) == nil && key(0,5) == .ignoredShortcut(.youtube) &&
          key(15,6) == nil && key(0,6.01) == .ignoredShortcut(.netflix),
          "long and bouncing app key presses are ignored")
    check(key(15,7) == nil && key(7,7.1) == .cancel && key(7,7.2) == nil && key(0,7.3) == nil,
          "a shortcut followed by a held center cannot confirm a draft")
    check(key(7,8) == .down && key(14,8.1) == .cancel && key(0,8.2) == nil,
          "an app key cannot turn a center press into a tap")
    check(key(14,9,15) == .other && key(15,9.1) == nil && key(0,9.2) == nil,
          "simultaneous app keys cannot switch windows")
    check(key(15,10) == nil && key(0,10.75) == .shortcut(.netflix) &&
          key(7,12) == .down && key(0,12.75) == .up &&
          !RemoteAudioManager.centerTapSeconds.contains(0.75),
          "a slower Netflix release can switch without relaxing white confirmation timing")
    check(key(10,13) == nil && key(10,13.1) == nil && key(0,13.2) == .shortcut(.home) &&
          key(0,13.21) == nil, "A0 Home triggers exactly once on a complete release")
    check(key(10,13.3) == .other && key(0,13.4) == nil &&
          key(0,14,10) == nil && key(0,14.2) == .shortcut(.home),
          "Home ignores bounce and accepts a fresh tap in either array slot")
    check(key(10,15) == nil && key(0,16.2) == .ignoredShortcut(.home) &&
          key(10,17) == nil && key(0,17.01) == .ignoredShortcut(.home),
          "Home ignores long holds and noisy pulses")
    check(key(10,18) == nil && key(10,18.1,7) == .cancel && key(7,18.2) == nil &&
          key(0,18.3) == nil && key(11,19) == .backDown && key(10,19.1) == .backCancelled &&
          key(0,19.2) == nil, "Home mixed with white or back cannot confirm, undo or switch")
    check(key(10,20) == nil && p.accept(id:1,data:[0,0],at:20.2) == .cancel &&
          key(0,20.3) == nil && key(17,21) == .bottomDown(.source) && key(0,21.2) == .bottomUp(.source),
          "Home requires a full release and the source button is independent")
    let apps = [ChatTarget.skyBundle, "com.apple.Terminal", ChatTarget.codexBundle, "com.google.Chrome"]
    check(ChatTarget.nextAI(available:apps,current:ChatTarget.codexBundle) == "com.google.Chrome" &&
          ChatTarget.nextAI(available:apps,current:"com.google.Chrome") == ChatTarget.skyBundle &&
          ChatTarget.nextAI(available:apps,current:ChatTarget.skyBundle) == ChatTarget.codexBundle,
          "cycle only the known running AI targets in stable order")
    check(ChatTarget.nextAI(available:[],current:nil) == nil &&
          ChatTarget.nextAI(available:["com.openai.chat"],current:"com.openai.chat") == nil &&
          ChatTarget.nextAI(available:apps,current:"com.apple.Terminal") == ChatTarget.codexBundle,
          "skip unavailable apps, current-only selection and non-AI windows")
}

private func testBackMinimize() {
    var parser = CenterReport()
    func report(_ a:UInt8, _ b:UInt8 = 0) -> CenterReport.Edge? {
        parser.accept(id:1,data:[1,a,b],at:1)
    }
    check(report(11) == .backDown && report(11) == nil && report(0) == .backUp && report(0) == nil,
          "A0 back down, repeats and one all-up produce only one pair")
    check(report(0,11) == .backDown && report(11) == nil && report(0) == .backUp,
          "back accepts either A0 slot")
    check(report(0x11) == .bottomDown(.source) && report(0) == .bottomUp(.source) && report(5) == .ringDown(.left) && report(0) == .ringUp,
          "source and D-pad left cannot request minimize")
    check(report(11,7) == .other && report(11) == nil && report(0) == nil,
          "chord cannot arm minimize when center is lifted")
    check(report(11) == .backDown && report(7) == .backCancelled && report(7) == nil && report(0) == nil,
          "back interrupted by center neither minimizes nor confirms")
    check(report(11) == .backDown && report(15) == .backCancelled && report(11) == nil && report(0) == nil,
          "switch key cancels minimize until all keys are released")
    check(report(11) == .backDown && parser.accept(id:2,data:[2,0,0]) == .backCancelled && report(0) == nil,
          "release from a different collection never completes back")
    check(report(11) == .backDown && parser.accept(id:1,data:[1,0]) == .backCancelled && report(0) == nil,
          "missing release byte cannot complete back")
    check(parser.accept(id:1,data:[1,11]) == .other && report(0) == nil,
          "short reports cannot start back")
    check(report(11) == .backDown && parser.menuPick(1,id:1) == nil && report(0) == .backUp,
          "decoded duplicate of an already raw collection stays ignored")
    var decoded = CenterReport()
    check(decoded.accept(id:1,data:[1,11,0]) == .backDown && decoded.menuPick(1,id:2) == .backCancelled &&
          decoded.accept(id:1,data:[1,0,0]) == nil, "independent decoded center cancels a pending minimize")

    typealias M = BackMinimizeGesture.Mode
    var hold = BackMinimizeGesture()
    func finish(_ duration:Double, from:M = .live(123), to:M = .live(123)) -> BackMinimizeGesture.Result {
        hold.begin(from,at:10)
        return hold.finish(to,at:10+duration)
    }
    check(finish(0.2) == .tap(123) && finish(0.03) == .ignored && finish(0.4) == .ignored && finish(0.999) == .ignored,
          "one short back gesture is distinct from the cancel interval and minimize")
    check(finish(0.2,from:.live(123),to:.live(124)) == .ignored && finish(0.2,from:.test,to:.test) != .tap(123),
          "a different app and foreground diagnostics never authorize undo")
    check(finish(1) == .request(123) && hold.finish(.live(123),at:12.1) == .ignored,
          "exactly one second authorizes one minimize request for the original PID")
    check(finish(2.1,from:.live(123),to:.live(124)) == .ignored, "front process must still match")
    check(finish(2.5,from:.off) == .ignored && finish(2.5,to:.off) == .ignored,
          "disabled at either end denies minimize")
    check(finish(2.5,from:.test,to:.test) == .test(2.5) &&
          finish(2.5,from:.test) == .ignored && finish(2.5,to:.test) == .ignored,
          "foreground test reports duration but cannot authorize a live minimize")
    check(finish(-1) == .ignored && finish(8.01) == .ignored && finish(.infinity) == .ignored && finish(.nan) == .ignored,
          "late, reversed and invalid releases ignored")
    hold.begin(.live(123),at:1)
    hold.cancel()
    check(hold.finish(.live(123),at:3) == .ignored, "switch away and back, disconnect or mode change disarms")
    let unit = RemoteAudioManager(log:DiagnosticLogger())
    var requests = 0
    unit.send = { _,_ in requests += 1; return true }
    unit.onCenterTap = { _ in requests += 1 }
    unit.center(.backDown,at:1); unit.center(.backUp,at:3); unit.center(.backCancelled,at:4)
    check(!unit.centerBusy && requests == 0, "back edges cannot start recording or confirm a draft")
}

private func testWhiteShortPress() {
    let unit = RemoteAudioManager(log:DiagnosticLogger())
    unit.control(caps,at:0)
    unit.centerTest = true
    var parser = CenterReport()
    var taps = [Double]()
    unit.onCenterTap = { taps.append($0) }
    unit.onCenterHold = { fatalError("a tap cannot trigger a hold") }
    unit.send = { _,_ in fatalError("unexpected microphone request") }
    func frame(_ bytes:[UInt8],_ t:Double) {
        if let edge = parser.accept(id:1,data:bytes,at:t) { unit.center(edge,at:t) }
    }
    func press(_ t:Double,_ duration:Double) {
        frame([1,7,0],t); frame([1,0,0],t+duration)
    }
    press(1,0.20)
    check(taps == [1],"white normal isolated press succeeds")
    press(2,0.030)
    check(taps == [1,2],"0110 complete 30 ms white press counts once without microphone")
    frame([1,0,0],2.031)
    press(2.05,0.030)
    check(taps == [1,2],"A0 white duplicate release and second fast tap cannot repeat the action")
    press(3,0.024)
    frame([1,7],4); frame([1,0,0],4.03)
    frame([1,7,0],5); frame([1,0],5.03)
    frame([1,7,0],6); frame([1,7,4],6.01); frame([1,0,0],6.03)
    frame([1,7,0],7); frame([1,7,0],7.58); frame([1,0,0],7.61)
    unit.center(.down,at:8); unit.center(.up,at:8.030)
    check(taps == [1,2] && !unit.centerBusy,"A0 white bounce, partial pair, chord, long repeat and fallback cannot become fast clicks")
    for i in 0..<1000 {
        let down = 10.0 + 2 * Double(i) // Never overlap the 500 ms release guard.
        let duration = Double([25,30,39,40,120,200,599,600][i % 8])/1000
        frame([1,0,7],down); frame([1,0,7],down+0.01)
        frame([1,0,0],down+duration); frame([1,0,0],down+duration+0.001)
    }
    check(taps.count == 1002 && Set(taps).count == taps.count,"1000 A0 white presses including boundary times and repeated reports each count once")
    press(2009,0.15)
    check(taps.count == 1002 && unit.centerStatus.contains("重复"),"white tap cooldown still rejects a second press")
    press(2012,0.012)
    check(unit.centerStatus.contains("12 毫秒") && unit.centerStatus.contains("太短"),"white tap feedback distinguishes short bounce with measured duration")
    press(2013,0.72)
    check(unit.centerStatus.contains("720 毫秒") && unit.centerStatus.contains("过长"),"white tap feedback distinguishes excessive duration")
}

private func testCenter0110() {
    var parser = CenterReport()
    let input = RemoteAudioManager(log:DiagnosticLogger())
    input.control(caps,at:0)
    input.centerTest = true
    var sent = [Data]()
    var taps = 0, holds = 0
    input.onCenterTap = { _ in taps += 1 }
    input.onCenterHold = { holds += 1 }
    input.send = { command,_ in sent.append(command); return true }
    func report(_ key:UInt8, _ t:Double) {
        if let edge = parser.accept(id:1,data:[1,key,0]) { input.center(edge,at:t) }
    }
    report(7,1); report(7,1.1); report(0,1.2); report(0,1.21)
    check(taps == 1 && holds == 0 && sent.isEmpty,"0110 tap is recognized once without opening audio")
    report(7,2); input.tick(at:4.99)
    check(sent.isEmpty && input.centerStatus.contains("测试收音"),"0110 foreground test waits for the full three seconds")
    input.tick(at:5); input.tick(at:5.05)
    check(holds == 1 && sent == [Data([12,0])],"0110 hold opens a single host stream")
    input.control(Data([4,0,2,0]),at:5.06)
    let frame = Data(repeating:0x19,count:160)
    for i in 0..<50 { input.audio(frame,at:5.1+Double(i)*0.02) }
    report(0,6.1); input.audio(frame,at:6.11)
    check(input.centerBusy && sent.last == Data([13,0]) && input.metrics.frames == 50,
          "0110 release stops sampling before the close acknowledgement")
    input.control(Data([0,0]),at:6.12)
    check(input.centerTestSummary.contains("50/50") && input.centerTestSummary.contains("已关麦")
          && input.metrics.pcm == 1 && !input.centerBusy && taps == 1,
          "0110 summary reports the 160-byte frames and confirmed close, no tap")
    report(7,7); input.tick(at:10); input.tick(at:11.7); report(0,12)
    check(!input.centerTestSummary.contains("50/50") && !input.centerBusy && taps == 1,
          "a failed host opening never borrows the previous take")
    input.centerTest = false
    input.centerRecords = true
    report(7,14); report(0,14.22)
    check(taps == 2 && !input.centerBusy && holds == 2,"0110 recording option leaves tap dispatch separate from hold")
    input.onCenterTap = nil
    input.onCenterHold = nil
}

private func testBottomKeys() {
    for key in [BottomKey.power, .source] {
        var parser=CenterReport()
        func input(_ a:UInt8,_ b:UInt8=0)->CenterReport.Edge? {
            parser.accept(id:1,data:[1,a,b],at:10)
        }
        check(input(0,key.rawValue) == .bottomDown(key) && input(key.rawValue)==nil &&
              input(0) == .bottomUp(key) && input(0)==nil,key.label+" fires only on matching release")
        check(!key.accepts(down:1,up:1+key.minimum-0.001) && key.accepts(down:1,up:1+key.minimum) &&
              !key.accepts(down:1,up:9.1) && !key.accepts(down:5,up:1) &&
              !key.accepts(down:1,up:.infinity),key.label+" rejects short and stale releases")
        check(input(key.rawValue) == .bottomDown(key) && input(key.rawValue,7) == .cancel &&
              input(7)==nil && input(0)==nil,key.label+" chording with white cannot quit, forget or send")
        check(input(key.rawValue) == .bottomDown(key) && parser.accept(id:2,data:[2,0,0],at:12) == .cancel &&
              input(0)==nil,key.label+" cannot be released by another collection")
        check(input(key.rawValue) == .bottomDown(key) && parser.accept(id:1,data:[0,0],at:12) == .cancel &&
              input(0)==nil,key.label+" requires a complete A0 release")
        check(parser.accept(id:1,data:[1,key.rawValue],at:14) == .other &&
              input(0)==nil && parser.accept(id:1,data:[1,key.rawValue,0]) == .other &&
              input(0)==nil,key.label+" ignores incomplete or untimed reports")
    }
}
