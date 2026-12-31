import Foundation
import AVFoundation
import Speech

enum DictationError: Error {
    case chatIdentity
    case noManualSendButton, codexFirstMismatch, codexTailMismatch
    case missing, format, empty, interrupted, unsafeTarget, draft, unavailable, failedWrite, unconfirmed
    case permission, unsupportedApp, noWindow, noPage, noWebArea, noAddress, noEditor, ambiguousEditor, unreadableEditor, focusChanged
    case noInput, partialInput, wrongSampleTarget, noCodexSendButton, skyUnavailable, skyNotReady, caret
}

@available(macOS 26.0, *)
enum LocalSpeech {
    static let chinese = Locale(identifier:"zh_CN")
    static func transcribe(_ clip:PreviewClip, useDictation: Bool = false) async throws -> String {
        guard !clip.samples.isEmpty else { throw DictationError.empty }
        if !useDictation, let locale = await SpeechTranscriber.supportedLocale(equivalentTo:chinese),
           await SpeechTranscriber.installedLocales.contains(locale) {
            let module = SpeechTranscriber(locale:locale,preset:.transcription)
            return try await recognize(clip, module:module) {
                var text = ""
                for try await result in module.results where result.isFinal { text += String(result.text.characters) }
                return text
            }
        }
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo:chinese),
              await DictationTranscriber.installedLocales.contains(locale) else { throw DictationError.missing }
        let module = DictationTranscriber(locale:locale,preset:.longDictation)
        return try await recognize(clip, module:module) {
            var text = ""
            for try await result in module.results where result.isFinal { text += String(result.text.characters) }
            return text
        }
    }
    private static func recognize(_ clip:PreviewClip, module:any SpeechModule,
                                  collect:@escaping @Sendable () async throws ->String) async throws ->String {
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[module]) else {
            throw DictationError.format
        }
        let pcm = try convert(clip, to:format)
        let analyzer = SpeechAnalyzer(modules:[module])
        let results = Task { try await collect() }
        let stream = AsyncStream<AnalyzerInput> { continuation in
            continuation.yield(AnalyzerInput(buffer:pcm))
            continuation.finish()
        }
        do {
            try Task.checkCancellation()
            if let end = try await analyzer.analyzeSequence(stream) {
                try await analyzer.finalizeAndFinish(through:end)
            } else { await analyzer.cancelAndFinishNow(); throw DictationError.empty }
            let text = try await results.value.trimmingCharacters(in:.whitespacesAndNewlines)
            try Task.checkCancellation()
            if text.isEmpty { throw DictationError.empty }
            return text
        } catch {
            results.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }
    private static func convert(_ clip:PreviewClip, to output:AVAudioFormat) throws ->AVAudioPCMBuffer {
        guard let source = AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:Double(clip.rate),channels:1,interleaved:false),
              let input = AVAudioPCMBuffer(pcmFormat:source,frameCapacity:AVAudioFrameCount(clip.samples.count)),
              let data = input.int16ChannelData else { throw DictationError.format }
        input.frameLength = input.frameCapacity
        clip.samples.withUnsafeBufferPointer { data[0].update(from:$0.baseAddress!,count:$0.count) }
        if source == output { return input }
        let frames = ceil(Double(clip.samples.count)*output.sampleRate/source.sampleRate)+512
        guard let converter = AVAudioConverter(from:source,to:output),
              let result = AVAudioPCMBuffer(pcmFormat:output,frameCapacity:AVAudioFrameCount(frames)) else {
            throw DictationError.format
        }
        var error:NSError?
        var index = 0
        let status = converter.convert(to:result,error:&error) { requested, flag in
            let n = min(Int(requested),clip.samples.count-index)
            guard n > 0, let part = AVAudioPCMBuffer(pcmFormat:source,frameCapacity:AVAudioFrameCount(n)) else {
                flag.pointee = .endOfStream
                return nil
            }
            part.frameLength = AVAudioFrameCount(n)
            part.int16ChannelData![0].update(from:data[0].advanced(by:index),count:n)
            index += n
            flag.pointee = .haveData
            return part
        }
        guard status != .error, error == nil, result.frameLength > 0 else { throw DictationError.format }
        return result
    }
}
