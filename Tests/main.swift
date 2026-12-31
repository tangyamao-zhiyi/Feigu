import Foundation

func check(_ ok: @autoclosure ()->Bool, _ label: String, line: Int = #line) {
    guard ok() else { print("FAIL line \(line): \(label)"); exit(1) }
    print("PASS \(label)")
}
let caps = Data([0x0b,1,0,2,3,0,247])
let packet = Data(repeating: 0x19, count:128)
let release = Data([0,2])
func start(_ id: UInt8) -> Data { Data([4,3,2,id]) }
let log = DiagnosticLogger()
let probe = RemoteAudioManager(log:log)
var tx = [Data]()
probe.send = { bytes, _ in tx.append(bytes); return true }
probe.control(caps, at: 0)
check(probe.ready, "v1.0 / hold / 16 kHz handshake")
probe.control(start(25), at: 1)
check(probe.phase == .waiting, "START alone does not confirm audio")
let realtime = CommandLine.arguments.contains("--realtime")
let epoch = ProcessInfo.processInfo.systemUptime
for i in 0..<3900 {
    let target = 0.22 + Double(i)*0.016
    if realtime {
        let delay = epoch + target - ProcessInfo.processInfo.systemUptime
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
    }
    let now = 1 + (realtime ? ProcessInfo.processInfo.systemUptime - epoch : target)
    probe.tick(at:now)
    probe.audio(packet, at:now)
    if i == 70 { check(probe.phase == .receiving && tx.isEmpty, "held past original 1 s timeout with no IME") }
}
let end = realtime ? 1 + ProcessInfo.processInfo.systemUptime - epoch : 63.62
probe.control(release, at:end)
let m = probe.metrics
print("Synthetic ADPCM · pacing=\(realtime ? "wall" : "virtual") · span=\(m.span) pcm=\(m.pcm) samples=\(m.samples) gap=\(m.gap) extends=\(tx.count)")
check(probe.phase == .idle && probe.passedLong && m.samples == 998400 && m.frames == 3900, "60 s data and physical release")
check(tx.count == 15 && tx.allSatisfy{$0 == Data([14,25])}, "4 s extensions scoped to live stream, no MIC_CLOSE")
check(log.entries.filter{$0.event == "packet"}.count == 3900, "one metadata entry per audio notification")
if realtime { exit(0) }
probe.control(release, at:64)
check(probe.streak == 1, "late duplicate STOP counted only once")
for n in 0..<20 {
    let t = 65.0 + Double(n)*2
    probe.control(start(UInt8(n+26)), at:t)
    for j in 0..<64 { probe.audio(packet, at:t + 0.19 + Double(j)*0.016) }
    probe.control(release, at:t+1.218)
}
check(probe.streak == 21 && probe.metrics.frames == 64, "20 more independent press/release cycles")
probe.control(start(80), at:108)
probe.tick(at:109.6)
check(probe.lastReason == "no_first_notification" && tx.last == Data([13,80]) && probe.streak == 0, "no first packet => host closes active stream")
probe.control(Data([0,0]),at:109.7)
check(probe.lastReason == "no_first_notification", "late acknowledgement preserves local cause")
probe.control(start(81),at:110)
probe.audio(Data(),at:110.2)
probe.tick(at:111.6)
check(probe.lastReason == "no_decodable_frame", "empty notification distinguished from silence on BLE")
probe.control(start(82),at:112)
probe.audio(packet,at:112.2)
probe.tick(at:113.41)
check(probe.lastReason == "packet_gap" && tx.last == Data([13,82]), "stalled stream fails closed")
let before = tx.count
probe.control(start(83),at:114)
probe.audio(packet,at:114.1)
probe.control(Data([0,8]),at:115)
check(probe.lastReason == "remote_timeout" && before == tx.count, "remote timeout does not fabricate a host stop")
probe.control(start(84),at:116)
probe.audio(packet,at:116.2)
probe.disconnected(at:117)
check(!probe.ready && probe.phase == .idle && probe.lastReason == "disconnected" && before == tx.count, "disconnect resets negotiation and does not write")
probe.control(caps,at:118)
probe.control(start(85),at:118.1)
probe.audio(packet,at:118.2)
probe.control(start(85),at:118.3)
check(probe.metrics.frames == 1, "duplicate START preserves decoder and metrics")
probe.control(Data([0]),at:118.4)
check(probe.lastReason == "malformed_stop", "missing STOP reason never classified as 0x00")
probe.control(start(86),at:120)
probe.audio(packet,at:120.1)
probe.control(Data([0,0]),at:120.2)
check(probe.lastReason == "external_close", "foreign MIC_CLOSE separated from button release")
probe.control(start(87),at:121)
probe.audio(packet,at:121.2)
probe.audio(packet,at:122.5)
check(probe.lastReason == "packet_gap" && probe.phase == .idle, "late packet cannot hide a timer delay")
probe.control(start(88),at:124)
probe.audio(packet,at:124.2)
probe.control(release,at:185)
check(!probe.metrics.good && probe.streak == 0, "elapsed time alone is insufficient")
probe.control(start(89),at:186)
for i in 0..<65 { probe.audio(Data(repeating:0,count:128),at:186.2 + 0.016*Double(i)) }
probe.control(release,at:187.25)
check(!probe.metrics.good && probe.metrics.peak == 0, "all-zero audio never passes")
let tiny = DiagnosticLogger(capacity:3)
for i in 0...4 { tiny.record(Double(i),"test",0,"index=\(i)") }
check(tiny.dropped == 2 && tiny.entries.first?.time == 2 && tiny.entries.last?.time == 4, "bounded chronological metadata buffer")
let csv = log.csv()
check(csv.contains("no_first_notification") && csv.contains("remote_timeout") && csv.contains("samples=998400") && !csv.contains("1919191919"), "CSV contains timing and totals without payload")
print("PASS offline suite · no live Bluetooth or microphone")

// The independently built capture app adds an explicitly armed, one-shot RAM buffer.
let memory = AudioBufferManager()
memory.begin(rate:16000)
memory.receive([1,2,3])
memory.finish()
check(memory.waveData() == nil, "default path retains no playable audio")
memory.setPreview(true)
memory.begin(rate:8000)
memory.receive([1,-1,0,Int16.min,Int16.max])
check(memory.waveData() == nil, "no replay while capturing")
memory.finish()
let wave = memory.waveData()!
check(wave.prefix(4) == Data("RIFF".utf8) && wave.count == 54 &&
      wave[24] == 0x40 && wave[25] == 0x1f && wave[46] == 0xff && wave[47] == 0xff,
      "one-shot PCM header and little-endian signed samples")
memory.begin(rate:16000)
memory.receive([1])
memory.finish()
check(memory.waveData() == nil && !memory.enabled, "next press clears buffer and disarms preview")
memory.setPreview(true)
memory.begin(rate:8000)
memory.receive(Array(repeating:1,count:720001))
memory.finish()
check(memory.truncated && memory.duration == 90, "RAM preview bounded independent of stream lifetime")
memory.setPreview(false)
check(memory.duration == 0 && memory.waveData() == nil, "clear discards buffer")

let visible = AudioBufferManager()
visible.setPreview(true)
check(visible.enabled,"monitor shows armed before press")
visible.begin(rate:16000)
check(visible.enabled,"monitor remains on when physical START arrives")
visible.receive([32,-6,9])
check(visible.enabled && visible.duration > 0, "monitor remains on while PCM arrives")
visible.finish()
check(!visible.enabled && visible.waveData() != nil,"recording becomes playable only after STOP")

var reference = ADPCMDecoder()
reference.reset(predictor:0,stepIndex:61)
check(reference.decode([0x00]).first == 312, "correct IMA step 61")
reference.reset(predictor:0,stepIndex:87)
check(reference.decode([0x40]).first == 32767, "IMA step 87 saturates on a large positive change")
let empty = AudioBufferManager()
empty.setPreview(true)
empty.begin(rate:16000)
empty.finish()
check(empty.state == .off && empty.clip == nil,"no phantom clip after release without packets")
for rate in [16000,8000] {
    var rng:UInt64 = 1525
    let source: [Int16] = (0..<(rate*3+17)).map { i in
        rng = rng &* 6364136223846793005 &+ 1442695040888963407
        let hiss = Double(rng >> 48) / 64 - 512
        let tone = (rate..<(2*rate)).contains(i) ? 6000 * sin(Double(i) * 2 * Double.pi * 440 / Double(rate)) : 0
        return Int16(tone + hiss)
    }
    let filtered = SpeechFilter.process(source, rate:rate)
    func change(_ range:Range<Int>) -> Double {
        func energy(_ x:[Int16]) -> Double { range.reduce(0.0) { $0+Double(x[$1])*Double(x[$1]) } }
        return 10*log10(energy(filtered)/energy(source))
    }
    let hiss = change((rate/4)..<(rate*3/4))
    let tone = change((rate*5/4)..<(rate*7/4))
    print(String(format:"Synthetic %d Hz: noise %.2f dB, tone region %.2f dB",rate,hiss,tone))
    check(filtered.count == source.count && hiss < -5 && abs(tone) < 1, "noise reduction with stable tone level and duration")
    let silence = [Int16](repeating:0,count:rate)
    check(SpeechFilter.process(silence,rate:rate) == silence,"silence is stable")
    let snap = PreviewClip(rate:rate,samples:source)
    let raw = snap.waveData(reduceNoise:false)
    let processed = snap.waveData(reduceNoise:true)
    check(raw.count == processed.count && raw != processed && snap.waveData(reduceNoise:false) == raw, "A/B playback preserves original PCM")
}

let integration = AudioBufferManager()
let capture = RemoteAudioManager(log:DiagnosticLogger())
capture.onStart = { integration.begin(rate:$0) }
capture.onPCM = { integration.receive($0) }
capture.onEnd = { _ in integration.finish() }
capture.control(caps, at:0)
integration.setPreview(true)
capture.control(start(3),at:1)
check(integration.state == .capturing && capture.phase == .waiting,"armed preview keeps active state before the first notification")
for i in 0..<666 { capture.audio(packet,at:1.2+Double(i)*0.016) }
check(integration.state == .capturing && capture.phase == .receiving && integration.clip == nil,"active for the whole 666-frame reproduction")
capture.control(release, at:11.86)
check(integration.state == .playable && integration.duration == 10.656 && capture.streak == 1,"release offers 10.656 seconds for local comparison")
capture.control(start(4),at:13)
capture.audio(packet,at:13.2)
check(integration.state == .off && integration.clip == nil && integration.duration == 0,"next unarmed press discards clip")
capture.control(release,at:13.4)
check(capture.metrics.issue != nil, "short sessions report the precise unmet check")

let chromeID = "com.google.Chrome"
let chatURL = URL(string:"https://www.doubao.com/chat/123")!
for (bundle,dest) in [(ChatTarget.weChatBundle,ChatTarget.weChat),(ChatTarget.weComBundle,.weCom)] {
    check(ChatTarget.resolve(bundle:bundle,document:nil) == dest && dest.isMessenger,"native messaging app recognized")
    check(ChatTarget.resolve(bundle:bundle,document:chatURL) == nil && ChatTarget.resolve(bundle:bundle+".helper",document:nil) == nil,
          "embedded documents and helper processes cannot send")
    check(!ChatTarget.shortcutOrder.contains(bundle),"personal messaging stays out of the AI rotation")
}
check(ChatTarget.resolve(bundle:chromeID,document:chatURL) == .doubao, "Doubao conversation accepted")
check(ChatTarget.resolve(bundle:"com.apple.Safari",document:URL(string:"https://www.doubao.com/chat/")) == .doubao, "Safari Doubao chat accepted")
check(ChatTarget.resolve(bundle:"com.openai.chat",document:nil) == .chatGPT, "ChatGPT desktop app allowed")
check(ChatTarget.resolve(bundle:"com.openai.codex",document:nil) == .codex, "Codex desktop has its own target")
check(ChatTarget.resolve(bundle:ChatTarget.codexBundle,document:URL(string:"https://chatgpt.com/c/demo")) == .codex, "Codex retains draft policy with embedded ChatGPT document")
check(ChatTarget.resolve(bundle:"com.openai.chat",document:URL(string:"https://chatgpt.com/c/demo")) == .chatGPT, "standalone ChatGPT retains its own route")
check(ChatTarget.resolve(bundle:ChatTarget.skyBundle,document:nil) == .skydive, "Skydive desktop recognized")
check(ChatTarget.resolve(bundle:ChatTarget.skyBundle,document:chatURL) == nil, "Skydive rejects all embedded web areas")
for app in ["com.apple.finder",chromeID,"com.apple.Safari","com.microsoft.edgemac",ChatTarget.codexBundle,"com.openai.chat"] {
    check(!ChatTarget.useSkydive(bundle:app,route:.current),"black key never redirects from "+app)
    check(ChatTarget.useSkydive(bundle:app,route:.skydive),"white center explicitly selects Skydive from "+app)
}
check(ChatTarget.useSkydive(bundle:ChatTarget.skyBundle,route:.current),"black can follow a foreground Skydive")
for title in ["Skydive Launcher","Skydive Composer"] {
    check(ChatTarget.skyEditor(window:title,role:"AXTextArea",description:"Instructions",placeholder:"Control computer"),"Skydive task field in "+title)
}
check(!ChatTarget.skyEditor(window:"Skydive composer backdrop",role:"AXTextArea",description:"Instructions",placeholder:""),"reject Skydive backdrop")
check(!ChatTarget.skyEditor(window:"Skydive Launcher",role:"AXButton",description:"Instructions",placeholder:""),"reject Skydive voice button")
check(!ChatTarget.skyEditor(window:"Skydive Launcher",role:"AXTextArea",description:"Search",placeholder:""),"reject unrecognized Skydive field")
let localTask = URL(string:"app://-/index.html#/thread/demo")
check(ChatTarget.resolve(bundle:"com.openai.codex",document:localTask) == .codex, "Codex local conversation accepted")
check(ChatTarget.resolve(bundle:chromeID,document:localTask) == nil, "browser cannot pretend to be desktop Codex")
for path in ["app://-/index.html#/settings/general","app://-/automations","https://unrelated.example/", "https://www.doubao.com/chat/1"] {
    check(ChatTarget.resolve(bundle:"com.openai.codex",document:URL(string:path)) == nil,"reject non-task Codex page "+path)
}
for label in ["Describe a task","描述任务","Ask Codex","请描述一项任务","Ask for follow-up changes","codex-composer"] {
    check(ChatTarget.isComposer(role:"AXTextArea",hints:[label],codex:true),"Codex prompt "+label)
    check(!ChatTarget.isComposer(role:"AXTextArea",hints:[label],web:.chatGPT),"Codex prompt alone cannot target a website "+label)
}
for bad in ["xterm-helper-textarea","monaco-editor","cm-content","AXSearchField","terminal","密码","自定义指令","automation-prompt","settings"] {
    check(!ChatTarget.isComposer(role:"AXTextArea",hints:[bad,"codex-composer"],codex:true),"Codex rejected "+bad)
}
check(!ChatTarget.isComposer(role:"AXTextField",hints:["codex-composer"],codex:true),"single-line text field is not a Codex composer")
check(ChatTarget.resolve(bundle:chromeID,document:URL(string:"https://chatgpt.com/c/x")) == .chatGPT, "ChatGPT website allowed")
for path in ["/settings","/#settings/Personalization","/codex/tasks","/auth/login","/share/demo"] {
    check(ChatTarget.resolve(bundle:chromeID,document:URL(string:"https://chatgpt.com"+path)) == nil,"reject non-conversation path "+path)
}
for hint in ["prompt-textarea","给豆包发送消息","Ask anything","chat-input-area","有问题尽管问"] {
    check(ChatTarget.isComposer(role:"AXTextArea",hints:[hint]),"recognized chat field "+hint)
}
for hint in ["","自定义指令","代码编辑器","Describe a task","AXSearchField composer","搜索聊天记录","terminal chat-input","AXSecureTextField 发送消息"] {
    check(!ChatTarget.isComposer(role:"AXTextArea",hints:[hint]),"unidentified or conflicting field rejected")
}
check(!ChatTarget.isComposer(role:"AXButton",hints:["发送消息"]),"send button is never an editor")
check(ChatTarget.isComposer(role:"AXTextArea",hints:["输入"],web:.chatGPT,focused:true),"focused voice page textbox on verified ChatGPT web")
check(!ChatTarget.isComposer(role:"AXTextArea",hints:["输入"],web:.chatGPT),"plain label alone not enough for an unfocused field")
check(!ChatTarget.isComposer(role:"AXTextArea",hints:["输入"],focused:true),"plain input label rejected outside verified website")
check(ChatTarget.isComposer(role:"AXGroup",hints:["tiptap ProseMirror ProseMirror-focused"],web:.doubao),"Doubao editable group with nested placeholder")
check(!ChatTarget.isComposer(role:"AXGroup",hints:["tiptap ProseMirror","search"],web:.doubao),"search marker overrides rich editor hint")
for u in ["https://www.doubao.com.evil.invalid/chat/1","http://www.doubao.com/chat/","https://www.doubao.com/" ,"https://www.doubao.com/chatty","https://chatgpt.com@evil.invalid/","https://www.doubao.com:8080/chat","https://other.invalid"] {
    check(ChatTarget.resolve(bundle:chromeID,document:URL(string:u)) == nil,"non-chat destination rejected")
}
check(ChatTarget.resolve(bundle:chromeID,document:nil) == nil && ChatTarget.resolve(bundle:"com.apple.Terminal",document:chatURL) == nil, "unknown origins and unrelated apps rejected")
check((try? ChatTarget.message("  你好，遥控器！ ")) == "你好，遥控器！" && (try? ChatTarget.message(" ？。")) == nil && (try? ChatTarget.message("/command")) == nil,"empty or command-like transcripts blocked")
let utterance = Utterance()
check(!utterance.start(rate:16000,preview:false),"automatic submission is disabled at startup")
utterance.enable(true)
check(!utterance.start(rate:16000,preview:true),"explicit preview takes priority over submission")
let gateSamples = [Int16](repeating:20,count:16000)
var testMetrics = Metrics(rate:16000,notifications:63,frames:63,samples:16000,peak:20)
for reason in ["packet_gap","manual","disconnected","remote_timeout","no_first_notification","external_close","quit","superseded"] {
    _ = utterance.start(rate:16000,preview:false)
    utterance.append(gateSamples)
    check(utterance.finish(reason,metrics:testMetrics) == nil,"cancel transcript on "+reason)
}
_ = utterance.start(rate:16000,preview:false)
utterance.append(gateSamples)
check(utterance.finish("release",metrics:testMetrics)?.samples.count == 16000 && utterance.finish("release",metrics:testMetrics) == nil,"normal release yields one utterance only")
_ = utterance.start(rate:16000,preview:false)
utterance.append(gateSamples)
utterance.enable(false)
check(utterance.finish("release",metrics:testMetrics) == nil,"switching off during hold cancels")
utterance.enable(true)
_ = utterance.start(rate:16000,preview:false)
utterance.append(gateSamples)
testMetrics.gap = 0.8
check(utterance.finish("release",metrics:testMetrics) == nil,"damaged utterance not submitted")
let audioCheck = PreviewClip(rate:16000,samples:(0..<16000).map { Int16(($0*123)%4000) })
let originalWav = audioCheck.waveData(mode:.original)
let gentleWav = audioCheck.waveData(mode:.gentle)
let strongWav = audioCheck.waveData(mode:.strong)
check(originalWav.count == gentleWav.count && gentleWav.count == strongWav.count && gentleWav != strongWav && gentleWav != originalWav,"gentle preview is distinct and duration-preserving")

let suite = "local.aivoiceremote.tests."+UUID().uuidString
let preferences = UserDefaults(suiteName:suite)!
defer { preferences.removePersistentDomain(forName:suite) }
let firstLaunch = LaunchConnection(defaults:preferences)
let remoteID = UUID()
let sameNameID = UUID()
check(firstLaunch.enabled && firstLaunch.target == nil,"first launch waits for a user connection")
check(LaunchConnection.matches(remoteID,name:"Chromecast Voice Remote",target:nil),"manual discovery accepts remote name")
firstLaunch.remember(remoteID)
let nextLaunch = LaunchConnection(defaults:UserDefaults(suiteName:suite)!)
check(nextLaunch.enabled && nextLaunch.target == remoteID,"relaunch finds remembered remote")
check(!LaunchConnection.matches(sameNameID,name:"Chromecast Voice Remote",target:nextLaunch.target),"relaunch ignores a different remote with the same name")
check(LaunchConnection.matches(remoteID,name:nil,target:nextLaunch.target),"cached identifier works before name is available")
nextLaunch.setEnabled(false,readyRemote:nil)
nextLaunch.remember(remoteID)
check(!firstLaunch.enabled && firstLaunch.target == nil,"manual disconnect or opt-out persists and suppresses future automatic starts")
nextLaunch.setEnabled(true,readyRemote:nil)
check(nextLaunch.target == nil,"opting in offline does not resurrect a discarded device")
nextLaunch.setEnabled(true,readyRemote:remoteID)
check(firstLaunch.target == remoteID,"opting in while ready immediately saves that remote")

firstLaunch.rememberDaily(remoteID)
check(firstLaunch.skyRelayRemote == nil,"daily mode alone never authorizes the system microphone relay")
firstLaunch.rememberSkyRelay(sameNameID)
check(firstLaunch.skyRelayRemote == nil,"only the daily remote can enroll for relay reuse")
firstLaunch.rememberSkyRelay(remoteID)
let reopened = LaunchConnection(defaults:UserDefaults(suiteName:suite)!)
check(reopened.skyRelayRemote == remoteID,"a new launch can reuse the exact enrolled remote")
reopened.rememberDaily(sameNameID)
reopened.rememberDaily(remoteID)
check(firstLaunch.skyRelayRemote == nil,"switching devices invalidates the previous relay grant")
nextLaunch.rememberSkyRelay(remoteID)
nextLaunch.rememberDaily(nil)
nextLaunch.rememberDaily(remoteID)
check(nextLaunch.skyRelayRemote == nil,"turning daily mode off forgets the relay grant")

// The photographed display has a 30 pt menu bar and a 90 pt Dock.
do {
    let frame=CGRect(x:0,y:0,width:2560,height:1600)
    let visible=CGRect(x:0,y:90,width:2560,height:1480)
    let size=CGSize(width:380,height:46)
    func position(_ screen:CGRect,_ area:CGRect,_ sky:Bool=true,_ recording:Bool=false) -> CGRect {
        CGRect(origin:IndicatorPlacement.origin(screen:screen,visible:area,size:size,sky:sky,recording:recording),size:size)
    }
    let composer=CGRect(x:1158,y:1520,width:244,height:40)
    let beside=position(frame,visible)
    check(beside.minX-composer.maxX==18 && beside.midY==composer.midY && visible.contains(beside),
          "Sky notice clears the expanded launcher and aligns centerlines")
    check(position(frame,visible,false).origin==CGPoint(x:1350,y:1498) &&
          position(frame,visible,true,true)==position(frame,visible,false,true),
          "ordinary dictation and recording retain their positions with Sky closed")
    let narrow=CGRect(x:-1024,y:-50,width:1024,height:768)
    let next=position(narrow,narrow)
    check(narrow.contains(next) && next.maxY<=narrow.maxY-124,"narrow secondary screen places the notice below Sky")
    let secondary=frame.offsetBy(dx:-2560,dy:230)
    check(position(secondary,visible.offsetBy(dx:-2560,dy:230))==beside.offsetBy(dx:-2560,dy:230),
          "Sky alignment follows negative and vertically offset screen coordinates")
    let cardSize = CGSize(width:440,height:76)
    for sky in [false,true] {
        let origin = IndicatorPlacement.origin(screen:frame,visible:visible,size:cardSize,sky:sky,recording:false)
        let card = CGRect(origin:origin,size:cardSize)
        check(visible.contains(card) && (!sky || !card.intersects(composer)),
              "larger remote key feedback stays below the menu bar and clears Sky")
    }
}

testBlackKey()
try testRecording()
