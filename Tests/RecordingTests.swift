import Foundation

func testRecording() throws {
    let threshold = RemoteAudioManager(log:DiagnosticLogger())
    threshold.control(caps,at:0)
    threshold.centerRecords = true
    var requests = [Data]()
    threshold.send = { bytes,_ in requests.append(bytes); return true }
    threshold.center(.down,at:1);threshold.tick(at:2.999)
    check(requests.isEmpty,"local recorder does not open before two seconds")
    threshold.tick(at:3)
    check(requests == [Data([12,0])],"white local recording opens at exactly two seconds")
    threshold.center(.up,at:3.1)
    threshold.control(Data([4,0,2,0]),at:3.45)
    check(threshold.centerStream && requests.count == 1,"releasing before the host responds leaves recording latched")
    threshold.stopWhiteRecording(at:3.46)
    threshold.stopWhiteRecording(at:3.47)
    check(!threshold.centerBusy && requests.last == Data([13,0]) && requests.count == 2,"manual finish sends one close and clears latch")
    threshold.center(.down,at:4);threshold.center(.up,at:6)
    check(threshold.recordingLatched && requests.count == 3,"release exactly at threshold starts recording between watchdog ticks")
    threshold.stopWhiteRecording(at:6.02)
    threshold.control(Data([4,0,2,0]),at:6.3)
    check(!threshold.centerBusy && threshold.phase == .idle,"stopping during open rejects a late start")
    var hid = CenterReport()
    check(hid.accept(id:1,data:[1,0,8]) == .muteDown && hid.accept(id:1,data:[1,8,0]) == nil &&
          hid.accept(id:1,data:[1,0,0]) == .muteUp,"A0 mute accepts either slot and ignores repeat")
    check(hid.accept(id:2,data:[2,0xe2,0,0]) == .muteDown && hid.accept(id:2,data:[2,0,0,0]) == .muteUp,
          "consumer mute usage requires its own release")
    check(hid.accept(id:1,data:[1,7,8]) == .other && hid.accept(id:1,data:[1,8,0]) == nil &&
          hid.accept(id:1,data:[1,0,0]) == nil,"overlapping buttons cannot start or stop a take")
    testVoiceProcessor()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("voice-tests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:folder) }
    try testRecordingLocation(in:folder)
    let io = DispatchQueue(label:"synthetic-takes")
    var results = [RecordingResult]()
    let takes = LocalRecorder(folder:folder,io:io) { _,result in results.append(result) }
    let samples = [Int16](repeating:55,count:5593) + [1,-2,3,-4,Int16.min,Int16.max]
    func files() throws -> [URL] { try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil) }
    takes.start(rate:16000,hostStream:true); takes.receive(samples + [0]); takes.end("release")
    takes.start(rate:16000,hostStream:false); takes.receive([]);takes.end("release")
    io.sync {}
    let noFiles = try files()
    check(noFiles.isEmpty,"wrong source and empty press create no files")
    takes.start(rate:16000,hostStream:false);takes.receive(samples);takes.end("release")
    io.sync {}
    let tapFiles = try files()
    check(tapFiles.isEmpty, "short press below 350 milliseconds does not leave a recording")
    check(results.count == 2 && results.compactMap(\.file).isEmpty,
          "empty and short takes never expose a file for playback or copying")
    for index in 0..<20 {
        takes.start(rate:16000,hostStream:false)
        takes.receive([Int16(index)])
        takes.receive(samples)
        takes.end(index == 19 ? "disconnected" : "release")
    }
    io.sync {}
    let urls = try files()
    check(urls.count == 20 && Set(urls).count == 20,"20 consecutive takes create separate files including interrupted last take")
    let published = results.compactMap(\.file)
    // Directory listings can resolve /var to /private/var on macOS.
    func canonical(_ files:[URL]) -> Set<String> { Set(files.map { $0.resolvingSymlinksInPath().path }) }
    check(published.count == 20 && canonical(published) == canonical(urls) && published.allSatisfy(RecordingResult.isAvailable),
          "actions target the exact finished WAVs, including rapid consecutive saves")
    check(results.last?.message.hasPrefix("已保存中断") == true && results.last?.file == published.last,
          "interrupted recording retains its own playable file and status")
    let output = try Set(urls.map { try Data(contentsOf:$0) })
    let expected = Set((0..<20).map { index in
        var leveler = RecordingVoiceProcessor(rate:16000)
        return PreviewClip(rate:16000,samples:leveler.process([Int16(index)] + samples)).waveData(mode:.original)
    })
    check(output == expected,"each WAV header, data size and audio payload matches its own source")
    let protected = try urls.allSatisfy { url in
        let a = try FileManager.default.attributesOfItem(atPath:url.path)
        return a[.posixPermissions] as? Int == 0o600
    }
    check(protected,"audio files created with owner read/write only")
    takes.start(rate:8000,hostStream:false)
    takes.receive([Int16](repeating:1,count:2750))
    takes.receive([Int16](repeating:2,count:50))
    takes.receive(samples)
    takes.end("release")
    io.sync {}
    let other = try files().filter { !urls.contains($0) }
    let bytes = try other.first.map { try Data(contentsOf:$0) }
    let sound = [Int16](repeating:1,count:2750) + [Int16](repeating:2,count:50) + samples
    var lowRate = RecordingVoiceProcessor(rate:8000)
    check(bytes == PreviewClip(rate:8000,samples:lowRate.process(sound)).waveData(mode:.original),"8 kHz hold keeps initial speech and subsequent streaming frames")
    let white = LocalRecorder(folder:folder,io:io,hostOnly:true) { _,result in results.append(result) }
    let before = try files().count
    white.start(rate:16000,hostStream:false)
    white.receive(samples+[0])
    white.end("release")
    io.sync {}
    let afterBlack = try files().count
    check(afterBlack == before,"white recorder never stores ordinary black dictation")
    let input = RemoteAudioManager(log:DiagnosticLogger())
    var commands = [String]()
    var taps = 0
    input.onCenterTap = { _ in taps += 1 }
    input.send = { _,tag in commands.append(tag);return true }
    input.onStart = { rate in white.start(rate:rate,hostStream:input.centerStream) }
    input.onPCM = { white.receive($0) }
    input.onEnd = { white.end($0) }
    input.control(caps,at:1)
    input.center(.down,at:2); input.tick(at:4.99); input.center(.up,at:4.99)
    check(!white.active,"releasing white before three seconds cannot create a recording")
    input.center(.down,at:5);input.tick(at:8)
    input.control(Data([4,0,2,0]),at:8.05)
    check(white.active && input.centerStream,"white recording accepts only an acknowledged host microphone")
    for i in 0..<40 { input.audio(packet,at:8.1+Double(i)*0.016) }
    input.center(.up,at:8.9);input.control(Data([0,0]),at:9.0)
    io.sync {}
    let afterWhite = try files().count
    check(results.last?.file.map(RecordingResult.isAvailable) == true && results.last?.file?.lastPathComponent != other.first?.lastPathComponent,
          "white continuous recording publishes a new, readable file")
    check(!white.active && afterWhite == before+1,"three-second white hold creates exactly one local WAV on release")
    let known = Set(try files())
    input.disconnected(at:10)
    input.centerRecords = true
    input.control(Data([0x0b,1,0,2,3,0,160]),at:11)
    let frame = Data(repeating:0x19,count:160)
    input.center(.down,at:11);input.center(.up,at:12.999)
    check(!input.centerBusy && !white.active,"1.999 second white hold cannot open recorder")
    for n in 0..<2 {
        commands.removeAll()
        let t = 14.0 + Double(n)*8
        input.center(.down,at:t);input.tick(at:t+2)
        input.control(Data([4,0,2,0]),at:t+2.4)
        for i in 0..<75 { input.audio(frame,at:t+2.5+Double(i)*0.02) }
        if n == 1 { input.center(.up,at:t+3.99) }
        input.control(release,at:t+4)
        if n == 0 { input.center(.up,at:t+4.01) }
        input.control(release,at:t+4.02)
        input.audio(frame,at:t+4.03)
        input.tick(at:t+4.1)
        input.audio(frame,at:t+4.2)
        check(white.active && commands == ["center_open","center_open"] && input.metrics.frames == 75,
              "either A0 release order keeps one take and ignores stale PCM until acknowledged")
        input.control(Data([4,0,2,0]),at:t+4.55)
        input.center(.muteDown,at:t+4.6);input.center(.muteUp,at:t+4.8)
        input.center(.down,at:t+4.81);input.center(.up,at:t+4.95)
        input.center(.muteDown,at:t+5)
        for i in 0..<100 { input.audio(frame,at:t+5.01+Double(i)*0.02) }
        input.tick(at:t+6.999)
        check(input.recordingLatched && white.active && taps == 0,"short mute and white taps during recording cannot stop or submit")
        if n == 0 { input.tick(at:t+7) }
        input.center(.muteUp,at:t+7)
        input.control(Data([0,0]),at:t+7.01)
        input.tick(at:t+7.5)
        check(input.lastReason == "release" && !white.active && !input.centerBusy &&
              commands == ["center_open","center_open","close"],"two-second mute via tick or release closes exactly once")
    }
    io.sync {}
    let captures = try files().filter { !known.contains($0) }
    let sizes = try captures.map { try Data(contentsOf:$0).count }
    check(sizes == [112044,112044],"two consecutive simulated A0 recordings have exactly 56000 samples per file")
    input.center(.down,at:31);input.tick(at:33);input.center(.up,at:33.1)
    input.control(Data([4,0,2,0]),at:33.2)
    for i in 0..<9200 {
        let time = 33.3 + Double(i)*0.02
        input.audio(frame,at:time)
        if i % 10 == 0 { input.tick(at:time) }
    }
    check(white.active && input.metrics.frames == 9200 && commands.contains("extend"),"recording survives three minutes with periodic keep-alive")
    input.control(release,at:217.31)
    input.disconnected(at:217.32)
    let count = commands.count
    input.tick(at:220)
    io.sync {}
    let interrupted = try files().filter { !known.contains($0) && !captures.contains($0) }
    let partial = try interrupted.first.map { try Data(contentsOf:$0).count }
    check(commands.count == count && !input.recordingLatched && !white.active && partial == 44+9200*640,
          "disconnect finalizes partial audio and cancels reopening")
    input.onStart = nil
}

private func testRecordingLocation(in root:URL) throws {
    let suite = "AI-Voice-Remote.Tests." + UUID().uuidString
    let defaults = UserDefaults(suiteName:suite)!
    defer { defaults.removePersistentDomain(forName:suite) }
    let music = root.appendingPathComponent("遥控器录音",isDirectory:true)
    let storage = RecordingLocation(defaults:defaults,suggested:music)
    check(storage.folder == nil && !FileManager.default.fileExists(atPath:music.path),
          "no recording folder created on startup")
    try FileManager.default.createDirectory(at:music,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:music) }
    check(storage.folder == music, "existing Music recording folder is offered without enabling recording")
    let chosen = root.appendingPathComponent("新位置 ①",isDirectory:true)
    try FileManager.default.createDirectory(at:chosen,withIntermediateDirectories:false)
    check(storage.select(chosen) && storage.folder == chosen, "selection stores the chosen location")
    let afterRestart = RecordingLocation(defaults:defaults,suggested:music)
    let files = try FileManager.default.contentsOfDirectory(atPath:chosen.path)
    check(afterRestart.folder == chosen && files.isEmpty, "folder survives relaunch without writing audio")
    let file = chosen.appendingPathComponent("test.txt")
    try Data().write(to:file)
    check(!storage.select(file) && !storage.select(URL(string:"https://example.invalid")!) &&
          storage.folder == chosen, "a file or non-file URL cannot replace a valid destination")
    try FileManager.default.removeItem(at:chosen)
    check(!RecordingLocation.canSave(to:chosen) && !storage.select(chosen) &&
          afterRestart.folder == chosen, "missing destination never redirects to another location")
}

private func testVoiceProcessor() {
    var filter = RecordingVoiceProcessor(rate:16000)
    let biased = [Int16](repeating:1500,count:8000)
    let settled = filter.process(biased)
    check(settled.suffix(1000).allSatisfy { abs(Int($0)) < 2 },"steady microphone bias is removed")
    filter.markSync()
    let jump = filter.process([Int16](repeating:-2000,count:320))
    check(jump.allSatisfy { abs(Int($0)) < 40 },"predictor discontinuity does not become a click")
    let voice = (0..<16000).map { Int16(550 * sin(2 * Double.pi * 300 * Double($0) / 16000)) }
    var joined = RecordingVoiceProcessor(rate:16000)
    let enhanced = joined.process(voice)
    check(enhanced.suffix(1000).max()! > 1400,"boosts quiet voice in the speech band")
    var split = RecordingVoiceProcessor(rate:16000)
    let blocks = split.process(Array(voice.prefix(373))) + split.process(Array(voice.dropFirst(373)))
    check(blocks == enhanced,"processing is independent of packet boundaries")
    let hot = (0..<8000).map { Int16(32767 * sin(Double($0) * 0.14)) }
    let peaks = joined.process(hot)
    check(peaks.count == hot.count && peaks.allSatisfy { abs(Int($0)) <= 30500 },"loud inputs retain headroom without changing length")
    for rate in [8000,16000] {
        var processor = RecordingVoiceProcessor(rate:rate)
        func steady(_ level:Double) -> Double {
            let amplitude = sqrt(2.0) * level
            let step = 2 * Double.pi * 300 / Double(rate)
            let input = (0..<rate).map { Int16((amplitude * sin(step * Double($0))).rounded()) }
            let tail = processor.process(input).suffix(rate/4)
            return sqrt(tail.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(tail.count))
        }
        let noise = steady(24), soft = steady(90), loud = steady(900), again = steady(90)
        check(soft > 500 && loud > soft && loud/soft < 3.2 && abs(soft-again) < 30,
              "\(rate) Hz: 20 dB speech-level change reduced below 10.2 dB, soft voice recovers")
        let tail = steady(24), strong = steady(6000)
        check(noise < 28 && tail < 28 && strong <= loud*1.2, "\(rate) Hz: quiet background settles and loud voice stays controlled")
    }
    var next = RecordingVoiceProcessor(rate:8000)
    check(next.process([Int16](repeating:0,count:8000)).allSatisfy { $0 == 0 },"8 kHz silence remains silent on a fresh take")
}
