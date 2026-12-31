import AppKit
import ApplicationServices

/// Ordinary WeChat can expose only the window's traffic-light buttons.
/// Hold a specific window, never a recipient or an editor inferred from position.
@MainActor struct WeChatWindow {
    let pid:pid_t
    private let app:AXUIElement
    private let window:AXUIElement
    private let conversation:AXRead.Conversation?

    // Counts only, never key codes, click coordinates, or the text under the caret.
    // A window-only client can reuse the very same AX window across many chats.
    private struct InputState {
        static var mouseDowns:UInt32 {
            CGEventSource.counterForEventType(.combinedSessionState,eventType:.leftMouseDown)
                &+ CGEventSource.counterForEventType(.combinedSessionState,eventType:.rightMouseDown)
                &+ CGEventSource.counterForEventType(.combinedSessionState,eventType:.otherMouseDown)
        }
        let clicks=mouseDowns
        let hardwareKeys=CGEventSource.counterForEventType(.hidSystemState,eventType:.keyDown)
        let keys=CGEventSource.counterForEventType(.combinedSessionState,eventType:.keyDown)
        let modifiers=CGEventSource.counterForEventType(.combinedSessionState,eventType:.flagsChanged)
        // Ignore our own PID-directed Unicode events while the draft is being typed.
        var physicalInputUnchanged:Bool {
            clicks==Self.mouseDowns &&
                hardwareKeys==CGEventSource.counterForEventType(.hidSystemState,eventType:.keyDown) &&
                modifiers==CGEventSource.counterForEventType(.combinedSessionState,eventType:.flagsChanged)
        }
        var unchanged:Bool {
            physicalInputUnchanged && keys==CGEventSource.counterForEventType(.combinedSessionState,eventType:.keyDown)
        }
    }
    private var directStart:InputState?
    private let startingField:AXUIElement?

    init?(pid:pid_t,direct:Bool) {
        let input=direct ? InputState() : nil
        guard pid>0, AXIsProcessTrusted() else { return nil }
        self.pid=pid
        let app=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.2)
        guard let window=AXRead.node(app,kAXFocusedWindowAttribute) else { return nil }
        self.app=app
        self.window=window
        startingField=AXRead.node(app,kAXFocusedUIElementAttribute)
        conversation=Self.conversation(app,window)
        guard current else { return nil }
        if let input,acceptsInput { directStart=input }
    }

    private static func conversation(_ app:AXUIElement,_ window:AXUIElement) -> AXRead.Conversation? {
        guard let field=AXRead.node(app,kAXFocusedUIElementAttribute),
              AXRead.messageBoxLayout(field,window:window) else { return nil }
        return AXRead.conversation(in:window,beside:field)
    }

    private var inFront:Bool {
        guard let front=NSWorkspace.shared.frontmostApplication else { return false }
        return front.processIdentifier==pid && front.bundleIdentifier==ChatTarget.weChatBundle &&
            !front.isTerminated && !front.isHidden
    }

    var isFrontWindow:Bool {
        inFront && AXIsProcessTrusted() && AXRead.same(AXRead.node(app,kAXFocusedWindowAttribute),window)
    }

    var current:Bool {
        var owner:pid_t=0
        guard isFrontWindow, AXUIElementGetPid(window,&owner) == .success,owner==pid,
              AXRead.str(window,kAXRoleAttribute)==kAXWindowRole,
              AXRead.str(window,kAXSubroleAttribute)==kAXStandardWindowSubrole,
              AXRead.value(window,kAXModalAttribute) as? Bool != true,
              AXRead.value(window,kAXMinimizedAttribute) as? Bool != true,
              (AXRead.value(window,"AXSheets") as? [AXUIElement] ?? []).isEmpty,
              !AXRead.children(window).contains(where:{ AXRead.str($0,kAXRoleAttribute)==kAXSheetRole }),
              let bounds=AXRead.frame(window),bounds.width>=600,bounds.height>=410 else { return false }
        return inFront
    }

    var canInsertOnRelease:Bool {
        guard let input=directStart else { return false }
        return sameTarget && input.unchanged
    }

    private var sameTarget:Bool {
        guard current,acceptsInput,conversation?.current(in:window) != false else { return false }
        let now=AXRead.node(app,kAXFocusedUIElementAttribute)
        if let startingField {
            guard AXRead.same(now,startingField) else { return false }
        } else if now != nil { return false }
        return inFront
    }

    // No text is stored or read back. The user must review the full WeChat
    // composer and recipient. Only a new physical White tap can use this once.
    @MainActor final class WhiteConfirmation {
        private let origin:WeChatWindow
        private let input=InputState()
        private let ready=uptime()
        private let deadline=Date().addingTimeInterval(60)
        private var used=false

        fileprivate init?(_ origin:WeChatWindow) {
            self.origin=origin
            guard origin.sameTarget,origin.directStart?.physicalInputUnchanged==true,
                  input.unchanged else { return nil }
        }

        func valid(since down:Double) -> Bool {
            !used && down>=ready && uptime()-ready<60 && Date()<deadline &&
                origin.sameTarget && input.unchanged
        }

        func confirm(since down:Double,checkOnly:Bool) -> Bool {
            guard valid(since:down) else { return false }
            used=true
            guard !checkOnly else { return true }
            guard CGPreflightPostEventAccess(),
                  let press=CGEvent(keyboardEventSource:nil,virtualKey:36,keyDown:true),
                  let release=CGEvent(keyboardEventSource:nil,virtualKey:36,keyDown:false),
                  origin.inFront,input.unchanged else { return false }
            press.flags=[]
            release.flags=[]
            press.postToPid(origin.pid)
            release.postToPid(origin.pid)
            return true
        }
    }
    func whiteConfirmation() -> WhiteConfirmation? { WhiteConfirmation(self) }

    // Window-only WeChat is supported by explicit user choice. A known
    // foreign control or an AX timeout must never be treated as a missing API.
    private var acceptsInput:Bool {
        var raw:CFTypeRef?
        switch AXUIElementCopyAttributeValue(app,kAXFocusedUIElementAttribute as CFString,&raw) {
        case .noValue,.attributeUnsupported,.notImplemented: return true
        case .success:
            guard let raw,CFGetTypeID(raw)==AXUIElementGetTypeID() else { return false }
            let field=raw as! AXUIElement
            guard AXRead.str(field,kAXRoleAttribute)==kAXTextAreaRole,
                  AXRead.messageBoxLayout(field,window:window) else { return false }
            if let range=AXRead.value(field,kAXSelectedTextRangeAttribute) {
                var selection=CFRange()
                guard CFGetTypeID(range)==AXValueGetTypeID(),
                      AXValueGetValue(range as! AXValue,.cfRange,&selection),
                      selection.location>=0,selection.length==0 else { return false }
            }
            return true
        default: return false
        }
    }

    /// Post only Unicode key pairs to the original PID. There is no Return,
    /// paste, focus change, or read-back. A successful post is not a receipt.
    func typeDraft(_ text:String,direct:Bool) async -> Bool {
        guard !Task.isCancelled,current,!text.isEmpty, text.rangeOfCharacter(from:.controlCharacters.union(.newlines))==nil,
              text.allSatisfy({$0.utf16.count<=20}),CGPreflightPostEventAccess() else { return false }
        let field=AXRead.node(app,kAXFocusedUIElementAttribute)
        let chat=conversation ?? Self.conversation(app,window)
        guard !direct || canInsertOnRelease else { return false }
        let initialClicks=InputState.mouseDowns
        for character in text {
            guard !Task.isCancelled,current,acceptsInput,
                  field.map({ AXRead.same(AXRead.node(app,kAXFocusedUIElementAttribute),$0) }) ?? true,
                  chat?.current(in:window) != false,
                  let down=CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:true),
                  let up=CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:false) else { return false }
            let units=Array(String(character).utf16)
            units.withUnsafeBufferPointer { buffer in
                for key in [down,up] {
                    key.flags=[]
                    key.keyboardSetUnicodeString(stringLength:buffer.count,unicodeString:buffer.baseAddress)
                }
            }
            guard inFront,InputState.mouseDowns==initialClicks else { return false }
            down.postToPid(pid)
            up.postToPid(pid)
            do { try await Task.sleep(nanoseconds:10_000_000) } catch { return false }
        }
        return true
    }
}

#if !DAILY_SIMULATION
/// A non-activating panel keeps the insertion point in WeChat. No default
/// button, responder shortcut or AX action can substitute for the user's click.
@MainActor final class WeChatPreviewPanel:NSPanel {
    private final class ClickButton:NSButton {
        private(set) var clicked=false
        override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
        override var acceptsFirstResponder:Bool { false }
        override func mouseDown(with event:NSEvent) {
            guard event.type == .leftMouseDown,event.window===window,
                  event.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty else { return }
            clicked=true
            defer { clicked=false }
            super.mouseDown(with:event)
        }
    }
    private let insert=ClickButton()
    private var onFill:(()->Void)?
    private var onCancel:(()->Void)?
    override var canBecomeKey:Bool { false }
    override var canBecomeMain:Bool { false }

    init() {
        super.init(contentRect:.zero,styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:true)
        isReleasedWhenClosed=false
        isFloatingPanel=true
        becomesKeyOnlyIfNeeded=true
        hidesOnDeactivate=false
        backgroundColor = .clear
        isOpaque=false
        hasShadow=true
        level = .floating
        collectionBehavior=[.fullScreenAuxiliary,.transient,.ignoresCycle]
    }

    func show(_ text:String,fill:@escaping ()->Void,cancel:@escaping ()->Void) {
        onFill=fill
        onCancel=cancel
        let area=NSScreen.main?.visibleFrame ?? NSRect(x:0,y:0,width:1024,height:768)
        let width=max(360,min(516,area.width-24))
        let padding:CGFloat=18
        let message=NSTextField(wrappingLabelWithString:text)
        message.font = .systemFont(ofSize:17)
        message.textColor = .labelColor
        message.preferredMaxLayoutWidth=width-2*padding-20
        message.maximumNumberOfLines=0
        let height=ceil(message.cell?.cellSize(forBounds:CGRect(x:0,y:0,width:message.preferredMaxLayoutWidth,
                                                                  height:CGFloat.greatestFiniteMagnitude)).height ?? 26)
        let bodyHeight=max(32,min(142,height+4))
        let size=NSSize(width:width,height:bodyHeight+126)
        let view=NSVisualEffectView(frame:NSRect(origin:.zero,size:size))
        view.material = .popover
        view.state = .active
        view.wantsLayer=true
        view.layer?.cornerRadius=17
        view.layer?.masksToBounds=true
        let icon=NSImageView(frame:NSRect(x:padding,y:size.height-36,width:23,height:23))
        icon.image=NSImage(systemSymbolName:"bubble.left.and.text.bubble.right.fill",accessibilityDescription:nil)
        icon.contentTintColor = .systemGreen
        let title=NSTextField(labelWithString:fg("微信听写 · 仅填入，不发送"))
        title.font = .systemFont(ofSize:15,weight:.semibold)
        title.frame=NSRect(x:padding+30,y:size.height-36,width:width-2*padding-30,height:22)
        let scroll=NSScrollView(frame:NSRect(x:padding,y:78,width:width-2*padding,height:bodyHeight))
        scroll.drawsBackground=false
        scroll.hasVerticalScroller=height>bodyHeight
        if scroll.hasVerticalScroller {
            scroll.scrollerStyle = .legacy
            scroll.autohidesScrollers=false
        }
        message.frame=NSRect(x:0,y:0,width:message.preferredMaxLayoutWidth,height:height+2)
        scroll.documentView=message
        scroll.contentView.scroll(to:NSPoint(x:0,y:message.isFlipped ? 0 : max(0,height+2-bodyHeight)))
        scroll.reflectScrolledClipView(scroll.contentView)
        let hint=NSTextField(labelWithString:fg("请核对聊天对象，点一下底部消息框，确认光标位置。"))
        hint.font = .systemFont(ofSize:13)
        hint.textColor = .labelColor
        hint.frame=NSRect(x:padding,y:53,width:width-2*padding,height:20)
        let lifetime=NSTextField(labelWithString:fg(scroll.hasVerticalScroller ? "预览 60 秒 · 滚动查看更多" : "预览保留 60 秒"))
        lifetime.textColor = .labelColor
        lifetime.font = .systemFont(ofSize:12)
        lifetime.frame=NSRect(x:padding,y:19,width:width-275,height:18)
        let dismiss=ClickButton()
        dismiss.title=fg("取消")
        dismiss.target=self
        dismiss.action=#selector(cancelPreview)
        dismiss.frame=NSRect(x:width-255,y:10,width:96,height:36)
        insert.title=fg("填入微信")
        insert.target=self
        insert.action=#selector(confirmPreview)
        insert.frame=NSRect(x:width-152,y:14,width:152-padding,height:29)
        for button in [dismiss,insert] {
            button.bezelStyle = .rounded
            button.controlSize = .large
            button.keyEquivalent=""
        }
        // A system default button can lose its tint on a non-key panel.
        insert.isBordered=false
        insert.wantsLayer=true
        insert.layer?.cornerRadius=14.5
        insert.layer?.backgroundColor=NSColor(srgbRed:0.01,green:0.36,blue:0.82,alpha:1).cgColor
        insert.attributedTitle=NSAttributedString(string:insert.title,attributes:[
            .font:NSFont.systemFont(ofSize:14,weight:.semibold),.foregroundColor:NSColor.white
        ])
        for child in [icon,title,scroll,hint,lifetime,dismiss,insert] as [NSView] { view.addSubview(child) }
        setContentSize(size)
        contentView=view
        setFrameTopLeftPoint(NSPoint(x:area.midX-width/2,y:area.maxY-16))
        orderFrontRegardless()
    }

    @objc private func confirmPreview() {
        guard insert.clicked,isVisible else { return }
        let action=onFill
        onFill=nil
        action?()
    }
    @objc private func cancelPreview() { onCancel?() }
    func hide() {
        onFill=nil
        onCancel=nil
        orderOut(nil)
        contentView=nil
    }
}
#endif
