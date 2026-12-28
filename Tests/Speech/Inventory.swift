import Speech
import Foundation

@main
struct Inventory {
    static func main() async {
        let target = Locale(identifier:"zh_CN")
        let a = await SpeechTranscriber.supportedLocale(equivalentTo:target)
        let b = await DictationTranscriber.supportedLocale(equivalentTo:target)
        let speech = await SpeechTranscriber.installedLocales
        let dictation = await DictationTranscriber.installedLocales
        print("speech=\(a?.identifier ?? "-") installed=\(speech.contains(where:{ $0 == a }))")
        print("dictation=\(b?.identifier ?? "-") installed=\(dictation.contains(where:{ $0 == b }))")
        if let a {
            let module = SpeechTranscriber(locale:a,preset:.transcription)
            print("speech status=\(await AssetInventory.status(forModules:[module]))")
        }
        if let b {
            let module = DictationTranscriber(locale:b,preset:.longDictation)
            print("dictation status=\(await AssetInventory.status(forModules:[module]))")
        }
    }
}
