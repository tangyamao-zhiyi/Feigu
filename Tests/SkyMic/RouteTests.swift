import Foundation
import CoreAudio

private final class Fixture:SkyHAL {
    var current:AudioObjectID?=9
    var installed=true, busy=false, published=false, autoSelect=false
    var acknowledgeOnly=false
    var eligible=true
    var changes=[AudioObjectID]()
    var writes=[SkyCommand]()
    func uid(_ id:AudioObjectID)->String? {
        switch id {
        case 9:return "initial"
        case 11:return "manual"
        case 12 where published:return SkyAudioDevice.uid
        default:return nil
        }
    }
    func find(_ name:String)->AudioObjectID? { [9,11,12].first { uid($0)==name } }
    func selectable(_ id:AudioObjectID)->Bool { uid(id) != nil && (id != 12 || eligible) }
    func select(_ id:AudioObjectID)->Bool {
        changes.append(id)
        if !acknowledgeOnly { current=id }
        return true
    }
    func send(_ command:SkyCommand, samples:[Float])->Bool {
        precondition(samples.isEmpty)
        writes.append(command)
        if command == .open {
            published=true
            if autoSelect {current=12}
        } else if command == .close {
            published=false
            if current==12 {current=0}
        }
        return true
    }
}
@main struct CheckRoutes {
    static func main() async throws {
        let root="/Applications/ChatGPT.app/Contents/"
        let service=root+"Frameworks/Codex Framework.framework/Versions/159.0.8154.113/Helpers/Codex (Service).app/Contents/MacOS/Codex (Service)"
        func helper(_ path:String, _ parent:pid_t=321, _ bundle:String="com.openai.codex.helper") -> Bool {
            VoiceClient.matches(owner:321,client:"com.openai.codex",executable:root+"MacOS/ChatGPT",
                                parent:parent,bundle:bundle,helper:path)
        }
        precondition(helper(service) && !helper(service,322) && !helper(service,321,"other") &&
                     !helper("/tmp/"+service) && !helper(service.replacingOccurrences(of:"Service",with:"Renderer")))
        print("PASS Codex service requires same process family, verified helper and application location")
        let chrome="/Applications/Google Chrome.app/Contents/"
        let audio=chrome+"Frameworks/Google Chrome Framework.framework/Versions/159.0.8154.113/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
        precondition(VoiceClient.matches(owner:616,client:"com.google.Chrome",executable:chrome+"MacOS/Google Chrome",
                                         parent:616,bundle:"com.google.Chrome.helper",helper:audio))
        precondition(!VoiceClient.matches(owner:616,client:"com.google.Chrome",executable:chrome+"MacOS/Google Chrome",
                                          parent:616,bundle:"com.apple.replayd",helper:"/usr/libexec/replayd"))
        print("PASS Chrome may use its own audio helper, never the Skydive system broker")
        let relay = SkyInputState.reader(pid:757, bundle:"com.apple.replayd", path:"/usr/libexec/replayd")
        precondition(relay == .systemCapture(757))
        print("PASS observed replayd is identified separately from a competing reader")
        precondition(SkyInputState.reader(pid:757,bundle:"com.apple.replayd",path:"/tmp/replayd") == .otherReader &&
                     SkyInputState.reader(pid:757,bundle:"other",path:"/usr/libexec/replayd") == .otherReader &&
                     SkyInputState.reader(pid:0,bundle:"com.apple.replayd",path:"/usr/libexec/replayd") == .otherReader)
        print("PASS name alone, unverified process or mismatched bundle never qualifies")
        precondition(SkyInputState.resolve([relay],wrongInput:false) == relay &&
                     SkyInputState.resolve([.listening],wrongInput:false) == .listening)
        print("PASS single direct or indirect reader remains distinguishable")
        for pair in [[relay,.otherReader],[.otherReader,relay],[relay,.listening],[.listening,relay],[relay,relay]] {
            precondition(SkyInputState.resolve(pair,wrongInput:false) == .otherReader)
        }
        print("PASS an additional direct, indirect or unrelated reader blocks the session in both orders")
        precondition(SkyInputState.resolve([relay],wrongInput:true) == .otherInput)
        print("PASS Sky already reading another input blocks relay")
        let f=Fixture(),d=SkyAudioDevice(f)
        f.eligible=false
        do { try await d.start();fatalError("ineligible tap selected") }catch SkyAudioDevice.Failure.activation {}
        precondition(f.changes.isEmpty && f.current==9 && !f.published)
        print("PASS 0.3.41 tap cannot be used as default")
        f.eligible=true;f.acknowledgeOnly=true
        do { try await d.start();fatalError("setter success is not enough") }catch SkyAudioDevice.Failure.selection {}
        precondition(f.current==9 && !f.published)
        print("PASS noErr with unchanged default is rejected")
        f.acknowledgeOnly=false
        try await d.start()
        precondition(d.valid && f.current==12 && d.close() && f.current==9 && !f.published)
        print("PASS restores original microphone by UID")
        f.current=0
        try await d.start()
        precondition(f.current==12 && d.close() && f.current==0 && !f.published)
        print("PASS Mac mini with no original mic returns to no input")
        f.current=9; f.autoSelect=true
        try await d.start()
        f.current=11
        precondition(!d.valid && d.close() && f.current==11)
        print("PASS manual route change wins")
        f.busy=true
        do {try await d.start();fatalError()} catch SkyAudioDevice.Failure.busy {}
        precondition(f.current==11 && !f.published && !f.writes.contains(.audio))
        print("PASS no default switch during a call or recording")
        f.busy=false;f.installed=false
        do {try await d.start();fatalError()} catch SkyAudioDevice.Failure.unavailable {}
        precondition(!f.published && f.current==11)
        print("PASS absent plug-in never opens another microphone")
    }
}