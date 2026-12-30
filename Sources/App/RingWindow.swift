import AppKit
import ApplicationServices

/// Only posts wheel events in the verified window.
@MainActor final class RingWindow {
    let pid:pid_t
    private let app:AXUIElement
    private let win:AXUIElement
    private let bounds:CGRect
    private let point:CGPoint
    private let direction:RingDirection
    private let doc:AXUIElement?
    private let page:URL?
    // Only fixed, non-content labels. Read synchronously on the main actor.
    static private(set) var failure = ""
    private(set) var context = "鼠标位置"

    static func hit(_ app:AXUIElement,_ point:CGPoint) -> AXUIElement? {
        var node:AXUIElement?
        guard AXUIElementCopyElementAtPosition(app,Float(point.x),Float(point.y),&node) == .success else { return nil }
        return node
    }
    init?(pid:pid_t,bundle:String,direction:RingDirection) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.16)
        Self.failure = "未读到前台窗口"
        guard let win = AXRead.node(app,kAXFocusedWindowAttribute) else { return nil }
        Self.failure = "当前窗口不支持滚动"
        guard AXRead.str(win,kAXRoleAttribute) == kAXWindowRole,
              AXRead.str(win,kAXSubroleAttribute) == kAXStandardWindowSubrole,
              AXRead.value(win,kAXModalAttribute) as? Bool != true,
              AXRead.value(win,kAXMinimizedAttribute) as? Bool != true else { return nil }
        Self.failure = "未读到窗口范围或指针"
        guard let bounds = AXRead.frame(win), let pointer = CGEvent(source:nil)?.location else { return nil }
        let codex = bundle == ChatTarget.codexBundle
        let known = codex || bundle == "com.openai.chat" || ChatTarget.browsers.contains(bundle)
        let field = known ? AXRead.node(app,kAXFocusedUIElementAttribute) : nil
        var doc = field.flatMap { AXRead.document(of:$0) }
        if doc == nil && known, let node = Self.hit(app,CGPoint(x:bounds.midX,y:bounds.midY)) {
            doc = AXRead.document(of:node)
        }
        let page = doc.flatMap { AXRead.pageURL($0,window:win) }
        let target = ChatTarget.resolve(bundle:bundle,document:page)
        let chat = known && (target != nil || (doc == nil && ChatTarget.browsers.contains(bundle) &&
            ChatDelivery.selectedChatPage(pid,bundle:bundle) != nil))
        var composer:CGRect?
        if chat, let field, AXRead.inside(field,win),
           ["AXTextArea","AXTextField","AXGroup"].contains(AXRead.str(field,kAXRoleAttribute)),
           AXRead.str(field,kAXSubroleAttribute) != "AXSecureTextField",
           let f = AXRead.frame(field), f.height < bounds.height*0.48, f.width > 90, f.midY > bounds.midY {
            composer = f
        }
        let area = RingArea(window:bounds,chat:chat,composer:composer)
        Self.failure = "指针不在当前窗口内"
        guard let anchor = area.anchor(for:direction,pointer:pointer) else { return nil }
        self.pid = pid
        self.app = app
        self.win = win
        self.bounds = bounds
        self.doc = doc
        self.page = page
        self.point = anchor
        self.direction = direction
        Self.failure = ""
        if chat { context = "聊天正文" }
        else if bundle == "com.google.Chrome" { context = "Chrome 鼠标位置" }
        else if bundle == "local.aivoiceremote.capture" { context = "飞咕窗口" }
    }
    func current() -> Bool {
        guard AXIsProcessTrusted(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              AXRead.same(AXRead.node(app,kAXFocusedWindowAttribute),win),
              AXRead.frame(win) == bounds else { return false }
        if let page, let doc, AXRead.pageURL(doc,window:win) != page { return false }
        return true
    }
    @discardableResult func scroll(_ pixels:Int32) -> Bool {
        Self.failure = "窗口或页面已改变"
        guard current() else { return false }
        // A system wheel is routed by the window server. Verify the actual
        // visible window at this point, including overlays from other apps.
        Self.failure = "未找到滚动位置"
        guard let hit = Self.hit(AXUIElementCreateSystemWide(),point) else { return false }
        Self.failure = "滚动位置被其他窗口遮挡"
        guard AXRead.inside(hit,win) else { return false }
        Self.failure = "控件或拖动保护"
        guard !["AXSlider","AXIncrementor","AXMenu","AXPopUpButton","AXComboBox","AXMenuItem",
                "AXTabGroup","AXToolbar","AXScrollBar"].contains(AXRead.str(hit,kAXRoleAttribute)),
              !CGEventSource.buttonState(.combinedSessionState,button:.left),
              !CGEventSource.buttonState(.combinedSessionState,button:.right) else { return false }
        let d = direction.wheel(pixels)
        Self.failure = "未能创建滚轮事件"
        guard let event = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,
                                  wheel1:d.vertical,wheel2:d.horizontal,wheel3:0),
              current() else { return false }
        event.location = point
        event.flags = []
        event.post(tap:.cghidEventTap)
        Self.failure = ""
        return true
    }
}

/// Mouse mode moves the system pointer independently of application focus.
@MainActor enum DesktopPointer {
    static var location:CGPoint? { CGEvent(source:nil)?.location }

    static func click(at point:CGPoint) -> Bool {
        guard AXIsProcessTrusted(), location == point,
              !CGEventSource.buttonState(.combinedSessionState,button:.left),
              !CGEventSource.buttonState(.combinedSessionState,button:.right),
              let down = CGEvent(mouseEventSource:nil,mouseType:.leftMouseDown,mouseCursorPosition:point,mouseButton:.left),
              let up = CGEvent(mouseEventSource:nil,mouseType:.leftMouseUp,mouseCursorPosition:point,mouseButton:.left) else { return false }
        for event in [down,up] {
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState,value:1)
            event.post(tap:.cghidEventTap)
        }
        return true
    }

    static func move(_ direction:RingDirection, step:CGFloat) -> Bool {
        guard AXIsProcessTrusted(),
              !CGEventSource.buttonState(.combinedSessionState,button:.left),
              !CGEventSource.buttonState(.combinedSessionState,button:.right),
              let cursor = CGEvent(source:nil)?.location,
              let main = NSScreen.screens.first else { return false }
        let screens = NSScreen.screens.map { screen in
            let frame = screen.frame
            return CGRect(x:frame.minX,y:main.frame.maxY-frame.maxY,width:frame.width,height:frame.height)
        }
        guard let current = screens.first(where:{ $0.contains(cursor) }) else { return false }
        let distance = direction == .left || direction == .up ? -step : step
        let desired = CGPoint(x:cursor.x + (direction.vertical ? 0 : distance),
                              y:cursor.y + (direction.vertical ? distance : 0))
        let target = screens.contains(where:{ $0.contains(desired) }) ? desired :
            direction.pointerDestination(from:cursor,in:current,step:step)
        return target == cursor || postMove(to:target)
    }

    fileprivate static func postMove(to point:CGPoint) -> Bool {
        // A warp updates the position without notifying the hovered app.
        // Send only a movement event so hover and cursor shape can refresh.
        guard let event = CGEvent(mouseEventSource:nil,mouseType:.mouseMoved,
                                  mouseCursorPosition:point,mouseButton:.left) else { return false }
        event.flags = []
        event.post(tap:.cghidEventTap)
        return true
    }
}

/// The remote operates the focused slide show, never the document behind it.
/// Bind key events to the original document so Escape cannot follow a tab switch.
@MainActor struct SlideShowWindow {
    private let pid:pid_t
    private let bundle:String
    private let window:AXUIElement
    // Only in memory. Validate both the player and its enclosing page.
    private let slideSurface:AXUIElement?
    private var browserTab:AXUIElement? = nil
    private let frames:[WebFrame]
    private struct WebFrame {
        let element:AXUIElement
        let url:URL
    }
    private static let powerPoint = "com.microsoft.Powerpoint"

    init?(pid:pid_t, bundle:String) {
        guard bundle == Self.powerPoint || bundle == ChatTarget.codexBundle || ChatTarget.browsers.contains(bundle),
              pid > 0, AXIsProcessTrusted(),
              let front=NSWorkspace.shared.frontmostApplication,front.processIdentifier == pid,
              front.bundleIdentifier == bundle else { return nil }
        let app=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.16)
        guard let win=AXRead.node(app,kAXFocusedWindowAttribute),
              AXRead.str(win,kAXRoleAttribute) == kAXWindowRole,
              ![kAXDialogSubrole,kAXSystemDialogSubrole].contains(AXRead.str(win,kAXSubroleAttribute)),
              AXRead.value(win,kAXModalAttribute) as? Bool != true,
              AXRead.value(win,kAXMinimizedAttribute) as? Bool != true else { return nil }
        let field=AXRead.node(app,kAXFocusedUIElementAttribute)
        if let field {
            guard !["AXTextField","AXTextArea","AXComboBox","AXSearchField","AXMenuItem","AXMenu",
                    "AXSlider","AXPopUpButton","AXSpinButton","AXIncrementor"].contains(AXRead.str(field,kAXRoleAttribute)),
                  AXRead.value(field,"AXEditable") as? Bool != true else { return nil }
        }
        if bundle == Self.powerPoint {
            guard Self.powerPointShow(win) else { return nil }
            frames=[]
            slideSurface=nil
        } else if bundle == ChatTarget.codexBundle {
            guard let field, let doc=AXRead.document(of:field), AXRead.inside(doc,win),
                  let url=AXRead.pageURL(doc,window:win), url.scheme?.lowercased()=="app",
                  let surface=Self.codexSlide(app:app,window:win,document:doc,focus:field) else { return nil }
            frames=[WebFrame(element:doc,url:url)]
            slideSurface=surface
        } else {
            guard let field, let doc=AXRead.document(of:field), AXRead.inside(doc,win),
                  let chain=Self.webFrames(from:doc,window:win),
                  Self.webShow(chain,focus:field,document:doc,window:win) else { return nil }
            frames=chain
            slideSurface=nil
        }
        self.pid=pid
        self.bundle=bundle
        window=win

    }

    // In Codex the focused root group has no presentation marker. The
    // full-window slide control is a separate hit target in the same document.
    private static func codexSlide(app:AXUIElement,window:AXUIElement,document:AXUIElement,
                                   focus:AXUIElement) -> AXUIElement? {
        guard AXRead.value(window,"AXFullScreen") as? Bool == true,
              let bounds=AXRead.frame(window),bounds.width>=320,bounds.height>=200,
              let view=AXRead.frame(document),view.contains(bounds.insetBy(dx:12,dy:12)) else { return nil }
        let role=AXRead.str(focus,kAXRoleAttribute)
        let checkContainer:Bool
        if role=="AXGroup" {
            guard AXRead.same(AXRead.parent(focus),document),
                  AXRead.str(focus,"AXDOMIdentifier") != "prompt-textarea",
                  !AXRead.classes(focus).contains(where:{ $0.lowercased().contains("prosemirror") }) else { return nil }
            // A fullscreen web dialog can itself be the slide player. A
            // dialog or selectable group must own the slide hit, not cover it.
            checkContainer = AXRead.str(focus,kAXSubroleAttribute)=="AXApplicationDialog" ||
                             AXRead.value(focus,kAXModalAttribute) as? Bool == true ||
                             AXRead.value(focus,kAXSelectedTextRangeAttribute) != nil
            if checkContainer {
                guard let box=AXRead.frame(focus),box.contains(bounds.insetBy(dx:12,dy:12)) else { return nil }
            }
        } else {
            guard AXRead.same(focus,document) || role==kAXButtonRole else { return nil }
            checkContainer=false
        }
        for fraction:CGFloat in [0.5,0.3,0.72] {
            let point=CGPoint(x:bounds.minX+bounds.width*fraction,y:bounds.midY)
            guard let hit=RingWindow.hit(app,point),
                  AXRead.str(hit,kAXRoleAttribute)==kAXButtonRole,
                  role != kAXButtonRole || AXRead.same(hit,focus),
                  let frame=AXRead.frame(hit),frame.contains(bounds.insetBy(dx:12,dy:12)),
                  AXRead.same(AXRead.document(of:hit),document) else { continue }
            let tags=AXRead.classes(hit)+[AXRead.str(hit,"AXDOMIdentifier")]
            guard tags.contains(where:{ $0.lowercased().hasPrefix("slide-") }) else { continue }
            if !checkContainer { return hit }
            var node=AXRead.parent(hit)
            for _ in 0..<32 {
                guard let item=node,!AXRead.same(item,document) else { break }
                if AXRead.same(item,focus) { return hit }
                node=AXRead.parent(item)
            }
        }
        return nil
    }

    private static func powerPointShow(_ win:AXUIElement) -> Bool {
        // PowerPoint 16.118 reports AXUnknown and AXFullScreen=false even
        // when presenting on the entire screen. Editing windows have a ribbon.
        let title=AXRead.str(win,kAXTitleAttribute).lowercased()
        let headers=["powerpoint 幻灯片放映","powerpoint 演示者视图","powerpoint 投影片放映",
                     "powerpoint 簡報者檢視畫面","powerpoint slide show","powerpoint presenter view"]
        guard headers.contains(where:{ title == $0 || title.hasPrefix($0+" - ") || title.hasPrefix($0+" – ") }) else { return false }
        let children=AXRead.children(win)
        let roles=children.map { AXRead.str($0,kAXRoleAttribute) }
        guard !roles.contains(kAXSheetRole), !roles.contains("AXTabGroup") else { return false }
        if roles.contains("AXLayoutArea") { return true }
        return roles.contains("AXSplitGroup") && children.contains {
            AXRead.str($0,kAXRoleAttribute) == kAXButtonRole &&
            ["结束放映","結束放映","end show","end slide show"].contains(AXRead.str($0,kAXTitleAttribute).lowercased())
        }
    }

    // Office sometimes keeps the editor URL while the player takes over the
    // viewport. Check the live focus chain as well as the Microsoft endpoint.
    private static func officeURL(_ url:URL) -> Bool {
        guard url.scheme?.lowercased()=="https",url.user==nil,url.password==nil,
              url.port==nil || url.port==443,let host=url.host?.lowercased() else { return false }
        let office=["officeapps.live.com","office.com","office365.com","cloud.microsoft","sharepoint.com",
                    "sharepoint.cn","partner.officewebapps.cn","onedrive.live.com","powerpoint.live.com"]
        return office.contains(where:{ host==$0 || host.hasSuffix("."+$0) })
    }

    private static func webFrames(from document:AXUIElement,window:AXUIElement) -> [WebFrame]? {
        var chain=[WebFrame]()
        var node:AXUIElement?=document
        for _ in 0..<32 {
            guard let item=node else { break }
            if AXRead.same(item,window) { break }
            if AXRead.str(item,kAXRoleAttribute)=="AXWebArea" {
                guard let url=AXRead.pageURL(item,window:window) else { return nil }
                guard officeURL(url) else { return nil }
                chain.append(WebFrame(element:item,url:url))
            }
            node=AXRead.parent(item)
        }
        return chain.isEmpty ? nil : chain
    }

    private static func isPowerPoint(_ frame:WebFrame) -> Bool {
        let url=frame.url
        let host=url.host?.lowercased() ?? ""
        let path=url.path.lowercased()
        let items=URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems ?? []
        let title=AXRead.str(frame.element,kAXTitleAttribute).lowercased()
        let extensions=[".pptx",".ppsx",".ppt",".pps",".pptm"]
        return host.hasPrefix("powerpoint.") || host.hasPrefix("ppt.") ||
            path.contains("powerpointframe.aspx") || path.contains("/:p:/") ||
            path.hasPrefix("/powerpoint/") || title.contains("powerpoint") ||
            extensions.contains(where:{ title.contains($0) || path.hasSuffix($0) }) ||
            items.contains { item in
                guard ["file","sourcedoc","src","id"].contains(item.name.lowercased()),
                      let file=item.value?.lowercased() else { return false }
                return extensions.contains(where:{file.hasSuffix($0)})
            }
    }

    private static func webShow(_ chain:[WebFrame],focus:AXUIElement,document:AXUIElement,window:AXUIElement) -> Bool {
        guard chain.contains(where:isPowerPoint) else { return false }
        var node:AXUIElement?=focus
        var player=false
        for _ in 0..<30 {
            guard let item=node else { return false }
            let role=AXRead.str(item,kAXRoleAttribute)
            guard !["AXDialog","AXSheet","AXMenu","AXMenuBar","AXToolbar","AXTabGroup","AXTextField",
                     "AXTextArea","AXComboBox","AXVideo"].contains(role),
                  AXRead.str(item,kAXSubroleAttribute) != "AXApplicationDialog",
                  AXRead.value(item,kAXModalAttribute) as? Bool != true,
                  AXRead.value(item,"AXEditable") as? Bool != true else { return false }
            if AXRead.same(item,document) { break }
            let ids=AXRead.classes(item)+[AXRead.str(item,"AXDOMIdentifier")]
            for raw in ids {
                let token=raw.lowercased().filter { $0.isLetter }
                if token.contains("ribbon") || token.contains("noteseditor") || token.contains("commenteditor") { return false }
                if ["AXGroup","AXLayoutArea","AXImage","AXCanvas","AXApplication"].contains(role),
                   token.contains("slideshow") || token.contains("presenterview") { player=true }
            }
            node=AXRead.parent(item)
        }
        guard AXRead.same(node,document) else { return false }
        if player || chain.contains(where:{ frame in
            let items=URLComponents(url:frame.url,resolvingAgainstBaseURL:false)?.queryItems ?? []
            let action=items.first(where:{$0.name.lowercased()=="action"})?.value?.lowercased()
            return ["slideshow","present","embedview"].contains(action ?? "")
        }) { return true }
        // A browser window simply maximized with its tabs and address bar
        // visible must not activate the slide keys.
        guard let view=AXRead.frame(document),let bounds=AXRead.frame(window),
              view.width>=320,view.height>=200,
              abs(view.minX-bounds.minX)<=12,abs(view.maxX-bounds.maxX)<=12,
              abs(view.minY-bounds.minY)<=32,abs(view.maxY-bounds.maxY)<=12 else { return false }
        return AXRead.value(window,"AXFullScreen") as? Bool == true ||
               AXRead.value(document,"AXFullScreen") as? Bool == true
    }

    func samePresentation(as other:Self?) -> Bool {
        guard let other, AXRead.same(window,other.window) else { return false }
        return frames.elementsEqual(other.frames) { a,b in
            AXRead.same(a.element,b.element) && a.url == b.url
        }
    }

    func rememberingTab() -> Self {
        var snapshot = self
        if ChatTarget.browsers.contains(bundle) {
            snapshot.browserTab = Self.browserTabs(in:window).first { tab in
                AXRead.value(tab,kAXSelectedAttribute) as? Bool == true ||
                    AXRead.value(tab,kAXValueAttribute) as? Bool == true
            }
        }
        return snapshot
    }

    private static func browserTabs(in window:AXUIElement) -> [AXUIElement] {
        func find(in node:AXUIElement, depth:Int) -> [AXUIElement] {
            guard depth < 5, AXRead.str(node,kAXRoleAttribute) != "AXWebArea" else { return [] }
            if AXRead.str(node,kAXRoleAttribute) == kAXTabGroupRole,
               let tabs = AXRead.value(node,kAXTabsAttribute) as? [AXUIElement], !tabs.isEmpty {
                return tabs
            }
            return AXRead.children(node).prefix(32).flatMap { find(in:$0,depth:depth+1) }
        }
        return find(in:window,depth:0)
    }

    private static func windows(of app:NSRunningApplication) -> [AXUIElement] {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.15)
        return (AXRead.value(root,kAXWindowsAttribute) as? [AXUIElement] ?? []).filter {
            AXRead.str($0,kAXRoleAttribute) == kAXWindowRole &&
            AXRead.value($0,kAXModalAttribute) as? Bool != true &&
            ![kAXDialogSubrole,kAXSystemDialogSubrole].contains(AXRead.str($0,kAXSubroleAttribute))
        }
    }

    private static func raise(_ window:AXUIElement, in app:NSRunningApplication) -> Bool {
        if AXRead.value(window,kAXMinimizedAttribute) as? Bool == true {
            _ = AXUIElementSetAttributeValue(window,kAXMinimizedAttribute as CFString,kCFBooleanFalse)
        }
        let activated = app.activate(options:[])
        let raised = AXUIElementPerformAction(window,kAXRaiseAction as CFString) == .success
        return activated || raised
    }

    func returnToPresentation() -> Bool {
        guard AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier:bundle).first(where:{
                  $0.processIdentifier == pid && !$0.isTerminated
              }),
              let original = Self.windows(of:app).first(where:{ AXRead.same($0,window) }) else { return false }
        if bundle == Self.powerPoint {
            guard Self.powerPointShow(original) else { return false }
        } else if let browserTab {
            guard let sameTab = Self.browserTabs(in:original).first(where:{ AXRead.same($0,browserTab) }) else { return false }
            if let url = AXRead.pageURL(sameTab,window:original), url != frames.last?.url { return false }
            guard AXRead.value(sameTab,kAXSelectedAttribute) as? Bool == true ||
                  AXUIElementPerformAction(sameTab,kAXPressAction as CFString) == .success else { return false }
        } else {
            guard let page = frames.last, AXRead.inside(page.element,original),
                  AXRead.pageURL(page.element,window:original) == page.url else { return false }
        }
        return Self.raise(original,in:app)
    }

    static func isPowerPoint(_ bundle:String?) -> Bool { bundle == powerPoint }

    private static func powerPointPlayControl(in window:AXUIElement) -> (button:AXUIElement, frame:CGRect)? {
        guard AXRead.str(window,kAXRoleAttribute) == kAXWindowRole,
              AXRead.str(window,kAXSubroleAttribute) == kAXStandardWindowSubrole,
              AXRead.value(window,kAXModalAttribute) as? Bool != true,
              AXRead.value(window,kAXMinimizedAttribute) as? Bool != true,
              let bounds = AXRead.frame(window), !powerPointShow(window) else { return nil }
        func named(_ node:AXUIElement, _ names:Set<String>) -> Bool {
            [kAXTitleAttribute,kAXDescriptionAttribute].contains { key in
                names.contains(AXRead.str(node,key).trimmingCharacters(in:.whitespaces).lowercased())
            }
        }
        let bars = AXRead.children(window).filter { named($0,["状态栏","狀態列","status bar"]) }
        guard bars.count == 1, let statusBar = bars.first else { return nil }
        let buttons = AXRead.children(statusBar).filter {
            [kAXRadioButtonRole,kAXButtonRole].contains(AXRead.str($0,kAXRoleAttribute)) &&
            AXRead.value($0,kAXEnabledAttribute) as? Bool != false &&
            named($0,["幻灯片放映","投影片放映","投影片放映模式","slide show","slide show view"])
        }
        guard buttons.count == 1, let button = buttons.first,
              let frame = AXRead.frame(button), frame.width <= 90, frame.height <= 72 else { return nil }
        let point = CGPoint(x:frame.midX,y:frame.midY)
        guard bounds.contains(point), point.y >= bounds.maxY-92,
              let hit = RingWindow.hit(AXUIElementCreateSystemWide(),point), AXRead.inside(hit,button) else { return nil }
        return (button,frame)
    }

    static func powerPointPlayPoint(in window:AXUIElement) -> CGPoint? {
        guard let control = powerPointPlayControl(in:window) else { return nil }
        return CGPoint(x:control.frame.midX,y:control.frame.midY)
    }

    static func powerPointPlayButton(pid:pid_t, at point:CGPoint) -> AXUIElement? {
        guard AXIsProcessTrusted(), let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier == pid, isPowerPoint(front.bundleIdentifier) else { return nil }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root,0.15)
        guard let window = AXRead.node(root,kAXFocusedWindowAttribute),
              let control = powerPointPlayControl(in:window), control.frame.contains(point),
              let hit = RingWindow.hit(AXUIElementCreateSystemWide(),point), AXRead.inside(hit,control.button),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              AXRead.same(AXRead.node(root,kAXFocusedWindowAttribute),window) else { return nil }
        return control.button
    }

    static func pointToPowerPointPlay(pid:pid_t) -> Bool {
        guard AXIsProcessTrusted(),
              let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier == pid, isPowerPoint(front.bundleIdentifier),
              !CGEventSource.buttonState(.combinedSessionState,button:.left),
              !CGEventSource.buttonState(.combinedSessionState,button:.right) else { return false }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root,0.15)
        guard let window = AXRead.node(root,kAXFocusedWindowAttribute),
              let point = powerPointPlayPoint(in:window),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              AXRead.same(AXRead.node(root,kAXFocusedWindowAttribute),window) else { return false }
        return DesktopPointer.postMove(to:point)
    }

    static func returnToOpenPowerPoint() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier:powerPoint)
            .filter { $0.isFinishedLaunching && !$0.isTerminated }
        for app in apps {
            let windows = windows(of:app)
            let chosen = windows.first(where:powerPointShow) ?? windows.first {
                AXRead.str($0,kAXSubroleAttribute) == kAXStandardWindowSubrole &&
                !AXRead.str($0,kAXTitleAttribute).isEmpty
            }
            if let chosen, raise(chosen,in:app) { return true }
        }
        return false
    }

    func current() -> Bool {
        guard let current=Self(pid:pid,bundle:bundle),
              AXRead.same(current.window,window) else { return false }
        if let slideSurface, !AXRead.same(current.slideSurface,slideSurface) { return false }
        return current.frames.elementsEqual(frames) { a,b in
            AXRead.same(a.element,b.element) && a.url==b.url
        }
    }

    @discardableResult func send(_ command:SlideShowCommand) -> Bool {
        guard current(),
              !CGEventSource.buttonState(.combinedSessionState,button:.left),
              !CGEventSource.buttonState(.combinedSessionState,button:.right) else { return false }
        guard let down=CGEvent(keyboardEventSource:nil,virtualKey:.init(command.rawValue),keyDown:true),
              let up=CGEvent(keyboardEventSource:nil,virtualKey:.init(command.rawValue),keyDown:false),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        down.flags=[]
        up.flags=[]
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }
}
