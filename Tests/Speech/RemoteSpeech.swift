import Foundation
@main
struct SimulatedSpeech {
    static func main() async {
        do {
            let encoded = try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))
            let log = DiagnosticLogger()
            let voice = RemoteAudioManager(log:log)
            let send = Utterance()
            var output:PreviewClip?
            send.enable(true)
            voice.onStart = { rate in _ = send.start(rate:rate,preview:false) }
            voice.onPCM = { send.append($0) }
            voice.onEnd = { reason in output = send.finish(reason,metrics:voice.metrics) }
            voice.send = { _,_ in true }
            voice.control(Data([11,1,0,2,3,0,247]),at:0)
            voice.control(Data([4,3,2,47]),at:1)
            for p in stride(from:0,to:encoded.count,by:128) {
                let t = 1.19 + Double(p)/8000
                voice.tick(at:t)
                voice.audio(encoded.subdata(in:p..<min(encoded.count,p+128)),at:t)
            }
            voice.control(Data([0,2]),at:1.2+Double(encoded.count)/8000)
            guard let clip=output else { exit(2) }
            let raw = try await LocalSpeech.transcribe(clip)
            let text = try ChatTarget.message(raw)
            print("synthetic: frames=\(voice.metrics.frames) pcm=\(voice.metrics.pcm) release=\(voice.lastReason)")
            print("local transcription:",text)
            guard text.contains("遥控") && text.contains("天气") else { exit(1) }
            guard !log.csv().contains(text) else { exit(3) }
            print("PASS synthetic ATVV -> decoded PCM -> on-device Chinese transcript. No UI interaction, no submission.")
        } catch { print("ERROR",error); exit(4) }
    }
}
