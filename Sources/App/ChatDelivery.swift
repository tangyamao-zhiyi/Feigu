import ApplicationServices
import AppKit
import Foundation

/// Chromium may only expose the window chrome until an assistive client subscribes.
/// This is a Chromium-specific hint, not a replacement for macOS user consent.
@MainActor
final class BrowserAccessibility {
    private var pid:pid_t?
    private var requested:AXUIElement?
    private var hint = "AXEnhancedUserInterface" as CFString
    func stop() {
        if let requested { _ = AXUIElementSetAttributeValue(requested,hint,kCFBooleanFalse) }
        requested = nil
        pid = nil
    }
    func prepare(active:Bool) {
        guard active, AXIsProcessTrusted(), let front = NSWorkspace.shared.frontmostApplication,
              let id = front.bundleIdentifier, ["com.google.Chrome","com.microsoft.edgemac",ChatTarget.codexBundle].contains(id)
        else { stop(); return }
        guard pid != front.processIdentifier else { return }
        stop()
        hint = (id == ChatTarget.codexBundle ? "AXManualAccessibility" : "AXEnhancedUserInterface") as CFString
        let app = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app,0.25)
        // Chromium initializes native accessibility when the application role is read.
        _ = AXRead.str(app,kAXRoleAttribute)
        pid = front.processIdentifier
        if (AXRead.value(app,hint as String) as? Bool) != true,
           AXUIElementSetAttributeValue(app,hint,kCFBooleanTrue) == .success { requested = app }
    }
}

/// No clipboard, address-bar keystrokes, or global Return key.
enum AXRead {
    static func value(_ element:AXUIElement,_ key:String) -> CFTypeRef? {
        var result:CFTypeRef?
        guard AXUIElementCopyAttributeValue(element,key as CFString,&result) == .success else { return nil }
        return result
    }
    static func node(_ e:AXUIElement,_ key:String) -> AXUIElement? {
        guard let v = value(e,key), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    static func str(_ e:AXUIElement,_ key:String) -> String {
        (value(e,key) as? String) ?? ""
    }
    static func children(_ e:AXUIElement) -> [AXUIElement] {
        (value(e,kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }
    static func pageURL(_ doc:AXUIElement, window:AXUIElement) -> URL? {
        // Only use the window document if the top-level web area supplies no URL.
        // Never override an unsupported address with another source.
        for (node,key) in [(doc,kAXURLAttribute),(doc,kAXDocumentAttribute),(window,kAXDocumentAttribute)] {
            guard let raw = value(node,key) else { continue }
            if let url = raw as? URL { return url }
            guard let address = raw as? String else { return nil }
            if address.isEmpty { continue }
            return URL(string:address)
        }
        return nil
    }
    static func parent(_ e:AXUIElement) -> AXUIElement? { node(e,kAXParentAttribute) }
    static func same(_ a:AXUIElement?,_ b:AXUIElement) -> Bool {
        guard let a else { return false }
        return CFEqual(a,b)
    }
    static func document(of e:AXUIElement) -> AXUIElement? {
        var cursor: AXUIElement? = e
        for _ in 0..<50 {
            guard let v = cursor else { break }
            if str(v,kAXRoleAttribute) == "AXWebArea" { return v }
            cursor = parent(v)
        }
        return nil
    }
    static func inside(_ e:AXUIElement,_ parent:AXUIElement) -> Bool {
        if let containing = node(e,kAXWindowAttribute) { return same(containing,parent) }
        var cursor: AXUIElement? = e
        for _ in 0..<55 {
            guard let v = cursor else { return false }
            if same(v,parent) { return true }
            cursor = self.parent(v)
        }
        return false
    }
    static func classes(_ e:AXUIElement) -> [String] {
        let classes = value(e,"AXDOMClassList")
        if let list = classes as? [String] { return list }
        if let list = classes as? String { return [list] }
        return []
    }
    static func groupEditor(_ e:AXUIElement) -> Bool {
        if str(e,"AXDOMIdentifier") == "prompt-textarea" { return true }
        if classes(e).contains(where:{ $0.lowercased().contains("prosemirror") }) { return true }
        return value(e,kAXSelectedTextRangeAttribute) != nil && value(e,kAXValueAttribute) is String
    }
    // With a Tab suggestion Chrome can omit the normal input label and
    // prompt ID. Recognize only a focused single-break ProseMirror editor
    // with one empty, explicitly marked placeholder in the top-level chat.
    static func chromeTabLine(_ e:AXUIElement) -> Bool {
        guard classes(e).contains("ProseMirror"), value(e,kAXFocusedAttribute) as? Bool == true,
              let wrapper = parent(e), str(wrapper,kAXRoleAttribute) == "AXGroup",
              value(e,kAXNumberOfCharactersAttribute) as? Int == 1, str(e,kAXValueAttribute) == "\n",
              str(e,kAXSelectedTextAttribute).isEmpty,
              let raw = value(e,kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return false }
        var caret = CFRange()
        guard AXValueGetValue(raw as! AXValue,.cfRange,&caret), caret.location == 0, caret.length == 0 else { return false }
        let items = children(e)
        guard items.count == 1, let marker = items.first, str(marker,kAXRoleAttribute) == "AXGroup",
              classes(marker).contains(where:{ $0 == "placeholder" || $0 == "is-editor-empty" }),
              str(marker,kAXValueAttribute).isEmpty,
              let nested = value(marker,kAXChildrenAttribute) as? [AXUIElement] else { return false }
        return nested.isEmpty
    }
    // Chrome can expose only a ChatGPT label and no prompt identifier after
    // typing or returning to the tab. Match the focused editor and its own
    // control strip, not merely another rich editor somewhere in the page.
    private static func chromeChatDraft(_ e:AXUIElement,labels:[String]) -> Bool {
        guard labels.contains(where:{ $0.lowercased().contains("chatgpt") }),
              classes(e).contains("ProseMirror"), value(e,kAXFocusedAttribute) as? Bool == true,
              let wrapper = parent(e), str(wrapper,kAXRoleAttribute) == "AXGroup" else { return false }
        let text = str(e,kAXValueAttribute)
        guard !ChatTarget.normalize(text).isEmpty, text != str(e,kAXPlaceholderValueAttribute),
              value(e,kAXNumberOfCharactersAttribute) as? Int == text.utf16.count,
              children(e).prefix(8).contains(where:{ paragraph in
                  str(paragraph,kAXRoleAttribute) == "AXGroup" &&
                      children(paragraph).contains(where:{ str($0,kAXRoleAttribute) == "AXStaticText" })
              }) else { return false }
        let siblings = children(wrapper)
        guard siblings.contains(where:{ same($0,e) }), siblings.count <= 16 else { return false }
        var buttons = 0
        for item in siblings where !same(item,e) {
            switch str(item,kAXRoleAttribute) {
            case "AXTextArea","AXTextField": return false
            case "AXButton": buttons += 1
            default: continue
            }
        }
        return buttons >= 2
    }
    private static let doubaoPrompt = ["发消息或按住空格说话...","发消息或按住空格说话…","发消息或按住空格说话"]

    static func doubaoEmptyPrompt(_ field:AXUIElement) -> Bool {
        func known(_ node:AXUIElement) -> Bool {
            [kAXPlaceholderValueAttribute,kAXDescriptionAttribute,kAXTitleAttribute,kAXValueAttribute].contains { key in
                doubaoPrompt.contains(ChatTarget.normalize(str(node,key)))
            }
        }
        if known(field) { return true }
        // The empty Tiptap paragraph can own the placeholder rather than
        // the enclosing editor. A richer subtree is not an empty prompt.
        let items = children(field)
        guard items.count == 1, let child = items.first,
              ["AXStaticText","AXParagraph","AXGroup"].contains(str(child,kAXRoleAttribute)) else { return false }
        if known(child) { return true }
        let leaf = children(child)
        return leaf.count == 1 && str(leaf[0],kAXRoleAttribute) == "AXStaticText" && known(leaf[0])
    }

    static func composer(_ e:AXUIElement,role:String,web:ChatTarget?,focused:Bool,codex:Bool,chrome:Bool = false) -> Bool {
        guard role == "AXTextArea" || role == "AXTextField" || role == "AXGroup",
              str(e,kAXSubroleAttribute) != "AXSecureTextField",
              (value(e,kAXEnabledAttribute) as? Bool) != false else { return false }
        let doubaoPrompt = web == .doubao && doubaoEmptyPrompt(e) &&
            (role != "AXGroup" || groupEditor(e) || value(e,"AXEditable") as? Bool == true)
        if role == "AXGroup" && !groupEditor(e) && !doubaoPrompt { return false }
        var hints = [kAXPlaceholderValueAttribute,kAXDescriptionAttribute,kAXTitleAttribute,kAXSubroleAttribute,kAXHelpAttribute].map { str(e,$0) }
        // The suggested next task can itself mention Settings, a terminal,
        // etc. Exclude only a dynamic placeholder from the label classifier.
        // Keep all structural exclusions and require an independent prompt ID.
        if codex, hints[0].count >= 8, classes(e).contains("ProseMirror"),
           (value(e,kAXNumberOfCharactersAttribute) as? Int) == 0,
           ChatTarget.isComposer(role:role,hints:Array(hints.dropFirst()),codex:true) {
            hints[0] = ""
        }
        // A follow-up may contain words like "search". It does not name
        // the control when Chrome reports an empty editor and a separate,
        // independently verified ChatGPT input label.
        if chrome, web == .chatGPT, role == "AXTextArea", focused, !hints[0].isEmpty,
           (value(e,kAXNumberOfCharactersAttribute) as? Int) == 0,
           hints[0] == str(e,kAXValueAttribute),
           ChatTarget.isComposer(role:role,hints:Array(hints.dropFirst()),web:web,focused:true) {
            hints[0] = ""
        }
        let labels = hints
        var cursor:AXUIElement? = e
        for _ in 0..<3 {
            guard let node = cursor else { break }
            hints += [str(node,"AXDOMIdentifier"),str(node,kAXIdentifierAttribute)]
            hints += classes(node)
            cursor = parent(node)
        }
        if doubaoPrompt { hints.append("给豆包发消息") }
        if ChatTarget.isComposer(role:role,hints:hints,web:web,focused:focused,codex:codex) { return true }
        guard chrome && web == .chatGPT && focused && role == "AXTextArea",
              chromeTabLine(e) || chromeChatDraft(e,labels:labels) else { return false }
        // Keep all label exclusions, including search and code editors.
        return ChatTarget.isComposer(role:role,hints:hints,web:web,focused:focused,verifiedWebComposer:true)
    }
    static func frame(_ node:AXUIElement) -> CGRect? {
        var p = CGPoint.zero, s = CGSize.zero
        guard let pos = AXRead.value(node,kAXPositionAttribute), CFGetTypeID(pos) == AXValueGetTypeID(),
              let size = AXRead.value(node,kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID(),
              AXValueGetValue(pos as! AXValue,.cgPoint,&p), AXValueGetValue(size as! AXValue,.cgSize,&s),
              p.x.isFinite,p.y.isFinite,s.width.isFinite,s.height.isFinite,s.width > 0,s.height > 0 else { return nil }
        return CGRect(origin:p,size:s)
    }
    static func skyTitle(_ window:AXUIElement) -> String {
        ChatTarget.normalize(str(window,kAXTitleAttribute)).lowercased()
    }
    static func skyWindow(_ window:AXUIElement) -> Bool {
        let title = skyTitle(window)
        return ["skydive launcher","skydive composer","skydive"].contains(title) ||
            (title.isEmpty && str(window,kAXSubroleAttribute) == "AXSystemDialog")
    }
    static func skyEditor(_ field:AXUIElement, in window:AXUIElement, voiceOnly:Bool = false) -> Bool {
        guard inside(field,window), document(of:field) == nil,
              str(field,kAXSubroleAttribute) != "AXSecureTextField" else { return false }
        guard skyWindow(window), ["AXTextField","AXTextArea"].contains(str(field,kAXRoleAttribute)) else { return false }
        let hints = [kAXPlaceholderValueAttribute,kAXDescriptionAttribute,kAXTitleAttribute].map {
            ChatTarget.normalize(str(field,$0)).lowercased()
        }
        guard !hints.contains(where:{ ["search","搜索","查找"].contains($0) }) else { return false }
        let exact = hints.contains(where:ChatTarget.skyPrompt)
        if (value(field,kAXEnabledAttribute) as? Bool) == false {
            // An open voice session can lock the Talk or type field. Use
            // this as a window anchor only, never as an editable target.
            guard voiceOnly, exact, let control=skyMicControl(window),
                  control.action == .alreadyOn else { return false }
            return inside(control.button,window)
        }
        if skyTitle(window).isEmpty {
            guard exact, let control = skyMicControl(window) else { return false }
            return inside(control.button,window)
        }
        if exact { return true }
        return ChatTarget.skyEditor(window:str(window,kAXTitleAttribute), role:str(field,kAXRoleAttribute),
                                    description:str(field,kAXDescriptionAttribute),
                                    placeholder:str(field,kAXPlaceholderValueAttribute))
    }
    // The floating launcher is an AXSystemDialog. Its separate backdrop is never editable.
    static func skyPanel(_ app:AXUIElement, voiceOnly:Bool = false) throws -> (AXUIElement,AXUIElement) {
        var windows = (value(app,kAXWindowsAttribute) as? [AXUIElement]) ?? []
        if let focused = node(app,kAXFocusedWindowAttribute), !windows.contains(where:{same($0,focused)}) {
            windows.append(focused)
        }
        var result:(AXUIElement,AXUIElement)?
        for win in windows where (value(win,kAXMinimizedAttribute) as? Bool) != true {
            guard skyWindow(win) else { continue }
            var stack = children(win)
            var remaining = 100
            while let e = stack.popLast() {
                remaining -= 1
                guard remaining >= 0 else { throw DictationError.ambiguousEditor }
                let role = str(e,kAXRoleAttribute)
                if role == "AXTextArea" || role == "AXTextField" {
                    if skyEditor(e,in:win,voiceOnly:voiceOnly) {
                        guard result == nil else { throw DictationError.ambiguousEditor }
                        result = (win,e)
                    }
                } else if ["AXGroup","AXScrollArea","AXSplitGroup","AXToolbar","AXLayoutArea"].contains(role) {
                    stack.append(contentsOf:children(e))
                }
            }
        }
        guard let result else { throw DictationError.skyUnavailable }
        return result
    }
    // Sky can add a separate image and a transparent screen-sized window.
    // An unreadable children list is NOT proof that the window is empty.
    private static func skyDecoration(_ win:AXUIElement) -> Bool {
        guard skyTitle(win).isEmpty, str(win,kAXSubroleAttribute) == "AXSystemDialog",
              let items=value(win,kAXChildrenAttribute) as? [AXUIElement] else { return false }
        if items.count==1 { return str(items[0],kAXRoleAttribute)=="AXImage" }
        guard items.isEmpty, str(win,kAXRoleAttribute)=="AXWindow",
              value(win,kAXFocusedAttribute) as? Bool == false,
              value(win,kAXMainAttribute) as? Bool == false,
              value(win,kAXModalAttribute) as? Bool == false,
              let bounds=frame(win) else { return false }
        var display=CGDirectDisplayID(), count:UInt32=0
        return CGGetDisplaysWithPoint(CGPoint(x:bounds.midX,y:bounds.midY),1,&display,&count) == .success &&
            count==1 && CGDisplayBounds(display)==bounds
    }
    // After the first turn the lower Expand button may show the task title.
    // Only the upper round button supplies mic state in this specific layout.
    // Require a centered task row below it, with Stop docked on its right.
    private static func listeningAboveCaption(_ controls:[(node:AXUIElement,state:String)], stop:AXUIElement) -> Bool {
        guard let orb=controls.first(where:{$0.state=="listening"}),
              let row=controls.first(where:{$0.state != "listening"}), !row.state.isEmpty,
              !["connect","starting","mute","paused","disabled","offline","disconnected","not listening",
                "stopped","静音","连接","暂停","未开启","未在听"].contains(where:row.state.contains),
              controls.allSatisfy({str($0.node,kAXHelpAttribute).lowercased()=="expand voice input"}),
              let circle=frame(orb.node), let title=frame(row.node), let square=frame(stop) else { return false }
        return (32...96).contains(circle.height) && abs(circle.width-circle.height)<=10 &&
            (20...44).contains(title.height) && title.width >= 64 && title.width > title.height*2 &&
            abs(title.midX-circle.midX)<=8 && (10...55).contains(title.minY-circle.midY) &&
            abs(square.midY-title.midY)<=4 && abs(square.maxX-title.maxX)<=8 &&
            (14...36).contains(square.width) && abs(square.width-square.height)<=4
    }
    // The two Expand controls are read-only anchors. Never press either or Stop.
    enum SkyBadge { case starting, working, listening }
    static func skyBadge(_ app:AXUIElement) -> (window:AXUIElement, state:SkyBadge)? {
        guard let windows=value(app,kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        let visible=windows.filter { skyWindow($0) && value($0,kAXMinimizedAttribute) as? Bool != true && !skyDecoration($0) }
        guard visible.count==1, let win=visible.first, skyTitle(win)=="skydive launcher",
              str(win,kAXSubroleAttribute)=="AXSystemDialog" else { return nil }
        var stack=children(win), remaining=100
        var stop:AXUIElement?
        var controls=[(node:AXUIElement,state:String)]()
        while let item=stack.popLast() {
            remaining-=1
            guard remaining>=0 else { return nil }
            switch str(item,kAXRoleAttribute) {
            case "AXGroup","AXToolbar","AXLayoutArea","AXSplitGroup","AXScrollArea":
                stack.append(contentsOf:children(item))
            case "AXButton":
                let name=ChatTarget.normalize(str(item,kAXDescriptionAttribute)).lowercased()
                let title=ChatTarget.normalize(str(item,kAXTitleAttribute)).lowercased()
                if name=="expand voice input" {
                    guard value(item,kAXEnabledAttribute) as? Bool == true else { return nil }
                    let state=ChatTarget.normalize(str(item,kAXValueAttribute)).lowercased()
                    controls.append((item,state.replacingOccurrences(of:"…",with:"...")))
                } else if name=="stop skydive" || title=="stop skydive" {
                    guard value(item,kAXEnabledAttribute) as? Bool == true else { return nil }
                    guard stop == nil else { return nil }
                    stop=item
                } else if [name,title].contains(where:{ $0.contains("microphone") || $0.contains("麦克风") }) {
                    return nil
                }
            case "AXTextField","AXTextArea","AXWebArea","AXComboBox": return nil
            default: break
            }
        }
        guard let stop, controls.count==2 else { return nil }
        let values=controls.map(\.state)
        if values.allSatisfy({ $0=="listening" }) { return (win,.listening) }
        if Set(values)==["starting voice...","connecting..."] { return (win,.starting) }
        // A task can be running even when the microphone is inactive. This
        // signal can only keep a wait alive. It never proves audio readiness.
        if values.contains(where:{ ["working","working...","正在处理","正在处理..."].contains($0) }) {
            return (win,.working)
        }
        if listeningAboveCaption(controls,stop:stop) { return (win,.listening) }
        return nil
    }
    // The tooltip names the action a click would take. "Mute microphone"
    // means voice is already on. Never press it or synthesize a shortcut.
    enum MicAction { case start, unmute, alreadyOn }
    static func skyMicControl(_ window:AXUIElement) -> (button:AXUIElement,action:MicAction)? {
        let names:Set<String> = ["speak to skydive","talk to skydive","start voice input","start voice control",
            "continue speaking to skydive","continue talking to skydive","start speaking to skydive",
            "与 skydive 说话","对 skydive 说话","向 skydive 说话","与 skydive 对话","开始语音输入","开始语音控制",
            "继续与 skydive 对话"]
        let excluded = ["stop","cancel","send","submit","mute","end voice","停止","取消","发送","提交","静音","结束"]
        var stack = children(window), remaining = 100
        var found:(button:AXUIElement,action:MicAction)?
        while let node = stack.popLast() {
            remaining -= 1
            guard remaining >= 0 else { return nil }
            let role = str(node,kAXRoleAttribute)
            if ["AXGroup","AXScrollArea","AXSplitGroup","AXToolbar","AXLayoutArea"].contains(role) {
                stack.append(contentsOf:children(node))
            } else if role == "AXButton", value(node,kAXEnabledAttribute) as? Bool == true {
                let labels = [kAXTitleAttribute,kAXDescriptionAttribute,kAXHelpAttribute].map { key -> String in
                    let raw = ChatTarget.normalize(str(node,key)).lowercased()
                    let text = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator:" ")
                    for suffix in [" · ⌘d"," (⌘d)"," ⌘d"] where text.hasSuffix(suffix) {
                        return String(text.dropLast(suffix.count))
                    }
                    return text
                }
                let on = ["mute microphone","将麦克风静音","麦克风静音"]
                let muted = ["unmute microphone","取消麦克风静音","取消静音麦克风"]
                let active = labels.contains(where:on.contains)
                let unmute = labels.contains(where:muted.contains)
                guard active || unmute || labels.contains(where:names.contains) else { continue }
                guard found == nil, !(active && unmute), !labels.contains(where:{ label in
                    !on.contains(label) && !muted.contains(label) && excluded.contains(where:label.contains)
                }) else { return nil }
                found = (node, active ? .alreadyOn : unmute ? .unmute : .start)
            }
        }
        return found
    }
    static func globallyFocused(_ editor:AXUIElement) -> Bool {
        same(node(AXUIElementCreateSystemWide(),kAXFocusedUIElementAttribute),editor)
    }
    static func skyHitPoint(_ field:AXUIElement) -> CGPoint? {
        guard let pos = value(field,kAXPositionAttribute), CFGetTypeID(pos) == AXValueGetTypeID(),
              let size = value(field,kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(pos as! AXValue,.cgPoint,&origin),
              AXValueGetValue(size as! AXValue,.cgSize,&dimensions),
              dimensions.width >= 32, dimensions.height >= 8,
              dimensions.width <= 2000, dimensions.height <= 600 else { return nil }
        let point = CGPoint(x:origin.x+dimensions.width*0.65, y:origin.y+dimensions.height*0.5)
        var hit:AXUIElement?
        guard point.x.isFinite, point.y.isFinite,
              AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit) == .success,
              same(hit,field) else { return nil }
        return point
    }
    // A native window may reuse its editor for different recipients. Keep
    // the selected row, not the contact's name or message history.
    struct Conversation {
        let list:AXUIElement
        let item:AXUIElement
        let attribute:String
        func current(in window:AXUIElement) -> Bool {
            guard AXRead.inside(list,window),
                  let selected=AXRead.value(list,attribute) as? [AXUIElement],
                  selected.count==1 else { return false }
            return AXRead.same(selected[0],item)
        }
        func matches(_ other:Conversation?) -> Bool {
            guard let other else { return false }
            return AXRead.same(list,other.list) && AXRead.same(item,other.item)
        }
    }
    static func conversation(in window:AXUIElement,beside editor:AXUIElement) -> Conversation? {
        guard let box=frame(editor),let bounds=frame(window) else {return nil}
        var stack=[window], examined=0
        let until=uptime()+0.38
        var match:Conversation?
        while let node=stack.popLast() {
            examined+=1
            guard examined<=128,uptime()<until else { return nil }
            let role=str(node,kAXRoleAttribute)
            if ["AXWindow","AXGroup","AXSplitGroup","AXScrollArea","AXTabGroup","AXUnknown"].contains(role) {
                let items=children(node)
                guard items.count<=96 else { continue }
                for item in items where !same(item,editor) {
                    if let rect=frame(item),rect.minX>=box.minX+8 { continue }
                    stack.append(item)
                }
            } else if ["AXTable","AXOutline","AXList"].contains(role),
                      let area=frame(node),area.width>=90,area.height>bounds.height*0.3,
                      area.maxX<=box.minX+22,area.intersects(bounds) {
                for key in [kAXSelectedRowsAttribute,kAXSelectedChildrenAttribute] {
                    guard let chosen=value(node,key) as? [AXUIElement],!chosen.isEmpty else { continue }
                    guard chosen.count==1,match==nil else { return nil }
                    match=Conversation(list:node,item:chosen[0],attribute:key)
                    break
                }
            }
        }
        return match
    }
    static func messageBoxLayout(_ field:AXUIElement, window:AXUIElement) -> Bool {
        guard inside(field,window),str(window,kAXRoleAttribute)==kAXWindowRole,
              !["AXDialog","AXSystemDialog","AXSheet"].contains(str(window,kAXSubroleAttribute)),
              value(window,kAXModalAttribute) as? Bool != true, value(window,kAXMinimizedAttribute) as? Bool != true,
              !children(window).contains(where:{str($0,kAXRoleAttribute)==kAXSheetRole}),
              ["AXTextArea","AXTextField"].contains(str(field,kAXRoleAttribute)),
              !["AXSearchField","AXSecureTextField"].contains(str(field,kAXSubroleAttribute)),
              value(field,kAXEnabledAttribute) as? Bool != false, value(field,"AXEditable") as? Bool != false,
              value(field,kAXFocusedAttribute) as? Bool != false, document(of:field)==nil,
              let bounds=frame(window), let box=frame(field), bounds.contains(CGPoint(x:box.midX,y:box.midY)),
              box.width>=max(150,bounds.width*0.25),box.height>=16,box.midY>bounds.midY,
              box.maxY>=bounds.maxY-max(112,bounds.height*0.17),
              box.minX>=bounds.minX+90,box.midX>bounds.midX else { return false }
        return true
    }
    enum MessageBoxCheck:String {
        case available = "输入框和会话核对通过 · 未读取正文，未发送"
        case noFocus = "未检测到输入框 · 点聊天底部再试，仍无效可在飞咕复制听写"
        case notInComposer = "请点聊天底部的消息框，再短按白键核对"
        case noConversation = "未确认会话 · 请在主窗口选中聊天，再点消息框"
        case noCaret = "无法核对光标 · 听写后可在飞咕复制文字"
    }
    // The White-key diagnostic works on an empty chat. Inspect capability
    // names only. Do not create a delivery, arm a send, or fetch any text.
    static func checkMessageBox(in app:AXUIElement) -> MessageBoxCheck {
        guard let window=node(app,kAXFocusedWindowAttribute),
              let field=node(app,kAXFocusedUIElementAttribute) else { return .noFocus }
        guard messageBoxLayout(field,window:window),str(field,kAXRoleAttribute)=="AXTextArea"
        else { return .notInComposer }
        var attributes:CFArray?
        guard AXUIElementCopyAttributeNames(field,&attributes) == .success,
              let names=attributes as? [String],names.contains(kAXValueAttribute),
              names.contains(kAXSelectedTextRangeAttribute) else { return .noCaret }
        guard let chat=conversation(in:window,beside:field),chat.current(in:window) else { return .noConversation }
        guard same(node(app,kAXFocusedWindowAttribute),window),same(node(app,kAXFocusedUIElementAttribute),field)
        else { return .noFocus }
        return .available
    }
    static func messagingField(_ field:AXUIElement, window:AXUIElement) -> Bool {
        guard messageBoxLayout(field,window:window) else {return false}
        let hints=[kAXSubroleAttribute,kAXIdentifierAttribute,kAXPlaceholderValueAttribute,kAXDescriptionAttribute]
            .map{ str(field,$0).lowercased() }.joined(separator:" ")
        guard !["search","secure","password","filter","remark","rename","login","find","搜索","查找","备注","密码","验证","重命名","筛选","签名"].contains(where:hints.contains) else {return false}
        return str(field,kAXRoleAttribute)=="AXTextArea" ||
            ["输入消息","发送消息","发消息","message input","type a message","chatinput","chat_input"].contains(where:hints.contains)
    }
    static func resolveEditor(_ window:AXUIElement, app:AXUIElement, bundle:String, focusedOnly:Bool = false, textCaret:Bool = false) throws -> AXUIElement {
        if ChatTarget.messenger(bundle) != nil {
            guard let field=node(app,kAXFocusedUIElementAttribute),messagingField(field,window:window)
            else { throw DictationError.noEditor }
            return field
        }
        let browser = ChatTarget.browsers.contains(bundle)
        var foundPage = !browser
        var seenWebArea = false
        var seenAddress = false
        func pageTarget(_ doc:AXUIElement) -> ChatTarget? {
            seenWebArea = true
            guard let url = pageURL(doc,window:window) else { return nil }
            seenAddress = true
            guard let dest = ChatTarget.resolve(bundle:bundle,document:url) else { return nil }
            foundPage = true
            return dest
        }
        func failure() -> DictationError {
            if foundPage { return .noEditor }
            if !seenWebArea { return .noWebArea }
            return seenAddress ? .noPage : .noAddress
        }
        func valid(_ e:AXUIElement,role:String,focused:Bool) -> Bool {
            guard ["AXTextArea","AXTextField","AXGroup"].contains(role) else { return false }
            let doc = document(of:e)
            if browser && doc == nil { return false }
            if let doc, let parent = parent(doc), document(of:parent) != nil { return false }
            let dest = doc.map(pageTarget) ?? ChatTarget.resolve(bundle:bundle,document:nil)
            guard let target = dest else { return false }
            return composer(e,role:role,web:browser ? target : nil,focused:focused,codex:target == .codex,
                            chrome:bundle == "com.google.Chrome")
        }
        if let focused = node(app,kAXFocusedUIElementAttribute), inside(focused,window) {
            if valid(focused,role:str(focused,kAXRoleAttribute),focused:true) { return focused }
            if let editable = node(focused,"AXEditableAncestor"), inside(editable,window),
               valid(editable,role:str(editable,kAXRoleAttribute),focused:true) { return editable }
            // Chrome may expose the clicked paragraph as the focus. Only
            // climb text descendants of a verified chat composer.
            if textCaret && browser {
                var child = focused
                for _ in 0..<4 {
                    guard ["AXStaticText","AXParagraph"].contains(str(child,kAXRoleAttribute)),
                          let p = parent(child) else { break }
                    if valid(p,role:str(p,kAXRoleAttribute),focused:true),
                       let doc = document(of:p), let chat = pageTarget(doc),
                       chat == .chatGPT || chat == .doubao { return p }
                    child = p
                }
            }
            // Never move from a terminal, search box or editor to a nearby Codex prompt.
            if bundle == ChatTarget.codexBundle,
               ["AXTextArea","AXTextField"].contains(str(focused,kAXRoleAttribute))
                || groupEditor(focused) || node(focused,"AXEditableAncestor") != nil {
                throw DictationError.noEditor
            }
        }
        guard !focusedOnly else { throw DictationError.focusChanged }
        // Search browser containers without treating the address bar as a text editor.
        var stack = [(window,false)]
        var count = 0
        var editors = [AXUIElement]()
        let deadline = uptime()+1.8
        while let (e,inDocument) = stack.popLast() {
            count += 1
            if count > 1800 || uptime() > deadline { throw failure() }
            let role = str(e,kAXRoleAttribute)
            if ["AXMenuBar","AXToolbar","AXStaticText","AXButton","AXLink","AXList","AXOutline","AXImage","AXMenu","AXRow"].contains(role) { continue }
            var inPage = inDocument
            if role == "AXWebArea" {
                guard !inDocument, pageTarget(e) != nil else { continue }
                inPage = true
            }
            if (!browser || inPage) && (role == "AXTextArea" || role == "AXTextField" ||
                (role == "AXGroup" && (groupEditor(e) ||
                 value(e,"AXEditable") as? Bool == true && doubaoEmptyPrompt(e)))) {
                if valid(e,role:role,focused:false) { editors.append(e) }
                if editors.count > 1 { throw DictationError.ambiguousEditor }
                continue
            }
            stack.append(contentsOf:children(e).map { ($0,inPage) })
        }
        guard editors.count == 1 else { throw failure() }
        return editors[0]
    }
}

@MainActor
final class ChatDelivery {
    private let conversation:AXRead.Conversation?
    private let pid:pid_t
    private let app:AXUIElement
    private let window:AXUIElement
    private let editor:AXUIElement
    private let document:AXUIElement?
    private let page:URL?
    private let title:String
    private let isBrowser:Bool
    private let bundleID:String
    private let hostApp:String
    fileprivate private(set) var originalText = ""
    private var initialHint = false
    fileprivate var caretIssue:String?
    private var requireDraft = false
    private(set) var recoveredWebBlank = false
    private(set) var writtenDraft = ""
    private(set) var followsCaret = false
    private var capturedCaret:CFRange?
    fileprivate private(set) var insertion:Range<Int>?
    var insertedInside:Bool { insertion.map { $0.upperBound < writtenDraft.utf16.count } ?? false }
    private var expectedCaret:Int?
    var hasDraft:Bool { !originalText.isEmpty }
    // For the explicit read-only check only. No original text in the UI or logs.
    var webCheck:String? {
        guard target == .chatGPT, bundleID == "com.google.Chrome" else { return nil }
        if recoveredWebBlank { return "空框已识别 · 兼容模式只填入" }
        if !hasDraft { return "空框已识别" }
        let kind:String
        if originalText == "\n" { kind = "单个换行" }
        else if originalText == AXRead.str(editor,kAXPlaceholderValueAttribute) { kind = "占位提示" }
        else if ChatTarget.normalize(originalText).isEmpty { kind = "空白字符" }
        else { return "已有内容，保留原文" }
        let cursor = selection()
        let position = !editorFocused() ? "未聚焦" : cursor == nil ? "光标未知" :
            cursor?.location == 0 && cursor?.length == 0 ? "光标在开头" : "光标或选区有变化"
        return "\(kind) · \(position) · 未确认空框"
    }
    let target:ChatTarget
    var displayName:String { target == .skydive ? "Skydive" : isBrowser ? "\(target.rawValue)网页（\(hostApp)）" : "\(target.rawValue)客户端" }

    // If the focused field is still being initialized at key-down, permit
    // one lookup at the hold threshold. Never search a different thread.
    @MainActor struct CodexLookup {
        private let pid:pid_t
        private let window,field,doc:AXUIElement
        private let url:URL
        private let title,text:String
        init?(_ pid:pid_t) {
            guard AXIsProcessTrusted(), let front = NSWorkspace.shared.frontmostApplication,
                  front.processIdentifier == pid, front.bundleIdentifier == ChatTarget.codexBundle else { return nil }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app,0.2)
            guard let window = AXRead.node(app,kAXFocusedWindowAttribute),
                  let field = AXRead.node(app,kAXFocusedUIElementAttribute),
                  AXRead.inside(field,window),
                  ["AXGroup","AXTextArea"].contains(AXRead.str(field,kAXRoleAttribute)),
                  AXRead.str(field,kAXSubroleAttribute) != "AXSecureTextField",
                  AXRead.classes(field).contains("ProseMirror"),
                  let doc = AXRead.document(of:field), let url = AXRead.pageURL(doc,window:window),
                  ChatTarget.resolve(bundle:ChatTarget.codexBundle,document:url) == .codex,
                  let text = AXRead.value(field,kAXValueAttribute) as? String else { return nil }
            self.pid = pid
            self.window = window
            self.field = field
            self.doc = doc
            self.url = url
            self.title = AXRead.str(window,kAXTitleAttribute)
            self.text = text
        }
        func resolve(atCaret:Bool = false) throws -> ChatDelivery {
            let next = try ChatDelivery(expected:pid,allowDraft:true,atCaret:atCaret)
            guard next.target == .codex, next.canReuse(pid), AXRead.same(next.window,window),
                  AXRead.same(next.editor,field), AXRead.same(next.document,doc), next.page == url,
                  next.title == title, next.originalText == text else { throw DictationError.unsafeTarget }
            next.requireDraft = true
            return next
        }
    }

    // Look only at the browser's current window and its selected document.
    // Never enumerate tabs, read a draft or navigate on a shortcut.
    static func selectedChatPage(_ pid:pid_t,bundle:String) -> ChatTarget? {
        guard AXIsProcessTrusted(), ChatTarget.browsers.contains(bundle) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.12)
        guard let window = AXRead.node(app,kAXFocusedWindowAttribute) else { return nil }
        let url:URL?
        if let field = AXRead.node(app,kAXFocusedUIElementAttribute), AXRead.inside(field,window),
           let doc = AXRead.document(of:field) {
            url = AXRead.pageURL(doc,window:window)
        } else {
            let value = AXRead.value(window,kAXDocumentAttribute)
            url = value as? URL ?? (value as? String).flatMap { URL(string:$0) }
        }
        return ChatTarget.resolve(bundle:bundle,document:url)
    }
    static func skyFocused(_ pid:pid_t) -> Bool {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application,0.2)
        guard let focused = AXRead.node(application,kAXFocusedUIElementAttribute) else { return false }
        return AXRead.globallyFocused(focused)
    }
    @MainActor struct SkyPanel {
        private let app:AXUIElement
        private let window:AXUIElement
        private let title:String
        private let compact:Bool
        // Continue can resume a task that controls the computer. Only report
        // its presence. Never use it as a microphone or other action target.
        static func needsContinue(pid:pid_t) -> Bool {
            guard AXIsProcessTrusted() else { return false }
            let app=AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app,0.12)
            guard let windows=AXRead.value(app,kAXWindowsAttribute) as? [AXUIElement] else { return false }
            for win in windows where AXRead.skyTitle(win)=="skydive launcher" &&
                AXRead.str(win,kAXSubroleAttribute)=="AXSystemDialog" &&
                AXRead.value(win,kAXMinimizedAttribute) as? Bool != true {
                var stack=AXRead.children(win), remaining=100
                while let e=stack.popLast(), remaining>0 {
                    remaining-=1
                    switch AXRead.str(e,kAXRoleAttribute) {
                    case "AXGroup","AXToolbar","AXLayoutArea","AXSplitGroup","AXScrollArea":
                        stack.append(contentsOf:AXRead.children(e))
                    case "AXButton":
                        for key in [kAXDescriptionAttribute,kAXTitleAttribute] {
                            let label=ChatTarget.normalize(AXRead.str(e,key)).lowercased()
                            if ["continue","resume","continue skydive","resume skydive","继续","继续任务","恢复任务"].contains(label) {
                                return true
                            }
                        }
                    default: break
                    }
                }
            }
            return false
        }
        static func compactState(pid:pid_t) -> AXRead.SkyBadge? {
            guard AXIsProcessTrusted() else { return nil }
            let app=AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app,0.2)
            return AXRead.skyBadge(app)?.state
        }
        init(pid:pid_t) throws {
            guard AXIsProcessTrusted() else { throw DictationError.permission }
            app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app,0.2)
            do {
                window = try AXRead.skyPanel(app,voiceOnly:true).0
                compact = false
            } catch DictationError.skyUnavailable {
                guard let badge=AXRead.skyBadge(app), badge.state == .listening else {
                    throw DictationError.skyUnavailable
                }
                window=badge.window
                compact=true
            }
            title = AXRead.skyTitle(window)
        }
        private var listeningBadge:Bool {
            guard AXIsProcessTrusted(), let badge=AXRead.skyBadge(app) else { return false }
            return badge.state == .listening && AXRead.same(badge.window,window)
        }
        enum Presence { case available, working, starting, missing }
        func presence() -> Presence {
            guard AXIsProcessTrusted(), AXRead.value(window,kAXMinimizedAttribute) as? Bool != true,
                  AXRead.skyWindow(window), AXRead.skyTitle(window) == title else { return .missing }
            if title == "skydive launcher", let badge=AXRead.skyBadge(app) {
                guard AXRead.same(badge.window,window) else { return .missing }
                switch badge.state {
                case .working: return .working
                case .starting: return .starting
                case .listening: return .available
                }
            }
            if compact { return .missing }
            let windows = AXRead.value(app,kAXWindowsAttribute) as? [AXUIElement] ?? []
            let found = windows.contains { AXRead.same($0,window) } || AXRead.same(AXRead.node(app,kAXFocusedWindowAttribute),window)
            return found ? .available : .missing
        }
        func present() -> Bool { presence() == .available }
        enum MicRequest {
            case opened, unmuting, alreadyOn, waiting, draft, unknownButton, interrupted, failed
        }
        var micAction:AXRead.MicAction? {
            if !compact, let action=AXRead.skyMicControl(window)?.action { return action }
            return listeningBadge ? .alreadyOn : nil
        }
        private func empty(_ field:AXUIElement) -> Bool {
            guard let text = try? ChatDelivery.readValue(field,sky:true) else { return false }
            let count = AXRead.value(field,kAXNumberOfCharactersAttribute) as? Int
            if text.isEmpty { return count == nil || count == 0 }
            // Only a confirmed zero-character native placeholder can stand in for an empty field.
            return count == 0 && ChatTarget.skyPrompt(text) &&
                AXRead.str(field,kAXPlaceholderValueAttribute) == text
        }
        // The launcher can display its own transcript. Never turn an older
        // instruction or a replacement panel into a voice confirmation.
        struct SpokenText {
            fileprivate let window:AXUIElement
            fileprivate let field:AXUIElement
            fileprivate let body:String
            let created:Double
            var expired:Bool { uptime()-created >= 60 }
            @MainActor fileprivate func matches(_ candidate:ChatDelivery) -> Bool {
                !expired && candidate.target == .skydive &&
                    AXRead.same(candidate.window,window) && AXRead.same(candidate.editor,field) &&
                    candidate.originalText.utf8.elementsEqual(body.utf8)
            }
        }
        private func currentField() -> AXUIElement? {
            guard !compact, present(), let (win,field) = try? AXRead.skyPanel(app),
                  AXRead.same(win,window) else { return nil }
            return field
        }
        func emptyInput() -> AXUIElement? {
            guard let field = currentField(), empty(field) else { return nil }
            return field
        }
        func spokenText(from origin:AXUIElement) -> SpokenText? {
            guard let field = currentField(), AXRead.same(field,origin),
                  let body = try? ChatDelivery.readValue(field,sky:true),
                  !ChatTarget.normalize(body).isEmpty, body != AXRead.str(field,kAXPlaceholderValueAttribute),
                  (AXRead.value(field,kAXNumberOfCharactersAttribute) as? Int) != 0 else { return nil }
            return SpokenText(window:window,field:field,body:body,created:uptime())
        }
        func requestMic(unmuteOnly:Bool = false, held:()->Bool) -> MicRequest {
            guard present(), held(), !CGEventSource.buttonState(.combinedSessionState,button:.left) else { return .interrupted }
            if listeningBadge { return .alreadyOn }
            if compact { return .waiting }
            guard let (current,field) = try? AXRead.skyPanel(app), AXRead.same(current,window) else { return .waiting }
            guard let control = AXRead.skyMicControl(window), AXRead.inside(control.button,window) else { return .unknownButton }
            if control.action == .alreadyOn { return .alreadyOn }
            if unmuteOnly && control.action != .unmute { return .waiting }
            guard empty(field) else { return .draft }
            guard present(), AXRead.inside(field,window), empty(field),
                  let latest = AXRead.skyMicControl(window), latest.action == control.action,
                  AXRead.same(latest.button,control.button), AXRead.inside(latest.button,window),
                  !CGEventSource.buttonState(.combinedSessionState,button:.left), held() else { return .interrupted }
            // Never retry an attempted action, even if AX does not acknowledge it.
            guard AXUIElementPerformAction(latest.button,kAXPressAction as CFString) == .success else { return .failed }
            return latest.action == .unmute ? .unmuting : .opened
        }
    }
    // Only called for the running Skydive process resolved by its exact bundle ID.
    @MainActor struct SkyFocus {
        fileprivate let application:AXUIElement
        fileprivate let window:AXUIElement
        fileprivate let field:AXUIElement
        fileprivate let pid:pid_t
        fileprivate let original:String
        func retryFocus() throws {
            try Task.checkCancellation()
            guard AXIsProcessTrusted() else { throw DictationError.permission }
            let (win,current) = try AXRead.skyPanel(application)
            guard AXRead.same(win,window), AXRead.same(current,field) else { throw DictationError.unsafeTarget }
            guard try ChatDelivery.readValue(field,sky:true) == original else { throw DictationError.draft }
            if !isFocused() {
                _ = AXUIElementPerformAction(win,kAXRaiseAction as CFString)
                _ = AXUIElementSetAttributeValue(field,kAXFocusedAttribute as CFString,kCFBooleanTrue)
            }
        }
        // A nonactivating panel can acknowledge AXFocused yet leave the previous
        // app in control. Only target the same unchanged field after a hit test.
        func requestInsertionPoint() throws {
            try Task.checkCancellation()
            guard AXIsProcessTrusted(), !CGEventSource.buttonState(.combinedSessionState,button:.left) else {
                throw DictationError.skyNotReady
            }
            if AXRead.globallyFocused(field) { return }
            let (win,current) = try AXRead.skyPanel(application)
            guard AXRead.same(win,window), AXRead.same(current,field) else { throw DictationError.unsafeTarget }
            guard try ChatDelivery.readValue(field,sky:true) == original else { throw DictationError.draft }
            guard let point = AXRead.skyHitPoint(field),
                  let down = CGEvent(mouseEventSource:nil,mouseType:.leftMouseDown,mouseCursorPosition:point,mouseButton:.left),
                  let up = CGEvent(mouseEventSource:nil,mouseType:.leftMouseUp,mouseCursorPosition:point,mouseButton:.left)
            else { throw DictationError.skyNotReady }
            down.flags = []
            up.flags = []
            down.setIntegerValueField(.mouseEventClickState,value:1)
            up.setIntegerValueField(.mouseEventClickState,value:1)
            down.postToPid(pid)
            up.postToPid(pid)
        }
        func isFocused() -> Bool { AXRead.globallyFocused(field) }
        func matches(_ editor:ChatDelivery) -> Bool {
            AXRead.same(field,editor.editor) && AXRead.same(window,editor.window) && editor.originalText == original
        }
    }
    @discardableResult
    static func focusSky(_ pid:pid_t,allowDraft:Bool = false) throws -> SkyFocus {
        guard AXIsProcessTrusted() else { throw DictationError.permission }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application,0.25)
        let (win,field) = try AXRead.skyPanel(application)
        let original = try readValue(field,sky:true)
        guard allowDraft || original.isEmpty else { throw DictationError.draft }
        if !AXRead.globallyFocused(field) {
            _ = AXUIElementPerformAction(win,kAXRaiseAction as CFString)
            _ = AXUIElementSetAttributeValue(field,kAXFocusedAttribute as CFString,kCFBooleanTrue)
        }
        return SkyFocus(application:application,window:win,field:field,pid:pid,original:original)
    }
    init(expected:pid_t, skyPanel:Bool = false, allowDraft:Bool = false, focusedOnly:Bool = false, atCaret:Bool = false) throws {
        guard AXIsProcessTrusted() else { throw DictationError.permission }
        let bundle:String
        if skyPanel {
            guard Self.skyFocused(expected) else { throw DictationError.skyNotReady }
            bundle = ChatTarget.skyBundle
        } else {
            guard let current = NSWorkspace.shared.frontmostApplication,
                  current.processIdentifier == expected,let id = current.bundleIdentifier,
                  ChatTarget.clients.contains(id) || ChatTarget.browsers.contains(id) ||
                  id == ChatTarget.weComBundle else { throw DictationError.unsupportedApp }
            // WeChat has no automatic editor or Return path, even if a future
            // client happens to expose the same controls as WeCom.
            bundle = id
        }
        pid = expected
        bundleID = bundle
        isBrowser = ChatTarget.browsers.contains(bundle)
        hostApp = bundle == "com.apple.Safari" ? "Safari" : (bundle == "com.microsoft.edgemac" ? "Edge" : "Chrome")
        let application = AXUIElementCreateApplication(expected)
        AXUIElementSetMessagingTimeout(application,0.25)
        app = application
        let win:AXUIElement, field:AXUIElement
        if bundle == ChatTarget.skyBundle {
            (win,field) = try AXRead.skyPanel(application)
        } else {
            guard let front = AXRead.node(application,kAXFocusedWindowAttribute),
                  !["AXDialog","AXSystemDialog"].contains(AXRead.str(front,kAXSubroleAttribute)) else { throw DictationError.noWindow }
            win = front
            field = try AXRead.resolveEditor(win,app:application,bundle:bundle,focusedOnly:focusedOnly,textCaret:atCaret)
        }
        window = win
        editor = field
        if ChatTarget.messenger(bundle) != nil {
            guard let active=AXRead.conversation(in:win,beside:field) else { throw DictationError.chatIdentity }
            conversation=active
        } else { conversation=nil }
        let doc = AXRead.document(of:field)
        document = doc
        let url = doc.flatMap { AXRead.pageURL($0,window:win) }
        page = url
        title = AXRead.str(win,kAXTitleAttribute)
        guard doc == nil || url != nil, let dest = ChatTarget.resolve(bundle:bundle,document:url) else { throw DictationError.unsafeTarget }
        target = dest
        if focusedOnly && !editorFocused(allowWebParagraph:atCaret) { throw DictationError.focusChanged }
        if allowDraft { originalText = try contents() }
        try verify(expectedText:originalText,focused:false)
        initialHint = confirmedPlaceholder(originalText)
        followsCaret = atCaret || target.isMessenger
        if followsCaret && editorFocused(allowWebParagraph:true) { capturedCaret = selection() }
    }
    func stillFront() -> Bool {
        if target == .skydive {
            return AXRead.globallyFocused(editor) && AXRead.skyEditor(editor,in:window)
                && AXRead.str(window,kAXTitleAttribute) == title
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              AXRead.same(AXRead.node(app,kAXFocusedWindowAttribute),window),
              AXRead.str(window,kAXTitleAttribute) == title else { return false }
        if target.isMessenger {
            return NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID &&
                AXRead.same(AXRead.node(app,kAXFocusedUIElementAttribute),editor) &&
                AXRead.messagingField(editor,window:window) && conversation?.current(in:window) == true
        }
        if let doc = document {
            guard AXRead.pageURL(doc,window:window) == page, AXRead.same(AXRead.document(of:editor),doc) else { return false }
        }
        return true
    }
    private static func readValue(_ field:AXUIElement,sky:Bool) throws -> String {
        if let value = AXRead.value(field,kAXValueAttribute) as? String { return value }
        if sky, (AXRead.value(field,kAXNumberOfCharactersAttribute) as? Int) == 0 { return "" }
        throw DictationError.unreadableEditor
    }
    private func contents() throws ->String {
        let raw = AXRead.value(editor,kAXValueAttribute) as? String
        if target == .codex, bundleID == ChatTarget.codexBundle, raw != "", isEmptyCodexRenderer(raw) {
            requireDraft = true
            return ""
        }
        if isBrowser, target == .doubao, AXRead.doubaoEmptyPrompt(editor),
           editorFocused(allowWebParagraph:true), AXRead.str(editor,kAXSelectedTextAttribute).isEmpty,
           raw == nil || raw == "\n",
           (AXRead.value(editor,kAXNumberOfCharactersAttribute) as? Int ?? 0) <= 1 {
            requireDraft = true
            return ""
        }
        let text = try raw ?? Self.readValue(editor,sky:target == .skydive)
        if target == .chatGPT, bundleID == "com.google.Chrome", text == "\n",
           AXRead.chromeTabLine(editor) {
            // Stop/queue controls belong to the previous response. They
            // block submission, but do not put text in this empty editor.
            guard editorFocused(allowWebParagraph:true),
                  nearbyButton(.send,anyMatch:true) == nil else { throw DictationError.draft }
            recoveredWebBlank = true
            return ""
        }
        if target == .chatGPT, isBrowser, !text.isEmpty, chromeBlank(text) {
            // A renderer filler is not proof of an empty pre-existing draft.
            // Never promote this recovery to automatic submission.
            recoveredWebBlank = true
            return ""
        }
        // Tiptap exposes its CSS hint as accessible text. Require positive evidence
        // of an empty document as well as an exact known placeholder.
        if isBrowser, target == .doubao,
           ["发消息或按住空格说话...","发消息或按住空格说话…"].contains(text),
           AXRead.classes(editor).joined(separator:" ").lowercased().contains("tiptap") {
            let children = AXRead.children(editor)
            let markedEmpty = children.count == 1 && AXRead.classes(children[0])
                .joined(separator:" ").split(separator:" ").contains("is-editor-empty")
            if markedEmpty || (AXRead.value(editor,kAXNumberOfCharactersAttribute) as? Int) == 0 { return "" }
        }
        return text
    }
    // A Codex prompt with attachments can enable Send while its text is
    // empty. Use the editor's own empty markers instead of its button state.
    private func isEmptyCodexRenderer(_ raw:String?) -> Bool {
        guard AXRead.classes(editor).joined(separator:" ").lowercased().split(separator:" ").contains("prosemirror") else { return false }
        let text = raw ?? ""
        let placeholder = AXRead.str(editor,kAXPlaceholderValueAttribute)
        guard text.isEmpty || Self.isBlankValue(text) || text == placeholder else { return false }
        if AXRead.value(editor,kAXNumberOfCharactersAttribute) as? Int == 0 { return true }
        var node = editor
        for _ in 0..<4 {
            let classes = AXRead.classes(node).joined(separator:" ").lowercased().split(separator:" ")
            if classes.contains("is-editor-empty") || classes.contains("is-empty") && text == placeholder {
                return true
            }
            let children = AXRead.children(node)
            guard children.count == 1 else { break }
            node = children[0]
        }
        return false
    }
    private func chromeBlank(_ text:String) -> Bool {
        guard bundleID == "com.google.Chrome",
              AXRead.str(editor,kAXRoleAttribute) == "AXTextArea",
              AXRead.str(editor,"AXDOMIdentifier") == "prompt-textarea" ||
                AXRead.classes(editor).contains("ProseMirror") ||
                ["输入","Input","询问 ChatGPT","询问ChatGPT","Ask ChatGPT","Ask anything"].contains(AXRead.str(editor,kAXDescriptionAttribute)),
              let cursor = selection(), cursor.location == 0, cursor.length == 0,
              editorFocused(allowWebParagraph:true),
              AXRead.str(editor,kAXSelectedTextAttribute).isEmpty else { return false }
        let count = AXRead.value(editor,kAXNumberOfCharactersAttribute) as? Int
        if text != "\n" {
            guard count == 0, !ChatTarget.normalize(text).isEmpty,
                  AXRead.str(editor,kAXPlaceholderValueAttribute).utf8.elementsEqual(text.utf8) else { return false }
            return nearbyButton(.send,anyMatch:true) == nil
        }
        guard nearbyButton(.send,anyMatch:true) == nil else { return false }
        guard count == nil || count == 0 || count == 1 else { return false }
        if count == 0 || firstEditableCharacter() == "" { return true }
        // Chrome can count the lone line break. Require an empty paragraph
        // without any text, attachment or secondary editable child.
        var node = editor
        for _ in 0..<3 {
            guard let children = AXRead.value(node,kAXChildrenAttribute) as? [AXUIElement] else { return false }
            if children.isEmpty { return true }
            guard children.count == 1, let child = children.first,
                  ["AXGroup","AXParagraph","AXLineBreak"].contains(AXRead.str(child,kAXRoleAttribute)),
                  AXRead.str(child,kAXValueAttribute).isEmpty else { return false }
            node = child
        }
        return false
    }
    private func verify(expectedText:String,focused:Bool,finalWebRead:Bool = false) throws {
        try Task.checkCancellation()
        guard stillFront(),AXRead.inside(editor,window) else { throw DictationError.unsafeTarget }
        if focused && !editorFocused(allowWebParagraph:finalWebRead || followsCaret) { throw DictationError.focusChanged }
        guard try contents() == expectedText else { throw expectedText.isEmpty ? DictationError.draft : DictationError.failedWrite }
    }
    // Restrict click-tolerant undo to the verified web composer. A collapsed
    // caret is not a deletion boundary: the queue owns the exact prior offset.
    fileprivate var webUndo:Bool {
        // resolveEditor already verified this exact chatgpt.com editor.
        // Chrome can expose only the localized label "输入" after a click.
        target == .chatGPT && isBrowser && document != nil && page != nil &&
        AXRead.str(editor,kAXSubroleAttribute) != "AXSecureTextField"
    }
    private func editorFocused(allowWebParagraph:Bool = false) -> Bool {
        if target == .skydive { return AXRead.globallyFocused(editor) }
        guard let focused = AXRead.node(app,kAXFocusedUIElementAttribute) else { return false }
        if AXRead.same(focused,editor) || (AXRead.same(AXRead.node(focused,"AXEditableAncestor"),editor) && AXRead.inside(focused,window)) { return true }
        // A web composer can move accessibility focus to its current paragraph
        // after line wrapping. Never extend this exception to submission.
        let webParagraph = allowWebParagraph && (webUndo || target == .doubao && isBrowser && document != nil)
        guard target == .codex || webParagraph, AXRead.inside(focused,window) else { return false }
        // Only accept non-interactive text descendants of this exact field.
        var child = focused
        for _ in 0..<4 {
            guard ["AXStaticText","AXParagraph"].contains(AXRead.str(child,kAXRoleAttribute)),
                  let parent = AXRead.parent(child) else { return false }
            if AXRead.same(parent,editor) { return true }
            child = parent
        }
        return false
    }
    private enum ButtonKind { case send, voiceMode, dictation, blockedSubmit }
    private func nearbyButton(_ kind:ButtonKind, anyMatch:Bool = false) -> AXUIElement? {
        var ancestor = AXRead.parent(editor)
        for _ in 0..<5 {
            guard let container = ancestor,
                  !["AXWindow","AXWebArea"].contains(AXRead.str(container,kAXRoleAttribute)) else { break }
            var nodes = AXRead.children(container)
            var found = [AXUIElement]()
            var budget = 48
            while let node = nodes.popLast() {
                budget -= 1
                if budget < 0 { return nil }
                if AXRead.same(node,editor) { continue }
                let role = AXRead.str(node,kAXRoleAttribute)
                if role == "AXButton" {
                    let names = [kAXTitleAttribute,kAXDescriptionAttribute,kAXHelpAttribute].map {
                        AXRead.str(node,$0).lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
                    }
                    var labels = ["send","send message","send prompt","发送","发送消息","发送提示","发送提示词"]
                    if target == .codex {
                        labels += ["submit prompt","send follow-up","发送后续消息","提交提示","发送至 codex"]
                        // Match complete titles only. Never accept Run, Queue or a partial match.
                        let suffixes = [" (enter)"," (return)","（回车）"," (回车)"," ↵"]
                        labels += labels.flatMap { label in suffixes.map { label + $0 } }
                    }
                    if kind == .dictation { labels = ["听写","开始听写","语音听写","dictate","start dictation","dictation"] }
                    if kind == .voiceMode {
                        labels = ["语音模式","开始语音模式","启动语音模式","使用语音模式","进入语音模式","开启语音模式",
                                  "开始语音对话","启动语音对话","voice mode","start voice mode","use voice mode","start voice chat"]
                    }
                    if kind == .blockedSubmit {
                        let busy = ["停止","停止生成","停止回复","停止响应","停止任务","停止流式传输","加入队列",
                                    "stop","stop generating","stop streaming","stop response","stop task","queue","queue message"]
                        if names.contains(where:busy.contains) ||
                            (names.contains(where:labels.contains) && AXRead.value(node,kAXEnabledAttribute) as? Bool == false) {
                            return node
                        }
                        continue
                    }
                    if names.contains(where:labels.contains),
                       AXRead.value(node,kAXEnabledAttribute) as? Bool == true {
                        if anyMatch { return node }
                        found.append(node)
                    }
                } else if role == "AXGroup" || role == "AXToolbar" { nodes.append(contentsOf:AXRead.children(node)) }
            }
            if found.count == 1 { return found[0] }
            if found.count > 1 { return nil }
            ancestor = AXRead.parent(container)
        }
        return nil
    }
    private func awaitText(_ expected:String, before tail:String = "", finalWebRead:Bool = false) async throws {
        // Web editors render asynchronously. Only wait for empty or partial
        // prefixes. A conflicting edit must never trigger a retry.
        for attempt in 0...15 {
            try await Task.sleep(nanoseconds:attempt == 0 ? 40_000_000 : 60_000_000)
            try Task.checkCancellation()
            guard stillFront(), editorFocused(allowWebParagraph:finalWebRead || followsCaret) else { throw DictationError.focusChanged }
            let actual = try contents()
            if actual == expected { return }
            guard actual.hasSuffix(tail), expected.dropLast(tail.count).hasPrefix(actual.dropLast(tail.count)) else {
                throw DictationError.failedWrite
            }
            if attempt == 15 { throw actual.isEmpty ? DictationError.noInput : DictationError.partialInput }
        }
    }
    private func typeCharacter(_ character:Character) throws {
        try Task.checkCancellation()
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              editorFocused(allowWebParagraph:followsCaret) else { throw DictationError.focusChanged }
        // Both messengers can reuse the focused control across conversations.
        if target.isMessenger && conversation?.current(in:window) != true {
            throw DictationError.focusChanged
        }
        let units = Array(String(character).utf16)
        guard units.count <= 20,
              let down = CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:true),
              let up = CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:false) else { throw DictationError.failedWrite }
        down.flags = []
        up.flags = []
        units.withUnsafeBufferPointer { buffer in
            down.keyboardSetUnicodeString(stringLength:buffer.count,unicodeString:buffer.baseAddress)
            up.keyboardSetUnicodeString(stringLength:buffer.count,unicodeString:buffer.baseAddress)
        }
        down.postToPid(pid)
        up.postToPid(pid)
    }
    private func typeText(_ text:String, after prefix:String = "", before tail:String = "", finalWebRead:Bool = false) async throws {
        // Chromium contenteditable views may acknowledge an AX edit without
        // changing their document. Use one Unicode character per key pair.
        var entered = prefix
        var batch = 0
        for character in text {
            if batch == 0 {
                try verify(expectedText:entered + tail,focused:true)
                if !tail.isEmpty {
                    guard let range = selection(), range.length == 0, range.location == entered.utf16.count,
                          editorAcceptsKey, AXRead.str(editor,kAXSelectedTextAttribute).isEmpty else { throw DictationError.caret }
                } else if !prefix.isEmpty && !caretAtEnd(of:entered) { throw DictationError.focusChanged }
            }
            try typeCharacter(character)
            entered.append(character)
            batch += 1
            if batch == 12 {
                try await awaitText(entered + tail,before:tail,finalWebRead:finalWebRead && entered == prefix + text)
                batch = 0
            }
        }
        if batch > 0 { try await awaitText(entered + tail,before:tail,finalWebRead:finalWebRead) }
    }
    // AX can place the caret at the *apparent* end of a non-editable
    // suggestion. The renderer then drops the entire suggestion on input.
    // Use one real character, never a disposable probe, delete or retry.
    private func startCodexDraft(_ addition:String, previous:String, atEnd:Bool, trial:Bool, draftOnly:Bool) async throws -> String {
        guard let first = addition.first else { throw DictationError.empty }
        try verify(expectedText:previous,focused:true)
        if atEnd {
            guard caretAtEnd(of:previous) else { throw DictationError.caret }
        } else {
            if draftOnly && Self.isBlankValue(previous) {
                try verifyBlankComposer(previous)
            } else if !codexSuggestion(previous,trial:trial) {
                guard draftOnly else { throw DictationError.caret }
                try await checkStationaryHint(previous)
            }
            requireDraft = true
        }
        try typeCharacter(first)
        let initial = String(first)
        let appended = previous + initial
        let remainder = String(addition.dropFirst())
        for _ in 0..<18 {
            try await Task.sleep(nanoseconds:40_000_000)
            try Task.checkCancellation()
            guard canReuse(pid) else { throw DictationError.focusChanged }
            let readback = try contents()
            if readback == previous || readback.isEmpty { continue }
            if readback == initial + previous && readback != appended { continue }
            guard readback == initial || (atEnd && readback == appended) else {
                throw trial ? DictationError.codexFirstMismatch : DictationError.failedWrite
            }
            // A renderer can briefly expose the old prefix together with the
            // first character. Wait for the text and caret to agree.
            guard caretAtEnd(of:readback) else { continue }
            try await Task.sleep(nanoseconds:40_000_000)
            try Task.checkCancellation()
            guard canReuse(pid) else { throw DictationError.focusChanged }
            guard try contents() == readback, caretAtEnd(of:readback) else { continue }
            do { try await typeText(remainder,after:readback) }
            catch DictationError.failedWrite where trial { throw DictationError.codexTailMismatch }
            return readback + remainder
        }
        throw DictationError.partialInput
    }
    fileprivate func canReuse(_ expected:pid_t,forUndo:Bool = false) -> Bool {
        pid == expected && stillFront() && AXRead.inside(editor,window) && editorFocused(allowWebParagraph:forUndo)
    }
    fileprivate func sameEditor(as other:ChatDelivery) -> Bool {
        pid == other.pid && target == other.target && page == other.page && title == other.title
            && (!target.isMessenger || conversation?.matches(other.conversation) == true)
            && AXRead.same(window,other.window) && AXRead.same(editor,other.editor)
    }
    fileprivate func remainsActive(afterActivationOf active:pid_t) -> Bool {
        (target == .skydive || active == pid) && stillFront()
    }
    private func selection() -> CFRange? {
        guard let raw = AXRead.value(editor,kAXSelectedTextRangeAttribute),
              CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(raw as! AXValue,.cfRange,&range),range.location >= 0,range.length >= 0 else { return nil }
        return range
    }
    private func caretAtEnd(of text:String) -> Bool {
        guard let range = selection(),range.length == 0,range.location == text.utf16.count else { return false }
        return AXRead.str(editor,kAXValueAttribute) == text
    }
    private func confirmedPlaceholder(_ text:String) -> Bool {
        guard target == .codex, !text.isEmpty,
              let range = selection(), range.length == 0, range.location == 0 else { return false }
        return (AXRead.value(editor,kAXNumberOfCharactersAttribute) as? Int) == 0 &&
            AXRead.str(editor,kAXPlaceholderValueAttribute) == text
    }
    private func firstEditableCharacter() -> String? {
        var first = CFRange(location:0,length:1)
        var result:CFTypeRef?
        guard let range = AXValueCreate(.cfRange,&first),
              AXUIElementCopyParameterizedAttributeValue(editor,kAXStringForRangeParameterizedAttribute as CFString,
                                                         range,&result) == .success else { return nil }
        return result as? String
    }
    // Codex may expose the suggested follow-up as AXValue even though its
    // editor is empty. Never classify a draft from its wording or color.
    private func codexSuggestion(_ text:String,trial:Bool) -> Bool {
        guard target == .codex, bundleID == ChatTarget.codexBundle, !text.isEmpty,
              let range = selection(), range.length == 0, range.location == 0,
              AXRead.str(editor,kAXValueAttribute) == text else { return false }
        let count = AXRead.value(editor,kAXNumberOfCharactersAttribute) as? Int
        let sameHint = AXRead.str(editor,kAXPlaceholderValueAttribute) == text
        if count == 0 && sameHint { return true }
        guard nearbyButton(.send,anyMatch:true) == nil else { return false }
        // Inspect only a single chain. Never infer emptiness from a widget
        // somewhere among real paragraphs or from a microphone alone.
        var node = editor
        var decoration = false
        for _ in 0..<4 {
            let tokens = Set(AXRead.classes(node).joined(separator:" ").lowercased().split(separator:" "))
            if tokens.contains("is-editor-empty") || tokens.contains("ghost-text") || tokens.contains("suggested-prompt") { return true }
            if tokens.contains("placeholder") || tokens.contains("prosemirror-widget") { decoration = true }
            let children = AXRead.children(node)
            guard children.count == 1 else { break }
            node = children[0]
        }
        if let first = firstEditableCharacter() { return first.isEmpty }
        if count == 0 || trial { return true }
        // A dictation microphone can coexist with a real draft. Only the
        // separate voice-mode action is evidence of the empty composer.
        return (count == nil && sameHint) || ((count == nil || decoration || sameHint) && nearbyButton(.voiceMode) != nil)
    }
    // Treat an invisible renderer value as a candidate only in the focused
    // Codex composer. Don't move the caret to the end of a virtual line.
    private static func isBlankValue(_ text:String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy {
            CharacterSet.whitespacesAndNewlines.contains($0) ||
            [0x200B,0xFEFF,0x2060].contains($0.value)
        }
    }
    private func verifyBlankComposer(_ text:String) throws {
        guard target == .codex, bundleID == ChatTarget.codexBundle, writtenDraft.isEmpty,
              text == originalText, Self.isBlankValue(text) else { throw DictationError.draft }
        try verify(expectedText:text,focused:true)
        let range = selection()
        let selected = AXRead.str(editor,kAXSelectedTextAttribute)
        guard (range?.length ?? 0) == 0, selected.isEmpty || (range != nil && Self.isBlankValue(selected)) else {
            caretIssue = "检测到选区，已停止"
            throw DictationError.caret
        }
        guard nearbyButton(.send,anyMatch:true) == nil else {
            caretIssue = "空框检测到发送按钮"
            throw DictationError.caret
        }
        try verify(expectedText:text,focused:true)
        guard (selection()?.length ?? 0) == 0 else { throw DictationError.caret }
    }
    // A displayed Codex suggestion can have a character count, a readable
    // first character and child nodes, just like a draft. After both end
    // moves fail, test one non-editing Right in this exact native composer.
    // Only a stationary, unselected caret allows the one-character handshake.
    private func checkStationaryHint(_ text:String) async throws {
        guard target == .codex, bundleID == ChatTarget.codexBundle,
              ChatTarget.resolve(bundle:bundleID,document:page) == .codex,
              writtenDraft.isEmpty, text == originalText else {
            caretIssue = "输入框内容已变化"
            throw DictationError.caret
        }
        // Some empty composers expose the suggestion and a zero character
        // count but no caret range until the first keystroke.
        if selection() == nil, AXRead.value(editor,kAXNumberOfCharactersAttribute) as? Int == 0,
           AXRead.str(editor,kAXSelectedTextAttribute).isEmpty,
           AXRead.str(editor,kAXPlaceholderValueAttribute) == text,
           nearbyButton(.send,anyMatch:true) == nil {
            try verify(expectedText:text,focused:true)
            return
        }
        guard let origin = selection(), origin.length == 0 else {
            caretIssue = "无法确认空框选区"
            throw DictationError.caret
        }
        // A leading empty paragraph can put the logical start at offset 1.
        // Only accept an offset which does not change during the probe.
        guard origin.location == 0 || origin.location == 1 && text.utf16.count > 1 else {
            caretIssue = "光标不在空框起点"
            throw DictationError.caret
        }
        func checkCursor() throws {
            try verify(expectedText:text,focused:true)
            guard let r = selection(), r.length == 0, r.location == origin.location,
                  AXRead.str(editor,kAXSelectedTextAttribute).isEmpty else {
                caretIssue = "光标已移动或有选区"
                throw DictationError.caret
            }
        }
        func verifyHint() throws {
            try checkCursor()
            let placeholder = AXRead.str(editor,kAXPlaceholderValueAttribute)
            guard placeholder.isEmpty || placeholder == text ||
                    ChatTarget.isComposer(role:"AXTextArea",hints:[placeholder],codex:true) else {
                caretIssue = "灰色建议发生变化"
                throw DictationError.caret
            }
            guard nearbyButton(.send,anyMatch:true) == nil else {
                caretIssue = "检测到可用发送按钮"
                throw DictationError.caret
            }
        }
        try verifyHint()
        guard let down = CGEvent(keyboardEventSource:nil,virtualKey:124,keyDown:true),
              let up = CGEvent(keyboardEventSource:nil,virtualKey:124,keyDown:false) else { throw DictationError.caret }
        try checkCursor()
        down.flags = []
        up.flags = []
        down.postToPid(pid)
        up.postToPid(pid)
        for _ in 0..<5 {
            try await Task.sleep(nanoseconds:40_000_000)
            try checkCursor()
        }
        try verifyHint()
        try checkCursor()
    }
    private func waitForEnd(_ previous:String) async throws -> Bool {
        for attempt in 0...5 {
            if attempt > 0 { try await Task.sleep(nanoseconds:30_000_000) }
            try verify(expectedText:previous,focused:true)
            if caretAtEnd(of:previous) { return true }
        }
        return false
    }
    private func requireEnd(of previous:String) async throws {
        guard !previous.isEmpty, !caretAtEnd(of:previous) else { return }
        try verify(expectedText:previous,focused:true)
        var end = CFRange(location:previous.utf16.count,length:0)
        if let value = AXValueCreate(.cfRange,&end),
           AXUIElementSetAttributeValue(editor,kAXSelectedTextRangeAttribute as CFString,value) == .success {
            if target != .codex {
                guard caretAtEnd(of:previous) else { throw DictationError.caret }
                try verify(expectedText:previous,focused:true)
                return
            }
            if try await waitForEnd(previous) { return }
        }
        // Some Electron fields reject AX range writes. Use one navigation
        // shortcut in this exact Codex composer, then verify before typing.
        guard target == .codex, bundleID == ChatTarget.codexBundle, selection() != nil,
              let down = CGEvent(keyboardEventSource:nil,virtualKey:125,keyDown:true),
              let up = CGEvent(keyboardEventSource:nil,virtualKey:125,keyDown:false) else { throw DictationError.caret }
        try verify(expectedText:previous,focused:true)
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        guard try await waitForEnd(previous) else { throw DictationError.caret }
    }
    // Submission still requires an end caret. Insertion and undo tolerate
    // a relocated, collapsed caret in the same unmodified draft.
    fileprivate func draftIssue(_ text:String, for expected:pid_t? = nil, forUndo:Bool = false, allowingInteriorCaret:Bool = false) -> TapIssue? {
        guard AXIsProcessTrusted(), canReuse(expected ?? pid,forUndo:forUndo) else { return .focus }
        guard !text.isEmpty, AXRead.str(editor,kAXValueAttribute).utf8.elementsEqual(text.utf8) else { return .edited }
        guard let range = selection(), range.length == 0 else { return .caret }
        if forUndo && (webUndo || followsCaret) {
            guard range.location <= text.utf16.count, AXRead.str(editor,kAXSelectedTextAttribute).isEmpty else { return .caret }
        } else if allowingInteriorCaret {
            guard Self.boundary(range.location,in:text) != nil, AXRead.str(editor,kAXSelectedTextAttribute).isEmpty else { return .caret }
        } else if range.location != text.utf16.count {
            guard target == .codex || (target == .chatGPT && isBrowser) else { return .caret }
            guard canReuse(pid,forUndo:forUndo) else { return .focus }
            guard let latest = selection(), latest.length == 0, latest.location == text.utf16.count else { return .caret }
        }
        return AXRead.str(editor,kAXValueAttribute).utf8.elementsEqual(text.utf8) ? nil : .edited
    }
    private var editorAcceptsKey:Bool {
        guard !CGEventSource.buttonState(.combinedSessionState,button:.left),
              AXRead.value(editor,kAXEnabledAttribute) as? Bool != false,
              AXRead.value(editor,kAXExpandedAttribute) as? Bool != true,
              AXRead.str(editor,kAXSubroleAttribute) != "AXSecureTextField" else { return false }
        let role = AXRead.str(window,kAXSubroleAttribute)
        // Skydive's verified floating composer is itself an AXSystemDialog.
        if role == "AXSystemDialog" {
            return target == .skydive && bundleID == ChatTarget.skyBundle && AXRead.skyEditor(editor,in:window)
        }
        return role != "AXDialog"
    }
    // Keep physical boundaries in AX UTF-16 units, but never split a
    // grapheme (including flags, composed accents and joined emoji).
    private static func boundary(_ offset:Int,in text:String) -> String.Index? {
        guard offset >= 0, offset <= text.utf16.count else { return nil }
        let i = String.Index(utf16Offset:offset,in:text)
        return i == text.endIndex || text.indices.contains(i) ? i : nil
    }
    private var realBody:Bool {
        guard !originalText.isEmpty, !initialHint, !recoveredWebBlank,
              AXRead.str(editor,kAXPlaceholderValueAttribute) != originalText,
              (AXRead.value(editor,kAXNumberOfCharactersAttribute) as? Int) != 0 else { return false }
        if target == .codex && (Self.isBlankValue(originalText) || codexSuggestion(originalText,trial:false)) { return false }
        return true
    }
    // Directions and manual Back are strictly focus-bound. They never search
    // for another input or place a cursor in an unfocused window.
    static func hasFocusedComposer(pid:pid_t) -> Bool {
        (try? ChatDelivery(expected:pid,allowDraft:true,focusedOnly:true)) != nil
    }

    static func focusedText(_ front:pid_t,skyPID:pid_t?) -> ChatDelivery? {
        let sky = skyPID.flatMap { skyFocused($0) ? $0 : nil }
        guard let snapshot = try? ChatDelivery(expected:sky ?? front,skyPanel:sky != nil,allowDraft:true,
                                                focusedOnly:true,atCaret:true), snapshot.realBody else { return nil }
        return snapshot
    }
    private func matchesCaret(_ offset:Int, in text:String) -> Bool {
        guard AXIsProcessTrusted(), editorAcceptsKey, canReuse(pid,forUndo:true),
              AXRead.str(editor,kAXValueAttribute).utf8.elementsEqual(text.utf8),
              let range = selection(), range.length == 0, range.location == offset,
              AXRead.str(editor,kAXSelectedTextAttribute).isEmpty else { return false }
        return Self.boundary(offset,in:text) != nil
    }
    func moveCaret(_ direction:RingDirection) -> Bool {
        guard !direction.vertical, let start = capturedCaret, start.length == 0 else { return false }
        let offset = expectedCaret ?? start.location
        guard matchesCaret(offset,in:originalText), let i = Self.boundary(offset,in:originalText) else { return false }
        let left = direction == .left
        guard left ? i > originalText.startIndex : i < originalText.endIndex else { return false }
        let next = left ? originalText.index(before:i) : originalText.index(after:i)
        var range = CFRange(location:next.utf16Offset(in:originalText),length:0)
        guard let raw = AXValueCreate(.cfRange,&range),
              AXUIElementSetAttributeValue(editor,kAXSelectedTextRangeAttribute as CFString,raw) == .success else { return false }
        // A browser may acknowledge AXSelectedTextRange before publishing it.
        // Flush the stale answer now so a second tap takes a fresh snapshot.
        // Only re-read, never issue a second movement or override a click.
        if let seen = selection(), seen.length == 0, seen.location == offset {
            _ = selection()
        }
        expectedCaret = range.location
        return true
    }
    func eraseCharacter() async throws {
        guard let start = capturedCaret, start.length == 0 else { throw UndoIssue.selection }
        guard start.location > 0 else { throw UndoIssue.start }
        guard realBody, matchesCaret(start.location,in:originalText),
              let i = Self.boundary(start.location,in:originalText) else { throw UndoIssue.changed }
        let previous = originalText.index(before:i).utf16Offset(in:originalText)
        _ = try await removeSegment(from:originalText,range:previous..<start.location,manual:true) { true }
    }
    // Later inserts are undone first, so each earlier range always addresses
    // the exact text snapshot at the time it was produced.
    fileprivate func firstBoundary(for text:String) -> [Range<Int>] {
        if let insertion { return [insertion] }
        let end = writtenDraft.utf16.count
        if writtenDraft.utf8.elementsEqual(text.utf8) { return [0..<end] }
        let expected = originalText + ChatTarget.suffix(text,after:originalText)
        guard writtenDraft.utf8.elementsEqual(expected.utf8) else { return [] }
        return [originalText.utf16.count..<end]
    }
    fileprivate func removeSegment(from text:String,range:Range<Int>,manual:Bool = false,stillValid:() -> Bool) async throws -> String {
        let end = text.utf16.count, offset = range.lowerBound
        guard !range.isEmpty, range.upperBound <= end, editorAcceptsKey,
              draftIssue(text,forUndo:true) == nil else { throw UndoIssue.changed }
        guard let index = Self.boundary(offset,in:text), let limit = Self.boundary(range.upperBound,in:text) else { throw UndoIssue.range }
        let remaining = String(text[..<index]) + String(text[limit...])
        var wanted = CFRange(location:offset,length:range.count)
        guard let value = AXValueCreate(.cfRange,&wanted),
              let down = CGEvent(keyboardEventSource:nil,virtualKey:51,keyDown:true),
              let up = CGEvent(keyboardEventSource:nil,virtualKey:51,keyDown:false),
              !Task.isCancelled, stillValid(), editorAcceptsKey, canReuse(pid,forUndo:true),
              AXRead.str(editor,kAXValueAttribute).utf8.elementsEqual(text.utf8),
              let origin = selection(), origin.length == 0, origin.location <= end,
              origin.location == end || webUndo || followsCaret,
              !manual || origin.location == range.upperBound,
              AXRead.str(editor,kAXSelectedTextAttribute).isEmpty,
              AXUIElementSetAttributeValue(editor,kAXSelectedTextRangeAttribute as CFString,value) == .success
        else { throw UndoIssue.range }
        // Selection setters can return success for a read-only editor. Never
        // issue a generic Undo or delete a collapsed/different selection.
        let attempts = (target == .chatGPT && isBrowser) ? 9 : 3
        for attempt in 0...attempts {
            guard !Task.isCancelled, stillValid(), AXIsProcessTrusted(), editorAcceptsKey, canReuse(pid,forUndo:true),
                  AXRead.str(editor,kAXValueAttribute).utf8.elementsEqual(text.utf8),
                  let actual = selection() else { throw UndoIssue.changed }
            if actual.location == offset && actual.length == range.count { break }
            // Wait only for the original collapsed caret while Chromium
            // publishes the selected range. Never delete a different selection.
            guard actual.location == origin.location, actual.length == 0, attempt < attempts else { throw UndoIssue.range }
            try await Task.sleep(nanoseconds:20_000_000)
        }
        let selected = AXRead.str(editor,kAXSelectedTextAttribute)
        guard selected.isEmpty || selected.utf8.elementsEqual(text[index..<limit].utf8),
              !Task.isCancelled, stillValid(), editorAcceptsKey, canReuse(pid,forUndo:true),
              AXRead.str(editor,kAXValueAttribute).utf8.elementsEqual(text.utf8),
              let final = selection(), final.location == offset, final.length == range.count else { throw UndoIssue.range }
        down.flags = []
        up.flags = []
        down.postToPid(pid)
        up.postToPid(pid)
        // Poll the result only. A lost acknowledgement never causes another key.
        for _ in 0..<12 {
            try await Task.sleep(nanoseconds:25_000_000)
            guard AXIsProcessTrusted(), canReuse(pid,forUndo:true) else { break }
            if let result = try? contents(),
               (result.utf8.elementsEqual(remaining.utf8) && (remaining.isEmpty || matchesCaret(offset,in:remaining))) ||
               (remaining.isEmpty && confirmedPlaceholder(result)) {
                writtenDraft = remaining
                insertion = nil
                return remaining
            }
        }
        throw UndoIssue.unconfirmed
    }
    // The caret is captured before recognition starts. For a queued second
    // clip use the insertion point produced by the preceding clip. Never
    // select, replace, or move to the end on a failed position check.
    private func insertHere(_ body:String,previous:String,continuing:Bool) async throws -> String? {
        guard followsCaret, !previous.isEmpty else { return nil }
        let offset:Int
        if continuing && !writtenDraft.isEmpty && writtenDraft.utf8.elementsEqual(previous.utf8) {
            offset = insertion?.upperBound ?? previous.utf16.count
        } else {
            guard previous.utf8.elementsEqual(originalText.utf8) else { throw DictationError.draft }
            if !continuing && !realBody {
                if target == .codex { return nil }
                throw DictationError.caret
            }
            guard let capture = capturedCaret, capture.length == 0 else { throw DictationError.caret }
            offset = capture.location
        }
        guard matchesCaret(offset,in:previous), let index = Self.boundary(offset,in:previous) else { throw DictationError.caret }
        if offset == previous.utf16.count { return nil }
        let left = String(previous[..<index]), right = String(previous[index...])
        let addition = try ChatTarget.message(body)
        let combined = left + addition + right
        let stop = offset + addition.utf16.count
        guard Self.boundary(offset,in:combined) != nil, Self.boundary(stop,in:combined) != nil else { throw DictationError.caret }
        try Task.checkCancellation()
        if isBrowser || target == .codex || target.isMessenger {
            try await typeText(addition,after:left,before:right,finalWebRead:webUndo)
        } else {
            try verify(expectedText:previous,focused:true)
            guard matchesCaret(offset,in:previous) else { throw DictationError.caret }
            let result = AXUIElementSetAttributeValue(editor,kAXSelectedTextAttribute as CFString,addition as CFString)
            if result == .success { try await awaitText(combined,before:right) }
            else if result == .attributeUnsupported || result == .notImplemented || result == .illegalArgument {
                try await typeText(addition,after:left,before:right)
            } else { throw DictationError.failedWrite }
        }
        try await Task.sleep(nanoseconds:100_000_000)
        try verify(expectedText:combined,focused:true,finalWebRead:webUndo)
        writtenDraft = combined
        insertion = offset..<stop
        return combined
    }
    // Append only to the exact untouched draft produced by this queue. This
    // path cannot submit, select, delete, or replace any existing text.
    fileprivate func appendContinuation(_ text:String, after previous:String) async throws -> String {
        if let result = try await insertHere(text,previous:previous,continuing:true) { return result }
        insertion = nil
        if target == .codex {
            // AXValue can update a little before AXSelectedTextRange. Never
            // move a user's caret or type a second time while waiting.
            for _ in 0..<8 {
                try verify(expectedText:previous,focused:true)
                if caretAtEnd(of:previous) { break }
                if let range = selection(), range.length > 0 { throw DictationError.draft }
                try await Task.sleep(nanoseconds:35_000_000)
            }
        }
        guard draftIssue(previous,forUndo:followsCaret) == nil else { throw DictationError.draft }
        let segment = try ChatTarget.message(text)
        let addition = target.isMessenger ? ChatTarget.suffix(segment,after:previous) :
            (previous.last?.isWhitespace == true ? "" : " ") + segment
        try await writeDraft(addition,after:previous,draftOnly:true)
        return previous + addition
    }
    private func writeDraft(_ text:String,after previous:String = "",dictation:Bool = false,codexTrial:Bool = false,draftOnly:Bool = false) async throws {
        guard stillFront(),AXRead.inside(editor,window) else { throw DictationError.unsafeTarget }
        if target.isMessenger {
            // Never reacquire focus, replace selected text, or move the user's
            // insertion point to the end in a direct message.
            let expected = dictation ? capturedCaret?.location : previous.utf16.count
            guard editorFocused(), editorAcceptsKey, let expected,
                  capturedCaret?.length == 0, matchesCaret(expected,in:previous) else { throw DictationError.caret }
        }
        func reconcile(_ old:String) throws -> String {
            let current = try contents()
            if current == old { return old }
            guard dictation, target == .codex, editorFocused(),
                  (initialHint && old == originalText && current.isEmpty && caretAtEnd(of:"")) ||
                  (old.isEmpty && confirmedPlaceholder(current)) else { throw DictationError.draft }
            requireDraft = true
            return current
        }
        if previous.isEmpty && recoveredWebBlank {
            // A disappearing hint must never cause us to refocus an editor,
            // replace a selection, or accept a suggestion on the user's behalf.
            guard editorFocused(allowWebParagraph:followsCaret), let range = selection(),
                  range.location == 0, range.length == 0,
                  AXRead.str(editor,kAXSelectedTextAttribute).isEmpty else { throw DictationError.focusChanged }
        }
        var previous = try reconcile(previous)
        if dictation && draftOnly && followsCaret {
            if try await insertHere(text,previous:previous,continuing:false) != nil { return }
            if originalText.isEmpty && !previous.isEmpty { throw DictationError.draft }
        }
        try verify(expectedText:previous,focused:false)
        if !editorFocused(allowWebParagraph:followsCaret) {
            guard !target.isMessenger else { throw DictationError.focusChanged }
            _ = AXUIElementSetAttributeValue(editor,kAXFocusedAttribute as CFString,kCFBooleanTrue)
            try await Task.sleep(nanoseconds:80_000_000)
            previous = try reconcile(previous)
        }
        try verify(expectedText:previous,focused:true)
        if dictation && target == .codex && previous.isEmpty {
            guard editorAcceptsKey, (selection()?.length ?? 0) == 0,
                  AXRead.str(editor,kAXSelectedTextAttribute).isEmpty else { throw DictationError.caret }
        }
        let codexStart = dictation && target == .codex && bundleID == ChatTarget.codexBundle && !previous.isEmpty
        let blank = codexStart && draftOnly && Self.isBlankValue(previous)
        var atEnd = !blank
        if !blank {
            do {
                if followsCaret && !previous.isEmpty && (realBody || !dictation) {
                    guard caretAtEnd(of:previous), AXRead.str(editor,kAXSelectedTextAttribute).isEmpty else { throw DictationError.caret }
                } else {
                    try await requireEnd(of:previous)
                }
            } catch DictationError.caret where codexStart && (!followsCaret || !realBody) {
                atEnd = false
            }
        }
        let text = dictation && atEnd ? ChatTarget.suffix(text,after:previous) : text
        var combined = previous + text
        // Allow final acknowledgement from the same web paragraph. Clicks
        // during legacy append cannot broaden its key or submission checks.
        let finalWebRead = draftOnly && webUndo
        if codexStart {
            combined = try await startCodexDraft(text,previous:previous,atEnd:atEnd,trial:codexTrial,draftOnly:draftOnly)
        } else if isBrowser || bundleID == ChatTarget.codexBundle || target.isMessenger {
            try await typeText(text,after:previous,finalWebRead:finalWebRead)
        } else {
            let status = AXUIElementSetAttributeValue(editor,kAXSelectedTextAttribute as CFString,text as CFString)
            if status == .attributeUnsupported || status == .notImplemented || status == .illegalArgument {
                try verify(expectedText:previous,focused:true)
                if previous.isEmpty {
                    guard AXUIElementSetAttributeValue(editor,kAXValueAttribute as CFString,text as CFString) == .success else { throw DictationError.failedWrite }
                    try await awaitText(combined)
                } else {
                    // Never replace an existing value. Only type the suffix
                    // into a foreground process with a verified end caret.
                    try await typeText(text,after:previous)
                }
            } else {
                guard status == .success else { throw DictationError.failedWrite }
                try await awaitText(combined)
            }
        }
        try await Task.sleep(nanoseconds:100_000_000)
        try verify(expectedText:combined,focused:true,finalWebRead:finalWebRead)
        writtenDraft = combined
    }
    func trySample(_ expected:SampleTarget) async throws {
        guard expected.bundle == bundleID, expected.target == target else { throw DictationError.wrongSampleTarget }
        guard !hasDraft else { throw DictationError.draft }
        try await writeDraft("遥控器测试")
    }
    enum Outcome { case draft, submitted }
    @discardableResult
    func deliver(_ transcript:String, sendToCodex:Bool = false, sendToSky:Bool = false, codexTrial:Bool = false, draftOnly:Bool = false) async throws -> Outcome {
        guard !codexTrial || (target == .codex && bundleID == ChatTarget.codexBundle) else { throw DictationError.unsafeTarget }
        let text = try ChatTarget.message(transcript)
        let onlyDraft = draftOnly || target.isMessenger
        try await writeDraft(text,after:originalText,dictation:true,codexTrial:codexTrial,draftOnly:onlyDraft)
        if codexTrial || onlyDraft || hasDraft || requireDraft || recoveredWebBlank { return .draft }
        if bundleID == ChatTarget.codexBundle && (target != .codex || !sendToCodex) { return .draft }
        if (target == .codex && !sendToCodex) || (target == .skydive && !sendToSky) { return .draft }
        // Preserve the legacy Codex opt-in's explicit disabled-button error.
        if replyBlocksSubmission {
            if target == .codex { throw DictationError.noCodexSendButton }
            return .draft
        }
        let action = try prepareSubmission(writtenDraft)
        try perform(action)
        return try await confirmSubmission()
    }
    // The physical white key authorizes only an already focused composer.
    // No focus changes, fallback editor search or text insertion in this path.
    fileprivate var whiteWholeSelection:Bool {
        guard target == .doubao, isBrowser, document != nil,
              !originalText.isEmpty, let range = selection(),
              range.location == 0, range.length == originalText.utf16.count else { return false }
        let selected = AXRead.str(editor,kAXSelectedTextAttribute)
        return selected.isEmpty || selected.utf8.elementsEqual(originalText.utf8)
    }
    fileprivate func currentWhiteText(wholeSelection:Bool = false) throws -> String {
        let text = originalText
        let visible = ChatTarget.normalize(text)
        guard !visible.isEmpty, !visible.hasPrefix("/"), !initialHint, !recoveredWebBlank,
              AXRead.str(editor,kAXPlaceholderValueAttribute) != text,
              (AXRead.value(editor,kAXNumberOfCharactersAttribute) as? Int) != 0 else { throw TapIssue.blank }
        guard editorAcceptsKey, !CGEventSource.buttonState(.combinedSessionState,button:.left) else { throw TapIssue.focus }
        if wholeSelection {
            guard AXIsProcessTrusted(), canReuse(pid) else { throw TapIssue.focus }
            guard AXRead.str(editor,kAXValueAttribute).utf8.elementsEqual(text.utf8) else { throw TapIssue.edited }
            guard whiteWholeSelection else { throw TapIssue.manualSelection }
        } else if let issue = draftIssue(text,allowingInteriorCaret:true) {
            throw issue == .caret ? TapIssue.manualSelection : issue
        }
        if !target.isMessenger && nearbyButton(.blockedSubmit) != nil { throw DictationError.noManualSendButton }
        return text
    }
    fileprivate func signature(_ text:String) -> Int {
        var key = Hasher()
        key.combine(pid)
        key.combine(target.rawValue)
        key.combine(page)
        key.combine(ChatTarget.normalize(text))
        return key.finalize()
    }
    fileprivate func verifiedButton(_ text:String, tapDeadline:Double?, manualWhite:Bool = false) throws -> AXUIElement? {
        let button = nearbyButton(.send)
        try verify(expectedText:text,focused:true)
        if let tapDeadline {
            // Button-only targets and the separate legacy Codex rehearsal.
            guard button != nil || target == .skydive else { throw DictationError.noManualSendButton }
            if let issue = draftIssue(text,allowingInteriorCaret:manualWhite) {
                throw issue == .caret && manualWhite ? TapIssue.manualSelection : issue
            }
            guard uptime() <= tapDeadline else { throw TapIssue.timeout }
        }
        return button
    }
    fileprivate enum Submission {
        case button(AXUIElement)
        case returnKey(CGEvent,CGEvent)
    }
    fileprivate var usesManualReturn:Bool {
        (target == .codex && bundleID == ChatTarget.codexBundle) ||
            (target == .chatGPT && isBrowser && document != nil)
    }
    fileprivate var replyBlocksSubmission:Bool {
        usesManualReturn && nearbyButton(.blockedSubmit) != nil
    }
    // A reminder uses the same busy check as submission but cannot arm a
    // press. Stop looking at the editor if it is no longer the user's target.
    fileprivate func waitingForChat(_ text:String) -> Bool? {
        guard usesManualReturn, AXIsProcessTrusted(), canReuse(pid) else { return nil }
        let busy = nearbyButton(.blockedSubmit) != nil
        guard draftIssue(text) == nil else { return nil }
        return busy
    }
    fileprivate func prepareSelectedWhiteSubmission(deadline:Double) throws -> Submission {
        // Send the verified whole draft using its button. No keystroke can
        // replace the selection or submit from a different focused control.
        guard let button = nearbyButton(.send) else { throw DictationError.noManualSendButton }
        _ = try currentWhiteText(wholeSelection:true)
        guard uptime() <= deadline else { throw TapIssue.timeout }
        return .button(button)
    }

    fileprivate func prepareSubmission(_ text:String, tapDeadline:Double? = nil, manualWhite:Bool = false) throws -> Submission {
        if target.isMessenger {
            // Messaging clients use their configured Return behavior. One
            // explicit White press only, no generic button scan and no retry.
            guard let deadline = tapDeadline, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID,
                  editorAcceptsKey, AXRead.str(editor,kAXSelectedTextAttribute).isEmpty else { throw TapIssue.focus }
            let action = try returnKey()
            try Task.checkCancellation()
            if let issue = draftIssue(text,allowingInteriorCaret:manualWhite) { throw issue }
            guard stillFront(), editorFocused(), uptime() <= deadline else { throw TapIssue.focus }
            return action
        }
        // Only an explicit remote tap can select this path. A missing AX
        // button is normal for an icon-only web composer. Never do both.
        if let deadline = tapDeadline, usesManualReturn {
            let action = try returnKey()
            guard nearbyButton(.blockedSubmit) == nil else { throw DictationError.noManualSendButton }
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID,
                  editorAcceptsKey else { throw TapIssue.focus }
            try Task.checkCancellation()
            if let issue = draftIssue(text,allowingInteriorCaret:manualWhite) {
                throw issue == .caret && manualWhite ? TapIssue.manualSelection : issue
            }
            guard uptime() <= deadline else { throw TapIssue.timeout }
            return action
        }
        let button = try verifiedButton(text,tapDeadline:tapDeadline,manualWhite:manualWhite)
        if let button { return .button(button) }
        guard target != .codex, bundleID != ChatTarget.codexBundle else { throw DictationError.noCodexSendButton }
        return try returnKey()
    }
    private func returnKey() throws -> Submission {
        guard let down = CGEvent(keyboardEventSource:nil,virtualKey:36,keyDown:true),
              let up = CGEvent(keyboardEventSource:nil,virtualKey:36,keyDown:false) else { throw DictationError.failedWrite }
        down.flags = []
        up.flags = []
        return .returnKey(down,up)
    }
    fileprivate func perform(_ action:Submission) throws {
        switch action {
        case .button(let button):
            guard AXUIElementPerformAction(button,kAXPressAction as CFString) == .success else { throw DictationError.unconfirmed }
        case .returnKey(let down,let up):
            down.postToPid(pid)
            up.postToPid(pid)
        }
    }
    fileprivate func confirmSubmission() async throws -> Outcome {
        // Only one submission attempt. A cleared field is not a server receipt.
        try await Task.sleep(nanoseconds:450_000_000)
        if target.isMessenger && !stillFront() { throw DictationError.unconfirmed }
        guard (target == .skydive || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid),
              (try? contents()) == "" else { throw DictationError.unconfirmed }
        return .submitted
    }
}

enum UndoIssue:String, Error {
    case start = "光标已在开头 · 未删除"
    case noneAvailable = "未撤销 · 没有本次听写记录，已保留原文"
    case selection = "未撤销 · 请取消选区并松开鼠标"
    case expired = "未撤销 · 距上次听写已超过 60 秒"
    case focus = "未撤销 · 原对话或输入框焦点已变化"
    case edited = "未撤销 · 草稿内容已改变"
    case caret = "未撤销 · 请取消选区并把光标放到末尾"
    case busy = "未撤销 · 请等本段听写完成"
    case changed = "未修改 · 请保持对话、文字和光标不变"
    case range = "未修改 · 无法核对待删除的文字"
    case unconfirmed = "撤销结果未确认 · 请查看输入框"
}

// Only fixed diagnostic labels leave the queue, never the user's draft.
enum TapIssue:String, Error {
    case whiteOnly = "请先核对微信对话和正文，再短按白键"
    case missing = "请从空框重新听写"
    case generating = "对话正忙，等回复结束后再短按白键"
    case blank = "请先在聊天框输入正文"
    case mixed = "含手打文字，请短按白键确认"
    case busy = "请等听写完成后再短按"
    case expired = "草稿已超过 60 秒"
    case timeout = "按键核对超时，请检查草稿"
    case focus = "对话或输入框焦点已变化"
    case edited = "文字与听写结果不一致"
    case caret = "请取消选区，将光标移到末尾"
    case manualSelection = "请取消选区后再短按白键"
    case consumed = "测试已核对，请从空框重新听写"
    case attempted = "已尝试提交，请查看对话，不会重复发送"
    case cancelled = "本次按键已取消"
}

/// Separate the lifetime of an accepted release from the next physical press.
/// Each job stays bound to its original editor. No retargeting or retry.
@MainActor
final class DictationQueue {
    private struct Job {
        let clip:PreviewClip
        let editor:ChatDelivery
        let sendCodex:Bool
        let sendSky:Bool
        let codexTrial:Bool
        let draftOnly:Bool
    }
    private var jobs = [Job]()
    private var worker:Task<Void,Never>?
    private var expiry:Task<Void,Never>?
    private struct Draft {
        let editor:ChatDelivery
        var text:String
        let voiceOnly:Bool
        let trial:Bool
        var undoRanges:[Range<Int>]
        var lastTap:Double?
        let created = uptime()
        var deadline:Double { created + 60 }
    }
    private var draft:Draft?
    private var undoing = false
    private var missingReason:TapIssue = .missing
    private(set) var tapIssue:TapIssue?
    enum TapKey { case white, black, rehearsal }
    private var armedTap:(down:Double,key:TapKey)?
    private let transcribe:(PreviewClip) async throws -> String
    var onResult:((Result<(ChatDelivery,ChatDelivery.Outcome),Error>) -> Void)?
    var onUnwritten:((String)->Void)?
    private(set) var lastCaretIssue:String?
    var count:Int { jobs.count }
    var canPromptForTap:Bool {
        guard !undoing, jobs.isEmpty, let draft, draft.voiceOnly, !draft.trial else { return false }
        return uptime() < draft.deadline
    }
    enum Reminder {
        case ready(ChatTarget), waiting(ChatTarget), unavailable
    }
    // Reading readiness for a mixed draft never makes it eligible for
    // black-key submission. A fresh white tap validates the current body.
    var canCheckChat:Bool {
        guard !undoing, jobs.isEmpty, let draft, !draft.trial else { return false }
        return draft.editor.usesManualReturn && uptime() < draft.deadline
    }
    func reminder() -> Reminder {
        guard canCheckChat, let draft, let busy = draft.editor.waitingForChat(draft.text),
              uptime() < draft.deadline else { return .unavailable }
        return busy ? .waiting(draft.editor.target) : .ready(draft.editor.target)
    }
    init(transcribe:@escaping (PreviewClip) async throws -> String) { self.transcribe = transcribe }

    private var writtenPress:(down:Double, editor:ChatDelivery, wholeSelection:Bool)?
    private var writtenExpiry:Task<Void,Never>?
    private var uncertain:Int?
    func disarmTap() {
        armedTap = nil
        writtenPress = nil
        writtenExpiry?.cancel()
        writtenExpiry = nil
    }
    @discardableResult
    func armDailyWhite(at down:Double, skyPID:pid_t? = nil, spoken:ChatDelivery.SkyPanel.SpokenText? = nil) -> Bool {
        // Preserve voice undo offsets, the original voice checks and busy reminders.
        let sky = skyPID.flatMap { ChatDelivery.skyFocused($0) ? $0 : nil }
        if let spoken, sky == nil || down < spoken.created || spoken.expired {
            disarmTap()
            tapIssue = .focus
            return false
        }
        if sky == nil {
            if armTap(at:down) { return true }
            if tapIssue == .generating { return false }
        }
        disarmTap()
        guard !undoing, jobs.isEmpty, draft?.trial != true, AXIsProcessTrusted(),
              let front = NSWorkspace.shared.frontmostApplication else { return false }
        do {
            let editor = try ChatDelivery(expected:sky ?? front.processIdentifier,skyPanel:sky != nil,
                                          allowDraft:true,focusedOnly:true)
            if let spoken, !spoken.matches(editor) { throw TapIssue.edited }
            let wholeSelection = editor.whiteWholeSelection
            let text = try editor.currentWhiteText(wholeSelection:wholeSelection)
            guard editor.signature(text) != uncertain else { throw TapIssue.attempted }
            guard uptime() <= down+1.5 else { throw TapIssue.timeout }
            writtenPress = (down,editor,wholeSelection)
            tapIssue = nil
            writtenExpiry = Task { [weak self] in
                try? await Task.sleep(nanoseconds:1_600_000_000)
                if !Task.isCancelled, self?.writtenPress?.down == down { self?.disarmTap() }
            }
            return true
        } catch DictationError.noManualSendButton {
            tapIssue = .generating
        } catch {
            tapIssue = (error as? TapIssue) ?? .focus
        }
        return false
    }
    func undoIssue(at down:Double) -> UndoIssue? {
        guard !undoing, jobs.isEmpty else { return .busy }
        guard let draft else {
            switch missingReason {
            case .expired: return .expired
            case .focus: return .focus
            case .edited: return .edited
            default: return .noneAvailable
            }
        }
        guard !draft.trial, !draft.undoRanges.isEmpty else { return .noneAvailable }
        guard down.isFinite, down >= draft.created, down > (draft.lastTap ?? 0) else { return .busy }
        guard down < draft.deadline, uptime() < draft.deadline else { return .expired }
        switch draft.editor.draftIssue(draft.text,forUndo:true) {
        case nil: return nil
        case .focus: return .focus
        case .edited: return .edited
        case .caret: return (draft.editor.webUndo || draft.editor.followsCaret) ? .selection : .caret
        default: return .changed
        }
    }
    func canUndo(at down:Double) -> Bool { undoIssue(at:down) == nil }
    var remainingUndoCount:Int { draft?.undoRanges.count ?? 0 }
    func undoLast(at down:Double) async throws {
        disarmTap()
        if let problem = undoIssue(at:down) { throw problem }
        guard var current = draft, let offset = current.undoRanges.popLast()
        else { throw UndoIssue.changed }
        undoing = true
        defer { undoing = false }
        do {
            let created = current.created
            current.text = try await current.editor.removeSegment(from:current.text,range:offset) {
                self.draft?.created == created && uptime() < current.deadline
            }
            guard !Task.isCancelled, draft?.created == current.created else { throw UndoIssue.unconfirmed }
            if current.undoRanges.isEmpty || current.text.isEmpty {
                forgetDraft()
            } else {
                // Preserve both the original expiry timer and any manual prefix.
                current.lastTap = uptime()
                draft = current
            }
        } catch {
            if draft?.created == current.created { forgetDraft() }
            throw error
        }
    }
    @discardableResult
    func armTap(at down:Double,key:TapKey = .white) -> Bool {
        disarmTap()
        tapIssue = nil
        guard !undoing, jobs.isEmpty else { tapIssue = .busy; return false }
        guard let draft else { tapIssue = missingReason; return false }
        guard !draft.editor.target.isMessenger || key == .white else {
            tapIssue = .whiteOnly
            return false
        }
        guard draft.voiceOnly else { tapIssue = .mixed; return false }
        guard draft.trial == (key == .rehearsal) else { tapIssue = .cancelled; return false }
        guard down >= draft.created else { tapIssue = .busy; return false }
        guard down < draft.deadline else { tapIssue = .expired; return false }
        if let last = draft.lastTap, down <= last { tapIssue = .cancelled; return false }
        tapIssue = draft.editor.draftIssue(draft.text)
        if let issue = tapIssue, issue == .focus || issue == .edited {
            // A black key-down probes for a tap before the hold is known.
            // A clicked paragraph is ineligible for submission, but can still
            // be the same unmodified editor with a valid undo history.
            if issue == .focus && draft.editor.followsCaret && draft.editor.webUndo &&
               draft.editor.draftIssue(draft.text,forUndo:true) == nil { return false }
            forgetDraft(reason:issue)
        }
        guard tapIssue == nil else { return false }
        // A press made while responding must not become a send if the
        // reply finishes during the button hold or the release debounce.
        // This only declines the tap. The same black hold may still dictate.
        if draft.editor.followsCaret && draft.editor.replyBlocksSubmission {
            tapIssue = .generating
            return false
        }
        armedTap = (down,key)
        return true
    }
    func checkBlackTap(startedAt down:Double) throws {
        defer { disarmTap() }
        guard armedTap?.down == down, armedTap?.key == .rehearsal, jobs.isEmpty,
              let draft, draft.trial, draft.voiceOnly, draft.editor.target == .codex else { throw DictationError.draft }
        _ = try draft.editor.verifiedButton(draft.text,tapDeadline:min(draft.deadline,down+3.5))
    }
    private func prepareTap(_ down:Double,key:TapKey) throws -> (ChatDelivery,ChatDelivery.Submission) {
        if key == .white, let press = writtenPress, press.down == down {
            defer { disarmTap() }
            guard jobs.isEmpty, !undoing, !Task.isCancelled, uptime() <= down+1.5 else { throw TapIssue.timeout }
            let text = try press.editor.currentWhiteText(wholeSelection:press.wholeSelection)
            guard press.editor.signature(text) != uncertain else { throw TapIssue.attempted }
            let action = try press.wholeSelection ? press.editor.prepareSelectedWhiteSubmission(deadline:down+1.5) :
                press.editor.prepareSubmission(text,tapDeadline:down+1.5,manualWhite:true)
            return (press.editor,action)
        }
        guard key != .rehearsal, armedTap?.down == down, armedTap?.key == key else { throw DictationError.draft }
        disarmTap()
        guard jobs.isEmpty, let draft, draft.voiceOnly, !draft.trial else { throw DictationError.draft }
        // Retire the physical press immediately, not the text. A button that
        // isn't ready must not look like a completed dry run on the next tap.
        self.draft?.lastTap = down
        let deadline = min(draft.deadline,down + (key == .black ? 3.5 : 1.5))
        guard uptime() <= deadline else { tapIssue = .timeout; throw DictationError.draft }
        if let issue = draft.editor.draftIssue(draft.text) {
            tapIssue = issue
            if issue != .caret { forgetDraft(reason:issue) }
            throw DictationError.draft
        }
        do {
            let action = try draft.editor.prepareSubmission(draft.text,tapDeadline:deadline)
            return (draft.editor,action)
        } catch DictationError.noManualSendButton {
            throw DictationError.noManualSendButton
        } catch TapIssue.timeout {
            throw TapIssue.timeout
        } catch {
            forgetDraft(reason:(error as? TapIssue) ?? .cancelled)
            throw error
        }
    }
    // Use the same checks and consume the same one-shot token, without ever
    // dispatching a button action or a Return key.
    func checkTap(startedAt down:Double,key:TapKey) throws {
        _ = try prepareTap(down,key:key)
        forgetDraft(reason:.consumed)
    }
    func submitTap(startedAt down:Double,key:TapKey = .white) async throws -> ChatTarget {
        let body = writtenPress?.editor.originalText ?? draft?.text
        let (editor,action) = try prepareTap(down,key:key)
        if let body { uncertain = editor.signature(body) }
        // No suspension between final verification, consuming the one-shot
        // authorization and dispatch. Even an uncertain result blocks replay.
        forgetDraft(reason:.attempted)
        try editor.perform(action)
        _ = try await editor.confirmSubmission()
        uncertain = nil
        return editor.target
    }

    func queuedEditor(for pid:pid_t) -> ChatDelivery? {
        guard !undoing else { return nil }
        if let current = jobs.last?.editor {
            return current.followsCaret && current.canReuse(pid) ? current : nil
        }
        // Chrome removes the placeholder group on the first character.
        // Retain the already proven editor only for this untouched end caret.
        // A moved caret must still get a new snapshot.
        guard let draft, draft.editor.recoveredWebBlank, draft.editor.followsCaret,
              uptime() < draft.deadline, draft.editor.draftIssue(draft.text,for:pid) == nil else { return nil }
        return draft.editor
    }
    func continuation(for pid:pid_t) -> ChatDelivery? {
        guard !undoing else { return nil }
        if let current = jobs.last?.editor, current.canReuse(pid) { return current }
        guard let draft else { return nil }
        if let issue = draft.editor.draftIssue(draft.text,for:pid) {
            forgetDraft(reason:issue)
            return nil
        }
        return draft.editor
    }
    func frontChanged(to pid:pid_t) {
        disarmTap()
        if let draft, !draft.editor.canReuse(pid,forUndo:true) { forgetDraft(reason:.focus) }
        if let first = jobs.first, !first.editor.remainsActive(afterActivationOf:pid) { cancel() }
    }
    func cancel() {
        worker?.cancel()
        worker = nil
        jobs.removeAll()
        forgetDraft()
    }
    private func forgetDraft(reason:TapIssue = .missing) {
        disarmTap()
        missingReason = reason
        expiry?.cancel()
        expiry = nil
        draft = nil
    }
    private func remember(_ text:String, in editor:ChatDelivery,voiceOnly:Bool,trial:Bool,undoRanges:[Range<Int>]) {
        forgetDraft()
        tapIssue = nil
        draft = Draft(editor:editor,text:text,voiceOnly:voiceOnly,trial:trial,undoRanges:undoRanges)
        expiry = Task { [weak self] in
            try? await Task.sleep(nanoseconds:60_000_000_000)
            if !Task.isCancelled { self?.forgetDraft(reason:.expired) }
        }
    }
    @discardableResult
    func enqueue(_ clip:PreviewClip, for editor:ChatDelivery, sendCodex:Bool, sendSky:Bool, codexTrial:Bool = false, draftOnly:Bool = false) -> Bool {
        disarmTap()
        guard !undoing, jobs.count < 8, !codexTrial || editor.target == .codex else { return false }
        // Skydive takes a fresh snapshot on each hold. An edit or clear
        // between holds invalidates the cached continuation, not the new
        // snapshot. Writes still require an exact match to that snapshot.
        if jobs.isEmpty, let draft, editor !== draft.editor,
           draft.editor.sameEditor(as:editor), draft.editor.draftIssue(draft.text,forUndo:editor.followsCaret) != nil {
            forgetDraft()
        }
        jobs.append(Job(clip:clip,editor:editor,sendCodex:sendCodex,sendSky:sendSky,codexTrial:codexTrial,draftOnly:draftOnly))
        if worker == nil { worker = Task { [weak self] in await self?.drain() } }
        return true
    }
    // A failed Codex insertion cancels further edits. Preserve already queued
    // speech for that composer as local text only, never as a sendable draft.
    private func recoverUnwritten(_ text:String, job:Job) async {
        var parts = [text]
        var index = 1
        while job.draftOnly && !Task.isCancelled && index < jobs.count {
            let next = jobs[index]
            guard next.draftOnly, next.editor.sameEditor(as:job.editor),
                  AXIsProcessTrusted(), job.editor.stillFront() else { break }
            index += 1
            if let part = try? ChatTarget.message(try await transcribe(next.clip)) {
                parts.append(part)
            }
        }
        if !Task.isCancelled { onUnwritten?(parts.joined(separator:" ")) }
    }
    private func drain() async {
        while !Task.isCancelled, let job = jobs.first {
            let editor = job.editor
            var recognized:String?
            lastCaretIssue = nil
            editor.caretIssue = nil
            do {
                guard AXIsProcessTrusted(), editor.stillFront() else { throw DictationError.unsafeTarget }
                let text = try ChatTarget.message(try await transcribe(job.clip))
                recognized = text
                try Task.checkCancellation()
                guard AXIsProcessTrusted(), editor.stillFront() else { throw DictationError.unsafeTarget }
                let outcome:ChatDelivery.Outcome
                if let draft, draft.editor.sameEditor(as:editor) {
                    let joined = try await editor.appendContinuation(text,after:draft.text)
                    try Task.checkCancellation()
                    remember(joined,in:editor,voiceOnly:draft.voiceOnly,trial:draft.trial || job.codexTrial,
                             undoRanges:job.draftOnly ? draft.undoRanges + [editor.insertion ?? (draft.text.utf16.count..<joined.utf16.count)] : [])
                    outcome = .draft
                } else {
                    forgetDraft()
                    outcome = try await editor.deliver(text,sendToCodex:job.sendCodex,sendToSky:job.sendSky,codexTrial:job.codexTrial,draftOnly:job.draftOnly)
                    try Task.checkCancellation()
                    if outcome == .draft {
                        // A pre-existing manual prefix must never become
                        // eligible just because a voice segment was appended.
                        let voiceOnly = editor.writtenDraft.utf8.elementsEqual(text.utf8)
                        remember(editor.writtenDraft,in:editor,voiceOnly:voiceOnly,trial:job.codexTrial,
                                 undoRanges:job.draftOnly ? editor.firstBoundary(for:text) : [])
                    }
                }
                jobs.removeFirst()
                onResult?(.success((editor,outcome)))
            } catch {
                guard !Task.isCancelled else { return }
                if editor.target == .codex || editor.target.isMessenger, let recognized,
                   let problem = error as? DictationError,
                   [.caret,.partialInput,.noInput,.failedWrite,.codexFirstMismatch,.codexTailMismatch].contains(problem) {
                    lastCaretIssue = editor.caretIssue
                    await recoverUnwritten(recognized,job:job)
                    guard !Task.isCancelled else { return }
                }
                jobs.removeFirst()
                // An empty clip does not invalidate another complete release.
                if (error as? DictationError) != .empty {
                    jobs.removeAll()
                    forgetDraft()
                }
                onResult?(.failure(error))
            }
        }
        if !Task.isCancelled { worker = nil }
    }
}
