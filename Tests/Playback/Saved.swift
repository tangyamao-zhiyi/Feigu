import AppKit
import AVFoundation

// Integration check for a logged-in Mac. No connection or microphone, only
// synthetic silence and a unique pasteboard (never the user's clipboard).
@main
struct SavedRecordingTests {
    static func check(_ passed:Bool, _ reason:String) {
        print(passed ? "PASS" : "FAIL",reason)
        if !passed { exit(1) }
    }
    @MainActor static func main() throws {
        let name="FeiguRecordingTest-"+UUID().uuidString
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(name,isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:dir) }
        let prefs=UserDefaults(suiteName:name)!
        defer { prefs.removePersistentDomain(forName:name) }
        let board=NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let location=RecordingLocation(defaults:prefs)
        precondition(location.select(dir))
        let model=CaptureModel(bluetooth:BluetoothManager(launch:LaunchConnection(defaults:prefs)), location:location)
        let file=dir.appendingPathComponent("录音 测试-1.wav")
        let next=dir.appendingPathComponent("录音 测试-2.wav")
        let data=PreviewClip(rate:16000,samples:[Int16](repeating:0,count:16000)).waveData(mode:.original)
        try data.write(to:file)
        try data.write(to:next)
        check(model.savedFile == nil,"unrelated WAVs in the folder are not selected")
        model.state.recordingResult = .saved(file,interrupted:false)
        model.copyFile(file,to:board)
        let files=board.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL]
        check(board.types?.contains(.fileURL) == true && files?.count == 1 && files?.first?.path == file.path &&
              model.copiedFile == file,"paste returns one WAV file URL with Chinese text and spaces")
        let pasted=dir.appendingPathComponent("copy.wav")
        if let source=files?.first { try FileManager.default.copyItem(at:source,to:pasted) }
        let copied=try Data(contentsOf:pasted)
        check(copied==data,"pasted WAV matches the original audio byte for byte")
        model.toggleFile(file)
        check(model.playingFile == file && !model.playing,"saved WAV starts playing independently of preview")
        model.toggleFile(file)
        check(model.playingFile == nil,"second click stops playback")
        model.toggleFile(file)
        var active=model.state
        active.savingAudio=true
        model.bluetooth.update?(active)
        let stamp=board.changeCount
        model.toggleFile(file)
        model.copyFile(file,to:board)
        check(model.playingFile == nil && model.savedFile == nil && stamp == board.changeCount,
              "new recording stops playback and blocks stale actions")
        model.state.savingAudio=false
        model.state.recordingResult = .saved(next,interrupted:true)
        model.copyFile(file,to:board)
        model.toggleFile(file)
        check(stamp == board.changeCount && model.playingFile == nil,"old button cannot target the previous recording")
        model.toggleFile(next)
        check(model.playingFile == next,"finalized interrupted recording can play")
        RunLoop.main.run(until:Date().addingTimeInterval(2.2))
        check(model.playingFile == nil && model.feedback.isEmpty,"playback ends naturally and restores the play button")
        model.copyFile(next,to:board)
        check(model.copiedFile == next && board.changeCount != stamp,"copy updates to the current recording")
        let beforeMissing=board.changeCount
        try FileManager.default.removeItem(at:next)
        model.copyFile(next,to:board)
        model.toggleFile(next)
        check(board.changeCount == beforeMissing && model.playingFile == nil && !model.feedback.isEmpty,
              "missing recording does not overwrite the clipboard or start playback")
        let outside=dir.deletingLastPathComponent().appendingPathComponent(file.lastPathComponent)
        model.state.recordingResult = .saved(outside,interrupted:false)
        check(model.savedFile == nil,"changing folders hides an unrelated recording")
    }
}
