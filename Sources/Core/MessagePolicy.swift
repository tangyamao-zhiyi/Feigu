import Foundation

enum ChatTarget:String {
    case chatGPT = "ChatGPT"
    case doubao = "豆包"
    case codex = "Codex"
    case skydive = "Skydive"
    case weChat = "微信"
    case weCom = "企业微信"
    static let weChatBundle = "com.tencent.xinWeChat"
    static let weComBundle = "com.tencent.WeWorkMac"
    var isMessenger:Bool { self == .weChat || self == .weCom }
    static func messenger(_ bundle:String) -> ChatTarget? {
        switch bundle {
        case weChatBundle: return .weChat
        case weComBundle: return .weCom
        default: return nil
        }
    }
    static let codexBundle = "com.openai.codex"
    static let skyBundle = "com.openai.sky.dive"
    static let clients = [codexBundle, "com.openai.chat", skyBundle]
    static let browsers = ["com.google.Chrome","com.apple.Safari","com.microsoft.edgemac"]
    static let shortcutOrder = [codexBundle, "com.openai.chat"] + browsers + [skyBundle]
    static func nextAI(available:[String],current:String?) -> String? {
        let choices = shortcutOrder.filter { available.contains($0) }
        guard !choices.isEmpty else { return nil }
        guard let current, let index = choices.firstIndex(of:current) else { return choices.first }
        return choices.count > 1 ? choices[(index + 1) % choices.count] : nil
    }
    static func resolve(bundle:String, document:URL?) -> ChatTarget? {
        // Native messaging editors only. Embedded payment pages, official
        // accounts and mini programs never inherit the desktop app's trust.
        if let chat = messenger(bundle) { return document == nil ? chat : nil }
        if bundle == skyBundle { return document == nil ? .skydive : nil }
        let client = clients.contains(bundle)
        guard client || browsers.contains(bundle) else { return nil }
        if client && document == nil { return bundle == codexBundle ? .codex : .chatGPT }
        guard let url = document else { return nil }
        if client && ["app","file"].contains(url.scheme) {
            if bundle == codexBundle {
                let route = (url.path + "#" + (url.fragment ?? "")).lowercased()
                let segments = route.split(whereSeparator: { "/#?".contains($0) })
                guard !segments.contains(where:{ ["settings","preferences","terminal","automations","extensions","plugins","login"].contains($0) }) else { return nil }
                return .codex
            }
            return .chatGPT
        }
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return nil }
        if host == "chatgpt.com" {
            guard url.path.isEmpty || url.path == "/" || url.path.hasPrefix("/c/") || url.path.hasPrefix("/g/"),
                  !(url.fragment?.lowercased().hasPrefix("settings") ?? false) else { return nil }
            // An embedded conversation must retain the Codex opt-in rule.
            // Only standalone ChatGPT and browsers use ChatGPT delivery.
            return bundle == codexBundle ? .codex : .chatGPT
        }
        guard !client, ["doubao.com","www.doubao.com"].contains(host),
              url.path == "/chat" || url.path.hasPrefix("/chat/") else { return nil }
        return .doubao
    }
    // The center is explicit. Black follows the actual foreground AI only.
    static func useSkydive(bundle:String, route:BlackKeyGesture.Route) -> Bool {
        route == .skydive || bundle == skyBundle
    }
    static func skyPrompt(_ label:String) -> Bool {
        ["control computer","控制电脑","控制计算机","ask skydive","询问 skydive",
         "talk or type","说话或输入","说话或打字"].contains(normalize(label).lowercased())
    }
    static func skyEditor(window:String, role:String, description:String, placeholder:String) -> Bool {
        guard ["skydive launcher","skydive composer","skydive"].contains(normalize(window).lowercased()),
              ["AXTextArea","AXTextField"].contains(role) else { return false }
        let name = normalize(description).lowercased()
        guard !["search","搜索","查找"].contains(name) else { return false }
        return ["instructions","指令","操作指令"].contains(name) || skyPrompt(name) || skyPrompt(placeholder)
    }
    // A generic text area in the same app could be a settings field or a code editor.
    static func isComposer(role:String, hints:[String], web:ChatTarget? = nil, focused:Bool = false,
                           codex:Bool = false, verifiedWebComposer:Bool = false) -> Bool {
        guard ["AXTextArea","AXTextField","AXGroup"].contains(role) else { return false }
        let hint = hints.joined(separator:" ").lowercased()
        if ["search","搜索","查找","password","密码","terminal","终端","地址栏","代码编辑",
            "monaco-editor","code editor","codemirror","custom instructions","自定义指令",
            "rename","重命名","securetextfield"].contains(where:hint.contains) { return false }
        let taskPrompt = ["描述任务","描述一项任务","描述你的任务","描述一个任务","describe a task",
                          "ask codex","message codex","询问 codex","询问codex","给 codex 发送消息",
                          "ask for follow-up","request follow-up","请求后续更改","要求后续更改",
                          "继续提问","添加后续指令","follow-up instructions","codex-composer","codex-prompt"]
            .contains(where:hint.contains)
        if codex {
            guard role != "AXTextField",
                  !["xterm","monaco","cm-content","settings","preferences","instructions-editor",
                    "shell-input","commit message","提交说明","偏好设置","快捷键","文件名","review-comment",
                    "automations","automation-prompt","自动化提示"].contains(where:hint.contains) else { return false }
            if taskPrompt { return true }
        } else if taskPrompt { return false }
        // On chatgpt.com the focused voice-page textbox can be labelled simply "输入".
        // Doubao uses a Tiptap contenteditable with its placeholder on a child paragraph.
        if let web {
            let tokens = Set(hint.split(whereSeparator: { $0.isWhitespace }))
            if web == .chatGPT {
                if verifiedWebComposer && focused && role == "AXTextArea" && tokens.contains("prosemirror") { return true }
                let input = hints.contains { ["输入","input","询问 chatgpt","询问chatgpt"].contains(normalize($0).lowercased()) }
                if input && (tokens.contains("prosemirror") || (focused && role == "AXTextArea")) { return true }
            }
            if web == .doubao && tokens.contains("prosemirror") && tokens.contains("tiptap") { return true }
        }
        return ["prompt-textarea","composer","chat-input","chat_input","chatinput","message chatgpt",
                "ask anything","send a message","ask chatgpt","message input","type a message",
                "输入消息","发送消息","给豆包","发消息","问问豆包","询问任何","输入你的问题",
                "向 chatgpt","询问 chatgpt","有问题尽管问","今天有什么","有什么可以帮你","输入你想问"].contains(where:hint.contains)
    }
    static func normalize(_ text:String) -> String {
        text.replacingOccurrences(of:"\u{200B}",with:"").trimmingCharacters(in:.whitespacesAndNewlines)
    }
    static func message(_ transcript:String) throws -> String {
        let text = transcript.components(separatedBy:.controlCharacters).joined(separator:" ")
        let clean = normalize(text)
        guard clean.rangeOfCharacter(from:.alphanumerics) != nil, !clean.hasPrefix("/") else { throw DictationError.empty }
        return clean
    }
    // Keep manual spacing and punctuation, including trailing newlines. Two
    // English words need a space; adjacent Chinese characters do not.
    static func suffix(_ text:String, after previous:String) -> String {
        func word(_ c:Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber) }
        guard let end = previous.last, let start = text.first, word(end), word(start) else { return text }
        return " " + text
    }
}

/// A sample destination must be chosen before the countdown. It never follows
/// a foreground change to a different service or to a different host app.
enum SampleTarget:String, CaseIterable {
    case skydive = "Skydive"
    case doubao = "豆包网页（Chrome）"
    case chatGPT = "ChatGPT 网页（Chrome）"
    case codex = "Codex 桌面端"
    var bundle:String {
        switch self {
        case .skydive: return ChatTarget.skyBundle
        case .codex: return ChatTarget.codexBundle
        case .chatGPT, .doubao: return "com.google.Chrome"
        }
    }
    var target:ChatTarget {
        switch self {
        case .skydive: return .skydive
        case .doubao: return .doubao
        case .chatGPT: return .chatGPT
        case .codex: return .codex
        }
    }
}

/// Active while dictation is enabled. A preview press never becomes a send.
final class Utterance {
    private(set) var enabled = false
    private(set) var live = false
    private var rate = 0
    private var samples:[Int16] = []
    private var overflow = false
    func enable(_ value: Bool) {
        enabled = value
        if !value { clear() }
    }
    func start(rate:Int, preview:Bool) -> Bool {
        clear()
        guard enabled && !preview && (rate == 16000 || rate == 8000) else { return false }
        self.rate = rate
        live = true
        return true
    }
    func append(_ data:[Int16]) {
        guard live, !overflow else { return }
        guard samples.count+data.count <= rate*180 else { overflow = true; samples=[]; return }
        samples.append(contentsOf:data)
    }
    func finish(_ reason:String, metrics: Metrics) -> PreviewClip? {
        defer { clear() }
        guard enabled, live, reason == "release", !overflow,
              samples.count >= rate/4, metrics.samples == samples.count, metrics.frames == metrics.notifications,
              metrics.gap < 0.5, metrics.peak > 0 else { return nil }
        return PreviewClip(rate:rate,samples:samples)
    }
    func clear() { live = false; samples=[]; overflow=false }
}
