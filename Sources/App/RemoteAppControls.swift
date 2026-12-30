import AppKit
import ApplicationServices
import Darwin
import SwiftUI

private struct ThumbnailCorner:Shape {
    func path(in rect:CGRect) -> Path {
        let inset:CGFloat = 4
        let bend = min(8,max(0,min(rect.width,rect.height) - 2 * inset))
        var path = Path()
        path.move(to:CGPoint(x:inset,y:max(inset,rect.height-inset)))
        path.addLine(to:CGPoint(x:inset,y:inset+bend))
        path.addQuadCurve(to:CGPoint(x:inset+bend,y:inset),control:CGPoint(x:inset,y:inset))
        path.addLine(to:CGPoint(x:max(inset+bend,rect.width-inset),y:inset))
        return path
    }
}

/// Drive the window thumbnails exposed by the macOS Mission Control surface.
@MainActor final class RemoteAppOverview {
    private struct Thumbnail {
        let element:AXUIElement
        let identifier:String
        let bounds:CGRect
        let title:String

        var bundleIdentifier:String? {
            MissionControlNavigation.spaceWindow(identifier)?.owner
        }

        var isBrowser:Bool {
            guard let bundleIdentifier else { return false }
            return ChatTarget.browsers.contains(bundleIdentifier)
        }

        func matches(_ other:Thumbnail) -> Bool {
            guard identifier == other.identifier else { return false }
            return AXRead.same(element,other.element) ||
                MissionControlNavigation.sameThumbnail(identifier:identifier,title:title,bounds:bounds,
                                                      otherIdentifier:other.identifier,otherTitle:other.title,
                                                      otherBounds:other.bounds)
        }
    }
    private typealias DockNotification = @convention(c) (CFString, UInt32) -> Void
    private static let dockNotification:DockNotification? = {
        let path = "/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/HIServices.framework/Versions/A/HIServices"
        guard let library = dlopen(path,RTLD_LAZY | RTLD_LOCAL),
              let symbol = dlsym(library,"CoreDockSendNotification") else { return nil }
        return unsafeBitCast(symbol,to:DockNotification.self)
    }()
    private static let launcher = URL(fileURLWithPath:"/System/Applications/Mission Control.app",isDirectory:true)
    private let marker = NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],
                                  backing:.buffered,defer:true)
    private var began:Double?
    private var observed = false
    private var lastVisible = 0.0
    private var thumbnailsAt = 0.0
    private var cachedThumbnails = [Thumbnail]()
    private var activeOwner:String?
    private var selected:Thumbnail?
    private var markerBounds:CGRect?
    private var completionID:UUID?
    private var watch:Task<Void,Never>?
    var isOpen:Bool { began != nil }

    init() {
        marker.identifier = NSUserInterfaceItemIdentifier(MissionControlNavigation.selectionOverlayID)
        marker.title = MissionControlNavigation.selectionOverlayID
        marker.backgroundColor = .clear
        marker.isOpaque = false
        marker.ignoresMouseEvents = true
        marker.hidesOnDeactivate = false
        marker.hasShadow = false
        marker.level = .statusBar
        marker.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.stationary,.ignoresCycle]
        let corner = ThumbnailCorner()
        let blue = Color(red:0.02,green:0.48,blue:1)
        marker.contentView = NSHostingView(rootView:
            ZStack(alignment:.topLeading) {
                corner.stroke(.white,style:StrokeStyle(lineWidth:7,lineCap:.round))
                corner.stroke(blue,style:StrokeStyle(lineWidth:4,lineCap:.round))
                GeometryReader { geometry in
                    if geometry.size.width >= 48 && geometry.size.height >= 43 {
                        Image(systemName:"checkmark")
                            .font(.system(size:14,weight:.bold))
                            .foregroundStyle(.white)
                            .frame(width:28,height:24)
                            .background(blue,in:RoundedRectangle(cornerRadius:7))
                            .padding(11)
                    }
                }
            }
            .clipped()
            .allowsHitTesting(false))
    }
    static func eligible(_ app:NSRunningApplication) -> Bool {
        app.activationPolicy == .regular && app.isFinishedLaunching && !app.isTerminated
    }
    private static var feiguWindow:NSWindow? {
        NSApp.windows.first { window in
            window.identifier?.rawValue == "capture" ||
            window.title.hasPrefix("飞咕 ·") || window.title.hasPrefix("Feigu ·")
        }
    }

    static func minimizeFeiguIfFrontmost() -> Bool {
        guard NSApp.isActive, let window = feiguWindow, window.isVisible, !window.isMiniaturized else { return false }
        if window.styleMask.contains(.fullScreen) { NSApp.hide(nil) }
        else { window.miniaturize(nil) }
        return true
    }

    static func showFeigu() -> Bool {
        guard let win = feiguWindow else { return false }
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps:true)
        if win.isMiniaturized { win.deminiaturize(nil) }
        win.makeKeyAndOrderFront(nil)
        return true
    }

    func open() -> Bool {
        close()
        // If the user opened the system overview by another means, adopt it.
        let alreadyOpen = !Self.displays().isEmpty
        let owner = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        guard alreadyOpen || NSWorkspace.shared.open(Self.launcher) else { return false }
        track(visible:alreadyOpen,owner:owner)
        return true
    }

    func stillRoutesKeys() -> Bool {
        guard isOpen else { return false }
        if observed && uptime() - lastVisible >= 0.25 {
            guard !Self.displays().isEmpty else { close(); return false }
            lastVisible = uptime()
        }
        return true
    }

    func adoptVisibleOverview() -> Bool {
        guard !Self.displays().isEmpty else { return false }
        if !isOpen { track(visible:true,owner:NSWorkspace.shared.frontmostApplication?.bundleIdentifier) }
        return true
    }

    private func track(visible:Bool, owner:String?) {
        activeOwner = owner
        began = uptime()
        observed = visible
        if visible { lastVisible = uptime() }
        watch = Task { @MainActor [weak self] in
            var missing = 0
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds:250_000_000) } catch { return }
                guard let self, self.isOpen else { return }
                let displays = Self.displays()
                if !displays.isEmpty {
                    missing = 0
                    self.observed = true
                    self.lastVisible = uptime()
                    if self.cachedThumbnails.isEmpty, let began = self.began, self.lastVisible - began >= 0.28 {
                        self.cacheThumbnails(from:displays)
                    }
                    if let selected = self.selected, self.completionID == nil {
                        self.positionMarker(on:selected)
                    }
                } else if self.observed {
                    missing += 1
                    if missing >= 4 { self.close(); return }
                } else if let began = self.began, uptime() - began >= 4 {
                    self.close()
                    return
                }
            }
        }
    }

    /// Forget the selection when focus has already moved, without toggling the system UI.
    func close() {
        watch?.cancel()
        watch = nil
        began = nil
        observed = false
        lastVisible = 0
        thumbnailsAt = 0
        cachedThumbnails.removeAll()
        activeOwner = nil
        selected = nil
        markerBounds = nil
        completionID = nil
        marker.orderOut(nil)
    }

    func dismiss() -> Bool {
        guard completionID == nil, !Self.displays().isEmpty else { return false }
        selected = nil
        marker.orderOut(nil)
        Self.toggleSystemOverview()
        return true
    }

    private static func toggleSystemOverview() {
        // Use the same UI toggle as the system's Mission Control launcher.
        if let dockNotification {
            dockNotification("com.apple.expose.awake" as CFString,0)
        } else {
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            config.activates = false
            NSWorkspace.shared.openApplication(at:launcher,configuration:config,completionHandler:nil)
        }
    }

    private func cacheThumbnails(from displays:[AXUIElement]) {
        cachedThumbnails = thumbnails(from:displays)
        thumbnailsAt = uptime()
    }

    // Mission Control can return a child of a thumbnail (for example its
    // caption). AXWindow points to the container, not the thumbnail itself.
    private func hitIndex(at point:CGPoint, in windows:[Thumbnail]) -> Int? {
        let desktop = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(desktop,0.04)
        var hit = RingWindow.hit(desktop,point)
        for _ in 0..<6 {
            guard let node = hit else { break }
            if let index = windows.firstIndex(where:{ AXRead.same(node,$0.element) }) { return index }
            hit = AXRead.parent(node)
        }
        return nil
    }

    private func index(of old:Thumbnail, in windows:[Thumbnail]) -> Int? {
        let matching = windows.indices.filter { old.matches(windows[$0]) }
        if matching.count == 1 { return matching.first }
        guard matching.isEmpty, old.isBrowser, !old.title.isEmpty, old.title != fg("窗口缩略图") else { return nil }
        // The AX proxy may be replaced during the opening animation.
        let named = windows.indices.filter { windows[$0].identifier == old.identifier && windows[$0].title == old.title }
        return named.count == 1 ? named.first : nil
    }

    func move(_ direction:RingDirection) -> String? {
        guard isOpen, completionID == nil else { return nil }
        if cachedThumbnails.isEmpty || uptime() - thumbnailsAt >= 0.85 {
            cacheThumbnails(from:Self.displays())
        }
        let windows = cachedThumbnails
        guard !windows.isEmpty else { selected = nil; marker.orderOut(nil); return nil }
        let points = windows.map { MissionControlNavigation.anchor(in:$0.bounds) }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let screens = NSScreen.screens.map { screen -> CGRect in
            let frame = screen.visibleFrame
            return CGRect(x:frame.minX,y:top-frame.maxY,width:frame.width,height:frame.height)
        }
        let layout = windows.map { MissionControlNavigation.visibleThumbnail($0.bounds,on:screens) }
        // Use a geometric fallback only for the first directional step.
        // White still requires a real, current AX thumbnail.
        let current:Int?
        if let selected {
            current = index(of:selected,in:windows)
        } else {
            current = DesktopPointer.location.flatMap {
                hitIndex(at:$0,in:windows) ?? MissionControlNavigation.uniqueHover(at:$0,in:layout)
            }
        }
        guard let index = MissionControlNavigation.next(direction,from:current,in:points,frames:layout) else { return nil }
        let thumb = windows[index]
        selected = thumb
        markerBounds = nil
        positionMarker(on:thumb)
        return thumb.title
    }

    private func positionMarker(on thumb:Thumbnail) {
        guard let bounds = AXRead.frame(thumb.element), bounds.width > 10,bounds.height > 10,
              let primary = NSScreen.screens.first else { marker.orderOut(nil); return }
        guard bounds != markerBounds || !marker.isVisible else { return }
        markerBounds = bounds
        let top = primary.frame.maxY
        let displays = NSScreen.screens.map {
            CGRect(x:$0.frame.minX,y:top-$0.frame.maxY,width:$0.frame.width,height:$0.frame.height)
        }
        guard let display = displays.first(where:{ $0.contains(bounds.origin) }) ??
                displays.first(where:{ $0.intersects(bounds) }) else { marker.orderOut(nil); return }

        let visibleBounds = bounds.intersection(display)
        guard !visibleBounds.isEmpty else { marker.orderOut(nil); return }
        let frame = CGRect(x:visibleBounds.minX,y:visibleBounds.minY,
                           width:min(94,visibleBounds.width),height:min(66,visibleBounds.height))
        guard !frame.isEmpty, frame.width >= 12,frame.height >= 12,
              canMarkCorner(of:thumb,at:frame.origin) else { marker.orderOut(nil); return }
        let panelFrame = CGRect(x:frame.minX,y:top-frame.maxY,width:frame.width,height:frame.height)
        if marker.frame != panelFrame { marker.setFrame(panelFrame,display:true) }
        if !marker.isVisible { marker.orderFrontRegardless() }
    }

    private func canMarkCorner(of thumb:Thumbnail, at origin:CGPoint) -> Bool {
        let browsers = cachedThumbnails.filter(\.isBrowser)
        guard thumb.isBrowser || !browsers.isEmpty else { return true }

        let desktop = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(desktop,0.04)
        let inside = CGPoint(x:origin.x+12,y:origin.y+12)
        if thumb.isBrowser {
            // A missed hit at the screen edge is not evidence of a ghost.
            // Suppress a conflicting or interior corner, not an unknown hit.
            if let index = hitIndex(at:inside,in:cachedThumbnails), !thumb.matches(cachedThumbnails[index]) {
                return false
            }
            for outside in [CGPoint(x:origin.x-8,y:inside.y),CGPoint(x:inside.x,y:origin.y-8)] {
                if let index = hitIndex(at:outside,in:cachedThumbnails), thumb.matches(cachedThumbnails[index]) {
                    return false
                }
            }
            return true
        }
        // A stale frame can put another application's mark over a browser.
        if let node = RingWindow.hit(desktop,inside) {
            var pid:pid_t = 0
            if AXUIElementGetPid(node,&pid) == .success, let app = NSRunningApplication(processIdentifier:pid),
               let bundle = app.bundleIdentifier, ChatTarget.browsers.contains(bundle) { return false }
            return !browsers.contains { AXRead.same(node,$0.element) || AXRead.inside(node,$0.element) }
        }
        return true
    }

    func choose() -> Bool {
        guard isOpen, completionID == nil, AXIsProcessTrusted() else { return false }
        let windows = thumbnails(from:Self.displays())
        let target:Thumbnail?
        if let selected {
            target = index(of:selected,in:windows).map { windows[$0] }
        } else if let point = DesktopPointer.location {
            target = hitIndex(at:point,in:windows).map { windows[$0] }
        } else {
            return false
        }
        guard let target else { return false }
        let fallback = Self.originalWindow(for:target)
        let pressed = AXUIElementPerformAction(target.element,kAXPressAction as CFString) == .success
        guard pressed || fallback != nil else { return false }
        let id = UUID()
        completionID = id
        marker.orderOut(nil)
        self.selected = nil
        // Some macOS builds accept AXPress without opening the thumbnail.
        // Only fall back to a uniquely matched real window if Exposé stays up.
        if let (app,window) = fallback {
            let confirmedTitle = AXRead.str(window,kAXTitleAttribute)
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds:350_000_000)
                guard let self, self.completionID == id else { return }
                defer { if self.completionID == id { self.completionID = nil } }
                guard !Self.displays().isEmpty, !app.isTerminated,
                      AXRead.str(window,kAXTitleAttribute) == confirmedTitle else { return }
                Self.toggleSystemOverview()
                for _ in 0..<12 {
                    try? await Task.sleep(nanoseconds:75_000_000)
                    guard AXIsProcessTrusted(), !app.isTerminated else { return }
                    if Self.displays().isEmpty {
                        guard AXRead.str(window,kAXTitleAttribute) == confirmedTitle else { return }
                        _ = app.activate(options:[])
                        _ = AXUIElementPerformAction(window,kAXRaiseAction as CFString)
                        return
                    }
                }
            }
        } else {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds:800_000_000)
                if self?.completionID == id { self?.completionID = nil }
            }
        }
        return true
    }

    private static func originalWindow(for target:Thumbnail) -> (NSRunningApplication,AXUIElement)? {
        guard let bundle = target.bundleIdentifier else { return nil }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier:bundle).filter(eligible)
        guard apps.count == 1, let app = apps.first else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.15)
        let windows = (AXRead.value(root,kAXWindowsAttribute) as? [AXUIElement] ?? []).filter {
            AXRead.str($0,kAXRoleAttribute) == kAXWindowRole
        }
        let exact = windows.filter { AXRead.str($0,kAXTitleAttribute) == target.title }
        if exact.count == 1, let window = exact.first { return (app,window) }
        guard exact.isEmpty, target.isBrowser else { return nil }
        let title = MissionControlNavigation.windowTitle(target.title,browserBundle:bundle)
        guard !title.isEmpty else { return nil }
        let normalized = windows.filter {
            MissionControlNavigation.windowTitle(AXRead.str($0,kAXTitleAttribute),browserBundle:bundle) == title
        }
        guard normalized.count == 1, let window = normalized.first else { return nil }
        return (app,window)
    }

    private static func displays() -> [AXUIElement] {
        guard AXIsProcessTrusted() else { return [] }
        // macOS 27 exposes Mission Control inside WindowManager. Older
        // versions place the display groups inside Dock's "mc" group.
        for bundle in ["com.apple.WindowManager","com.apple.dock"] {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier:bundle).first else { continue }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(root,0.12)
            let nodes = AXRead.children(root)
            let candidates = nodes + nodes.filter { AXRead.str($0,kAXIdentifierAttribute) == "mc" }
                .flatMap(AXRead.children)
            let displays = candidates.filter { AXRead.str($0,kAXIdentifierAttribute) == "mc.display" }
            if !displays.isEmpty { return displays }
        }
        return []
    }

    private typealias OverviewNode = (element:AXUIElement, id:String)
    private static func overviewNode(_ item:AXUIElement) -> OverviewNode {
        (item, AXRead.str(item,kAXIdentifierAttribute))
    }

    private static func spaceSelection(in nodes:[OverviewNode]) -> (index:Int?, count:Int) {
        let groups = nodes.filter { $0.id == "mc.spaces" }
        let nested = groups.flatMap { AXRead.children($0.element) }.map(overviewNode)
        guard let list = (nested + nodes).first(where:{ $0.id == "mc.spaces.list" })?.element else { return (nil,0) }
        let spaces = AXRead.children(list)
        let selected = AXRead.value(list,kAXSelectedChildrenAttribute) as? [AXUIElement] ?? []
        if selected.count == 1, let current = selected.first,
           let index = spaces.firstIndex(where:{ AXRead.same(current,$0) }) {
            return (index,spaces.count)
        }
        let marked = spaces.indices.filter { AXRead.value(spaces[$0],kAXSelectedAttribute) as? Bool == true }
        return (marked.count == 1 ? marked.first : nil,spaces.count)
    }

    private func thumbnails(from displays:[AXUIElement]) -> [Thumbnail] {
        let ownBundle = Bundle.main.bundleIdentifier
        let ownWindowTitle = Self.feiguWindow?.title
        let overlayBounds = NSScreen.screens.first.flatMap { primary -> CGRect? in
            let frame = marker.frame
            guard frame.width > 0,frame.height > 0 else { return nil }
            return CGRect(x:frame.minX,y:primary.frame.maxY-frame.maxY,width:frame.width,height:frame.height)
        }
        func thumbnail(_ element:AXUIElement, _ identifier:String) -> Thumbnail? {
            guard AXRead.str(element,kAXRoleAttribute) == kAXButtonRole,
                  AXRead.value(element,kAXEnabledAttribute) as? Bool != false,
                  let bounds = AXRead.frame(element), bounds.width > 10, bounds.height > 10 else { return nil }
            var actions:CFArray?
            guard AXUIElementCopyActionNames(element,&actions) == .success,
                  (actions as? [String])?.contains(kAXPressAction) == true else { return nil }
            let title = AXRead.str(element,kAXTitleAttribute)
            guard !MissionControlNavigation.isInternalThumbnail(identifier:identifier,title:title,bounds:bounds,
                                                                 ownBundle:ownBundle,ownWindowTitle:ownWindowTitle,
                                                                 overlayBounds:overlayBounds) else { return nil }
            return Thumbnail(element:element,identifier:identifier,
                             bounds:bounds,title:title.isEmpty ? fg("窗口缩略图") : title)
        }

        var windows = [Thumbnail]()
        for display in displays {
            let nodes = AXRead.children(display).map(Self.overviewNode)
            let selection = Self.spaceSelection(in:nodes)
            func currentWindows(_ buttons:[OverviewNode]) -> [Thumbnail] {
                guard !buttons.isEmpty else { return [] }
                let ids = buttons.map { $0.id }
                func visible(_ owner:String?) -> [Int] {
                    MissionControlNavigation.visibleIndices(ids,selected:selection.index,count:selection.count,activeOwner:owner)
                }
                var indices = visible(displays.count == 1 ? activeOwner : nil)
                if indices.isEmpty, displays.count == 1, let window = Self.feiguWindow,
                   window.isVisible, !window.isMiniaturized, window.isOnActiveSpace {
                    indices = visible(ownBundle)
                }
                return indices.compactMap { thumbnail(buttons[$0].element,buttons[$0].id) }
            }
            let grouped = nodes.filter { $0.id == "mc.windows" }
                .flatMap { AXRead.children($0.element) }.map(Self.overviewNode)
            // Prefer the explicit system windows group when present. Some
            // versions expose the same windows directly under the display.
            let scoped = currentWindows(grouped)
            let candidates = scoped.isEmpty ? currentWindows(nodes.filter {
                MissionControlNavigation.spaceWindow($0.id) != nil
            }) : scoped
            for candidate in candidates where !windows.contains(where:{ $0.matches(candidate) }) {
                windows.append(candidate)
            }
        }
        return windows.sorted {
            if $0.bounds.minY != $1.bounds.minY { return $0.bounds.minY < $1.bounds.minY }
            return $0.bounds.minX < $1.bounds.minX
        }
    }
}

@MainActor enum RemoteZoomAction {
    private static let viewNames = ["View","显示","视图","檢視","顯示"]
    private static let increaseNames = ["Zoom In","放大","放大页面","放大頁面"]
    private static let decreaseNames = ["Zoom Out","缩小","縮小","缩小页面","縮小頁面"]

    static func perform(_ direction:VolumeZoom, app:NSRunningApplication) -> Bool {
        guard AXIsProcessTrusted(), app.isActive, !app.isTerminated,
              NSWorkspace.shared.frontmostApplication?.isEqual(app) == true,
              !CGEventSource.buttonState(.combinedSessionState,button:.left),
              !CGEventSource.buttonState(.combinedSessionState,button:.right) else { return false }

        // Let macOS handle the lens and its pointer tracking when the user
        // has enabled the system Zoom shortcut. Never change those settings.
        let settings = UserDefaults(suiteName:"com.apple.universalaccess")
        if settings?.bool(forKey:"closeViewHotkeysEnabled") == true,
           let pointer = CGEvent(source:nil)?.location {
            let virtualKey:CGKeyCode = direction == .increase ? 24 : 27
            guard let down = CGEvent(keyboardEventSource:nil,virtualKey:virtualKey,keyDown:true),
                  let up = CGEvent(keyboardEventSource:nil,virtualKey:virtualKey,keyDown:false) else { return false }
            for event in [down,up] {
                event.flags = [.maskAlternate,.maskCommand]
                event.location = pointer
                event.post(tap:.cghidEventTap)
            }
            return true
        }

        // Only invoke the actual Zoom In/Out menu item in the focused app.
        // A hotkey would do something unrelated in apps with custom bindings.
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.18)
        guard let window = AXRead.node(root,kAXFocusedWindowAttribute),
              AXRead.str(window,kAXRoleAttribute) == kAXWindowRole,
              AXRead.value(window,kAXModalAttribute) as? Bool != true,
              !AXRead.children(window).contains(where:{ AXRead.str($0,kAXRoleAttribute) == kAXSheetRole }),
              let menuBar = AXRead.node(root,kAXMenuBarAttribute) else { return false }
        let names = direction == .increase ? increaseNames : decreaseNames
        let viewMenus = AXRead.children(menuBar).filter {
            viewNames.contains(AXRead.str($0,kAXTitleAttribute))
        }
        let items = viewMenus.flatMap(AXRead.children).flatMap(AXRead.children).filter {
            AXRead.str($0,kAXRoleAttribute) == kAXMenuItemRole &&
            names.contains(AXRead.str($0,kAXTitleAttribute)) &&
            AXRead.value($0,kAXEnabledAttribute) as? Bool == true
        }
        guard items.count == 1, AXRead.same(AXRead.node(root,kAXFocusedWindowAttribute),window),
              NSWorkspace.shared.frontmostApplication?.isEqual(app) == true else { return false }
        return AXUIElementPerformAction(items[0],kAXPressAction as CFString) == .success
    }
}
