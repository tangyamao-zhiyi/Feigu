import Foundation
import AppKit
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
    check(sequence == GuideButton.allCases && guide.button == .black,"guide covers all eleven controls and loops")
    check(GuidePlayback.interval * sequence.count == .seconds(44),"eleven guide screens take 44 seconds")
    guide.move(-1)
    check(guide.button == .volume && guide.playing,"back arrow wraps without pausing playback")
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
    testMissionControlNavigation()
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

private func testMissionControlNavigation() {
    let bounds = CGRect(x:100,y:100,width:200,height:200)
    let pointer = CGPoint(x:180,y:190)
    check(RingDirection.up.pointerDestination(from:pointer,in:bounds,step:34)==CGPoint(x:180,y:156) &&
          RingDirection.down.pointerDestination(from:pointer,in:bounds,step:34)==CGPoint(x:180,y:224) &&
          RingDirection.left.pointerDestination(from:pointer,in:bounds,step:34)==CGPoint(x:146,y:190) &&
          RingDirection.right.pointerDestination(from:pointer,in:bounds,step:34)==CGPoint(x:214,y:190),
          "the chat pointer moves along all four axes in screen coordinates")
    check(RingDirection.right.pointerDestination(from:CGPoint(x:290,y:180),in:bounds,step:34)==CGPoint(x:298,y:180),
          "the chat pointer stays inside the original window")
    check(RingDirection.right.pointerDestination(from:CGPoint(x:298,y:180),in:bounds,step:64)==CGPoint(x:298,y:180),
          "a held pointer against the right edge does not jump to the center")
    let original = CGRect(x:16,y:30,width:1400,height:900)
    let proxy = CGRect(x:17,y:32,width:520,height:334)
    let anotherWindow = CGRect(x:604,y:32,width:520,height:334)
    let identifier = "com.example.app.space.2"
    check(MissionControlNavigation.sameThumbnail(identifier:identifier,title:"Document",bounds:original,
                                                 otherIdentifier:identifier,otherTitle:"Document",otherBounds:proxy),
          "two system representations of the same thumbnail count as one")
    check(!MissionControlNavigation.sameThumbnail(identifier:identifier,title:"Document",bounds:original,
                                                  otherIdentifier:identifier,otherTitle:"Document",otherBounds:anotherWindow),
          "same-title windows of the same app remain separate selections")
    let layout = [CGRect(x:10,y:20,width:740,height:440),
                  CGRect(x:460,y:470,width:170,height:100),
                  CGRect(x:840,y:300,width:200,height:100)]
    check(MissionControlNavigation.next(.left,from:2,in:layout.map(MissionControlNavigation.anchor),frames:layout)==0,
          "left chooses a large window overlapping the same row rather than the offset lower window")
    // A large browser ends just above the active editor. The much smaller
    // Finder window starts lower but its bottom is farther from the editor.
    let desktop = [CGRect(x:558,y:602,width:920,height:532),
                   CGRect(x:19,y:56,width:921,height:532),
                   CGRect(x:1180,y:233,width:330,height:157),
                   CGRect(x:19,y:1150,width:576,height:323),
                   CGRect(x:1892,y:383,width:921,height:532)]
    func move(_ direction:RingDirection, _ current:Int?, _ frames:[CGRect]) -> Int? {
        MissionControlNavigation.next(direction,from:current,in:frames.map(MissionControlNavigation.anchor),frames:frames)
    }
    for scale:CGFloat in [0.65,1,1.5] {
        let frames = desktop.map { $0.applying(CGAffineTransform(scaleX:scale,y:scale)).offsetBy(dx:-2000,dy:120) }
        check(move(.up,0,frames)==1 && move(.left,0,frames)==1,
              "an adjacent upper-left browser wins over the smaller, farther Finder and the lower slide deck")
        check(move(.up,nil,frames)==1 && move(.left,nil,frames)==1,
              "with no native selection, Up and Left start at the upper-left instead of the opposite edge")
        check(move(.down,1,frames)==0 && move(.down,0,frames)==3 && move(.right,1,frames)==2,
              "the editor, lower slides and upper Finder remain reachable")
    }
    // Bottom right of a crowded overview. AX can report the original window
    // size while the origin is already at the scaled thumbnail position.
    let store = CGRect(x:1214,y:1040,width:324,height:198)
    let browser = CGRect(x:2048,y:1045,width:492,height:404)
    let editor = CGRect(x:1548,y:627,width:698,height:403)
    let slides = CGRect(x:1336,y:1252,width:435,height:246)
    let settings = CGRect(x:1787,y:1182,width:205,height:317)
    let panel = CGRect(x:1910,y:1051,width:138,height:108)
    for factor:CGFloat in [1,1.1,1.5,2,3.67] {
        let boxes = [store,browser,editor,slides,settings,panel].map {
            CGRect(origin:$0.origin,size:CGSize(width:$0.width*factor,height:$0.height*factor))
        }
        let corner = Array(boxes.prefix(3))
        check(move(.down,2,corner)==1 && move(.right,0,corner)==1,
              "a diagonal neighbour cannot block the browser below the editor or right of the store (x\(factor))")
        let right = move(.right,0,boxes)
        check(move(.down,2,boxes)==1 && move(.right,4,boxes)==1 && move(.right,5,boxes)==1 &&
              (right==1 || right.flatMap { move(.right,$0,boxes) }==1),
              "the lower-right browser stays within two right taps without detouring to the slides (x\(factor))")
    }
    let mixed = [store,browser,editor,slides,settings,panel,CGRect(x:1815,y:500,width:228,height:407)]
    check(move(.down,2,mixed)==1 && move(.down,4,Array(mixed.reversed()))==5 && move(.up,1,mixed)==2,
          "an oversize calculator above the editor cannot obstruct movement below it in either AX order")
    let narrow = [CGRect(x:0,y:0,width:400,height:200),CGRect(x:420,y:20,width:55,height:93),
                  CGRect(x:500,y:0,width:780,height:480)]
    check(move(.right,0,narrow)==1 && move(.right,1,narrow)==2,
          "a small window directly in the path remains selectable before a larger window")
    let displays = [CGRect(x:0,y:25,width:2560,height:1485),CGRect(x:-1440,y:0,width:1440,height:900)]
    let edge = CGRect(x:-200,y:720,width:800,height:400)
    check(MissionControlNavigation.visibleThumbnail(edge,on:displays)==CGRect(x:-200,y:720,width:200,height:100)
          && MissionControlNavigation.visibleThumbnail(browser,on:displays)==browser,
          "only oversized frames are fitted to the display containing their origin")
    // Two different Chrome windows flank the editor. In a live 26-entry
    // overview a Finder entry began 246 pt across and 18 pt into the editor.
    // Use the actual geometry, without any document titles or window handles.
    let measured = [
        CGRect(x:1199,y:377,width:680,height:393), // upper browser
        CGRect(x:2052,y:676,width:479,height:393), // right browser
        CGRect(x:1180,y:787,width:680,height:393), // editor
        CGRect(x:1476,y:242,width:244,height:116), // visible Finder
        CGRect(x:1903,y:431,width:237,height:229), // visible Finder
        CGRect(x:2153,y:1085,width:314,height:192),
        CGRect(x:1497,y:1196,width:425,height:239),
        CGRect(x:1937,y:1210,width:200,height:286),
        CGRect(x:734,y:729,width:425,height:239),
        CGRect(x:1426,y:805,width:1116,height:693)
    ]
    let ids = ["x.space.4","finder.space.4","finder.space.5"] +
        ["chrome","chrome","codex","finder","finder","store","slides","settings","slides"].map { $0+".space.1" }
    let all = [CGRect(x:18,y:79,width:1396,height:754),measured[9],
               CGRect(x:628,y:609,width:1669,height:853)] + measured.prefix(9)
    func visible(_ names:[String], _ selected:Int?, _ count:Int, _ owner:String? = nil) -> [Int] {
        MissionControlNavigation.visibleIndices(names,selected:selected,count:count,activeOwner:owner)
    }
    let current = visible(ids,2,3)
    check(current == Array(3..<ids.count),"the selected third desktop is space 1, regardless of ID or frame order")
    let onScreen = current.map { all[$0] }
    check(move(.down,0,onScreen)==2 && move(.left,1,onScreen)==2,
          "both browsers lead to the editor instead of a Finder marker in its content")
    check(move(.up,2,onScreen)==0 && move(.right,2,onScreen)==1,
          "the editor reaches the two visible browser windows in their respective directions")
    check(move(.up,0,onScreen)==3 && move(.right,0,onScreen)==4,
          "both visible Finder thumbnails remain selectable")
    check(visible(ids,0,3)==[0,1] && visible(ids,1,3)==[2],
          "a desktop with a single real Finder window is selectable even when other desktops have more windows")
    let repeated = ["chrome.space.4","chrome.space.1"]
    check(visible(repeated,0,2)==[0] && visible(repeated,1,2)==[1] &&
          !MissionControlNavigation.sameThumbnail(identifier:repeated[0],title:"Tab",bounds:original,
              otherIdentifier:repeated[1],otherTitle:"Tab",otherBounds:original),
          "a fresh confirmation cannot match an identical browser title and location on a different desktop")
    check(visible(["app.space.91","x.space.91","app.space.2"],1,2)==[2],
          "the selected desktop follows the system list, independent of numbering")
    check(visible(["old.space.4","editor.space.1"],2,3,"editor")==[1] &&
          visible(["x.space.4","editor.space.1","y.space.4"],nil,3,"editor")==[1],
          "an unambiguous active owner identifies the desktop with empty or interleaved groups")
    check(visible(["x.space.4","x.space.1"],2,3,"x").isEmpty &&
          visible(["x.space.4","x.space.1"],nil,2).isEmpty,
          "ambiguous desktop IDs never select a different desktop by guessing")
    check(visible(["a","b"],nil,0)==[0,1] && visible(["a.space.7","b.space.7"],nil,0)==[0,1],
          "single-desktop and legacy grouped layouts keep their windows")
    check(MissionControlNavigation.uniqueHover(at:CGPoint(x:1500,y:840),in:onScreen)==2 &&
          MissionControlNavigation.uniqueHover(at:CGPoint(x:1500,y:840),in:measured)==nil &&
          MissionControlNavigation.uniqueHover(at:CGPoint(x:10,y:10),in:onScreen)==nil,
          "when AX hits a hidden desktop, only one visible thumbnail can become the navigation origin")
    check(MissionControlNavigation.windowTitle("Example - Google Chrome",browserBundle:"com.google.Chrome")=="Example" &&
          MissionControlNavigation.windowTitle("Example - Google Chrome",browserBundle:"com.openai.codex")=="Example - Google Chrome",
          "browser window title fallback removes only its own browser suffix")
    check(RingDirection.left.pointerRepeatStep(elapsed:0.4)>RingDirection.right.pointerRepeatStep(elapsed:0.4) &&
          RingDirection.right.pointerRepeatStep(elapsed:0.4)==48,
          "left pointer hold is faster while right keeps its existing speed")
    let first = MissionControlNavigation.anchor(in:CGRect(x:16,y:30,width:1400,height:900))
    let samePosition = MissionControlNavigation.anchor(in:CGRect(x:16,y:30,width:900,height:500))
    check(first == samePosition,"large AX window sizes do not move the thumbnail anchor")
    let marker = CGRect(x:920,y:500,width:94,height:66)
    let ownBundle = "local.aivoiceremote.capture"
    func isInternal(_ identifier:String,_ title:String,_ bounds:CGRect) -> Bool {
        MissionControlNavigation.isInternalThumbnail(identifier:identifier,title:title,bounds:bounds,
                                                      ownBundle:ownBundle,ownWindowTitle:"飞咕 · Test",overlayBounds:marker)
    }
    check(isInternal(ownBundle+".space.2","",marker) &&
          isInternal("",MissionControlNavigation.selectionOverlayID,marker) &&
          isInternal("","",marker),
          "the named marker, its anonymous fixed-position proxy and other Feigu panels cannot be selected")
    check(!isInternal(ownBundle+".space.2","飞咕 · Test",bounds) &&
          !isInternal("com.google.Chrome.space.2","New Tab",marker) &&
          !isInternal("","",marker.offsetBy(dx:30,dy:0)),
          "Feigu's main window and neighboring real windows remain selectable")
    let points = [CGPoint(x:30,y:40),CGPoint(x:320,y:65),CGPoint(x:55,y:300),CGPoint(x:340,y:320)]
    check(MissionControlNavigation.next(.right,from:0,in:points)==1 &&
          MissionControlNavigation.next(.left,from:3,in:points)==2,
          "Mission Control moves horizontally between adjacent windows")
    check(MissionControlNavigation.next(.down,from:0,in:points)==2 &&
          MissionControlNavigation.next(.up,from:3,in:points)==1,
          "Mission Control moves vertically between adjacent windows")
    check(MissionControlNavigation.next(.up,from:0,in:points)==0 &&
          MissionControlNavigation.next(.down,from:3,in:points)==3 &&
          MissionControlNavigation.next(.right,from:nil,in:[]) == nil,
          "vertical navigation stays at the edge and handles an empty overview")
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
              element.accept(id:2,data:[0,0,0]) == nil &&
              element.menuElement(0,usage:usage,id:1) == .ringUp,"decoded-only Consumer \(direction) produces one edge pair")
        var interleaved = CenterReport()
        check(interleaved.accept(id:1,data:[1,code,0]) == .ringDown(direction) &&
              interleaved.accept(id:2,data:[2,0,0,0]) == nil &&
              interleaved.accept(id:2,data:[0,0]) == nil &&
              interleaved.accept(id:1,data:[1,0,code]) == nil &&
              interleaved.accept(id:2,data:[2,0,0]) == nil &&
              interleaved.accept(id:1,data:[1,0,0]) == .ringUp &&
              interleaved.accept(id:1,data:[1,0,0]) == nil,
              "neutral report 2 never releases a held report 1 direction \(direction)")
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
    for report:[UInt8] in [[2,0xe2,0,0],[0x41,0],[2,0,0,1],[0],[0,0,0,0]] {
        var mixed = CenterReport()
        check(mixed.accept(id:1,data:[1,5,0]) == .ringDown(.left) &&
              mixed.accept(id:2,data:report) == .ringCancelled &&
              mixed.accept(id:1,data:[1,7,0]) == nil &&
              mixed.accept(id:1,data:[1,0,0]) == nil,
              "another button or invalid consumer packet cancels a hold without submitting")
    }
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
    check(key(14,3) == nil && key(0,5) == .shortcutHeld(.youtube) &&
          key(15,6) == nil && key(0,6.01) == .ignoredShortcut(.netflix),
          "a YouTube hold is distinct from quick or bouncing app key taps")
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
    check(key(10,13) == .homeDown && key(10,13.1) == nil && key(0,13.2) == .shortcut(.home) &&
          key(0,13.21) == nil, "A0 Home triggers exactly once on a complete release")
    check(key(10,13.215) == nil && key(0,13.23) == nil &&
          key(0,13.3,10) == .homeDown && key(0,13.4) == .shortcut(.home),
          "Home ignores bounce but accepts the second tap in the other slot")
    check(key(10,15) == .homeDown && key(0,16.2) == .shortcutHeld(.home) &&
          key(10,17) == .homeDown && key(0,17.01) == .ignoredShortcut(.home),
          "Home distinguishes the pointer toggle from short or noisy taps")
    check(key(10,18) == .homeDown && key(10,18.1,7) == .cancel && key(7,18.2) == nil &&
          key(0,18.3) == nil && key(11,19) == .backDown && key(10,19.1) == .backCancelled &&
          key(0,19.2) == nil, "Home mixed with white or back cannot confirm, undo or switch")
    check(key(10,20) == .homeDown && p.accept(id:1,data:[0,0],at:20.2) == .cancel &&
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
    // Inspect the pair locally without posting anything to the user's Mac.
    for (key,code) in [(MacSoundKey.mute,7),(.louder,0),(.quieter,1)] {
        guard let (down,up) = key.events() else { check(false,"Mac output key creation"); continue }
        for (raw,flags) in [(down,0xa00),(up,0xb00)] {
            let event = NSEvent(cgEvent:raw)
            check(event?.type == .systemDefined && event?.subtype.rawValue == 8 &&
                  event?.data1 == ((code << 16) | flags) && event?.data2 == -1,
                  "\(key) builds a complete system media event")
        }
    }
    check(BottomKey.switchesApp(down:10,up:10.16) &&
          !BottomKey.switchesApp(down:10,up:10.6) &&
          !BottomKey.switchesApp(down:10,up:11) &&
          !BottomKey.switchesApp(down:10,up:.infinity),
          "source tap switches apps and cannot overlap the quit hold")
    for key in [VolumeZoom.increase,.decrease] {
        var parser = CenterReport()
        func volume(_ first:UInt8,_ second:UInt8=0) -> CenterReport.Edge? {
            parser.accept(id:1,data:[1,first,second],at:10)
        }
        check(volume(key.rawValue) == .zoom(key) && volume(0,key.rawValue)==nil &&
              volume(0) == .zoomUp && volume(0)==nil,
              "volume zoom emits only one complete press and release")
        check(volume(key.rawValue) == .zoom(key) && volume(key.rawValue,7) == .cancel &&
              volume(7)==nil && volume(0)==nil && volume(7) == .down,
              "volume and center chords cannot zoom or arm a send")
    }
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
