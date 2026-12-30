import AppKit
import ApplicationServices

/// Keep the original application instance across the hold. All of its windows
/// share one normal quit request, even when the front window has no close button.
@MainActor struct RemoteQuitApplication {
    private let app:NSRunningApplication
    private let pid:pid_t
    private let originalWindow:AXUIElement?
    var name:String { app.localizedName ?? "当前应用" }

    private static func eligible(_ app:NSRunningApplication) -> Bool {
        guard app.processIdentifier > 0, app.isActive, app.isFinishedLaunching,
              !app.isTerminated, app.activationPolicy == .regular, app.bundleIdentifier != "com.apple.finder",
              AXIsProcessTrusted() else { return false }
        let element=AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element,0.2)
        var value:CFTypeRef?
        let result=AXUIElementCopyAttributeValue(element,kAXFocusedWindowAttribute as CFString,&value)
        // A regular app can remain active after the user closes its last window.
        if result == .noValue { return true }
        guard result == .success, let value, CFGetTypeID(value)==AXUIElementGetTypeID() else { return false }
        let win=value as! AXUIElement
        return AXRead.str(win,kAXRoleAttribute)==kAXWindowRole &&
            ![kAXDialogSubrole,kAXSystemDialogSubrole].contains(AXRead.str(win,kAXSubroleAttribute)) &&
            AXRead.value(win,kAXModalAttribute) as? Bool != true &&
            !AXRead.children(win).contains(where:{ AXRead.str($0,kAXRoleAttribute)==kAXSheetRole })
    }
    init?() {
        guard let front=NSWorkspace.shared.frontmostApplication, Self.eligible(front) else { return nil }
        app=front
        pid=front.processIdentifier
        originalWindow=AXRead.node(AXUIElementCreateApplication(pid),kAXFocusedWindowAttribute)
    }
    func requestQuit() -> Bool {
        guard let front=NSWorkspace.shared.frontmostApplication, front.processIdentifier==pid,
              front.isEqual(app), Self.eligible(front),
              !CGEventSource.buttonState(.combinedSessionState,button:.left),
              !CGEventSource.buttonState(.combinedSessionState,button:.right),
              NSWorkspace.shared.frontmostApplication?.isEqual(app)==true else { return false }
        // The target may show a save prompt or decline. Never retry or force quit.
        return app.terminate()
    }

    /// The user can return to this exact running instance. Hiding preserves
    /// its open windows, editing state, and any unsaved work.
    func hideTemporarily() -> Bool {
        guard let front=NSWorkspace.shared.frontmostApplication, front.isEqual(app),
              Self.eligible(front),
              !CGEventSource.buttonState(.combinedSessionState,button:.left),
              !CGEventSource.buttonState(.combinedSessionState,button:.right),
              NSWorkspace.shared.frontmostApplication?.isEqual(app) == true else { return false }
        return app.hide()
    }

    func restoreHidden() -> Bool {
        guard AXIsProcessTrusted(), !app.isTerminated, app.isFinishedLaunching else { return false }
        if app.isHidden { _ = app.unhide() }
        let activated = app.activate(options:[])
        guard let originalWindow, AXRead.str(originalWindow,kAXRoleAttribute) == kAXWindowRole else { return activated }
        let raised = AXUIElementPerformAction(originalWindow,kAXRaiseAction as CFString) == .success
        return activated || raised
    }
}

/// Only navigate to Apple's confirmation. Never press its final Forget button.
@MainActor enum RemoteBluetoothPanel {
    static let settingsURL=URL(string:"x-apple.systempreferences:com.apple.BluetoothSettings")!
    static let settingsID="com.apple.systempreferences"
    static func focused() -> AXUIElement? {
        guard AXIsProcessTrusted(),let front=NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier==settingsID else {return nil}
        let app=AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app,0.18)
        return AXRead.node(app,kAXFocusedWindowAttribute)
    }
    private static func label(_ item:AXUIElement) -> String {
        for key in [kAXTitleAttribute,kAXDescriptionAttribute] {
            let text=AXRead.str(item,key)
            if !text.isEmpty { return text }
        }
        return ""
    }
    private static func enabledButton(_ node:AXUIElement,_ labels:[String]) -> Bool {
        AXRead.str(node,kAXRoleAttribute)==kAXButtonRole && AXRead.value(node,kAXEnabledAttribute) as? Bool == true &&
        labels.contains(label(node))
    }
    // macOS 26 exposes the paired device list as flat name/status/info triples.
    // A same-name disconnected device may appear in this very group.
    static func details(in window:AXUIElement, name:String) -> AXUIElement? {
        guard AXRead.str(window,kAXRoleAttribute)==kAXWindowRole,
              ["蓝牙","Bluetooth","藍牙"].contains(AXRead.str(window,kAXTitleAttribute)),
              !AXRead.children(window).contains(where:{ AXRead.str($0,kAXRoleAttribute)==kAXSheetRole }),
              ["Chromecast Remote","Chromecast Voice Remote"].contains(name) else { return nil }
        var groups=[window], matches=[AXUIElement]()
        var index=0
        while index < groups.count {
            guard groups.count<=80 else { return nil }
            let children=AXRead.children(groups[index])
            index+=1
            for (i,item) in children.enumerated() {
                let role=AXRead.str(item,kAXRoleAttribute)
                if ["AXGroup","AXSplitGroup","AXScrollArea"].contains(role) {groups.append(item)}
                guard role==kAXStaticTextRole, AXRead.str(item,kAXValueAttribute)==name,
                      i+2<children.count,AXRead.str(children[i+1],kAXRoleAttribute)==kAXStaticTextRole else { continue }
                let state=AXRead.str(children[i+1],kAXValueAttribute)
                guard state.hasPrefix("已连接") || state.hasPrefix("已連接") || state.hasPrefix("Connected") else {continue}
                let detail=children[i+2]
                guard enabledButton(detail,["显示细节","顯示細節","Show Details","Show details","More Info"]) else {return nil}
                matches.append(detail)
            }
        }
        return matches.count==1 ? matches.first : nil
    }
    static func forgetPrompt(in sheet:AXUIElement, name:String) -> AXUIElement? {
        guard AXRead.str(sheet,kAXRoleAttribute)==kAXSheetRole,
              ["Chromecast Remote","Chromecast Voice Remote"].contains(name) else { return nil }
        let rows=AXRead.children(sheet).flatMap { item in
            AXRead.str(item,kAXRoleAttribute)=="AXGroup" ? AXRead.children(item) : [item]
        }
        var items=rows
        for _ in 0..<3 {
            items=items.flatMap { e in
                ["AXGroup","AXScrollArea"].contains(AXRead.str(e,kAXRoleAttribute)) ? AXRead.children(e) : [e]
            }
        }
        let fields=items.filter { AXRead.str($0,kAXRoleAttribute)==kAXTextFieldRole }
        let prompts=rows.filter { enabledButton($0,["忽略此设备…","忽略此裝置…","Forget This Device…"]) }
        let connected=rows.filter { enabledButton($0,["断开","断开连接","断开连接…","斷開連線","Disconnect"]) }
        guard fields.count==1,AXRead.str(fields[0],kAXValueAttribute)==name,
              prompts.count==1,connected.count==1 else {return nil}
        return prompts.first
    }
    static func request(name:String,valid:()->Bool,arm:()->Bool) async -> Bool {
        var settingsWindow:AXUIElement?
        var opened:AXUIElement?
        for _ in 0..<22 {
            do { try await Task.sleep(nanoseconds:150_000_000) } catch { return false }
            guard valid() else { return false }
            guard let win=focused() else {
                if settingsWindow != nil {return false}
                continue
            }
            if let opened {
                if AXRead.same(win,opened) { continue }
                guard AXRead.str(win,kAXRoleAttribute)==kAXSheetRole else {return false}
                guard let action=forgetPrompt(in:win,name:name) else {continue}
                guard valid(),AXRead.same(focused(),win),AXRead.same(forgetPrompt(in:win,name:name),action),
                      arm() else { return false }
                return AXUIElementPerformAction(action,kAXPressAction as CFString) == .success
            }
            guard AXRead.str(win,kAXRoleAttribute)==kAXWindowRole else {return false}
            if let settingsWindow, !AXRead.same(win,settingsWindow) {return false}
            settingsWindow=win
            guard let info=details(in:win,name:name) else {continue}
            guard valid(),AXRead.same(focused(),win),AXRead.same(details(in:win,name:name),info),
                  AXUIElementPerformAction(info,kAXPressAction as CFString) == .success else {return false}
            opened=win
        }
        return false
    }
}
