import AVFoundation
import Foundation
import Speech

@main
struct SpeechTest {
    static func main() async {
        do {
            let file = try AVAudioFile(forReading:URL(fileURLWithPath:CommandLine.arguments[1]),commonFormat:.pcmFormatInt16,interleaved:false)
            let pcm = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length))!
            try file.read(into:pcm)
            let samples = Array(UnsafeBufferPointer(start:pcm.int16ChannelData![0],count:Int(pcm.frameLength)))
            let clip = PreviewClip(rate:16000,samples:samples)
            let text = try await LocalSpeech.transcribe(clip,useDictation:CommandLine.arguments.contains("--dictation"))
            print("SYNTHETIC:",text)
            guard text.contains("遥控") && text.contains("天气") else { exit(1) }
        } catch { print("error",error); exit(2) }
    }
}
