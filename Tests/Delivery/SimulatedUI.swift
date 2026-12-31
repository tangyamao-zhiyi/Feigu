import Foundation
import AppKit
import ApplicationServices

// Only linked into this test. No OS windows, event posts, clipboard or network.
final class AXUIElement:NSObject {
    var attributes = [String:AnyObject]()
    init(_ role:String, _ children:[AXUIElement] = []) {
        super.init()
        attributes[kAXRoleAttribute] = role as NSString
        attributes[kAXChildrenAttribute] = children as NSArray
        for child in children { child.attributes[kAXParentAttribute] = self }
    }
    var text:String {
        get { attributes[kAXValueAttribute] as? String ?? "" }
        set { attributes[kAXValueAttribute] = newValue as NSString }
    }
}
#if !DAILY_SIMULATION
struct NSScreen {
    static let screens = [NSScreen(frame:CGRect(x:0,y:0,width:1920,height:1080))]
    let frame:CGRect
}
final class NSRunningApplication:NSObject {
    static func runningApplications(withBundleIdentifier id:String) -> [NSRunningApplication] {
        guard let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == id else { return [] }
        return [front]
    }
    var processIdentifier:pid_t = 1900
    var bundleIdentifier:String? = "com.google.Chrome"
    var localizedName:String? { bundleIdentifier }
    enum Policy {case regular,accessory}
    var activationPolicy=Policy.regular
    var isActive=true, isFinishedLaunching=true, isTerminated=false
    var acceptsQuit=true
    var requests=0
    var isHidden=false
    func hide()->Bool { isHidden=true; return true }
    func unhide()->Bool { isHidden=false; return true }
    func activate(options:NSApplication.ActivationOptions)->Bool { true }
    func terminate()->Bool { requests+=1; return acceptsQuit }
}
final class NSWorkspace {
    static let shared = NSWorkspace()
    var frontmostApplication:NSRunningApplication? = NSRunningApplication()
    var processIdentifier:pid_t {
        get {frontmostApplication?.processIdentifier ?? -1}
        set {frontmostApplication?.processIdentifier=newValue}
    }
    var bundleIdentifier:String? {
        get {frontmostApplication?.bundleIdentifier}
        set {frontmostApplication?.bundleIdentifier=newValue}
    }
}
func AXIsProcessTrusted() -> Bool { true }
#endif
private let field = AXUIElement("AXTextArea")
private let promptParagraph = AXUIElement("AXParagraph")
private let button = AXUIElement("AXButton")
private let group = AXUIElement("AXGroup",[field,button])
private let page = AXUIElement("AXWebArea",[group])
private let win = AXUIElement("AXWindow",[page])
private let application = AXUIElement("AXApplication",[win])
private var presses = 0
private var controlPress:((AXUIElement)->AXError)?
private var writes = 0
private var keyEvents = [Bool]()
private var deletes = 0
private var dropDelete = false
private var changeDuringSelection = false
private var changed = false
private var retainDraft = false
private var newlineOnReturn = false
private var browserRequests = [Bool]()
private var typed = [String]()
private var maxTyped:Int?
private var switchAfterFirst = false
private var changeRecipientOnKeyUp = false
private var simulateAXNoOp = false
private var rejectSelectedText = false
private var suggestion:String?
private var readOnlyRange = false
private var deferredCaret:CFTypeRef?
private var delayRange = false
private var jumps = 0
private var suppressJump = false
private var changeOnJump = false
private var virtualHintEnd = false
private var transientHint:String?
private var staleSelectionReads = 0
private var manualRequests = [Bool]()
private var rangeValue:String?
func AXUIElementCopyParameterizedAttributeValue(_ e:AXUIElement,_ key:CFString,_ parameter:CFTypeRef,
                                                 _ result:inout CFTypeRef?) -> AXError {
    precondition(e === field && key as String == kAXStringForRangeParameterizedAttribute)
    guard let rangeValue else { return .attributeUnsupported }
    result = rangeValue as NSString
    return .success
}
private var simulateInsertion = false
private var simulatedCursor:CFRange {
    var range = CFRange()
    let raw = field.attributes[kAXSelectedTextRangeAttribute] as! AXValue
    precondition(AXValueGetValue(raw,.cfRange,&range))
    return range
}
private func insertMock(_ text:String) {
    let caret = simulatedCursor
    precondition(caret.length == 0)
    field.text = (field.text as NSString).replacingCharacters(in:NSRange(location:caret.location,length:0),with:text)
    placeCursor(caret.location + text.utf16.count)
}
private func placeCursor(_ location:Int, length:Int = 0) {
    var cursor = CFRange(location:location,length:length)
    field.attributes[kAXSelectedTextRangeAttribute] = AXValueCreate(.cfRange,&cursor)
}
func AXUIElementCreateSystemWide() -> AXUIElement { application }
let AXUIElementCreateApplication:(pid_t)->AXUIElement = { _ in application }
func AXUIElementSetMessagingTimeout(_ app:AXUIElement,_ timeout:Float) {}
func AXUIElementGetTypeID() -> CFTypeID { CFGetTypeID(application) }
func AXUIElementCopyAttributeNames(_ e:AXUIElement,_ out:inout CFArray?) -> AXError {
    out = Array(e.attributes.keys) as CFArray
    return .success
}
func AXUIElementCopyAttributeValue(_ e:AXUIElement,_ k:CFString,_ out:inout CFTypeRef?) -> AXError {
    if MessengerFixture.checkingStructure {
        precondition(![kAXTitleAttribute,kAXDescriptionAttribute,kAXValueAttribute,kAXPlaceholderValueAttribute,
                       kAXSelectedTextAttribute,kAXSelectedTextRangeAttribute,kAXNumberOfCharactersAttribute,
                       kAXIdentifierAttribute].contains(k as String),"diagnostic must not fetch private content")
    }
    out = e.attributes[k as String]
    if e === field, k as String == kAXValueAttribute, let tail = transientHint, typed.count == 1 {
        transientHint = nil
        out = (field.text + tail) as NSString
    }
    if e === field, k as String == kAXSelectedTextRangeAttribute, staleSelectionReads > 0 {
        staleSelectionReads -= 1
        var cursor = CFRange(location:0,length:0)
        out = AXValueCreate(.cfRange,&cursor)
    }
    if e === field, k as String == kAXSelectedTextRangeAttribute, let pendingRange = deferredCaret {
        field.attributes[kAXSelectedTextRangeAttribute] = pendingRange
        deferredCaret = nil
    }
    return out == nil ? .noValue : .success
}
func AXUIElementSetAttributeValue(_ e:AXUIElement,_ k:CFString,_ value:CFTypeRef) -> AXError {
    if e === application && k as String == "AXManualAccessibility" {
        manualRequests.append(value as! Bool)
        return .success
    }
    if e === application && k as String == "AXEnhancedUserInterface" {
        browserRequests.append(value as! Bool)
        return .success
    }
    precondition(e === field)
    if k as String == kAXFocusedAttribute {
        application.attributes[kAXFocusedUIElementAttribute] = field
    } else if k as String == kAXSelectedTextRangeAttribute {
        if readOnlyRange { return .attributeUnsupported }
        if suggestion != nil && !virtualHintEnd { return .success } // Renderer clamps the caret to zero.
        if delayRange { deferredCaret = value;return .success }
        field.attributes[kAXSelectedTextRangeAttribute] = value
        if changeDuringSelection { field.text = "刚刚手动修改" }
    } else {
        if rejectSelectedText && k as String == kAXSelectedTextAttribute { return .attributeUnsupported }
        if simulateAXNoOp { return .success }
        writes += 1
        if simulateInsertion && !changed && k as String == kAXSelectedTextAttribute {
            insertMock(value as! String)
            return .success
        }
        let before = k as String == kAXSelectedTextAttribute ? field.text : ""
        field.text = changed ? "another edit" : before + (value as! String)
        var caret = CFRange(location:field.text.utf16.count,length:0)
        field.attributes[kAXSelectedTextRangeAttribute] = AXValueCreate(.cfRange,&caret)
    }
    return .success
}
private var skyRaises = 0
private var hitRing:((CGPoint)->AXUIElement?)?
private var ringMoves:[(CGPoint,Int32,Int32)] = []
func AXUIElementPerformAction(_ e:AXUIElement,_ action:CFString) -> AXError {
    precondition(hitRing == nil,"ring must never press any UI control")
    if let controlPress,action as String==kAXPressAction {return controlPress(e)}
    if action as String == kAXRaiseAction {
        if e === SimulatedWindow.original { SimulatedWindow.raisedWindows += 1; return .success }
        if e === win && NSWorkspace.shared.bundleIdentifier == ChatTarget.skyBundle { skyRaises += 1; return .success }
        return .actionUnsupported
    }
    precondition(e === button && action as String == kAXPressAction)
    presses += 1
    if !retainDraft { field.text = "" }
    return .success
}
private var hitField:AXUIElement?
private var focusClicks = [Bool]()
private var pointerMoves = [CGPoint]()
private var userDragging = false
private var slideEvents=[Int]()
private var checkingSlides=false
enum CGEventSource {
    static var testCounts=[CGEventType:UInt32]()
    static func counterForEventType(_ state:CGEventSourceStateID,eventType:CGEventType)->UInt32 {
        testCounts[eventType,default:0]
    }
    static func buttonState(_ state:CGEventSourceStateID,button:CGMouseButton)->Bool {
        precondition(button == .left || ((checkingSlides || hitRing != nil || controlPress != nil) && button == .right))
        return userDragging
    }
}
func AXUIElementCopyElementAtPosition(_ scope:AXUIElement,_ x:Float,_ y:Float,_ out:inout AXUIElement?) -> AXError {
    if let hitRing {
        out = hitRing(CGPoint(x:CGFloat(x),y:CGFloat(y)))
        return .success
    }
    precondition(abs(x-230)<0.1 && abs(y-60)<0.1)
    out = hitField
    return .success
}
final class CGEvent {
    var flags:CGEventFlags = []
    var location = CGPoint(x:70,y:390)
    var delta:(Int32,Int32) = (0,0)
    init?(source:Any?) {
        precondition(hitRing != nil)
        if let moved = pointerMoves.last { location = moved }
        key = -3;down = false
    }
    init?(scrollWheelEvent2Source:Any?,units:CGScrollEventUnit,wheelCount:UInt32,wheel1:Int32,wheel2:Int32,wheel3:Int32) {
        precondition(hitRing != nil && units == .pixel && wheelCount == 2 && wheel3 == 0)
        key = -2;down = false;delta = (wheel1,wheel2)
    }
    let down:Bool
    let key:Int
    var text = ""
    init?(keyboardEventSource:Any?,virtualKey:Int,keyDown:Bool) {
        precondition([36,0,125,124,51].contains(virtualKey) || (checkingSlides && [123,53].contains(virtualKey)))
        down = keyDown
        key = virtualKey
    }
    init?(mouseEventSource:Any?,mouseType:CGEventType,mouseCursorPosition:CGPoint,mouseButton:CGMouseButton) {
        precondition(mouseButton == .left)
        if mouseType == .mouseMoved {
            key = -4
            location = mouseCursorPosition
        } else {
            precondition(mouseCursorPosition == CGPoint(x:230,y:60))
            key = -1
        }
        down = mouseType == .leftMouseDown
    }
    func setIntegerValueField(_ index:CGEventField,value:Int64) {
        precondition(key == -1 && index == .mouseEventClickState && value == 1)
    }
    func keyboardSetUnicodeString(stringLength:Int,unicodeString:UnsafePointer<UniChar>?) {
        precondition(key == 0 && stringLength > 0)
        text = String(utf16CodeUnits:unicodeString!,count:stringLength)
    }
    func post(tap:CGEventTapLocation) {
        precondition(tap == .cghidEventTap && flags.isEmpty)
        if key == -4 {
            pointerMoves.append(location)
        } else {
            precondition(key == -2)
            ringMoves.append((location,delta.0,delta.1))
        }
    }
    func postToPid(_ pid:pid_t) {
        precondition(pid == NSWorkspace.shared.processIdentifier && key != -2)
        if checkingSlides {
            precondition([123,124,53].contains(key) && flags.isEmpty)
            slideEvents.append(down ? key : -key)
            return
        }
        if key == 51 {
            let focus = application.attributes[kAXFocusedUIElementAttribute]
            precondition(flags.isEmpty && (focus === field ||
                (focus === promptParagraph && promptParagraph.attributes[kAXParentAttribute] === field)))
            guard down else { return }
            var range = CFRange()
            let value = field.attributes[kAXSelectedTextRangeAttribute] as! AXValue
            precondition(AXValueGetValue(value,.cfRange,&range) && range.length > 0)
            precondition(range.location + range.length <= field.text.utf16.count)
            deletes += 1
            if !dropDelete {
                field.text = (field.text as NSString).replacingCharacters(in:NSRange(location:range.location,length:range.length),with:"")
                placeCursor(range.location)
            }
            return
        }
        if key == 124 {
            precondition(flags.isEmpty && NSWorkspace.shared.bundleIdentifier == ChatTarget.codexBundle)
            if down {
                if switchAfterFirst { application.attributes[kAXFocusedUIElementAttribute] = button }
                if suggestion == nil && !field.text.isEmpty { placeCursor(1) }
            }
            return
        }
        if key == 125 {
            precondition(flags == .maskCommand && NSWorkspace.shared.bundleIdentifier == ChatTarget.codexBundle)
            if down {
                jumps += 1
                if changeOnJump { field.text = "新输入的文字" }
                if !suppressJump && suggestion == nil { placeCursor(field.text.utf16.count) }
            }
            return
        }
        if key == -1 {
            focusClicks.append(down)
            if !down { application.attributes[kAXFocusedUIElementAttribute] = field }
            return
        }
        if key == 0 {
            precondition(!text.isEmpty && !text.contains("\n") && !text.contains("\r"))
            if down {
                if suggestion != nil {
                    field.text = ""
                    suggestion = nil
                    field.attributes[kAXNumberOfCharactersAttribute] = nil
                    field.attributes[kAXPlaceholderValueAttribute] = nil
                }
                typed.append(text)
                if let limit = maxTyped, typed.count > limit { return }
                if field.text.isEmpty { writes += 1 }
                if simulateInsertion && !changed { insertMock(text); return }
                field.text = changed ? "another edit" : field.text + text
                var caret = CFRange(location:field.text.utf16.count,length:0)
                field.attributes[kAXSelectedTextRangeAttribute] = AXValueCreate(.cfRange,&caret)
            } else if changeRecipientOnKeyUp {
                changeRecipientOnKeyUp = false
                MessengerFixture.select(AXUIElement("AXRow"))
            } else if switchAfterFirst {
                application.attributes[kAXFocusedUIElementAttribute] = button
            }
            return
        }
        precondition(key == 36 && flags.isEmpty)
        keyEvents.append(down)
        if !down && newlineOnReturn { field.text += "\n" }
        else if !down && !retainDraft { field.text = "" }
    }
}
// Shape observed after returning to a ChatGPT tab with a typed draft.
// There is no stable prompt ID or placeholder on this text area.
private func modelTypedChromeComposer() {
    field.attributes["AXDOMIdentifier"] = nil
    field.attributes[kAXFocusedAttribute] = NSNumber(value:true)
    field.attributes["AXDOMClassList"] = ["ProseMirror","focus-visible:outline-none"] as NSArray
    field.attributes[kAXDescriptionAttribute] = "ChatGPT" as NSString
    field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:field.text.utf16.count)
    let paragraph = AXUIElement("AXGroup",[AXUIElement("AXStaticText")])
    paragraph.attributes[kAXParentAttribute] = field
    field.attributes[kAXChildrenAttribute] = [paragraph] as NSArray
    group.attributes[kAXChildrenAttribute] = [field,AXUIElement("AXButton"),AXUIElement("AXButton"),button] as NSArray
}
// An editor reused across conversations. The AX window, title and focused
// object deliberately stay identical when a different chat is selected.
enum MessengerFixture {
    static var checkingStructure = false
    static var dictation="模拟听写"
    static func changeChatOnNextKey() { changeRecipientOnKeyUp=true }
    static func selectAll() { placeCursor(0,length:field.text.utf16.count) }
    static let list = AXUIElement("AXTable")
    static let row = AXUIElement("AXRow")
    static func frame(_ el:AXUIElement,_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat) {
        var p=CGPoint(x:x,y:y), s=CGSize(width:w,height:h)
        el.attributes[kAXPositionAttribute]=AXValueCreate(.cgPoint,&p)
        el.attributes[kAXSizeAttribute]=AXValueCreate(.cgSize,&s)
    }
    static func select(_ chosen:AXUIElement?) {
        list.attributes[kAXSelectedRowsAttribute] = chosen.map { [$0] as NSArray }
    }
    // WeCom's main window can contain four independent tables. Mimic the
    // observed roles and dimensions, with no row text or window title.
    static func weComLayout() -> (search:AXUIElement, members:AXUIElement) {
        configure(ChatTarget.weComBundle)
        func element(_ role:String, _ rect:CGRect, _ children:[AXUIElement] = []) -> AXUIElement {
            let node=AXUIElement(role,children)
            frame(node,rect.minX,rect.minY,rect.width,rect.height)
            return node
        }
        func pane(_ child:AXUIElement) -> AXUIElement { AXUIElement("AXScrollArea",[child]) }
        frame(win,0,0,1080,760)
        frame(list,59,63,252,698)
        frame(field,311,671,608,84)
        let nav=element("AXTable",CGRect(x:-1,y:81,width:62,height:562))
        let search=element("AXTextField",CGRect(x:75,y:15,width:180,height:34))
        let history=element("AXTable",CGRect(x:310,y:63,width:610,height:568))
        let members=element("AXTable",CGRect(x:919,y:63,width:162,height:698))
        let body=element("AXSplitGroup",CGRect(x:311,y:64,width:608,height:696),[pane(history),pane(field)])
        let right=element("AXSplitGroup",CGRect(x:311,y:64,width:769,height:696),[body,pane(members)])
        let main=element("AXSplitGroup",CGRect(x:60,y:0,width:1020,height:760),[search,pane(list),right])
        let split=AXUIElement("AXSplitGroup",[pane(nav),main])
        split.attributes[kAXParentAttribute]=win
        win.attributes[kAXChildrenAttribute]=[split] as NSArray
        return (search,members)
    }
    static func focusSearch() {
        let search=AXUIElement("AXTextField")
        search.attributes[kAXSubroleAttribute]="AXSearchField" as NSString
        search.attributes[kAXParentAttribute]=win
        frame(search,75,15,180,34)
        application.attributes[kAXFocusedUIElementAttribute]=search
    }
    // On the tested WeChat 4.2.1 build only three title-bar buttons are visible to AX.
    static func windowOnlyWeChat() {
        configure(ChatTarget.weChatBundle)
        win.attributes[kAXChildrenAttribute]=[AXUIElement("AXButton"),AXUIElement("AXButton"),AXUIElement("AXButton")] as NSArray
        application.attributes[kAXFocusedUIElementAttribute]=nil
    }
    static func configure(_ bundle:String,body:String = "") {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier = bundle
        application.attributes[kAXFocusedWindowAttribute]=win
        application.attributes[kAXFocusedUIElementAttribute]=field
        win.attributes[kAXSubroleAttribute]="AXStandardWindow" as NSString
        win.attributes[kAXChildrenAttribute]=[list,group] as NSArray
        group.attributes[kAXParentAttribute]=win
        group.attributes[kAXChildrenAttribute]=[field] as NSArray
        field.attributes=[kAXRoleAttribute:"AXTextArea" as NSString,kAXParentAttribute:group,
                          kAXEnabledAttribute:true as NSNumber,kAXFocusedAttribute:true as NSNumber]
        list.attributes[kAXParentAttribute]=win
        row.attributes[kAXParentAttribute]=list
        select(row)
        frame(win,0,0,1328,1400)
        frame(list,164,60,245,1330)
        frame(group,410,1170,918,230)
        frame(field,424,1210,890,174)
        simulateInsertion=true
        field.text=body
        placeCursor(body.utf16.count)
    }
}
enum SimulatedWindow {
    static var closedWindows=0
    static var raisedWindows=0
    static var original:AXUIElement?
    static func closeFixture(_ active:Bool=true) {
        controlPress=nil
        original=nil
        guard active else {application.attributes[kAXFocusedWindowAttribute]=win;return}
        let close=AXUIElement(kAXButtonRole)
        close.attributes[kAXSubroleAttribute]=kAXCloseButtonSubrole as NSString
        close.attributes[kAXEnabledAttribute]=true as NSNumber
        let window=AXUIElement(kAXWindowRole,[close])
        window.attributes[kAXSubroleAttribute]=kAXStandardWindowSubrole as NSString
        window.attributes[kAXMinimizedAttribute]=false as NSNumber
        window.attributes[kAXCloseButtonAttribute]=close
        application.attributes[kAXFocusedWindowAttribute]=window
        original=window
        controlPress={ target in
            precondition(target===close)
            closedWindows+=1
            return .success
        }
    }
}
#if DAILY_SIMULATION
// Use a virtual display even when the offline runner has no WindowServer.
func CGDisplayBounds(_ display:CGDirectDisplayID) -> CGRect {
    CGRect(x:0,y:0,width:2560,height:1600)
}
func CGGetDisplaysWithPoint(_ point:CGPoint,_ limit:UInt32,_ display:inout CGDirectDisplayID,_ count:inout UInt32) -> CGError {
    display=1
    count=limit>0 && CGDisplayBounds(display).contains(point) ? 1 : 0
    return .success
}
enum SimulatedChat {
    // The next simulated app reuses the same AX objects. Do not leak Chrome
    // paragraph metadata or a nonzero character count into its empty panel.
    static func preserveEditor() -> () -> Void {
        // Skydive also reparents the field into a launcher panel and replaces
        // the window's children. Restore the original hierarchy as a unit.
        let snapshot = [application,win,page,group,field,button].map { ($0,$0.attributes) }
        return { for (element,attributes) in snapshot { element.attributes = attributes } }
    }
    static func restoredWebDraft(_ value:String) {
        chatGPTWeb(value)
        modelTypedChromeComposer()
    }
    static var text:String { field.text }
    static var keys:[Bool] { keyEvents }
    static var clicks:Int { presses }
    static func sky() {
        let panel = AXUIElement("AXGroup",[field,button])
        panel.attributes[kAXParentAttribute] = win
        win.attributes[kAXChildrenAttribute] = [panel] as NSArray
        application.attributes[kAXWindowsAttribute] = [win] as NSArray
        win.attributes[kAXTitleAttribute] = "Skydive Launcher" as NSString
        win.attributes[kAXSubroleAttribute] = "AXSystemDialog" as NSString
        field.attributes[kAXDescriptionAttribute] = "Instructions" as NSString
        field.attributes[kAXPlaceholderValueAttribute] = "Control computer" as NSString
        application.attributes[kAXFocusedUIElementAttribute] = field
        field.text = ""
        placeCursor(0)
        skyAction("Speak to Skydive")
    }
    static func skyConnecting() {
        let note = AXUIElement("AXStaticText")
        note.attributes[kAXValueAttribute] = "Connecting..." as NSString
        let stop = AXUIElement("AXButton")
        stop.attributes[kAXTitleAttribute] = "Stop Skydive" as NSString
        stop.attributes[kAXEnabledAttribute] = NSNumber(value:true)
        let panel = AXUIElement("AXGroup",[note, stop])
        panel.attributes[kAXParentAttribute] = win
        win.attributes[kAXChildrenAttribute] = [panel] as NSArray
    }
    // Native compact launcher: two Expand controls expose the voice status.
    // There is no AXTextField and the square button would stop the task.
    static func skyBubble(_ first:String="Starting voice…", _ second:String="Connecting…",
                          stop:String="Stop Skydive", duplicate:Bool=false) {
        sky()
        func control(_ name:String, _ value:String) -> AXUIElement {
            let item=AXUIElement("AXButton")
            item.attributes[kAXDescriptionAttribute]=name as NSString
            item.attributes[kAXEnabledAttribute]=NSNumber(value:true)
            item.text=value
            return item
        }
        let row=AXUIElement("AXGroup",[control(stop,""),control("Expand voice input",second)])
        let panel=AXUIElement("AXGroup",[control("Expand voice input",first),row])
        panel.attributes[kAXParentAttribute]=win
        win.attributes[kAXChildrenAttribute]=[panel] as NSArray
        if duplicate {
            let sibling=AXUIElement("AXWindow")
            sibling.attributes[kAXTitleAttribute]="Skydive Launcher" as NSString
            sibling.attributes[kAXSubroleAttribute]="AXSystemDialog" as NSString
            application.attributes[kAXWindowsAttribute]=[win,sibling] as NSArray
        }
    }
    static func skyReadOnly(_ locked:Bool) {
        field.attributes[kAXEnabledAttribute] = NSNumber(value:!locked)
    }
    // A compact follow-up can put the task caption in the lower button.
    // Its stop control is embedded at the right edge of the caption.
    static func skyTaskBubble(_ state:String="Listening",caption:String="示例任务标题",
                              image:Bool=false, shift:CGFloat=0, duplicate:Bool=false) {
        skyBubble(state,caption,duplicate:duplicate)
        let panel = AXRead.children(win)[0]
        let top = AXRead.children(panel)[0], row = AXRead.children(panel)[1]
        let stop = AXRead.children(row)[0], label = AXRead.children(row)[1]
        func position(_ e:AXUIElement,_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat) {
            var p=CGPoint(x:x,y:y), s=CGSize(width:w,height:h)
            e.attributes[kAXPositionAttribute]=AXValueCreate(.cgPoint,&p)
            e.attributes[kAXSizeAttribute]=AXValueCreate(.cgSize,&s)
        }
        for control in [top,label] { control.attributes[kAXHelpAttribute]="Expand voice input" as NSString }
        position(top,1254,34,54,56)
        position(label,1223+shift,83,115,28)
        position(stop,1312,85,24,24)
        if image {
            let overlay = AXUIElement("AXWindow",[AXUIElement("AXImage")])
            overlay.attributes[kAXSubroleAttribute]="AXSystemDialog" as NSString
            overlay.attributes[kAXTitleAttribute]="" as NSString
            application.attributes[kAXWindowsAttribute]=[overlay,win] as NSArray
        }
    }
    static func skyCover(focused:Bool=false,modal:Bool=false,small:Bool=false,editor:Bool=false) {
        let overlay=AXUIElement("AXWindow",editor ? [AXUIElement("AXTextArea")] : [])
        overlay.attributes[kAXSubroleAttribute]="AXSystemDialog" as NSString
        overlay.attributes[kAXTitleAttribute]="" as NSString
        overlay.attributes[kAXFocusedAttribute]=NSNumber(value:focused)
        overlay.attributes[kAXMainAttribute]=NSNumber(value:false)
        overlay.attributes[kAXModalAttribute]=NSNumber(value:modal)
        let bounds=CGDisplayBounds(1)
        var p=bounds.origin, size=small ? CGSize(width:200,height:74) : bounds.size
        overlay.attributes[kAXPositionAttribute]=AXValueCreate(.cgPoint,&p)
        overlay.attributes[kAXSizeAttribute]=AXValueCreate(.cgSize,&size)
        let windows=application.attributes[kAXWindowsAttribute] as! [AXUIElement]
        application.attributes[kAXWindowsAttribute]=([overlay]+windows) as NSArray
    }
    static func skyPause() {
        sky()
        let resume=AXUIElement("AXButton")
        resume.attributes[kAXDescriptionAttribute]="Continue" as NSString
        resume.attributes[kAXEnabledAttribute]=NSNumber(value:true)
        let note=AXUIElement("AXStaticText")
        note.text="Paused · 40% of weekly limit left"
        let panel=AXUIElement("AXGroup",[field,button,note,resume])
        panel.attributes[kAXParentAttribute]=win
        win.attributes[kAXChildrenAttribute]=[panel] as NSArray
    }
    static func skyAction(_ name:String) {
        button.attributes[kAXTitleAttribute] = name as NSString
        button.attributes[kAXEnabledAttribute] = NSNumber(value:true)
    }
    static func skyTitle(_ title:String) { win.attributes[kAXTitleAttribute] = title as NSString }
    static func skyFollowUp() {
        field.attributes[kAXDescriptionAttribute] = "" as NSString
        field.attributes[kAXPlaceholderValueAttribute] = "Talk or type" as NSString
        let stop = AXUIElement("AXButton")
        stop.attributes[kAXTitleAttribute] = "Stop task" as NSString
        stop.attributes[kAXEnabledAttribute] = NSNumber(value:true)
        let bar = AXUIElement("AXToolbar",[field,button,stop])
        bar.attributes[kAXParentAttribute] = win
        win.attributes[kAXChildrenAttribute] = [bar] as NSArray
    }
    static func typeDraft(_ value:String) { field.text = value;placeCursor(value.utf16.count) }
    static func graySuggestion() {
        precondition(field.text.isEmpty)
        suggestion = "继续检查上一轮操作。"
        field.text = suggestion!
        field.attributes[kAXPlaceholderValueAttribute] = field.text as NSString
        field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:0)
        placeCursor(0)
    }
    static func codex() {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier = ChatTarget.codexBundle
        application.attributes[kAXFocusedWindowAttribute] = win
        application.attributes[kAXFocusedUIElementAttribute] = field
        page.attributes[kAXURLAttribute] = NSURL(string:"app://-/index.html#/thread/demo")!
        field.attributes["AXDOMClassList"] = ["ProseMirror"] as NSArray
        field.attributes[kAXDescriptionAttribute] = "描述任务" as NSString
        field.text = ""
        placeCursor(0)
        busy(false)
    }
    static var cursor:Int { simulatedCursor.location }
    static func chatGPTWeb(_ prior:String) {
        simulateInsertion = true
        codex()
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier = "com.google.Chrome"
        page.attributes[kAXURLAttribute] = NSURL(string:"https://chatgpt.com/")!
        field.attributes["AXDOMIdentifier"] = "prompt-textarea" as NSString
        field.attributes[kAXDescriptionAttribute] = "询问 ChatGPT" as NSString
        typeDraft(prior)
    }
    static func doubaoWeb() {
        chatGPTWeb("")
        page.attributes[kAXURLAttribute] = NSURL(string:"https://www.doubao.com/chat/test")!
        field.attributes[kAXDescriptionAttribute] = "发消息" as NSString
        field.attributes["AXDOMClassList"] = ["tiptap","ProseMirror"] as NSArray
    }
    static func liveButton(_ label:String, end:String? = nil) {
        group.attributes[kAXChildrenAttribute] = [field,button] as NSArray
        button.attributes[kAXTitleAttribute] = label as NSString
        if let end {
            let other=AXUIElement("AXButton")
            other.attributes[kAXTitleAttribute]=end as NSString
            other.attributes[kAXParentAttribute]=group
            other.attributes[kAXEnabledAttribute]=NSNumber(value:true)
            group.attributes[kAXChildrenAttribute] = [field,button,other] as NSArray
        }
    }
    static func switchLiveTab() { page.attributes[kAXURLAttribute] = NSURL(string:"https://chatgpt.com/c/not-original")! }
    static func webClick(_ index:Int,paragraph:Bool = false,length:Int = 0) {
        promptParagraph.attributes[kAXParentAttribute] = field
        application.attributes[kAXFocusedUIElementAttribute] = paragraph ? promptParagraph : field
        placeCursor(index,length:length)
    }
    static func busy(_ active:Bool) {
        button.attributes[kAXTitleAttribute] = (active ? "停止生成" : "发送") as NSString
        button.attributes[kAXEnabledAttribute] = NSNumber(value:true)
    }
}
#else
@main
struct TestChatDelivery {
    @MainActor static func checkMessenger() async throws {
        for (bundle,target) in [(ChatTarget.weChatBundle,ChatTarget.weChat),(ChatTarget.weComBundle,.weCom)] {
            func setup(_ text:String = "") { MessengerFixture.configure(bundle,body:text) }
            @MainActor func snap() throws -> ChatDelivery {
                try ChatDelivery(expected:1900,allowDraft:true,atCaret:true)
            }
            @MainActor func reject(_ reason:String) {
                precondition((try? snap()) == nil, reason)
            }
            let q = DictationQueue { _ in "你好" }
            let events=keyEvents.count
            func checkStructure(_ expected:AXRead.MessageBoxCheck) {
                MessengerFixture.checkingStructure=true
                defer { MessengerFixture.checkingStructure=false }
                precondition(AXRead.checkMessageBox(in:application) == expected)
            }
            if target == .weCom {
                let panes=MessengerFixture.weComLayout()
                checkStructure(.available)
                field.attributes[kAXSelectedTextRangeAttribute]=nil
                checkStructure(.noCaret)
                placeCursor(0)
                let editor=try snap()
                let result=try await editor.deliver("核对")
                precondition(result == .draft && field.text=="核对")
                let tap=uptime()
                precondition(q.armDailyWhite(at:tap))
                try q.checkTap(startedAt:tap,key:.white)
                application.attributes[kAXFocusedUIElementAttribute]=panes.search
                checkStructure(.notInComposer)
                reject("cannot use sidebar search")
                application.attributes[kAXFocusedUIElementAttribute]=MessengerFixture.list
                checkStructure(.notInComposer)
                reject("cannot type in conversation list")
                application.attributes[kAXFocusedUIElementAttribute]=field
                MessengerFixture.list.attributes[kAXSelectedRowsAttribute]=[] as NSArray
                panes.members.attributes[kAXSelectedRowsAttribute]=[AXUIElement("AXRow")] as NSArray
                checkStructure(.noConversation)
                reject("member selection must never identify a chat")
                precondition(keyEvents.count==events && presses==0)
                print("PASS WeCom split panes, focused composer, conversation vs. members, dry White")
            } else {
                setup()
                win.attributes[kAXChildrenAttribute]=[AXUIElement("AXButton")] as NSArray
                application.attributes[kAXFocusedUIElementAttribute]=nil
                checkStructure(.noFocus)
                reject("window controls alone cannot identify a chat")
                precondition(!q.armDailyWhite(at:uptime()) && keyEvents.count==events && presses==0)
                setup("仅手动发送")
                reject("WeChat must never use automatic delivery, even if the AX editor is present")
                precondition(!q.armDailyWhite(at:uptime()) && keyEvents.count==events && presses==0)
                print("PASS WeChat denies both automatic delivery and white-key submission")
                continue
            }
            setup()
            let chat = try snap()
            precondition(chat.target == target)
            let result=try await chat.deliver("你好",sendToCodex:true,sendToSky:true,draftOnly:false)
            precondition(result == .draft && field.text == "你好" && keyEvents.count==events && presses==0)
            setup("甲乙"); placeCursor(1)
            let middle=try snap()
            try await middle.deliver("补充")
            precondition(field.text=="甲补充乙")
            setup("保留");placeCursor(0,length:2)
            do { try await snap().deliver("测试");fatalError("selection overwritten") } catch {}
            precondition(field.text=="保留" && !q.armDailyWhite(at:uptime()))
            setup()
            let changed=try snap()
            MessengerFixture.select(AXUIElement("AXRow"))
            do { try await changed.deliver("私信");fatalError("changed conversation") } catch {}
            precondition(field.text.isEmpty)
            setup()
            changeRecipientOnKeyUp=true
            do { try await snap().deliver("第一句话");fatalError("sent into reused editor") }
            catch DictationError.focusChanged {}
            precondition(field.text=="第" && keyEvents.count==events && presses==0)
            setup()
            field.attributes[kAXSubroleAttribute]="AXSearchField" as NSString
            reject("search")
            field.attributes[kAXSubroleAttribute]="AXSecureTextField" as NSString
            reject("secure")
            setup(); field.attributes[kAXPlaceholderValueAttribute]="搜索" as NSString
            reject("search hint")
            setup(); application.attributes[kAXFocusedUIElementAttribute]=button
            reject("must never search for a different editor")
            setup(); MessengerFixture.frame(field,170,20,226,40)
            reject("sidebar")
            setup(); win.attributes[kAXModalAttribute]=true as NSNumber
            reject("modal")
            win.attributes[kAXModalAttribute]=nil
            setup(); MessengerFixture.select(nil)
            reject("no conversation anchor")
            setup()
            let normal=try snap()
            let ok=q.enqueue(PreviewClip(rate:16000,samples:[1]),for:normal,sendCodex:true,sendSky:true,draftOnly:false)
            precondition(ok)
            for _ in 0..<250 where q.count > 0 { try await Task.sleep(nanoseconds:10_000_000) }
            precondition(field.text=="你好" && !q.armTap(at:uptime(),key:.black))
            let dry=uptime()
            precondition(q.armDailyWhite(at:dry))
            try q.checkTap(startedAt:dry,key:.white)
            precondition(field.text=="你好" && keyEvents.count==events && presses==0)
            let stale=uptime()
            precondition(q.armDailyWhite(at:stale))
            MessengerFixture.select(AXUIElement("AXRow"))
            do { _=try await q.submitTap(startedAt:stale);fatalError("stale white") } catch {}
            setup("核对原文")
            let edited=uptime()
            precondition(q.armDailyWhite(at:edited))
            field.text="更改正文";placeCursor(4)
            do { _=try await q.submitTap(startedAt:edited);fatalError("changed draft") } catch {}
            precondition(keyEvents.count==events && presses==0)
            let fresh=uptime()
            precondition(q.armDailyWhite(at:fresh))
            let dest=try await q.submitTap(startedAt:fresh)
            precondition(dest==target && field.text.isEmpty && keyEvents.count==events+2 && presses==0)
            do { _=try await q.submitTap(startedAt:fresh);fatalError("replayed tap") } catch {}
            setup("回车是换行")
            newlineOnReturn=true
            let single=uptime()
            precondition(q.armDailyWhite(at:single))
            do { _=try await q.submitTap(startedAt:single);fatalError("false send success") }
            catch DictationError.unconfirmed {}
            placeCursor(field.text.utf16.count)
            precondition(!q.armDailyWhite(at:uptime()) && keyEvents.count==events+4)
            newlineOnReturn=false
            print("PASS \(target.rawValue) draft, selection, focus, list change, login/search, black tap, white dry run, edit, one-shot submit, no retry")
        }
    }
    @MainActor static func checkUndo(_ target:ChatTarget) async throws {
        let starting = (presses,keyEvents,deletes)
        let q = DictationQueue { clip in clip.samples[0] == 1 ? "第一段" : "再来一段" }
        @MainActor func dictate(_ prefix:String) async throws {
            q.cancel()
            field.text = prefix
            placeCursor(prefix.utf16.count)
            let editor = try ChatDelivery(expected:1900,skyPanel:target == .skydive,allowDraft:true)
            precondition(editor.target == target)
            for id:Int16 in [1,2] {
                precondition(q.enqueue(PreviewClip(rate:16000,samples:[id]),for:editor,sendCodex:false,sendSky:false,draftOnly:true))
            }
            for _ in 0..<300 where q.count > 0 { try await Task.sleep(nanoseconds:10_000_000) }
            precondition(q.count == 0 && field.text == prefix + "第一段 再来一段")
        }
        let original = "手打 👩‍💻\n"
        try await dictate(original)
        delayRange = true
        try await q.undoLast(at:uptime())
        delayRange = false
        precondition(field.text == original + "第一段" && !q.armTap(at:uptime()))
        try await q.undoLast(at:uptime())
        precondition(field.text == original && !q.canUndo(at:uptime()) && !q.armTap(at:uptime()))
        print("PASS \(target.rawValue) two undos restore the exact manual prefix, emoji and newline")
        try await dictate("")
        let stamp = uptime()
        precondition(q.armTap(at:stamp))
        try await q.undoLast(at:uptime())
        do { try q.checkTap(startedAt:stamp,key:.white);fatalError("stale confirmation survived undo") }
        catch DictationError.draft {}
        precondition(field.text == "第一段" && q.canPromptForTap && !q.canUndo(at:stamp+61))
        try await q.undoLast(at:uptime())
        precondition(field.text.isEmpty && !q.canPromptForTap && deletes == starting.2 + 4)
        print("PASS \(target.rawValue) undo disarms the old confirmation, removes separators and expires with the draft")
        try await dictate("")
        placeCursor(1,length:1)
        precondition(!q.canUndo(at:uptime()))
        placeCursor(field.text.utf16.count)
        application.attributes[kAXFocusedUIElementAttribute] = button
        precondition(!q.canUndo(at:uptime()))
        application.attributes[kAXFocusedUIElementAttribute] = field
        field.text = "第一段 这段改了"
        precondition(!q.canUndo(at:uptime()) && deletes == starting.2 + 4)
        print("PASS \(target.rawValue) edits, selection and lost focus reject undo")
        try await dictate("")
        userDragging = true
        do { try await q.undoLast(at:uptime()); fatalError("drag interrupted") } catch UndoIssue.changed {}
        userDragging = false
        precondition(field.text == "第一段 再来一段" && deletes == starting.2 + 4)
        print("PASS \(target.rawValue) undo leaves a manual mouse selection in progress untouched")
        if target != .skydive {
            try await dictate("")
            win.attributes[kAXSubroleAttribute] = "AXSystemDialog" as NSString
            do { try await q.undoLast(at:uptime()); fatalError("unexpected dialog edit") } catch UndoIssue.changed {}
            win.attributes[kAXSubroleAttribute] = nil
            precondition(field.text == "第一段 再来一段" && deletes == starting.2 + 4)
            print("PASS \(target.rawValue) undo rejects unrelated dialogs")
        }
        try await dictate("")
        changeDuringSelection = true
        do { try await q.undoLast(at:uptime()); fatalError("changed text deleted") } catch {}
        changeDuringSelection = false
        precondition(field.text == "刚刚手动修改" && deletes == starting.2 + 4)
        print("PASS \(target.rawValue) edit during selection cancels deletion")
        try await dictate("")
        readOnlyRange = true
        do { try await q.undoLast(at:uptime());fatalError("blind delete") } catch {}
        readOnlyRange = false
        precondition(deletes == starting.2 + 4)
        try await dictate("")
        dropDelete = true
        do { try await q.undoLast(at:uptime());fatalError("no-op deletion accepted") } catch {}
        dropDelete = false
        precondition(deletes == starting.2 + 5 && !q.canUndo(at:uptime()) && !q.canPromptForTap)
        precondition(presses == starting.0 && keyEvents == starting.1)
        print("PASS \(target.rawValue) no blind deletion, submission, undo shortcut or repeated action on failure")
        try await dictate("")
        try await q.undoLast(at:uptime())
        let resumed = q.continuation(for:1900)!
        precondition(q.enqueue(PreviewClip(rate:16000,samples:[2]),for:resumed,sendCodex:false,sendSky:false,draftOnly:true))
        for _ in 0..<300 where q.count > 0 { try await Task.sleep(nanoseconds:10_000_000) }
        precondition(field.text == "第一段 再来一段")
        try await q.undoLast(at:uptime())
        precondition(field.text == "第一段" && q.armTap(at:uptime()))
        precondition(presses == starting.0 && keyEvents == starting.1)
        print("PASS \(target.rawValue) undo, dictate again and undo keep the first segment eligible for fresh confirmation")
        q.cancel()
        field.text = ""
        placeCursor(0)
    }
    @MainActor static func checkCenterDraft(_ target:ChatTarget) async throws {
        field.text = ""
        placeCursor(0)
        let manualReturn = target == .codex || target == .chatGPT
        let keySubmission = manualReturn || target == .skydive
        let prior = (presses,keyEvents)
        let queue = DictationQueue { _ in "第一段" }
        let clip = PreviewClip(rate:16000,samples:[1])
        @MainActor func prepare(_ trial:Bool = false, twice:Bool = false) async throws {
            queue.cancel()
            let editor = try ChatDelivery(expected:1900,skyPanel:target == .skydive,allowDraft:true)
            precondition(editor.target == target)
            if target != .codex {
                precondition(!queue.enqueue(clip,for:editor,sendCodex:true,sendSky:true,codexTrial:true))
            }
            for _ in 0..<(twice ? 2 : 1) {
                precondition(queue.enqueue(clip,for:editor,sendCodex:true,sendSky:true,codexTrial:trial,draftOnly:!trial))
            }
            for _ in 0..<400 where queue.count > 0 { try await Task.sleep(nanoseconds:10_000_000) }
            precondition(queue.count == 0 && field.text.hasSuffix("第一段"))
        }
        @MainActor func reject(_ down:Double) async throws {
            do { _ = try await queue.submitTap(startedAt:down); fatalError("unexpected tap") }
            catch DictationError.draft {}
        }
        try await checkUndo(target)
        if target == .codex {
            try await prepare(true,twice:true)
            precondition(!queue.canUndo(at:uptime()))
            precondition(field.text == "第一段 第一段")
            var down = uptime()
            queue.armTap(at:down)
            try await reject(down)
            queue.armTap(at:down,key:.rehearsal)
            try queue.checkBlackTap(startedAt:down)
            queue.armTap(at:down,key:.black)
            do { _ = try await queue.submitTap(startedAt:down,key:.black); fatalError() }
            catch DictationError.draft {}
            precondition(presses == prior.0 && keyEvents == prior.1 && field.text == "第一段 第一段")
            print("PASS black tap rehearsal finds the enabled button without ever approving a real submission")
            print("PASS Codex trial locks both automatic and tap actions even after a second utterance")
            field.text = "手打"
            try await prepare(twice:true)
            down = uptime()
            queue.armTap(at:down)
            try await reject(down)
            precondition(field.text == "手打第一段 第一段")
            print("PASS manual text remains ineligible after two voice appends")
            field.text = ""
            try await prepare()
            down = uptime()
            queue.armTap(at:down)
            field.text = "已更改"
            try await reject(down)
            precondition(field.text == "已更改")
            print("PASS equal length change while the center is down blocks submission")
            field.text = ""
            try await prepare()
            down = uptime()
            queue.armTap(at:down)
            let originalURL = page.attributes[kAXURLAttribute]
            page.attributes[kAXURLAttribute] = NSURL(string:"app://-/index.html#/thread/different")!
            try await reject(down)
            page.attributes[kAXURLAttribute] = originalURL
            print("PASS a different conversation cannot receive the earlier tap")
            field.text = ""
            try await prepare()
            down = uptime()
            queue.armTap(at:down)
            button.attributes[kAXEnabledAttribute] = NSNumber(value:false)
            do { _ = try await queue.submitTap(startedAt:down); fatalError() }
            catch DictationError.noManualSendButton {}
            button.attributes[kAXEnabledAttribute] = NSNumber(value:true)
            try await reject(down)
            print("PASS missing button disarms tap without Return or retry")
            field.text = ""
            try await prepare()
            down = uptime()
            queue.armTap(at:down)
            queue.frontChanged(to:1901)
            try await reject(down)
            print("PASS switching apps cancels a pending manual submission")
            field.text = ""
        }
        if target == .codex || target == .chatGPT {
            if target == .codex { button.attributes[kAXTitleAttribute] = "发送 (Enter)" as NSString }
            try await prepare()
            let notReady = uptime()
            precondition(queue.armTap(at:notReady))
            button.attributes[kAXEnabledAttribute] = NSNumber(value:false)
            do { _ = try await queue.submitTap(startedAt:notReady); fatalError("disabled send button") }
            catch DictationError.noManualSendButton {}
            button.attributes[kAXEnabledAttribute] = NSNumber(value:true)
            try await reject(notReady)
            precondition(!queue.armTap(at:notReady))
            guard queue.canPromptForTap, queue.armTap(at:uptime()) else {
                print("FAIL \(target.rawValue) button not ready used up the draft before any action")
                exit(1)
            }
            queue.disarmTap()
            precondition(presses == prior.0 && keyEvents == prior.1)
            print("PASS \(target.rawValue) button not ready permits a later fresh press, never replay")
            let focusStamp = uptime()
            precondition(queue.armTap(at:focusStamp))
            application.attributes[kAXFocusedUIElementAttribute] = button
            try await reject(focusStamp)
            application.attributes[kAXFocusedUIElementAttribute] = field
            precondition(!queue.armTap(at:uptime()) && queue.tapIssue == .focus)
            precondition(presses == prior.0 && keyEvents == prior.1)
            print("PASS \(target.rawValue) losing composer focus before key-up cancels the single Return")
            field.text = ""
            try await prepare()
            let busyStamp = uptime()
            precondition(queue.armTap(at:busyStamp))
            let title = button.attributes[kAXTitleAttribute]
            button.attributes[kAXTitleAttribute] = "停止生成" as NSString
            do { _ = try await queue.submitTap(startedAt:busyStamp); fatalError("busy chat accepted Return") }
            catch DictationError.noManualSendButton {}
            button.attributes[kAXTitleAttribute] = title
            precondition(keyEvents == prior.1 && presses == prior.0)
            print("PASS \(target.rawValue) busy composer does not receive Return")
            field.text = ""
            try await prepare()
            // Black down first checks for a tap, then captures a continuation
            // for the hold. Simulate lag through both reads of the first check.
            staleSelectionReads = 3
            precondition(!queue.armTap(at:uptime(),key:.black))
            let next = try queue.continuation(for:1900) ?? ChatDelivery(expected:1900,allowDraft:true)
            queue.disarmTap()
            precondition(queue.enqueue(clip,for:next,sendCodex:false,sendSky:false,draftOnly:true))
            for _ in 0..<400 where queue.count > 0 { try await Task.sleep(nanoseconds:10_000_000) }
            guard queue.canPromptForTap && field.text == "第一段 第一段" else {
                print("FAIL \(target.rawValue) stale cursor on a separate second hold loses pure-voice ownership")
                exit(1)
            }
            print("PASS \(target.rawValue) second hold preserves the first voice-only draft across a stale cursor read")
            let stamp = uptime()
            staleSelectionReads = 1
            guard queue.armTap(at:stamp) else { print("FAIL stale caret at center key down");exit(1) }
            staleSelectionReads = 1
            try queue.checkTap(startedAt:stamp,key:.white)
            precondition(presses == prior.0 && keyEvents == prior.1)
            print("PASS \(target.rawValue) temporary caret lag on tap is rechecked before a dry run")
            precondition(!queue.armTap(at:uptime()) && queue.tapIssue == .consumed)
            field.text = ""
            try await prepare()
            placeCursor(1)
            precondition(!queue.armTap(at:uptime()) && queue.tapIssue == .caret)
            placeCursor(1,length:1)
            precondition(!queue.armTap(at:uptime()) && queue.tapIssue == .caret)
            precondition(queue.continuation(for:1900) == nil)
            precondition(presses == prior.0 && keyEvents == prior.1 && field.text == "第一段")
            print("PASS \(target.rawValue) moved caret and selection still block a tap, with a precise reason")
            field.text = "手打"
            try await prepare()
            precondition(!queue.armTap(at:uptime()) && queue.tapIssue == .mixed)
            precondition(presses == prior.0 && keyEvents == prior.1)
            print("PASS \(target.rawValue) manual prefix is reported separately from expiry")
            field.text = ""
        }
        for key in [DictationQueue.TapKey.white, .black] {
            try await prepare(twice:true)
            let stamp = uptime()
            precondition(queue.canPromptForTap && queue.armTap(at:stamp,key:key))
            try queue.checkTap(startedAt:stamp,key:key)
            precondition(!queue.canPromptForTap && !queue.armTap(at:stamp,key:key))
            try await reject(stamp)
            precondition(field.text == "第一段 第一段" && presses == prior.0 && keyEvents == prior.1)
            field.text = ""
        }
        print("PASS simulated \(target.rawValue) white and black tap checks consume draft authorization without submission")
        try await prepare(twice:true)
        precondition(presses == prior.0 && keyEvents == prior.1 && field.text == "第一段 第一段")
        let down = uptime()
        queue.armTap(at:down - 2)
        precondition(queue.tapIssue == .busy)
        try await reject(down - 2)
        queue.armTap(at:down + 61)
        precondition(queue.tapIssue == .expired)
        try await reject(down + 61)
        try await reject(down)
        var reports = CenterReport()
        let remote = RemoteAudioManager(log:DiagnosticLogger())
        remote.control(Data([0x0B,1,0,2,3,0,160]),at:0)
        remote.centerRecords = true
        var accepted:Double?
        remote.onCenterTap = { accepted = $0 }
        for (key,time) in [(UInt8(7),down),(UInt8(0),down+0.2)] {
            guard let edge = reports.accept(id:1,data:[1,key,0],at:time) else { fatalError("missing center edge") }
            remote.center(edge,at:time)
            if !edge.isCenterUp { queue.disarmTap() }
            if edge == .down { precondition(queue.armTap(at:time)) }
        }
        precondition(accepted == down && !remote.recordingLatched)
        if manualReturn { group.attributes[kAXChildrenAttribute] = [field] as NSArray }
        let actual = try await queue.submitTap(startedAt:accepted!)
        if manualReturn { group.attributes[kAXChildrenAttribute] = [field,button] as NSArray }
        try await reject(down)
        precondition(actual == target && field.text.isEmpty)
        precondition(presses == prior.0 + (keySubmission ? 0 : 1))
        precondition(keyEvents == prior.1 + (keySubmission ? [true,false] : []))
        if manualReturn { print("PASS \(target.rawValue) one PID-directed Return with no accessible send button") }
        print("PASS simulated \(target.rawValue) short tap submits one unchanged two-part voice draft exactly once")
        try await prepare(twice:true)
        let nextDown = uptime()
        queue.armTap(at:nextDown,key:.black)
        try await reject(nextDown)
        let confirmed = try await queue.submitTap(startedAt:nextDown,key:.black)
        precondition(confirmed == target && field.text.isEmpty)
        do { _ = try await queue.submitTap(startedAt:nextDown,key:.black); fatalError() }
        catch DictationError.draft {}
        precondition(presses == prior.0 + (keySubmission ? 0 : 2))
        precondition(keyEvents == prior.1 + (keySubmission ? [true,false,true,false] : []))
        if manualReturn { print("PASS \(target.rawValue) black tap uses Return even with a visible send button, never both") }
        print("PASS simulated \(target.rawValue) black tap sends one voice draft, never replays or crosses keys")
        if target == .codex || target == .chatGPT {
            let before = (presses,keyEvents)
            try await prepare(twice:true)
            let attempt = uptime()
            precondition(queue.armTap(at:attempt))
            retainDraft = true
            do { _ = try await queue.submitTap(startedAt:attempt); fatalError("unchanged editor reported success") }
            catch DictationError.unconfirmed {}
            retainDraft = false
            precondition(!queue.armTap(at:uptime()) && queue.tapIssue == .attempted)
            precondition(!queue.armTap(at:uptime(),key:.black) && queue.tapIssue == .attempted)
            try await reject(attempt)
            precondition(field.text == "第一段 第一段")
            precondition(presses == before.0 && keyEvents == before.1 + [true,false])
            print("PASS \(target.rawValue) one attempt only on uncertain result, blocked on both keys, not a rehearsal")
            field.text = ""
            try await prepare()
            let newlineStamp = uptime()
            precondition(queue.armTap(at:newlineStamp))
            newlineOnReturn = true
            do { _ = try await queue.submitTap(startedAt:newlineStamp); fatalError("newline reported success") }
            catch DictationError.unconfirmed {}
            newlineOnReturn = false
            precondition(field.text == "第一段\n" && presses == before.0 && keyEvents == before.1 + [true,false,true,false])
            precondition(!queue.armTap(at:uptime()) && queue.tapIssue == .attempted)
            print("PASS \(target.rawValue) newline stays untouched without retry or fallback click")
            field.text = ""
        }
    }
    @MainActor static func checkDoubaoEmptyFocus() async throws {
        NSWorkspace.shared.bundleIdentifier = "com.google.Chrome"
        application.attributes[kAXFocusedWindowAttribute] = win
        page.attributes[kAXURLAttribute] = NSURL(string:"https://www.doubao.com/chat/test")!
        field.attributes[kAXRoleAttribute] = "AXGroup" as NSString
        field.attributes[kAXDescriptionAttribute] = nil
        field.attributes["AXDOMIdentifier"] = nil
        field.attributes["AXDOMClassList"] = ["tiptap"] as NSArray
        field.attributes["AXEditable"] = NSNumber(value:true)
        field.attributes[kAXValueAttribute] = nil
        field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:0)
        field.attributes[kAXSelectedTextRangeAttribute] = nil
        let line = AXUIElement("AXParagraph")
        line.attributes[kAXDescriptionAttribute] = "发消息或按住空格说话…" as NSString
        line.attributes[kAXParentAttribute] = field
        field.attributes[kAXChildrenAttribute] = [line] as NSArray
        application.attributes[kAXFocusedUIElementAttribute] = line
        let editor = try ChatDelivery(expected:1900,allowDraft:true,atCaret:true)
        precondition(editor.target == .doubao && !editor.hasDraft)
        let result = try await editor.deliver("测试",draftOnly:true)
        precondition(result == .draft && field.text == "测试" && presses == 0 && keyEvents.isEmpty)
        print("PASS verified Doubao empty editor handles paragraph focus and a missing AXValue without sending")
    }

    @MainActor static func checkCodexEmptyWithAttachment() async throws {
        NSWorkspace.shared.bundleIdentifier = ChatTarget.codexBundle
        application.attributes[kAXFocusedWindowAttribute] = win
        application.attributes[kAXFocusedUIElementAttribute] = field
        page.attributes[kAXURLAttribute] = NSURL(string:"app://-/index.html#/thread/demo")!
        field.attributes["AXDOMClassList"] = ["ProseMirror"] as NSArray
        field.attributes[kAXDescriptionAttribute] = "描述任务" as NSString
        let hint = "和 Codex 一起工作"
        suggestion = hint
        field.text = hint
        field.attributes[kAXPlaceholderValueAttribute] = hint as NSString
        field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:0)
        field.attributes[kAXSelectedTextRangeAttribute] = nil
        button.attributes[kAXTitleAttribute] = "发送" as NSString
        button.attributes[kAXEnabledAttribute] = NSNumber(value:true)
        let queue = DictationQueue { _ in "附件说明" }
        precondition(!queue.armDailyWhite(at:uptime()) && queue.tapIssue == .blank)
        let editor = try ChatDelivery(expected:1900,allowDraft:true,atCaret:true)
        let result = try await editor.deliver("附件说明",sendToCodex:true,draftOnly:true)
        precondition(result == .draft && field.text == "附件说明" && presses == 0 && keyEvents.isEmpty)
        print("PASS Codex attachment-only composer accepts initial dictation without a typed seed or submission")
        placeCursor(1,length:2)
        precondition(!queue.armDailyWhite(at:uptime()) && queue.tapIssue == .manualSelection)
        placeCursor(1)
        let stamp = uptime()
        precondition(queue.armDailyWhite(at:stamp))
        try queue.checkTap(startedAt:stamp,key:.white)
        precondition(field.text == "附件说明" && simulatedCursor.location == 1 && presses == 0 && keyEvents.isEmpty)
        print("PASS explicit white dry-run accepts a collapsed middle caret without moving it; an active selection is blocked")
    }

    @MainActor static func checkCodexCaret(_ mode:String) async throws {
        NSWorkspace.shared.bundleIdentifier = ChatTarget.codexBundle
        application.attributes[kAXFocusedWindowAttribute] = win
        application.attributes[kAXFocusedUIElementAttribute] = field
        page.attributes[kAXURLAttribute] = NSURL(string:mode == "https" ? "https://chatgpt.com/c/demo" : "app://-/index.html#/thread/demo")!
        field.attributes["AXDOMClassList"] = ["ProseMirror"] as NSArray
        field.attributes[kAXDescriptionAttribute] = (mode == "https" ? "composer" : "描述任务") as NSString
        field.attributes[kAXRoleAttribute] = "AXTextArea" as NSString
        field.attributes[kAXChildrenAttribute] = [] as NSArray
        field.attributes[kAXPlaceholderValueAttribute] = nil
        field.attributes[kAXNumberOfCharactersAttribute] = nil
        group.attributes[kAXChildrenAttribute] = [field,button] as NSArray
        button.attributes[kAXTitleAttribute] = "发送" as NSString
        button.attributes[kAXEnabledAttribute] = NSNumber(value:true)
        if mode == "tap" {
            try await checkCenterDraft(.codex)
            return
        }
        suggestion = nil
        readOnlyRange = ["readOnly","blocked","changed","unmarked","hasText","mic","selected","unreadable","nested","opaque"].contains(mode)
        virtualHintEnd = mode == "virtual" || mode == "queued"
        delayRange = mode == "delayed"
        suppressJump = ["blocked","hasText","mic","selected","unreadable"].contains(mode)
        changeOnJump = mode == "changed"
        jumps = 0
        typed = []
        let blankCases = ["lineFiller","zeroWidthFiller","blankNoRange","offsetHint","embeddedHint","unreportedRange","selectedFiller","editedFiller"]
        let hint = blankCases.contains(mode) || ["hint","unmarked","counted","decoration","https","nested","virtual","opaque","queued",
                    "dynamic","dynamicConflict","flicker","stale","gone","typedDuringHold","child","normalOpaque","dailyOpaque","readableBody","countedGhost","noHintDetails","grayFocusLoss"].contains(mode)
        if hint {
            suggestion = mode == "dynamic" ? "请帮我检查终端里的代码编辑错误" : "继续检查上一轮操作。"
            if ["lineFiller","selectedFiller","editedFiller","blankNoRange"].contains(mode) { suggestion = "\n" }
            if mode == "zeroWidthFiller" { suggestion = "\u{200B}" }
            field.text = suggestion!
            if ["hint","dynamic","dynamicConflict","flicker","stale","gone","typedDuringHold","child"].contains(mode) {
                field.attributes[kAXPlaceholderValueAttribute] = field.text as NSString
                field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:0)
            } else {
                button.attributes[kAXTitleAttribute] = "启动语音模式" as NSString
                if mode == "nested" || virtualHintEnd {
                    field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:field.text.utf16.count)
                    let span = AXUIElement("AXStaticText")
                    span.attributes["AXDOMClassList"] = ["ghost-text"] as NSArray
                    span.text = field.text
                    field.attributes[kAXChildrenAttribute] = [AXUIElement("AXGroup",[span])] as NSArray
                    button.attributes[kAXTitleAttribute] = "听写" as NSString
                }
                if mode == "opaque" || mode == "normalOpaque" || mode == "dailyOpaque" || mode == "readableBody" {
                    field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:field.text.utf16.count)
                    button.attributes[kAXTitleAttribute] = "听写" as NSString
                }
                if ["counted","decoration"].contains(mode) {
                    field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:field.text.utf16.count)
                    let node = AXUIElement("AXGroup")
                    node.attributes["AXDOMClassList"] = [mode == "decoration" ? "ProseMirror-widget" : "placeholder"] as NSArray
                    field.attributes[kAXChildrenAttribute] = [node] as NSArray
                }
            }
        } else { field.text = "已有文字😀，" }
        let original = field.text
        if mode == "flicker" { transientHint = original }
        rangeValue = mode == "normalOpaque" ? "" : mode == "readableBody" ? "已" : nil
        if ["countedGhost","noHintDetails","grayFocusLoss"].contains(mode) {
            field.attributes[kAXNumberOfCharactersAttribute] = mode == "noHintDetails" ? nil : NSNumber(value:original.utf16.count)
            button.attributes[kAXTitleAttribute] = "麦克风" as NSString
            let child = AXUIElement("AXGroup")
            child.attributes[kAXParentAttribute] = field
            field.attributes[kAXChildrenAttribute] = [child] as NSArray
            if mode == "countedGhost" { rangeValue = String(original.prefix(1)) }
            if mode == "grayFocusLoss" { switchAfterFirst = true }
        }
        if mode == "dynamicConflict" { field.attributes[kAXPlaceholderValueAttribute] = "请帮我检查终端里的代码编辑错误" as NSString }
        if mode == "child" {
            let paragraph = AXUIElement("AXStaticText")
            paragraph.attributes[kAXParentAttribute] = field
            application.attributes[kAXFocusedUIElementAttribute] = paragraph
            field.attributes[kAXChildrenAttribute] = [paragraph] as NSArray
        }
        placeCursor(0,length:["readOnly","selected"].contains(mode) ? 2 : 0)
        if blankCases.contains(mode) {
            field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:original.utf16.count)
            button.attributes[kAXTitleAttribute] = "听写" as NSString
            let child = AXUIElement("AXGroup")
            child.attributes[kAXParentAttribute] = field
            field.attributes[kAXChildrenAttribute] = [child] as NSArray
            if mode == "embeddedHint" {
                page.attributes[kAXURLAttribute] = NSURL(string:"https://chatgpt.com/c/demo")!
                field.attributes[kAXDescriptionAttribute] = "composer" as NSString
            }
            if mode == "unreportedRange" {
                field.attributes[kAXPlaceholderValueAttribute] = original as NSString
                field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:0)
            }
            if mode == "offsetHint" { placeCursor(1) }
            if mode == "selectedFiller" { placeCursor(0,length:1) }
        }
        if mode == "unreadable" || mode == "blankNoRange" || mode == "unreportedRange" { field.attributes[kAXSelectedTextRangeAttribute] = nil }
        if mode == "readableBody" {
            suggestion = nil
            field.text = original
            suppressJump = true
            readOnlyRange = true
        }
        if mode == "mic" { button.attributes[kAXTitleAttribute] = "听写" as NSString }
        if ["hasText","selected"].contains(mode) {
            button.attributes[kAXTitleAttribute] = "语音模式" as NSString
            if mode == "hasText" { field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:original.utf16.count) }
        }
        do {
            let target = try ChatDelivery(expected:1900,allowDraft:true)
            if mode == "selectedFiller" || mode == "editedFiller" {
                if mode == "editedFiller" { field.text = "手动输入"; suggestion = nil }
                let currentText = field.text
                do { try await target.deliver("第一段",draftOnly:true);fatalError() }
                catch DictationError.caret {}
                catch DictationError.draft {}
                precondition(typed.isEmpty && presses == 0 && keyEvents.isEmpty && currentText == field.text)
                print("PASS Codex selection or text change in a blank composer prevents insertion")
                return
            }
            if mode == "grayFocusLoss" {
                defer { switchAfterFirst = false; application.attributes[kAXFocusedUIElementAttribute] = field }
                do { try await target.deliver("第一段",draftOnly:true);fatalError() }
                catch DictationError.focusChanged {}
                precondition(typed.isEmpty && presses == 0 && keyEvents.isEmpty && original == field.text)
                print("PASS Codex focus lost during a gray hint check blocks the first character")
                return
            }
            if mode == "readableBody" {
                let queue = DictationQueue { $0.samples[0] == 1 ? "第一段" : "第二段" }
                var recovered:String?
                queue.onUnwritten = { recovered = $0 }
                for n:Int16 in [1,2] {
                    precondition(queue.enqueue(PreviewClip(rate:16000,samples:[n]),for:target,sendCodex:false,sendSky:false,draftOnly:true))
                }
                for _ in 0..<400 where queue.count > 0 { try await Task.sleep(nanoseconds:10_000_000) }
                guard recovered == "第一段 第二段" && !queue.armTap(at:uptime()) else {
                    print("FAIL Codex pending transcript lost after refusing to overwrite a draft");exit(1)
                }
                precondition(typed.isEmpty && presses == 0 && keyEvents.isEmpty && original == field.text)
                print("PASS Codex unreadable caret: preserve real text, offer both pending transcripts without arming confirmation")
                return
            }
            if mode == "gone" { suggestion = nil;field.text = "";placeCursor(0) }
            if mode == "typedDuringHold" {
                suggestion = nil;field.text = "手动输入"; placeCursor(4)
                do { try await target.deliver("第一段",sendToCodex:true);fatalError() }
                catch DictationError.draft {}
                precondition(typed.isEmpty && field.text == "手动输入" && presses == 0 && keyEvents.isEmpty)
                print("PASS manual text replacing a gray hint before delivery cancels the write")
                return
            }
            guard target.target == .codex else {
                print("FAIL Codex document classified as \(target.target.rawValue)")
                exit(1)
            }
            let usesDaily = blankCases.contains(mode) || ["dailyOpaque","countedGhost","noHintDetails"].contains(mode)
            if mode == "queued" || mode == "stale" || usesDaily {
                let queue = DictationQueue {
                    if mode == "stale" && $0.samples[0] == 2 { staleSelectionReads = 2 }
                    return $0.samples[0] == 1 ? "第一段" : "第二段"
                }
                for n:Int16 in [1,2] {
                    precondition(queue.enqueue(PreviewClip(rate:16000,samples:[n]),for:target,
                                               sendCodex:true,sendSky:true,codexTrial:mode == "queued",draftOnly:usesDaily))
                }
                for _ in 0..<300 where queue.count > 0 { try await Task.sleep(nanoseconds:10_000_000) }
                guard queue.count == 0 && field.text == "第一段 第二段" else {
                    print("FAIL \(mode): missing queued append");exit(1)
                }
                precondition(presses == 0 && keyEvents.isEmpty && typed.joined() == field.text)
                if usesDaily {
                    button.attributes[kAXTitleAttribute] = "发送（回车）" as NSString
                    let stamp = uptime()
                    precondition(queue.canPromptForTap && queue.armTap(at:stamp))
                    try queue.checkTap(startedAt:stamp,key:.white)
                    precondition(presses == 0 && keyEvents.isEmpty && field.text == "第一段 第二段")
                    print("PASS Codex white tap verifies a pure voice draft after a gray hint, without pressing Send")
                }
                print("PASS Codex \(mode) with consecutive queued dictation, no duplication or submission")
                return
            }
            let result = try await target.deliver("第一段",sendToCodex:true,codexTrial:mode == "opaque")
            precondition(!suppressJump && !changeOnJump)
            precondition(result == .draft && field.text == (hint ? "" : original) + "第一段")
            precondition(keyEvents.isEmpty && presses == 0 && typed.joined() == "第一段")
            if delayRange { precondition(jumps == 0) }
            let next = try ChatDelivery(expected:1900,allowDraft:true)
            try await next.deliver("第二段",sendToCodex:true)
            precondition(field.text == (hint ? "" : original) + "第一段第二段" && presses == 0 && keyEvents.isEmpty)
            print("PASS Codex \(mode): dictation twice without submission")
        } catch DictationError.failedWrite where mode == "virtual" {
            print("FAIL Codex virtual: suggestion vanished during typing, the saved prefix no longer matches")
            exit(1)
        } catch DictationError.caret where suppressJump || mode == "dynamicConflict" {
            precondition(typed.isEmpty && presses == 0 && keyEvents.isEmpty && original == field.text)
            print("PASS Codex \(mode): no input or submission with an unverified end position")
        } catch DictationError.failedWrite where changeOnJump {
            precondition(typed.isEmpty && field.text == "新输入的文字" && presses == 0 && keyEvents.isEmpty)
            print("PASS Codex manual edit during cursor movement aborts insertion")
        } catch DictationError.caret {
            print("FAIL Codex \(mode): 未写入。若只有灰色建议，请先输入一个字。")
            exit(1)
        } catch {
            print("FAIL Codex \(mode): \(error)");exit(1)
        }
    }
    @MainActor static func checkGPTEmpty() async {
        NSWorkspace.shared.bundleIdentifier = "com.google.Chrome"
        application.attributes[kAXFocusedWindowAttribute] = win
        application.attributes[kAXFocusedUIElementAttribute] = field
        page.attributes[kAXURLAttribute] = NSURL(string:"https://chatgpt.com/c/empty")!
        field.attributes[kAXDescriptionAttribute] = "询问 ChatGPT" as NSString
        field.attributes["AXDOMIdentifier"] = "prompt-textarea" as NSString
        field.attributes["AXDOMClassList"] = ["ProseMirror"] as NSArray
        button.attributes[kAXTitleAttribute] = "语音模式" as NSString
        button.attributes[kAXEnabledAttribute] = NSNumber(value:true)
        // A single empty paragraph renders as a break, with no editable text.
        let raw = CommandLine.arguments.dropFirst(2).first == "control" ? "" : "\n"
        field.text = raw
        field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:raw.utf16.count)
        placeCursor(0)
        suggestion = raw.isEmpty ? nil : raw // Chromium drops its filler on first input.
        do {
            let read = try ChatDelivery(expected:1900,allowDraft:true)
            precondition(read.target == .chatGPT && typed.isEmpty)
            precondition(!read.hasDraft && read.recoveredWebBlank == !raw.isEmpty)
            let sample = try ChatDelivery(expected:1900)
            try await sample.trySample(.chatGPT)
            precondition(field.text == "遥控器测试" && typed.count == 5 && presses == 0 && keyEvents.isEmpty)
            print("PASS ChatGPT empty paragraph accepts one trial, no submit")
            guard !raw.isEmpty else { return }
            @MainActor func rejected(_ value:String, location:Int = 0, length:Int = 0) throws {
                field.text = value
                placeCursor(location,length:length)
                field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:value.utf16.count)
                do {
                    _ = try ChatDelivery(expected:1900)
                    fatalError("real draft or conflicting editor treated as empty")
                } catch DictationError.draft {}
                precondition(field.text == value && presses == 0 && keyEvents.isEmpty && typed.count == 5)
            }
            for draft in [" ", "\n\n", " \n", "\u{200B}", "询问 ChatGPT", "草稿\n", "\n草稿"] { try rejected(draft) }
            try rejected("\n",location:1)
            try rejected("\n",length:1)
            button.attributes[kAXTitleAttribute] = "发送" as NSString
            try rejected("\n")
            button.attributes[kAXTitleAttribute] = "语音模式" as NSString
            let child = AXUIElement("AXStaticText")
            child.text = "草稿"
            field.attributes[kAXChildrenAttribute] = [child] as NSArray
            try rejected("\n")
            field.attributes[kAXChildrenAttribute] = [] as NSArray
            application.attributes[kAXFocusedUIElementAttribute] = button
            try rejected("\n")
            application.attributes[kAXFocusedUIElementAttribute] = field
            let pending = try ChatDelivery(expected:1900)
            field.text = "用户刚刚输入"
            do { try await pending.trySample(.chatGPT); fatalError() } catch DictationError.draft {}
            precondition(field.text == "用户刚刚输入" && typed.count == 5)
            let existing = try ChatDelivery(expected:1900,allowDraft:true)
            field.text = ""
            do { try await existing.trySample(.chatGPT); fatalError() } catch DictationError.draft {}
            precondition(field.text == "" && typed.count == 5)
            print("PASS ChatGPT real whitespace, selections, edits, children, send button and focus conflicts block trial")
            field.text = raw
            suggestion = raw
            let recovered = try ChatDelivery(expected:1900,allowDraft:true)
            let outcome = try await recovered.deliver("这是第一段")
            precondition(outcome == .draft && field.text == "这是第一段" && keyEvents.isEmpty && presses == 0)
            print("PASS ChatGPT recovered paragraph permits dictation but never auto-submits")
            field.text = "询问 ChatGPT"
            field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:0)
            field.attributes[kAXPlaceholderValueAttribute] = field.text as NSString
            placeCursor(0)
            suggestion = field.text
            let hint = try ChatDelivery(expected:1900)
            try await hint.trySample(.chatGPT)
            precondition(field.text == "遥控器测试" && keyEvents.isEmpty && presses == 0)
            print("PASS ChatGPT explicitly empty placeholder allows a trial")
        } catch {
            print("FAIL ChatGPT empty paragraph: \(error), typed=\(typed.count), submitted=\(presses)")
            exit(1)
        }
    }
    @MainActor static func checkGPTTab() async throws {
        NSWorkspace.shared.bundleIdentifier = "com.google.Chrome"
        application.attributes[kAXFocusedWindowAttribute] = win
        application.attributes[kAXFocusedUIElementAttribute] = field
        page.attributes[kAXURLAttribute] = NSURL(string:"https://chatgpt.com/c/tab-demo")!
        field.attributes[kAXDescriptionAttribute] = "输入" as NSString
        button.attributes[kAXTitleAttribute] = "语音模式" as NSString
        button.attributes[kAXEnabledAttribute] = NSNumber(value:true)
        simulateInsertion = true
        @MainActor func snap() throws -> ChatDelivery {
            try ChatDelivery(expected:1900,allowDraft:true,atCaret:true)
        }
        let prompt = "好了，接下来我们正式开始。"
        let badge = "按 Tab 键接受"
        @MainActor func show(_ raw:String,_ count:Int?,_ hint:String? = nil) {
            field.text = raw
            field.attributes[kAXNumberOfCharactersAttribute] = count.map { NSNumber(value:$0) }
            field.attributes[kAXPlaceholderValueAttribute] = hint as NSString?
            field.attributes[kAXChildrenAttribute] = [] as NSArray
            placeCursor(0)
            suggestion = raw
        }
        show(prompt,0,prompt)
        let edit = try snap()
        guard !edit.hasDraft else {
            print("FAIL ChatGPT dynamic placeholder is counted as a manual draft")
            exit(1)
        }
        let outcome = try await edit.deliver("第一段",draftOnly:true)
        precondition(outcome == .draft && field.text == "第一段" && typed.joined() == "第一段")
        print("PASS ChatGPT dynamic zero-character placeholder receives only the dictation")
        show("请搜索一下这个主题",0,"请搜索一下这个主题")
        let dynamic = try snap()
        suggestion = nil
        field.text = ""
        field.attributes[kAXPlaceholderValueAttribute] = nil
        field.attributes[kAXNumberOfCharactersAttribute] = nil
        let gone = try await dynamic.deliver("听写内容")
        precondition(gone == .draft && field.text == "听写内容" && keyEvents.isEmpty && presses == 0)
        print("PASS changing hint wording does not override a trusted composer label or cause auto-send")
        show(prompt,0,prompt)
        let changed = try snap()
        suggestion = nil
        field.text = "新输入"
        field.attributes[kAXPlaceholderValueAttribute] = nil
        field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:3)
        placeCursor(0)
        do { _ = try await changed.deliver("不要插入",draftOnly:true); fatalError() } catch DictationError.draft {}
        precondition(field.text == "新输入" && deletes == 0 && keyEvents.isEmpty)
        print("PASS real text typed while a suggestion disappears is never overwritten")
        show(prompt+badge,(prompt+badge).utf16.count)
        suggestion = nil
        button.attributes[kAXTitleAttribute] = "发送" as NSString
        let real = try snap()
        precondition(real.hasDraft)
        _ = try await real.deliver("插入",draftOnly:true)
        precondition(field.text == "插入"+prompt+badge && presses == 0 && keyEvents.isEmpty && deletes == 0)
        print("PASS same words as a real user draft are preserved")
        // Observed Chrome accessibility shape with the Tab suggestion showing.
        // The visible suggestion is absent from AXValue.
        button.attributes[kAXTitleAttribute] = "" as NSString
        field.attributes[kAXDescriptionAttribute] = nil
        field.attributes["AXDOMIdentifier"] = nil
        field.attributes["AXDOMClassList"] = ["ProseMirror"] as NSArray
        field.attributes[kAXFocusedAttribute] = NSNumber(value:true)
        let blankGroup = AXUIElement("AXGroup")
        blankGroup.attributes["AXDOMClassList"] = ["placeholder"] as NSArray
        blankGroup.attributes[kAXParentAttribute] = field
        @MainActor func tabLine() {
            show("\n",1)
            rangeValue = "\n"
            field.attributes[kAXChildrenAttribute] = [blankGroup] as NSArray
        }
        tabLine()
        let candidate:ChatDelivery
        do { candidate = try snap() }
        catch { print("FAIL Chrome Tab composer was rejected at lookup: \(error)"); exit(1) }
        guard candidate.recoveredWebBlank && !candidate.hasDraft else {
            print("FAIL Chrome Tab single break was mistaken for body text")
            exit(1)
        }
        let queue = DictationQueue { $0.samples[0] == 1 ? "第一段" : "第二段" }
        precondition(!queue.armDailyWhite(at:uptime()) && ChatDelivery.focusedText(1900,skyPID:nil) == nil)
        print("PASS Chrome Tab placeholder cannot be sent or edited by a tap")
        @MainActor func speak(_ n:Int16,into editor:ChatDelivery) async throws {
            precondition(queue.enqueue(PreviewClip(rate:16000,samples:[n]),for:editor,sendCodex:false,sendSky:false,draftOnly:true))
            for _ in 0..<300 where queue.count > 0 { try await Task.sleep(nanoseconds:10_000_000) }
            precondition(queue.count == 0)
        }
        try await speak(1,into:candidate)
        precondition(field.text == "第一段" && keyEvents.isEmpty && presses == 0 && deletes == 0)
        print("PASS Chrome Tab hint with a single break, ProseMirror and an empty group is draft-only")
        field.attributes[kAXChildrenAttribute] = [] as NSArray
        rangeValue = nil
        placeCursor(1)
        precondition(queue.queuedEditor(for:1900) == nil)
        placeCursor(3)
        guard let continued = queue.queuedEditor(for:1900) else { fatalError("lost original focused Tab editor") }
        try await speak(2,into:continued)
        precondition(field.text == "第一段 第二段" && queue.remainingUndoCount == 2 && queue.canPromptForTap)
        precondition(queue.armDailyWhite(at:uptime()))
        queue.disarmTap()
        try await queue.undoLast(at:uptime())
        precondition(field.text == "第一段")
        try await queue.undoLast(at:uptime())
        precondition(field.text.isEmpty && keyEvents.isEmpty && presses == 0 && deletes == 2)
        print("PASS Chrome Tab recovery keeps both dictation segments, explicit confirmation eligibility and undo")
        blankGroup.attributes["AXDOMClassList"] = ["is-editor-empty"] as NSArray
        tabLine()
        let turning = try snap()
        suggestion = nil
        field.text = ""
        field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:0)
        field.attributes[kAXChildrenAttribute] = [] as NSArray
        let tabOutcome = try await turning.deliver("不会发送")
        precondition(tabOutcome == .draft && field.text == "不会发送" && presses == 0 && keyEvents.isEmpty)
        print("PASS Chrome Tab suggestion disappearing during recognition cannot cause automatic submission")
        tabLine()
        let moved = try snap()
        let n = typed.count
        application.attributes[kAXFocusedUIElementAttribute] = button
        do { _ = try await moved.deliver("不应写入",draftOnly:true); fatalError() } catch DictationError.focusChanged {}
        application.attributes[kAXFocusedUIElementAttribute] = field
        placeCursor(0,length:1)
        do { _ = try await moved.deliver("不应写入",draftOnly:true); fatalError() } catch DictationError.focusChanged {}
        placeCursor(0)
        precondition(typed.count == n && field.text == "\n")
        print("PASS lost focus and selected text block Chrome Tab recovery without refocusing")
        @MainActor func reject(_ reason:String) {
            do { _ = try snap(); fatalError("unverified Tab recovery: \(reason)") }
            catch { precondition(typed.count == n && deletes == 2 && keyEvents.isEmpty && presses == 0) }
            print("PASS Tab placeholder rejects \(reason)")
        }
        button.attributes[kAXTitleAttribute] = "发送" as NSString
        reject("a conflicting send action")
        button.attributes[kAXTitleAttribute] = "" as NSString
        field.attributes[kAXDescriptionAttribute] = "搜索" as NSString
        reject("a search control")
        field.attributes[kAXDescriptionAttribute] = "其他标签" as NSString
        field.attributes[kAXFocusedAttribute] = NSNumber(value:false)
        reject("an unfocused editor")
        field.attributes[kAXFocusedAttribute] = NSNumber(value:true)
        blankGroup.attributes["AXDOMClassList"] = ["ordinary"] as NSArray
        reject("an unmarked rich editor")
        blankGroup.attributes["AXDOMClassList"] = ["placeholder"] as NSArray
        blankGroup.attributes[kAXChildrenAttribute] = [AXUIElement("AXLink")] as NSArray
        reject("another child inside the marker")
        blankGroup.attributes[kAXChildrenAttribute] = [] as NSArray
        field.text = "真"
        reject("one real editable character")
        tabLine()
        page.attributes[kAXURLAttribute] = NSURL(string:"https://example.org/c/test")!
        reject("an unrelated web site")
        page.attributes[kAXURLAttribute] = NSURL(string:"https://chatgpt.com/c/tab-demo")!
        NSWorkspace.shared.bundleIdentifier = "com.apple.Safari"
        reject("other browser engines")
    }
    @MainActor static func checkChromeDraft() async throws {
        application.attributes[kAXFocusedWindowAttribute] = win
        application.attributes[kAXFocusedUIElementAttribute] = field
        page.attributes[kAXURLAttribute] = NSURL(string:"https://chatgpt.com/c/typed")!
        modelTypedChromeComposer()
        let controls = group.attributes[kAXChildrenAttribute]
        button.attributes[kAXTitleAttribute] = "发送" as NSString
        button.attributes[kAXEnabledAttribute] = NSNumber(value:true)
        simulateInsertion = true
        @MainActor func typedDraft(_ text:String) {
            field.text = text
            field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:text.utf16.count)
            placeCursor(text.utf16.count)
        }
        typedDraft("手打")
        guard let first = ChatDelivery.focusedText(1900,skyPID:nil) else {
            print("FAIL Chrome lost the focused ChatGPT composer after manual input removed its placeholder")
            exit(1)
        }
        let result = try await first.deliver("接着说",draftOnly:true)
        precondition(result == .draft && field.text.hasPrefix("手打") && field.text.hasSuffix("接着说"))
        print("PASS Chrome typed text without a prompt ID remains editable after its placeholder disappears")
        typedDraft("甲乙丙")
        button.attributes[kAXTitleAttribute] = "停止生成" as NSString
        for _ in 0..<2 { precondition(ChatDelivery.focusedText(1900,skyPID:nil)?.moveCaret(.left) == true) }
        precondition(simulatedCursor.location == 1)
        let edit = try ChatDelivery(expected:1900,allowDraft:true,atCaret:true)
        _ = try await edit.deliver("测试",draftOnly:true)
        precondition(field.text == "甲测试乙丙" && keyEvents.isEmpty && presses == 0)
        print("PASS Chrome typed draft accepts speech at the ring caret during a reply")
        typedDraft(field.text)
        let q = DictationQueue { _ in "未调用" }
        precondition(!q.armDailyWhite(at:uptime()) && q.tapIssue == .generating)
        button.attributes[kAXTitleAttribute] = "发送" as NSString
        precondition(q.armDailyWhite(at:uptime()) && keyEvents.isEmpty && presses == 0)
        q.disarmTap()
        print("PASS ready mixed text requires a fresh white press and never triggers a delayed send")
        @MainActor func reject(_ reason:String) {
            precondition(ChatDelivery.focusedText(1900,skyPID:nil) == nil,reason)
            precondition(!q.armDailyWhite(at:uptime()) && keyEvents.isEmpty && presses == 0 && deletes == 0)
            print("PASS typed Chrome fallback rejects \(reason)")
        }
        field.attributes[kAXDescriptionAttribute] = "ChatGPT 搜索" as NSString
        reject("search with the product name")
        field.attributes[kAXDescriptionAttribute] = "ChatGPT" as NSString
        field.attributes[kAXFocusedAttribute] = NSNumber(value:false)
        reject("stale AX focus")
        field.attributes[kAXFocusedAttribute] = NSNumber(value:true)
        group.attributes[kAXChildrenAttribute] = [field,button] as NSArray
        reject("an unrelated editor without the composer controls")
        group.attributes[kAXChildrenAttribute] = controls
        field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:0)
        reject("a mismatched character count")
        field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:field.text.utf16.count)
        field.attributes[kAXDescriptionAttribute] = "ChatGPT code editor" as NSString
        reject("a code editor")
        field.attributes[kAXDescriptionAttribute] = "其他编辑器" as NSString
        reject("a generic rich text editor")
        field.attributes[kAXDescriptionAttribute] = "ChatGPT" as NSString
        page.attributes[kAXURLAttribute] = NSURL(string:"https://example.org/c/other")!
        reject("a different website")
    }
    @MainActor static func checkBusyDraft() async throws {
        application.attributes[kAXFocusedWindowAttribute] = win
        application.attributes[kAXFocusedUIElementAttribute] = field
        field.attributes["AXDOMClassList"] = ["ProseMirror"] as NSArray
        field.attributes[kAXFocusedAttribute] = NSNumber(value:true)
        button.attributes[kAXEnabledAttribute] = NSNumber(value:true)
        simulateInsertion = true
        let marker = AXUIElement("AXGroup")
        marker.attributes["AXDOMClassList"] = ["placeholder"] as NSArray
        marker.attributes[kAXParentAttribute] = field
        for web in [true,false] {
            let name = web ? "ChatGPT" : "Codex"
            NSWorkspace.shared.bundleIdentifier = web ? "com.google.Chrome" : ChatTarget.codexBundle
            page.attributes[kAXURLAttribute] = NSURL(string:web ? "https://chatgpt.com/c/active" : "app://-/index.html#/thread/active")!
            field.attributes[kAXDescriptionAttribute] = (web ? "输入" : "描述任务") as NSString
            field.attributes[kAXChildrenAttribute] = [] as NSArray
            button.attributes[kAXTitleAttribute] = "发送" as NSString
            field.text = "第一条"
            placeCursor(3)
            let q = DictationQueue { clip in clip.samples[0] == 1 ? "第二条" : "再补一句" }
            let initial = keyEvents.count
            let first = uptime()
            precondition(q.armDailyWhite(at:first))
            _ = try await q.submitTap(startedAt:first)
            precondition(keyEvents.count == initial + 2 && field.text.isEmpty)
            // The reply starts, the active text area remains editable.
            button.attributes[kAXTitleAttribute] = (web ? "停止生成" : "Stop task") as NSString
            if web {
                field.attributes[kAXDescriptionAttribute] = "其他标签" as NSString
                field.attributes[kAXChildrenAttribute] = [marker] as NSArray
                field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:1)
                field.text = "\n"
                suggestion = field.text
            }
            placeCursor(0)
            @MainActor func next(_ n:Int16) async throws {
                let editor = try q.queuedEditor(for:1900) ?? ChatDelivery(expected:1900,allowDraft:true,atCaret:true)
                precondition(q.enqueue(PreviewClip(rate:16000,samples:[n]),for:editor,sendCodex:false,sendSky:false,draftOnly:true))
                for _ in 0..<300 where q.count > 0 { try await Task.sleep(nanoseconds:10_000_000) }
                precondition(q.count == 0)
            }
            do { try await next(1) } catch {
                print("FAIL \(name) cannot start next dictation while answering: \(error)")
                exit(1)
            }
            precondition(field.text == "第二条" && presses == 0 && keyEvents.count == initial + 2)
            guard case .waiting = q.reminder() else { fatalError("missing busy status") }
            print("PASS \(name) next dictation fills after first message was submitted, while response is active")
            field.attributes[kAXChildrenAttribute] = [] as NSArray
            let early = uptime()
            precondition(!q.armDailyWhite(at:early) && q.tapIssue == .generating)
            button.attributes[kAXTitleAttribute] = "发送" as NSString
            do { _ = try await q.submitTap(startedAt:early); fatalError("early white must not replay on release") } catch {}
            precondition(keyEvents.count == initial+2 && presses == 0)
            print("PASS \(name) white pressed while busy cannot submit even when ready before release")
            button.attributes[kAXTitleAttribute] = "停止生成" as NSString
            let black = uptime()
            precondition(!q.armTap(at:black,key:.black) && q.tapIssue == .generating)
            try await next(2)
            precondition(field.text == "第二条 再补一句" && q.remainingUndoCount == 2)
            precondition(keyEvents.count == initial+2 && presses == 0)
            print("PASS \(name) black hold appends another segment without interrupting the active reply")
            button.attributes[kAXTitleAttribute] = "发送" as NSString
            guard case .ready = q.reminder() else { fatalError("missing ready status") }
            precondition(keyEvents.count == initial+2 && presses == 0)
            let fresh = uptime()
            precondition(q.armDailyWhite(at:fresh))
            _ = try await q.submitTap(startedAt:fresh)
            precondition(keyEvents.count == initial+4 && presses == 0 && field.text.isEmpty)
            print("PASS \(name) only a new white tap after readiness sends one simulated Return")
        }
    }
    @MainActor static func checkBottom() async {
        func verify(_ ok:Bool,_ label:String) {
            guard ok else {print("FAIL bottom "+label);exit(1)}
            print("PASS bottom "+label)
        }
        let ws=NSWorkspace.shared
        let app=ws.frontmostApplication!
        for id in ChatTarget.browsers + ["com.example.Document", ChatTarget.codexBundle] {
            ws.bundleIdentifier=id
            SimulatedWindow.closeFixture()
            let held=RemoteQuitApplication()!
            let count=app.requests
            SimulatedWindow.closeFixture()
            verify(held.requestQuit() && app.requests==count+1 && SimulatedWindow.closedWindows==0,
                   "one app quit spans all windows in "+id)
            let other=NSRunningApplication()
            other.bundleIdentifier=id
            ws.frontmostApplication=other
            verify(!held.requestQuit() && other.requests==0 && app.requests==count+1,
                   "same bundle and reused PID cannot replace the captured instance in "+id)
            ws.frontmostApplication=app
        }
        let current=RemoteQuitApplication()!
        let target=AXRead.node(application,kAXFocusedWindowAttribute)!
        let count=app.requests
        userDragging=true
        verify(!current.requestQuit(),"drag blocks quit")
        userDragging=false
        app.isActive=false
        verify(!current.requestQuit(),"inactive target never quits")
        app.isActive=true
        app.isTerminated=true
        verify(!current.requestQuit(),"terminated target never retried")
        app.isTerminated=false
        app.activationPolicy = .accessory
        verify(RemoteQuitApplication()==nil,"background agents protected")
        app.activationPolicy = .regular
        ws.bundleIdentifier="com.apple.finder"
        verify(RemoteQuitApplication()==nil,"Finder protected")
        ws.bundleIdentifier=ChatTarget.codexBundle
        target.attributes[kAXModalAttribute]=true as NSNumber
        verify(!current.requestQuit(),"no modal dismissal")
        target.attributes[kAXModalAttribute]=nil
        target.attributes[kAXSubroleAttribute]=kAXDialogSubrole as NSString
        verify(RemoteQuitApplication()==nil,"dialog blocks a new hold")
        target.attributes[kAXSubroleAttribute]=kAXStandardWindowSubrole as NSString
        target.attributes[kAXChildrenAttribute]=[AXUIElement(kAXSheetRole)] as NSArray
        verify(!current.requestQuit() && app.requests==count,"save sheet blocks release")
        target.attributes[kAXChildrenAttribute]=[] as NSArray
        target.attributes[kAXCloseButtonAttribute]=nil
        app.acceptsQuit=false
        verify(!current.requestQuit() && app.requests==count+1 && SimulatedWindow.closedWindows==0,
               "declined quit leaves window open without retry or shortcut")
        app.acceptsQuit=true
        application.attributes[kAXFocusedWindowAttribute]=nil
        verify(RemoteQuitApplication()?.requestQuit()==true && app.requests==count+2,
               "regular app can quit even after closing its last window")
        SimulatedWindow.closeFixture(false)
        let name="Chromecast Remote"
        func make(_ role:String,_ value:String)->AXUIElement {
            let e=AXUIElement(role)
            e.attributes[role==kAXButtonRole ? kAXTitleAttribute : kAXValueAttribute]=value as NSString
            e.attributes[kAXEnabledAttribute]=true as NSNumber
            return e
        }
        let offline=make(kAXButtonRole,"显示细节"),online=make(kAXButtonRole,"显示细节")
        let state=make(kAXStaticTextRole,"未连接")
        let group=AXUIElement("AXGroup",[make(kAXStaticTextRole,name),state,offline,make(kAXStaticTextRole,name),
                                       make(kAXStaticTextRole,"已连接 · 78%"),online])
        let settings=AXUIElement(kAXWindowRole,[AXUIElement("AXScrollArea",[group])])
        settings.attributes[kAXTitleAttribute]="蓝牙" as NSString
        func detail()->AXUIElement? {RemoteBluetoothPanel.details(in:settings,name:name)}
        verify(detail()===online,"offline same-name entry never selected")
        state.text="已连接"
        verify(detail()==nil,"two connected same-name entries block automation")
        state.text="未连接"
        online.attributes[kAXTitleAttribute]="断开" as NSString
        verify(detail()==nil,"cannot use Disconnect as Info")
        online.attributes[kAXTitleAttribute]="显示细节" as NSString
        let forget=make(kAXButtonRole,"忽略此设备…")
        let device=make(kAXTextFieldRole,name)
        let disconnect=make(kAXButtonRole,"")
        disconnect.attributes[kAXDescriptionAttribute]="断开连接" as NSString
        let sheet=AXUIElement(kAXSheetRole,[AXUIElement("AXGroup",[AXUIElement("AXScrollArea",[AXUIElement("AXGroup",[device])]),
                                 forget,disconnect,make(kAXButtonRole,"完成")])])
        func prompt()->AXUIElement? {RemoteBluetoothPanel.forgetPrompt(in:sheet,name:name)}
        verify(prompt()===forget,"device sheet with exact name and connected status")
        disconnect.attributes[kAXDescriptionAttribute]="连接" as NSString
        verify(prompt()==nil,"disconnected sheet never opens the prompt")
        disconnect.attributes[kAXDescriptionAttribute]="断开" as NSString
        device.text="Other"
        verify(prompt()==nil,"different device sheet protected")
        device.text=name
        forget.attributes[kAXTitleAttribute]="忽略此设备" as NSString
        verify(prompt()==nil,"never press a final confirmation")
        forget.attributes[kAXTitleAttribute]="忽略此设备…" as NSString
        ws.bundleIdentifier=RemoteBluetoothPanel.settingsID
        application.attributes[kAXFocusedWindowAttribute]=settings
        var calls=[String]()
        controlPress={ e in
            if e===online {
                application.attributes[kAXFocusedWindowAttribute]=sheet
                calls.append("info")
            } else if e===forget {
                calls.append("ask")
                application.attributes[kAXFocusedWindowAttribute]=AXUIElement(kAXSheetRole,[make(kAXButtonRole,"忽略")])
            } else {preconditionFailure("unexpected UI operation")}
            return .success
        }
        let ok=await RemoteBluetoothPanel.request(name:name,valid:{true},arm:{calls.append("arm");return true})
        verify(ok && calls==["info","arm","ask"],"stops at system confirmation without forgetting")
        application.attributes[kAXFocusedWindowAttribute]=settings
        let blocked=await RemoteBluetoothPanel.request(name:name,valid:{false},arm:{false})
        verify(!blocked && calls.count==3,"busy or lost remote cancels before first action")
        let cancelled=await RemoteBluetoothPanel.request(name:name,valid:{true},arm:{false})
        verify(!cancelled && calls==["info","arm","ask","info"],"lost connection after details stops before Forget")
        verify(presses==0 && keyEvents.isEmpty && deletes==0 && ringMoves.isEmpty,"no chat, keyboard, or wheel side effects")
    }
    @MainActor static func checkSlideShow() {
        checkingSlides=true
        let ws=NSWorkspace.shared
        func capture()->SlideShowWindow? { SlideShowWindow(pid:1900,bundle:ws.bundleIdentifier!) }
        func verify(_ success:Bool,_ label:String) {
            guard success else { print("FAIL PPT " + label);exit(1) }
            print("PASS PPT " + label)
        }
        func title(_ s:String) { win.attributes[kAXTitleAttribute]=s as NSString }
        func web(_ s:String) { page.attributes[kAXURLAttribute]=NSURL(string:s) }
        func bounds(_ element:AXUIElement,_ y:Int) {
            var pt=CGPoint(x:0,y:y),sz=CGSize(width:1680,height:1024-y)
            element.attributes[kAXPositionAttribute]=AXValueCreate(.cgPoint,&pt)
            element.attributes[kAXSizeAttribute]=AXValueCreate(.cgSize,&sz)
        }
        ws.bundleIdentifier="com.microsoft.Powerpoint"
        let area=AXUIElement("AXLayoutArea")
        win.attributes[kAXChildrenAttribute]=[area] as NSArray
        win.attributes[kAXSubroleAttribute]="AXUnknown" as NSString
        win.attributes["AXFullScreen"]=false as NSNumber
        application.attributes[kAXFocusedWindowAttribute]=win
        application.attributes[kAXFocusedUIElementAttribute]=area
        title("PowerPoint 幻灯片放映 - [测试]")
        let show=capture()!
        verify(show.send(.previous) && show.send(.next) && show.send(.exit) &&
               slideEvents == [123,-123,124,-124,53,-53],"full-screen native uses one targeted key pair per press")
        title("PowerPoint Slide Show - [Test]")
        verify(capture() != nil,"English slide show")
        verify(SlideShowWindow.powerPointPlayPoint(in:win)==nil,"play-button positioning ignores an active slideshow")
        win.attributes[kAXSubroleAttribute]=kAXStandardWindowSubrole as NSString
        title("Test deck")
        bounds(win,0)
        let play = AXUIElement(kAXRadioButtonRole)
        play.attributes[kAXTitleAttribute]="幻灯片放映" as NSString
        var position = CGPoint(x:1430,y:980), size = CGSize(width:28,height:24)
        play.attributes[kAXPositionAttribute]=AXValueCreate(.cgPoint,&position)
        play.attributes[kAXSizeAttribute]=AXValueCreate(.cgSize,&size)
        let bar = AXUIElement("AXGroup",[play])
        bar.attributes[kAXDescriptionAttribute]="状态栏" as NSString
        bar.attributes[kAXParentAttribute]=win
        win.attributes[kAXChildrenAttribute]=[bar] as NSArray
        hitRing={ _ in play }
        verify(SlideShowWindow.powerPointPlayPoint(in:win)==CGPoint(x:1444,y:992),
               "editor resolves exact bottom status-bar playback control")
        verify(SlideShowWindow.powerPointPlayButton(pid:ws.processIdentifier,at:CGPoint(x:1444,y:992)) === play &&
               SlideShowWindow.powerPointPlayButton(pid:ws.processIdentifier,at:CGPoint(x:900,y:900)) == nil,
               "white-key routing identifies the play button only under the pointer")
        verify(SlideShowWindow.pointToPowerPointPlay(pid:ws.processIdentifier) &&
               pointerMoves == [CGPoint(x:1444,y:992)] && focusClicks.isEmpty,
               "editor positioning sends a plain mouse move without a click")
        hitRing={ _ in win }
        verify(SlideShowWindow.powerPointPlayPoint(in:win)==nil &&
               SlideShowWindow.powerPointPlayButton(pid:ws.processIdentifier,at:CGPoint(x:1444,y:992)) == nil,
               "an overlapping surface prevents pointer repositioning and play-button routing")
        hitRing=nil
        title("PowerPoint Slide Show - [Test]")
        win.attributes[kAXChildrenAttribute]=[AXUIElement("AXTabGroup"),area] as NSArray
        verify(!show.send(.exit),"ribbon editor with a misleading title is rejected")
        let end=AXUIElement(kAXButtonRole)
        end.attributes[kAXTitleAttribute]="结束放映" as NSString
        win.attributes[kAXChildrenAttribute]=[end,AXUIElement("AXSplitGroup")] as NSArray
        title("PowerPoint 演示者视图 - [测试]")
        verify(capture() != nil,"presenter view with end-show button")
        application.attributes[kAXFocusedUIElementAttribute]=field
        verify(capture()==nil,"typing in presenter notes keeps normal text editing")
        application.attributes[kAXFocusedUIElementAttribute]=page
        win.attributes[kAXChildrenAttribute]=[page] as NSArray
        win.attributes[kAXSubroleAttribute]="AXStandardWindow" as NSString
        page.attributes[kAXParentAttribute]=win
        page.attributes[kAXTitleAttribute]="Sales.pptx - PowerPoint" as NSString
        title("Browser")
        // Codex presents the slide viewer in an app document. Keyboard focus is
        // on the root group, not on the full-window slide button underneath.
        ws.bundleIdentifier=ChatTarget.codexBundle
        web("app://codex/test.html")
        page.attributes[kAXTitleAttribute]="" as NSString
        win.attributes["AXFullScreen"]=true as NSNumber
        bounds(win,0);bounds(page,0)
        application.attributes[kAXFocusedUIElementAttribute]=group
        func slideButton()->AXUIElement {
            let surface=AXUIElement("AXButton")
            surface.attributes[kAXParentAttribute]=page
            surface.attributes["AXDOMClassList"]=["slide-interaction-surface"] as NSArray
            bounds(surface,0)
            return surface
        }
        let surface=slideButton()
        hitRing={ _ in surface }
        let codex=capture()
        verify(codex?.send(.next)==true && codex?.send(.previous)==true && codex?.send(.exit)==true &&
               slideEvents.suffix(6)==[124,-124,123,-123,53,-53],"Codex full-screen slide with root group focus receives Right, Left and Escape")
        application.attributes[kAXFocusedUIElementAttribute]=field
        verify(capture()==nil && codex?.send(.exit)==false,"Codex text focus cancels a held Back")
        application.attributes[kAXFocusedUIElementAttribute]=group
        group.attributes[kAXSubroleAttribute]="AXApplicationDialog" as NSString
        bounds(group,0)
        verify(capture()==nil,"unrelated dialog covering a slide cannot take over presentation keys")
        surface.attributes[kAXParentAttribute]=group
        let layer=capture()
        verify(layer?.send(.previous)==true && layer?.send(.next)==true && layer?.send(.exit)==true,
               "Codex full-screen dialog containing the slide is the player")
        bounds(group,360)
        verify(capture()==nil && layer?.send(.exit)==false,"a small dialog never inherits a full-screen slide")
        bounds(group,0)
        group.attributes["AXEditable"]=true as NSNumber
        verify(capture()==nil,"editable dialog blocks slide navigation")
        group.attributes["AXEditable"]=nil
        group.attributes[kAXSubroleAttribute]=nil
        group.attributes[kAXSelectedTextRangeAttribute]=NSValue(range:NSRange(location:0,length:0))
        group.attributes[kAXValueAttribute]="" as NSString
        verify(capture()?.send(.next)==true,"a full-screen slide group can expose a text range without being an editor")
        surface.attributes[kAXParentAttribute]=page
        verify(capture()==nil,"a sibling text range is not the slide container")
        group.attributes[kAXSelectedTextRangeAttribute]=nil
        group.attributes[kAXValueAttribute]=nil
        group.attributes["AXDOMClassList"]=["ProseMirror"] as NSArray
        verify(capture()==nil,"Codex editable group stays an editor")
        group.attributes["AXDOMClassList"]=nil
        surface.attributes["AXDOMClassList"]=["slider-control","canvas"] as NSArray
        verify(capture()==nil && codex?.send(.exit)==false,"full-screen chat or canvas is not a slide")
        surface.attributes["AXDOMClassList"]=["slide-interaction-surface"] as NSArray
        bounds(surface,350)
        verify(capture()==nil,"embedded Codex thumbnail cannot route keys")
        bounds(surface,0)
        win.attributes["AXFullScreen"]=false as NSNumber
        verify(capture()==nil,"ordinary Codex window does not enable slide keys")
        win.attributes["AXFullScreen"]=true as NSNumber
        web("https://untrusted.invalid/slides")
        verify(capture()==nil,"unrelated web content inside Codex cannot claim slide keys")
        web("app://codex/test.html")
        surface.attributes[kAXParentAttribute]=AXUIElement("AXWebArea")
        verify(capture()==nil,"slide hit must be in focused Codex document")
        let other=slideButton()
        hitRing={ _ in other }
        verify(capture() != nil && codex?.send(.exit)==false,"new slide viewer at same URL cancels pending Escape")
        hitRing={ _ in nil }
        verify(capture()==nil,"missing slide control does not send keys")
        hitRing=nil
        page.attributes[kAXTitleAttribute]="Sales.pptx - PowerPoint" as NSString
        application.attributes[kAXFocusedUIElementAttribute]=page
        let office="https://tenant.sharepoint.com/:p:/r/sites/demo/_layouts/15/Doc.aspx?file=Sales.pptx"
        web(office+"&action=edit")
        ws.bundleIdentifier="com.google.Chrome"
        bounds(win,0);bounds(page,90)
        win.attributes["AXFullScreen"]=true as NSNumber
        verify(capture()==nil,"normal browser editor with address bar stays a scroll target")
        bounds(page,7)
        verify(capture()?.send(.previous)==true,"PowerPoint full screen tolerates a narrow top inset")
        bounds(page,0)
        let embedded=AXUIElement("AXWebArea")
        embedded.attributes[kAXParentAttribute]=page
        embedded.attributes[kAXURLAttribute]=NSURL(string:"https://ppt-host.officeapps.live.com/p/frame.aspx")
        bounds(embedded,0)
        application.attributes[kAXFocusedUIElementAttribute]=embedded
        let nested=capture()
        verify(nested?.send(.next)==true && nested?.send(.previous)==true && nested?.send(.exit)==true,
               "focused Office frame inherits PowerPoint identity from the surrounding SharePoint deck")
        web(office+"&action=edit&fileId=changed")
        verify(nested?.send(.exit)==false,"outer page change invalidates a held web Back")
        web("https://untrusted.invalid/test")
        verify(capture()==nil,"untrusted wrapper does not supply presentation identity")
        web(office+"&action=edit")
        embedded.attributes[kAXURLAttribute]=NSURL(string:"https://untrusted.invalid/frame")
        verify(capture()==nil,"third-party embedded frame never borrows the parent identity")
        application.attributes[kAXFocusedUIElementAttribute]=page
        bounds(page,0)
        verify(capture()?.send(.next)==true,"full viewport in browser presentation mode advances")
        let current=capture()!
        web(office+"&action=edit&tab=changed")
        verify(!current.send(.exit),"Escape cannot follow the user to a different page")
        web("https://tenant.sharepoint.com.invalid/:p:/r/?action=embedview")
        verify(capture()==nil,"lookalike domain and presentation title cannot claim slide commands")
        web("https://chatgpt.com/c/demo")
        verify(capture()==nil,"full-screen chat never becomes a presentation")
        win.attributes["AXFullScreen"]=false as NSNumber
        web(office+"&action=embedview")
        for browser in ChatTarget.browsers {
            ws.bundleIdentifier=browser
            verify(capture()?.send(.previous)==true,"Microsoft embedded player in "+browser)
        }
        web("https://powerpoint.cloud.microsoft/presentation/123")
        application.attributes[kAXFocusedUIElementAttribute]=group
        group.attributes["AXDOMClassList"]=["SlideShowContainer"] as NSArray
        let webPlayer=capture()!
        verify(webPlayer.send(.exit),"focused slide player supports Escape without a URL change")
        group.attributes["AXDOMClassList"]=nil
        verify(!webPlayer.send(.exit),"back release after leaving player cannot target the editor")
        web(office+"&action=embedview")
        application.attributes[kAXFocusedUIElementAttribute]=field
        verify(capture()==nil,"comment or address field blocks slide keys")
        application.attributes[kAXFocusedUIElementAttribute]=group
        userDragging=true
        verify(capture()?.send(.next)==false,"dragging cannot advance a slide")
        userDragging=false
        win.attributes[kAXModalAttribute]=true as NSNumber
        verify(capture()==nil,"modal window blocks presentation controls")
        win.attributes[kAXModalAttribute]=nil
        let prior=capture()!
        application.attributes[kAXFocusedWindowAttribute]=AXUIElement("AXWindow")
        verify(!prior.send(.exit) && keyEvents.isEmpty && ringMoves.isEmpty && deletes==0 && presses==0,
               "no stale-window Escape, chat key, delete, click or wheel fallback")
    }
    @MainActor static func main() async throws {
        if CommandLine.arguments.contains("--messenger") { try await checkMessenger();return }
        if CommandLine.arguments.contains("--bottom") { await checkBottom();return }
        if CommandLine.arguments.contains("--slideshow") { checkSlideShow();return }
        if CommandLine.arguments.contains("--chrome-draft") { try await checkChromeDraft(); return }
        if CommandLine.arguments.contains("--busy-draft") { try await checkBusyDraft(); return }
        if CommandLine.arguments.contains("--gpt-tab") { try await checkGPTTab(); return }
        if CommandLine.arguments.contains("--editing") {
            simulateInsertion = true
            application.attributes[kAXFocusedWindowAttribute] = win
            application.attributes[kAXFocusedUIElementAttribute] = field
            application.attributes[kAXWindowsAttribute] = [win] as NSArray
            field.attributes["AXDOMIdentifier"] = "prompt-textarea" as NSString
            field.attributes["AXDOMClassList"] = ["ProseMirror"] as NSArray
            button.attributes[kAXTitleAttribute] = "发送" as NSString
            button.attributes[kAXEnabledAttribute] = NSNumber(value:true)
            for target:ChatTarget in [.chatGPT,.doubao,.codex,.skydive] {
                switch target {
                case .weChat,.weCom: preconditionFailure("Native messengers use the dedicated conversation fixture")
                case .chatGPT:
                    page.attributes[kAXURLAttribute] = NSURL(string:"https://chatgpt.com/c/demo")!
                    field.attributes[kAXDescriptionAttribute] = "询问 ChatGPT" as NSString
                case .doubao:
                    page.attributes[kAXURLAttribute] = NSURL(string:"https://www.doubao.com/chat/test")!
                    field.attributes[kAXDescriptionAttribute] = "发消息" as NSString
                    field.attributes["AXDOMClassList"] = ["tiptap","ProseMirror"] as NSArray
                case .codex:
                    NSWorkspace.shared.bundleIdentifier = ChatTarget.codexBundle
                    page.attributes[kAXURLAttribute] = NSURL(string:"app://-/index.html#/thread/demo")!
                    field.attributes[kAXDescriptionAttribute] = "描述任务" as NSString
                case .skydive:
                    NSWorkspace.shared.bundleIdentifier = ChatTarget.skyBundle
                    win.attributes[kAXTitleAttribute] = "Skydive Launcher" as NSString
                    win.attributes[kAXSubroleAttribute] = "AXSystemDialog" as NSString
                    field.attributes[kAXDescriptionAttribute] = "Instructions" as NSString
                    field.attributes[kAXPlaceholderValueAttribute] = "Control computer" as NSString
                    button.attributes[kAXTitleAttribute] = "Speak to Skydive" as NSString
                    group.attributes[kAXParentAttribute] = win
                    win.attributes[kAXChildrenAttribute] = [group] as NSArray
                }
                let original = "甲👩‍💻乙\n丙"
                let endEmoji = "甲👩‍💻".utf16.count
                field.text = original
                placeCursor(1)
                @MainActor func snapshot() -> ChatDelivery {
                    guard let s = ChatDelivery.focusedText(1900,skyPID:target == .skydive ? 1900:nil), s.target == target else {
                        fatalError("missing focused \(target)")
                    }
                    return s
                }
                let s = snapshot()
                precondition(s.moveCaret(.right) && simulatedCursor.location == endEmoji)
                precondition(s.moveCaret(.left) && simulatedCursor.location == 1)
                print("PASS \(target) ring moves over a full joined emoji")
                delayRange = true
                guard snapshot().moveCaret(.right), snapshot().moveCaret(.right),
                      snapshot().moveCaret(.left), snapshot().moveCaret(.left),
                      simulatedCursor.location == 1 && field.text == original else {
                    print("FAIL \(target) rapid ring taps lose a step when the AX caret updates one read late")
                    exit(1)
                }
                delayRange = false
                print("PASS \(target) rapid taps reverse direction with delayed AX caret updates")
                let q = DictationQueue { clip in clip.samples[0] == 1 ? "第一段" : "第二段" }
                @MainActor func dictate(_ id:Int16) async throws {
                    let ed = snapshot()
                    precondition(q.enqueue(PreviewClip(rate:16000,samples:[id]),for:ed,sendCodex:false,sendSky:false,draftOnly:true))
                    for _ in 0..<300 where q.count > 0 { try await Task.sleep(nanoseconds:10_000_000) }
                    precondition(q.count == 0)
                }
                try await dictate(1)
                precondition(field.text == "甲第一段👩‍💻乙\n丙")
                placeCursor(0)
                try await dictate(2)
                precondition(field.text == "第二段甲第一段👩‍💻乙\n丙")
                print("PASS \(target) re-read the clicked caret between two insertions, including position zero")
                placeCursor(2)
                try await q.undoLast(at:uptime())
                precondition(field.text == "甲第一段👩‍💻乙\n丙" && simulatedCursor.location == 0)
                try await q.undoLast(at:uptime())
                precondition(field.text == original && simulatedCursor.location == 1 && !q.canUndo(at:uptime()))
                print("PASS \(target) undo in reverse order preserves both sides")
                placeCursor(endEmoji)
                try await snapshot().eraseCharacter()
                precondition(field.text == "甲乙\n丙" && simulatedCursor.location == 1)
                placeCursor(3)
                try await snapshot().eraseCharacter()
                precondition(field.text == "甲乙丙" && simulatedCursor.location == 2)
                print("PASS \(target) manual Back removes exactly one emoji or newline")
                let count = deletes
                let stale = snapshot()
                placeCursor(1)
                do { try await stale.eraseCharacter(); fatalError() } catch UndoIssue.changed {}
                do { _ = try await stale.deliver("不得写入",draftOnly:true); fatalError() } catch DictationError.caret {}
                placeCursor(0,length:1)
                let selected = snapshot()
                precondition(!selected.moveCaret(.right))
                do { try await selected.eraseCharacter(); fatalError() } catch UndoIssue.selection {}
                do { _ = try await selected.deliver("不得覆盖",draftOnly:true); fatalError() } catch DictationError.caret {}
                placeCursor(0)
                do { try await snapshot().eraseCharacter(); fatalError() } catch UndoIssue.start {}
                precondition(deletes == count && field.text == "甲乙丙" && presses == 0 && keyEvents.isEmpty)
                print("PASS \(target) caret change, selection and start guard against unintended edits, no send")
                placeCursor(1)
                let moved = snapshot()
                application.attributes[kAXFocusedUIElementAttribute] = button
                precondition(!moved.moveCaret(.right))
                do { try await moved.eraseCharacter(); fatalError() } catch UndoIssue.changed {}
                precondition(ChatDelivery.focusedText(1900,skyPID:target == .skydive ? 1900:nil) == nil)
                application.attributes[kAXFocusedUIElementAttribute] = field
                precondition(deletes == count && field.text == "甲乙丙")
                print("PASS \(target) change of focus cancels the pending edit")
                if target == .chatGPT {
                    let queued = snapshot()
                    for n:Int16 in [1,2] {
                        precondition(q.enqueue(PreviewClip(rate:16000,samples:[n]),for:queued,sendCodex:false,sendSky:false,draftOnly:true))
                    }
                    for _ in 0..<300 where q.count > 0 { try await Task.sleep(nanoseconds:10_000_000) }
                    precondition(field.text == "甲第一段第二段乙丙")
                    try await q.undoLast(at:uptime())
                    try await q.undoLast(at:uptime())
                    precondition(field.text == "甲乙丙" && simulatedCursor.location == 1)
                    print("PASS queued voice segments share an insertion point and undo separately")
                    field.text = ""
                    placeCursor(0)
                    let empty = try ChatDelivery(expected:1900,allowDraft:true,atCaret:true)
                    precondition(q.enqueue(PreviewClip(rate:16000,samples:[1]),for:empty,sendCodex:false,sendSky:false,draftOnly:true))
                    for _ in 0..<300 where q.count > 0 { try await Task.sleep(nanoseconds:10_000_000) }
                    precondition(field.text == "第一段")
                    placeCursor(1)
                    promptParagraph.attributes[kAXParentAttribute] = field
                    application.attributes[kAXFocusedUIElementAttribute] = promptParagraph
                    precondition(!q.armTap(at:uptime(),key:.black))
                    guard q.canUndo(at:uptime()) else {
                        print("FAIL clicking a pure voice paragraph before another hold loses its undo")
                        exit(1)
                    }
                    try await dictate(2)
                    precondition(field.text == "第第二段一段")
                    try await q.undoLast(at:uptime())
                    try await q.undoLast(at:uptime())
                    precondition(field.text.isEmpty && keyEvents.isEmpty && presses == 0)
                    print("PASS clicking in a pure voice paragraph preserves both undo steps during black key preflight")
                    application.attributes[kAXFocusedUIElementAttribute] = field
                    field.text = "甲乙丙"
                    placeCursor(1)
                    let pageEdit = snapshot()
                    page.attributes[kAXURLAttribute] = NSURL(string:"https://chatgpt.com/c/different")!
                    precondition(!pageEdit.moveCaret(.left))
                    do { try await pageEdit.eraseCharacter(); fatalError() } catch UndoIssue.changed {}
                    precondition(field.text == "甲乙丙")
                    print("PASS changed ChatGPT thread rejects editing even with identical contents")
                }
            }
            return
        }
        if CommandLine.arguments.contains("--followup") {
            application.attributes[kAXFocusedWindowAttribute] = win
            application.attributes[kAXFocusedUIElementAttribute] = field
            application.attributes[kAXWindowsAttribute] = [win] as NSArray
            page.attributes[kAXURLAttribute] = NSURL(string:"https://chatgpt.com/")!
            field.attributes["AXDOMIdentifier"] = "prompt-textarea" as NSString
            field.attributes["AXDOMClassList"] = ["ProseMirror"] as NSArray
            field.attributes[kAXDescriptionAttribute] = "输入" as NSString
            field.text = "保留，"
            placeCursor(field.text.utf16.count)
            let queue = DictationQueue { clip in clip.samples[0] == 1 ? "第一段" : "第二段" }
            let editor = try ChatDelivery(expected:1900,allowDraft:true)
            for n:Int16 in [1,2] {
                precondition(queue.enqueue(PreviewClip(rate:16000,samples:[n]),for:editor,sendCodex:false,sendSky:false,draftOnly:true))
            }
            for _ in 0..<300 where queue.count > 0 { try await Task.sleep(nanoseconds:10_000_000) }
            precondition(field.text == "保留，第一段 第二段")
            promptParagraph.attributes[kAXParentAttribute] = group
            application.attributes[kAXFocusedUIElementAttribute] = promptParagraph
            precondition(queue.undoIssue(at:uptime()) == .focus)
            promptParagraph.attributes[kAXParentAttribute] = field
            precondition(queue.canUndo(at:uptime()) && !queue.armDailyWhite(at:uptime()))
            print("PASS ChatGPT paragraph in the same composer keeps undo only, outside text is rejected")
            page.attributes[kAXURLAttribute] = NSURL(string:"https://chatgpt.com/c/unrelated")!
            precondition(queue.undoIssue(at:uptime()) == .focus)
            page.attributes[kAXURLAttribute] = NSURL(string:"https://chatgpt.com/")!
            placeCursor(1,length:1)
            precondition(queue.undoIssue(at:uptime()) == .selection)
            placeCursor(field.text.utf16.count)
            precondition(queue.undoIssue(at:uptime()+61) == .expired)
            print("PASS ChatGPT undo distinguishes a changed page, selection and expiry")
            placeCursor(1)
            guard queue.canUndo(at:uptime()) else {
                print("FAIL ChatGPT plain mouse click inside the original composer blocks voice undo")
                exit(1)
            }
            queue.frontChanged(to:1900)
            precondition(queue.canUndo(at:uptime()))
            application.attributes[kAXFocusedUIElementAttribute] = field
            // An interior caret in the verified composer accepts an explicit
            // White tap. Mixed text is still ineligible for Black or a prompt.
            precondition(!queue.canPromptForTap && !queue.armTap(at:uptime(),key:.black))
            precondition(queue.armDailyWhite(at:uptime()))
            queue.disarmTap()
            precondition(presses == 0 && keyEvents.isEmpty && simulatedCursor.location == 1)
            placeCursor(0,length:1)
            precondition(!queue.armDailyWhite(at:uptime()) && queue.tapIssue == .manualSelection)
            precondition(queue.undoIssue(at:uptime()) == .selection)
            do { try await queue.undoLast(at:uptime());fatalError() } catch UndoIssue.selection {}
            precondition(deletes == 0 && field.text == "保留，第一段 第二段")
            placeCursor(field.text.utf16.count+1)
            precondition(!queue.canUndo(at:uptime()))
            placeCursor(1)
            field.attributes[kAXSelectedTextAttribute] = "保" as NSString
            precondition(!queue.canUndo(at:uptime()))
            field.attributes[kAXSelectedTextAttribute] = nil
            print("PASS ChatGPT clicked composer rejects selection, inconsistent selected text and invalid caret")
            field.attributes["AXDOMIdentifier"] = nil
            field.attributes["AXDOMClassList"] = nil
            delayRange = true
            try await queue.undoLast(at:uptime())
            delayRange = false
            precondition(field.text == "保留，第一段" && deletes == 1)
            print("PASS click inside manual prefix and asynchronous browser selection delete only the last voice segment")
            placeCursor(4)
            application.attributes[kAXFocusedUIElementAttribute] = promptParagraph
            try await queue.undoLast(at:uptime())
            precondition(field.text == "保留，" && deletes == 2 && presses == 0 && keyEvents.isEmpty)
            precondition(queue.undoIssue(at:uptime()) == .noneAvailable)
            print("PASS ChatGPT paragraph focus permits two verified undos preserving typed prefix and no send")
            application.attributes[kAXFocusedUIElementAttribute] = field
            let again = try ChatDelivery(expected:1900,allowDraft:true)
            precondition(queue.enqueue(PreviewClip(rate:16000,samples:[1]),for:again,sendCodex:false,sendSky:false,draftOnly:true))
            for _ in 0..<300 where queue.count > 0 { try await Task.sleep(nanoseconds:10_000_000) }
            staleSelectionReads = 8
            let down = uptime()
            precondition(queue.canUndo(at:down))
            try await queue.undoLast(at:down)
            precondition(field.text == "保留，" && deletes == 3 && keyEvents.isEmpty)
            print("PASS quick ChatGPT Back waits for the exact suffix even if the web caret lags")
            queue.cancel()
            win.attributes[kAXTitleAttribute] = "Skydive Launcher" as NSString
            win.attributes[kAXSubroleAttribute] = "AXSystemDialog" as NSString
            let stop = AXUIElement("AXButton")
            stop.attributes[kAXTitleAttribute] = "Stop task" as NSString
            stop.attributes[kAXEnabledAttribute] = NSNumber(value:true)
            let bar = AXUIElement("AXToolbar",[field,button,stop])
            bar.attributes[kAXParentAttribute] = win
            win.attributes[kAXChildrenAttribute] = [bar] as NSArray
            button.attributes[kAXTitleAttribute] = "Speak to Skydive" as NSString
            button.attributes[kAXEnabledAttribute] = NSNumber(value:true)
            field.attributes[kAXDescriptionAttribute] = "Control computer" as NSString
            field.text = ""
            placeCursor(0)
            let sky = try ChatDelivery.SkyPanel(pid:1900)
            field.attributes[kAXDescriptionAttribute] = "Talk or type" as NSString
            precondition(sky.requestMic(held:{ true }) == .opened && presses == 1)
            print("PASS Skydive Talk or type next to Stop uses the unique voice control")
            field.attributes[kAXPlaceholderValueAttribute] = "Talk or type" as NSString
            field.text = "Talk or type"
            precondition(sky.requestMic(held:{ true }) == .draft && presses == 1)
            field.attributes[kAXNumberOfCharactersAttribute] = NSNumber(value:0)
            precondition(sky.requestMic(held:{ true }) == .opened && presses == 2)
            field.text = "保留指令"
            precondition(sky.requestMic(held:{ true }) == .draft && presses == 2 && field.text == "保留指令")
            print("PASS Skydive requires positive proof before treating a nonempty placeholder as empty")
            field.text = ""
            var checks = 0
            precondition(sky.requestMic(held:{ checks += 1;return checks < 2 }) == .interrupted)
            button.attributes[kAXTitleAttribute] = "Stop" as NSString
            precondition(sky.requestMic(held:{ true }) == .unknownButton)
            button.attributes[kAXTitleAttribute] = "Speak to Skydive" as NSString
            stop.attributes[kAXTitleAttribute] = "Start voice input" as NSString
            precondition(sky.requestMic(held:{ true }) == .unknownButton)
            precondition(presses == 2 && keyEvents.isEmpty)
            print("PASS Skydive release, stop-only and ambiguous controls cannot trigger a click")
            stop.attributes[kAXTitleAttribute] = "Stop Skydive" as NSString
            button.attributes[kAXHelpAttribute] = "Mute microphone · ⌘D" as NSString
            field.text = "你现在能听得到吗？"
            precondition(sky.requestMic(held:{ true }) == .alreadyOn && presses == 2)
            button.attributes[kAXHelpAttribute] = "Unmute microphone · ⌘D" as NSString
            precondition(sky.requestMic(held:{ true }) == .draft && presses == 2)
            field.text = ""
            button.attributes[kAXTitleAttribute] = "Mute microphone" as NSString
            precondition(sky.requestMic(held:{ true }) == .unknownButton && presses == 2)
            button.attributes[kAXTitleAttribute] = "Microphone" as NSString
            precondition(sky.requestMic(held:{ true }) == .unmuting && presses == 3)
            precondition(keyEvents.isEmpty)
            print("PASS Mute microphone is read-only, only exact Unmute with empty composer can be pressed")
            return
        }
        if CommandLine.arguments.contains("--setup") {
            application.attributes[kAXFocusedWindowAttribute] = win
            application.attributes[kAXWindowsAttribute] = [win] as NSArray
            application.attributes[kAXFocusedUIElementAttribute] = field
            NSWorkspace.shared.bundleIdentifier = ChatTarget.codexBundle
            page.attributes[kAXURLAttribute] = NSURL(string:"app://-/index.html#/thread/demo")!
            field.attributes["AXDOMClassList"] = ["ProseMirror"] as NSArray
            field.attributes[kAXDescriptionAttribute] = "描述任务" as NSString
            button.attributes[kAXTitleAttribute] = "发送" as NSString
            button.attributes[kAXEnabledAttribute] = NSNumber(value:true)
            field.text = "刚刚手打的内容";placeCursor(field.text.utf16.count)
            let queue = DictationQueue { _ in "模拟" }
            let down = uptime()
            precondition(queue.armDailyWhite(at:down))
            try queue.checkTap(startedAt:down,key:.white)
            precondition(presses == 0 && keyEvents.isEmpty)
            print("PASS white can verify typed text without sending")
            @MainActor func rejectWhite(_ reason:String,change:()->Void) async throws {
                let t = uptime(), oldClicks = presses, oldKeys = keyEvents
                precondition(queue.armDailyWhite(at:t))
                change()
                do { _ = try await queue.submitTap(startedAt:t); fatalError("unexpected manual submission") } catch {}
                precondition(oldClicks == presses && oldKeys == keyEvents)
                print("PASS manual confirmation blocked after \(reason)")
            }
            try await rejectWhite("typing between press and release") { field.text += "！" }
            placeCursor(field.text.utf16.count)
            try await rejectWhite("focus moved") { application.attributes[kAXFocusedUIElementAttribute] = button }
            precondition(!queue.armDailyWhite(at:uptime()))
            application.attributes[kAXFocusedUIElementAttribute] = field
            try await rejectWhite("thread change") { page.attributes[kAXURLAttribute] = NSURL(string:"app://-/index.html#/thread/other")! }
            try await rejectWhite("intervening activation") { queue.frontChanged(to:1901) }
            try await rejectWhite("reply begins") { button.attributes[kAXTitleAttribute] = "停止生成" as NSString }
            precondition(!queue.armDailyWhite(at:uptime()) && queue.tapIssue == .generating)
            button.attributes[kAXTitleAttribute] = "发送" as NSString
            try await rejectWhite("selection change") { placeCursor(0,length:1) }
            field.text = "继续下一项";placeCursor(field.text.utf16.count)
            field.attributes[kAXPlaceholderValueAttribute] = field.text as NSString
            precondition(!queue.armDailyWhite(at:uptime()) && queue.tapIssue == .blank)
            field.attributes[kAXPlaceholderValueAttribute] = nil
            for value in ["", " \n", "\u{200B}", "/command"] {
                field.text = value;placeCursor(value.utf16.count)
                precondition(!queue.armDailyWhite(at:uptime()))
            }
            precondition(!queue.armTap(at:uptime(),key:.black))
            print("PASS gray hints, blank text, commands and manual black taps never confirm")
            @MainActor func sendManual(_ target:ChatTarget,_ useButton:Bool) async throws {
                let t = uptime(), clicks = presses, keys = keyEvents
                field.text = "改过的内容 👋";placeCursor(field.text.utf16.count)
                precondition(queue.armDailyWhite(at:t))
                let sent = try await queue.submitTap(startedAt:t)
                precondition(sent == target && field.text.isEmpty)
                precondition(presses == clicks+(useButton ? 1 : 0) && keyEvents == keys+(useButton ? [] : [true,false]))
                do { _ = try await queue.submitTap(startedAt:t);fatalError("replay") } catch {}
                print("PASS one physical white tap confirms one simulated \(target.rawValue) manual draft")
            }
            try await sendManual(.codex,false)
            field.text = "无法确认的内容";placeCursor(field.text.utf16.count)
            let unsure = uptime()
            retainDraft = true
            precondition(queue.armDailyWhite(at:unsure))
            do { _ = try await queue.submitTap(startedAt:unsure);fatalError() } catch DictationError.unconfirmed {}
            precondition(!queue.armDailyWhite(at:uptime()) && queue.tapIssue == .attempted)
            retainDraft = false
            print("PASS no manual replay when the first action did not clear the field")
            NSWorkspace.shared.bundleIdentifier = "com.google.Chrome"
            page.attributes[kAXURLAttribute] = NSURL(string:"https://chatgpt.com/c/example")!
            field.attributes[kAXDescriptionAttribute] = "询问 ChatGPT" as NSString
            try await sendManual(.chatGPT,false)
            page.attributes[kAXURLAttribute] = NSURL(string:"https://www.doubao.com/chat/test")!
            field.attributes[kAXDescriptionAttribute] = "发消息" as NSString
            field.attributes["AXDOMClassList"] = ["tiptap","ProseMirror"] as NSArray
            try await sendManual(.doubao,true)
            let selectedBody = "整段豆包草稿 👋"
            field.text = selectedBody
            let selectedStart = uptime(), selectedClicks = presses, selectedKeys = keyEvents
            placeCursor(0,length:selectedBody.utf16.count)
            field.attributes[kAXSelectedTextAttribute] = selectedBody as NSString
            precondition(queue.armDailyWhite(at:selectedStart))
            try queue.checkTap(startedAt:selectedStart,key:.white)
            precondition(field.text == selectedBody && presses == selectedClicks && keyEvents == selectedKeys)
            let changedSelection = uptime()
            precondition(queue.armDailyWhite(at:changedSelection))
            placeCursor(1,length:1)
            field.attributes[kAXSelectedTextAttribute] = "段" as NSString
            do { _ = try await queue.submitTap(startedAt:changedSelection); fatalError("partial selection") }
            catch TapIssue.manualSelection {}
            precondition(!queue.armDailyWhite(at:uptime()) && presses == selectedClicks && keyEvents == selectedKeys)
            placeCursor(0,length:selectedBody.utf16.count)
            field.attributes[kAXSelectedTextAttribute] = selectedBody as NSString
            let lostButton = uptime()
            precondition(queue.armDailyWhite(at:lostButton))
            button.attributes[kAXEnabledAttribute] = NSNumber(value:false)
            do { _ = try await queue.submitTap(startedAt:lostButton); fatalError("send button disabled") }
            catch DictationError.noManualSendButton {}
            precondition(presses == selectedClicks && keyEvents == selectedKeys)
            button.attributes[kAXEnabledAttribute] = NSNumber(value:true)
            let selectedSend = uptime()
            precondition(queue.armDailyWhite(at:selectedSend))
            let selectedTarget = try await queue.submitTap(startedAt:selectedSend)
            precondition(selectedTarget == .doubao && field.text.isEmpty && presses == selectedClicks+1 && keyEvents == selectedKeys)
            field.attributes[kAXSelectedTextAttribute] = nil
            print("PASS Doubao White confirms one stable full selection by its button without a Return fallback")
            page.attributes[kAXURLAttribute] = NSURL(string:"https://example.org/chat")!
            field.text = "拒绝未知页面";placeCursor(field.text.utf16.count)
            precondition(!queue.armDailyWhite(at:uptime()))
            print("PASS unrelated web page cannot use the manual white action")
            NSWorkspace.shared.bundleIdentifier = ChatTarget.skyBundle
            win.attributes[kAXTitleAttribute] = "Skydive Launcher" as NSString
            win.attributes[kAXSubroleAttribute] = "AXSystemDialog" as NSString
            field.attributes[kAXDescriptionAttribute] = "Control computer" as NSString
            field.text = "";placeCursor(0)
            button.attributes[kAXTitleAttribute] = "Speak to Skydive" as NSString
            let tray = AXUIElement("AXToolbar",[field,button])
            tray.attributes[kAXParentAttribute] = win
            win.attributes[kAXChildrenAttribute] = [tray] as NSArray
            func probe(_ label:String) {
                precondition((try? AXRead.skyPanel(application)) != nil,label)
                print("PASS \(label)")
            }
            probe("Control computer in toolbar")
            field.attributes[kAXPlaceholderValueAttribute] = "Control computer" as NSString
            probe("toolbar with known placeholder")
            tray.attributes[kAXRoleAttribute] = "AXGroup" as NSString
            probe("known baseline")
            field.attributes[kAXPlaceholderValueAttribute] = nil
            probe("Control computer as description")
            win.attributes[kAXTitleAttribute] = "" as NSString
            field.attributes[kAXPlaceholderValueAttribute] = "Control computer" as NSString
            probe("untitled native dialog with verified microphone")
            button.attributes[kAXTitleAttribute] = "Stop" as NSString
            precondition((try? AXRead.skyPanel(application)) == nil)
            win.attributes[kAXTitleAttribute] = "Skydive composer backdrop" as NSString
            precondition((try? AXRead.skyPanel(application)) == nil)
            print("PASS Skydive backdrop and untitled dialogs without a unique voice control are rejected")
            win.attributes[kAXTitleAttribute] = "Skydive Launcher" as NSString
            precondition(!queue.armDailyWhite(at:uptime()))
            button.attributes[kAXTitleAttribute] = "发送" as NSString
            try await sendManual(.skydive,true)
            return
        }
        if CommandLine.arguments.contains("--ring-window") {
            func rect(_ e:AXUIElement,_ x:Int,_ y:Int,_ w:Int,_ h:Int) {
                var p = CGPoint(x:x,y:y), s = CGSize(width:w,height:h)
                e.attributes[kAXPositionAttribute] = AXValueCreate(.cgPoint,&p)
                e.attributes[kAXSizeAttribute] = AXValueCreate(.cgSize,&s)
            }
            let bundle = ChatTarget.codexBundle
            NSWorkspace.shared.bundleIdentifier = bundle
            application.attributes[kAXFocusedWindowAttribute] = win
            win.attributes[kAXSubroleAttribute] = kAXStandardWindowSubrole as NSString
            page.attributes[kAXURLAttribute] = NSURL(string:"app://codex/chat")
            application.attributes[kAXFocusedUIElementAttribute] = field
            rect(win,0,0,1200,800)
            rect(field,300,600,400,100)
            hitRing = { _ in group }
            let scroll = RingWindow(pid:1900,bundle:bundle,direction:.down)!
            precondition(scroll.scroll(72))
            precondition(ringMoves[0].0 == CGPoint(x:500,y:330) && ringMoves[0].1 == -72 && ringMoves[0].2 == 0)
            print("PASS real ring adapter sends only vertical pixels to the conversation column")
            let horizontal = RingWindow(pid:1900,bundle:bundle,direction:.right)!
            precondition(horizontal.scroll(72) && ringMoves[1].1 == 0 && ringMoves[1].2 == -72 && keyEvents.isEmpty)
            print("PASS horizontal wheel only, no keyboard or history command")
            let ordinary = RingWindow(pid:1900,bundle:"ordinary.app",direction:.up)!
            precondition(ordinary.scroll(72) && ringMoves[2].0 == CGPoint(x:70,y:390))
            application.attributes[kAXFocusedWindowAttribute] = AXUIElement("AXWindow")
            precondition(!ordinary.scroll(72))
            application.attributes[kAXFocusedWindowAttribute] = win
            print("PASS ordinary window uses mouse position and refuses to follow a changed window")
            hitRing = { _ in AXUIElement("AXWindow") }
            precondition(!ordinary.scroll(72) && RingWindow.failure.contains("遮挡"))
            hitRing = { _ in nil }
            precondition(!ordinary.scroll(72) && RingWindow.failure.contains("未找到"))
            hitRing = { _ in group }
            userDragging = true
            precondition(!ordinary.scroll(72) && ringMoves.count == 3 && RingWindow.failure.contains("拖动"))
            userDragging = false
            print("PASS system wheel suppressed at covered, unreadable and dragged targets")
            let pick = AXUIElement("AXRadioButton")
            pick.attributes[kAXValueAttribute] = NSNumber(value:false)
            let card = AXUIElement("AXGroup",[AXUIElement("AXRadioGroup",[pick])])
            card.attributes["AXDOMClassList"] = ["@container/request-card"] as NSArray
            card.attributes[kAXParentAttribute] = page
            hitRing = { _ in pick }
            for direction in RingDirection.allCases {
                let plain = RingWindow(pid:1900,bundle:bundle,direction:direction)!
                let before = ringMoves.count
                precondition(plain.scroll(72) && ringMoves.count == before + 1)
                let expected = direction.wheel(72)
                precondition(ringMoves.last!.1 == expected.vertical && ringMoves.last!.2 == expected.horizontal)
                precondition(pick.attributes[kAXValueAttribute] as? Bool == false && keyEvents.isEmpty && presses == 0)
                print("PASS Codex question present, wheel only, no selection or submission for \(direction)")
            }
            page.attributes[kAXURLAttribute] = NSURL(string:"app://codex/other")
            precondition(!scroll.scroll(72))
            print("PASS changing chat while the ring is held stops the wheel")
            win.attributes[kAXSubroleAttribute] = "AXSystemDialog" as NSString
            precondition(RingWindow(pid:1900,bundle:bundle,direction:.down) == nil)
            print("PASS system dialogs do not accept scroll events")
            for direction in [RingDirection.right,.left] {
                let origin = DesktopPointer.location!
                var x = origin.x
                for step in [RingDirection.pointerTapStep,direction.pointerRepeatStep(elapsed:0),
                             direction.pointerRepeatStep(elapsed:0.2)] {
                    precondition(DesktopPointer.move(direction,step:step))
                    x += direction == .left ? -step : step
                    precondition(DesktopPointer.location == CGPoint(x:x,y:origin.y))
                }
            }
            userDragging = true
            precondition(!DesktopPointer.move(.left,step:16) && pointerMoves.count == 6 &&
                         keyEvents.isEmpty && focusClicks.isEmpty)
            print("PASS horizontal mouse events accumulate on one axis and stop during a drag")
            return
        }
        if CommandLine.arguments.contains("--gpt-empty") {
            await checkGPTEmpty()
            return
        }
        if CommandLine.arguments.contains("--doubao-empty-focus") {
            try await checkDoubaoEmptyFocus()
            return
        }
        if CommandLine.arguments.contains("--codex-attachment") {
            try await checkCodexEmptyWithAttachment()
            return
        }
        if CommandLine.arguments.contains("--codex-caret") {
            try await checkCodexCaret(CommandLine.arguments.dropFirst(2).first ?? "hint")
            return
        }
        let url = NSURL(string:"https://www.doubao.com/chat/demo")!
        application.attributes[kAXFocusedWindowAttribute] = win
        let browser = BrowserAccessibility()
        browser.prepare(active:false)
        precondition(browserRequests.isEmpty)
        browser.prepare(active:true)
        browser.prepare(active:true)
        precondition(browserRequests == [true])
        NSWorkspace.shared.bundleIdentifier = "com.apple.Terminal"
        browser.prepare(active:true)
        precondition(browserRequests == [true,false])
        NSWorkspace.shared.bundleIdentifier = "com.google.Chrome"
        application.attributes["AXEnhancedUserInterface"] = NSNumber(value:true)
        browser.prepare(active:true)
        browser.stop()
        precondition(browserRequests == [true,false])
        print("PASS request Chromium accessibility once, release on exit, preserve an existing request")
        NSWorkspace.shared.bundleIdentifier = ChatTarget.codexBundle
        browser.prepare(active:true);browser.prepare(active:true)
        browser.stop()
        precondition(manualRequests == [true,false])
        application.attributes["AXManualAccessibility"] = NSNumber(value:true)
        browser.prepare(active:true);browser.stop()
        precondition(manualRequests == [true,false])
        NSWorkspace.shared.bundleIdentifier = "com.google.Chrome"
        print("PASS Codex accessibility requested once, existing assistive setting preserved")
        let chromeBundle = "com.google.Chrome"
        win.attributes[kAXDocumentAttribute] = url
        precondition(ChatDelivery.selectedChatPage(1900,bundle:chromeBundle) == .doubao)
        application.attributes[kAXFocusedUIElementAttribute] = field
        page.attributes[kAXURLAttribute] = NSURL(string:"https://example.org/chat")!
        precondition(ChatDelivery.selectedChatPage(1900,bundle:chromeBundle) == nil)
        page.attributes[kAXURLAttribute] = NSURL(string:"https://chatgpt.com/c/demo")!
        precondition(ChatDelivery.selectedChatPage(1900,bundle:chromeBundle) == .chatGPT)
        precondition(writes == 0 && presses == 0 && keyEvents.isEmpty && typed.isEmpty)
        win.attributes[kAXDocumentAttribute] = nil
        print("PASS shortcut checks the selected ChatGPT or Doubao page only, no typing or submitting")
        page.attributes[kAXURLAttribute] = url
        button.attributes[kAXTitleAttribute] = "发送" as NSString
        button.attributes[kAXEnabledAttribute] = NSNumber(value:true)
        application.attributes[kAXFocusedUIElementAttribute] = field
        field.text = ""
        field.attributes[kAXDescriptionAttribute] = "输入" as NSString
        page.attributes[kAXURLAttribute] = NSURL(string:"https://chatgpt.com/c/test?voice=demo")!
        let voiceView = try ChatDelivery(expected:1900)
        precondition(voiceView.target == .chatGPT && writes == 0 && presses == 0 && keyEvents.isEmpty)
        print("PASS ChatGPT voice view label without DOM id, read-only check")
        page.attributes[kAXURLAttribute] = nil
        do { _ = try ChatDelivery(expected:1900); fatalError() } catch DictationError.noAddress {}
        page.attributes[kAXDocumentAttribute] = "https://chatgpt.com/c/test" as NSString
        let knownDocument = try ChatDelivery(expected:1900)
        precondition(knownDocument.target == .chatGPT)
        page.attributes[kAXDocumentAttribute] = nil
        win.attributes[kAXDocumentAttribute] = "https://chatgpt.com/c/fromWindow" as NSString
        let windowURL = try ChatDelivery(expected:1900)
        precondition(windowURL.target == .chatGPT && !knownDocument.stillFront())
        page.attributes[kAXURLAttribute] = "https://example.org/" as NSString
        do { _ = try ChatDelivery(expected:1900); fatalError() } catch DictationError.noPage {}
        precondition(!windowURL.stillFront())
        print("PASS document and window URL fallback, reject conflicting non-chat origin")
        page.attributes[kAXURLAttribute] = nil
        application.attributes[kAXFocusedUIElementAttribute] = nil
        win.attributes[kAXChildrenAttribute] = [] as NSArray
        do { _ = try ChatDelivery(expected:1900); fatalError() } catch DictationError.noWebArea {}
        let tabs = AXUIElement("AXTabGroup",[page])
        tabs.attributes[kAXParentAttribute] = win
        win.attributes[kAXChildrenAttribute] = [tabs] as NSArray
        field.attributes[kAXDescriptionAttribute] = "Ask anything" as NSString
        let underTabs = try ChatDelivery(expected:1900)
        precondition(underTabs.target == .chatGPT)
        let subdoc = AXUIElement("AXWebArea",[group])
        subdoc.attributes[kAXParentAttribute] = page
        page.attributes[kAXChildrenAttribute] = [subdoc] as NSArray
        application.attributes[kAXFocusedUIElementAttribute] = field
        do { _ = try ChatDelivery(expected:1900); fatalError() } catch DictationError.noEditor {}
        group.attributes[kAXParentAttribute] = page
        page.attributes[kAXChildrenAttribute] = [group] as NSArray
        win.attributes[kAXDocumentAttribute] = nil
        precondition(writes == 0 && presses == 0 && keyEvents.isEmpty)
        print("PASS browser tab container supported, missing web area and nested frame blocked")
        field.attributes[kAXDescriptionAttribute] = nil
        field.attributes[kAXRoleAttribute] = "AXGroup" as NSString
        field.attributes["AXDOMClassList"] = ["tiptap","ProseMirror","ProseMirror-focused"] as NSArray
        page.attributes[kAXURLAttribute] = url
        let webView = try ChatDelivery(expected:1900)
        precondition(webView.target == .doubao && writes == 0 && presses == 0 && keyEvents.isEmpty)
        print("PASS Doubao rich editor as focused group without accessible placeholder")
        page.attributes[kAXURLAttribute] = NSURL(string:"https://example.org/chat/")!
        do { _ = try ChatDelivery(expected:1900); fatalError() } catch DictationError.noPage {}
        page.attributes[kAXURLAttribute] = url
        field.attributes["AXDOMClassList"] = nil
        field.attributes[kAXRoleAttribute] = "AXTextArea" as NSString
        application.attributes[kAXFocusedUIElementAttribute] = nil
        do { _ = try ChatDelivery(expected:1900); fatalError() } catch DictationError.noEditor {}
        print("PASS wrong site and missing editor have distinct errors")
        field.attributes[kAXPlaceholderValueAttribute] = "给豆包发送消息" as NSString
        field.text = "existing draft"
        do { _ = try ChatDelivery(expected:1900); fatalError() } catch DictationError.draft {}
        precondition(writes == 0 && field.text == "existing draft")
        print("PASS preexisting draft is untouched")
        field.text = ""
        let target = try ChatDelivery(expected:1900)
        field.text = "typed during dictation"
        do { try await target.deliver("测试"); fatalError() } catch DictationError.draft {}
        precondition(writes == 0 && field.text == "typed during dictation")
        print("PASS draft added during dictation is untouched")
        field.text = ""
        page.attributes[kAXURLAttribute] = NSURL(string:"https://www.doubao.com/chat/other")!
        do { try await target.deliver("测试"); fatalError() } catch DictationError.unsafeTarget {}
        page.attributes[kAXURLAttribute] = url
        NSWorkspace.shared.processIdentifier = 1901
        do { try await target.deliver("测试"); fatalError() } catch DictationError.unsafeTarget {}
        NSWorkspace.shared.processIdentifier = 1900
        precondition(writes == 0 && presses == 0 && keyEvents.isEmpty)
        print("PASS changed conversation and foreground app blocked")
        changed = true
        do { try await target.deliver("测试"); fatalError() } catch DictationError.failedWrite {}
        precondition(writes == 1 && presses == 0 && keyEvents.isEmpty)
        print("PASS changed text after write blocks submission")
        changed = false
        field.text = ""
        try await target.deliver("测试")
        precondition(writes == 2 && presses == 1 && keyEvents.isEmpty)
        print("PASS one simulated send press, no Return")
        retainDraft = true
        do { try await target.deliver("测试"); fatalError() } catch DictationError.unconfirmed {}
        retainDraft = false
        precondition(presses == 2 && keyEvents.isEmpty)
        print("PASS no retry when composer did not clear")
        field.text = ""
        group.attributes[kAXChildrenAttribute] = [field] as NSArray
        try await target.deliver("测试")
        precondition(presses == 2 && keyEvents == [true,false])
        print("PASS one simulated key pair directed to the verified process")
        let baselineKeys = keyEvents
        let baselinePresses = presses
        do { try await target.trySample(.chatGPT); fatalError() } catch DictationError.wrongSampleTarget {}
        typed = []
        try await target.trySample(.doubao)
        precondition(typed.joined() == "遥控器测试" && field.text == "遥控器测试" && presses == baselinePresses && keyEvents == baselineKeys)
        print("PASS Doubao fixed sample without send and rejection of mismatched ChatGPT selection")
        field.text = ""
        field.attributes[kAXDescriptionAttribute] = "询问 ChatGPT" as NSString
        field.attributes[kAXPlaceholderValueAttribute] = nil
        page.attributes[kAXURLAttribute] = NSURL(string:"https://chatgpt.com/c/test")!
        let chrome = try ChatDelivery(expected:1900)
        precondition(chrome.displayName.contains("Chrome"))
        simulateAXNoOp = true
        typed = []
        try await chrome.trySample(.chatGPT)
        precondition(typed.joined() == "遥控器测试" && field.text == "遥控器测试" && presses == baselinePresses && keyEvents == baselineKeys)
        print("PASS sample writes and verifies exactly once without submission despite no-op AX editing")
        do { try await chrome.trySample(.chatGPT); fatalError() } catch DictationError.draft {}
        precondition(field.text == "遥控器测试" && typed.count == 5)
        field.text = ""
        typed = []
        maxTyped = 0
        do { try await chrome.deliver("测试"); fatalError() } catch DictationError.noInput {}
        precondition(typed.count == 2 && field.text.isEmpty && keyEvents == baselineKeys)
        print("PASS an empty readback has a distinct error with no duplicate entry")
        typed = []
        maxTyped = 1
        do { try await chrome.deliver("测试"); fatalError() } catch DictationError.partialInput {}
        precondition(typed.count == 2 && field.text == "测" && keyEvents == baselineKeys)
        print("PASS partial text stops without submit or retry")
        maxTyped = nil
        field.text = ""
        switchAfterFirst = true
        typed = []
        do { try await chrome.deliver("焦点切换"); fatalError() } catch DictationError.focusChanged {}
        precondition(typed.count == 1 && field.text == "焦" && keyEvents == baselineKeys)
        print("PASS focus switch cancels remaining characters")
        switchAfterFirst = false
        field.text = ""
        application.attributes[kAXFocusedUIElementAttribute] = field
        typed = []
        let expected = "一二三四五六七八九十！😀 文字核对完毕。"
        try await chrome.deliver(expected)
        precondition(typed.joined() == expected && keyEvents == baselineKeys + [true,false])
        print("PASS long Unicode draft, UTF-16, batch readback and only one simulated submission")
        let alreadySent = (presses,keyEvents)
        field.text = "Hello"
        let chatDraft = try ChatDelivery(expected:1900,allowDraft:true)
        let result = try await chatDraft.deliver("world")
        precondition(result == .draft && field.text == "Hello world" && presses == alreadySent.0 && keyEvents == alreadySent.1)
        print("PASS ChatGPT appends to existing English text and never submits the joined draft")
        page.attributes[kAXURLAttribute] = url
        field.attributes[kAXDescriptionAttribute] = nil
        field.attributes["AXDOMClassList"] = ["tiptap","ProseMirror"] as NSArray
        field.text = "发消息或按住空格说话..."
        do { _ = try ChatDelivery(expected:1900); fatalError() } catch DictationError.draft {}
        let paragraph = AXUIElement("AXGroup")
        paragraph.attributes["AXDOMClassList"] = ["is-empty","is-editor-empty"] as NSArray
        field.attributes[kAXChildrenAttribute] = [paragraph] as NSArray
        let blankTiptap = try ChatDelivery(expected:1900)
        precondition(blankTiptap.target == .doubao)
        field.text = "草稿不能被替换"
        do { _ = try ChatDelivery(expected:1900); fatalError() } catch DictationError.draft {}
        let doubaoDraft = try ChatDelivery(expected:1900,allowDraft:true)
        let doubaoResult = try await doubaoDraft.deliver("，继续")
        precondition(doubaoResult == .draft && field.text == "草稿不能被替换，继续" &&
            presses == alreadySent.0 && keyEvents == alreadySent.1)
        print("PASS Doubao retains handwritten text and never submits on append")
        print("PASS Doubao placeholder needs empty editor evidence and never hides arbitrary drafts")
        field.text = ""
        field.attributes[kAXDescriptionAttribute] = "询问 ChatGPT" as NSString
        page.attributes[kAXURLAttribute] = NSURL(string:"https://chatgpt.com/c/test")!
        NSWorkspace.shared.bundleIdentifier = "com.openai.chat"
        simulateAXNoOp = false
        let desktop = try ChatDelivery(expected:1900)
        let priorTyped = typed
        do { try await desktop.trySample(.chatGPT); fatalError() } catch DictationError.wrongSampleTarget {}
        try await desktop.deliver("原生路径")
        precondition(typed == priorTyped && field.text.isEmpty && desktop.displayName.contains("客户端"))
        print("PASS native client retains independent accessibility edit and disallows browser sample")
        NSWorkspace.shared.bundleIdentifier = "com.openai.codex"
        page.attributes[kAXURLAttribute] = NSURL(string:"app://-/index.html#/thread/demo")!
        field.attributes["AXDOMClassList"] = ["ProseMirror"] as NSArray
        field.attributes[kAXDescriptionAttribute] = "描述任务" as NSString
        field.attributes[kAXChildrenAttribute] = [] as NSArray
        typed = []
        let initialKeys = keyEvents
        let initialPresses = presses
        let codex = try ChatDelivery(expected:1900)
        precondition(codex.target == .codex && codex.displayName.contains("Codex"))
        field.attributes[kAXDescriptionAttribute] = nil
        do { _ = try ChatDelivery(expected:1900,allowDraft:true);fatalError() } catch DictationError.noEditor {}
        guard let anchor = ChatDelivery.CodexLookup(1900) else { fatalError("missing Codex anchor") }
        field.attributes[kAXDescriptionAttribute] = "描述任务" as NSString
        page.attributes[kAXURLAttribute] = NSURL(string:"app://-/index.html#/thread/new")!
        do { _ = try anchor.resolve();fatalError() } catch DictationError.unsafeTarget {}
        page.attributes[kAXURLAttribute] = NSURL(string:"app://-/index.html#/thread/demo")!
        field.text = "编辑过"
        do { _ = try anchor.resolve();fatalError() } catch DictationError.unsafeTarget {}
        field.text = ""
        let readyEditor = try anchor.resolve()
        let once = try await readyEditor.deliver("重新定位",sendToCodex:true)
        precondition(once == .draft && field.text == "重新定位" && presses == initialPresses && keyEvents == initialKeys)
        field.text = ""
        typed = []
        placeCursor(0)
        print("PASS late Codex metadata recovers the same editor as draft only, rejects a changed thread or edited field")
        do { try await codex.trySample(.doubao); fatalError() } catch DictationError.wrongSampleTarget {}
        do { try await codex.trySample(.chatGPT); fatalError() } catch DictationError.wrongSampleTarget {}
        precondition(typed.isEmpty)
        try await codex.trySample(.codex)
        precondition(typed.joined() == "遥控器测试" && field.text == "遥控器测试" && presses == initialPresses && keyEvents == initialKeys)
        print("PASS Codex sample stays in the draft and requires explicit target match")
        do { try await codex.deliver("另一段",sendToCodex:true); fatalError() } catch DictationError.draft {}
        precondition(field.text == "遥控器测试" && presses == initialPresses)
        field.text = ""
        group.attributes[kAXChildrenAttribute] = [field,button] as NSArray
        retainDraft = false
        let draftResult = try await codex.deliver("说明项目")
        precondition(draftResult == .draft && field.text == "说明项目" && presses == initialPresses && keyEvents == initialKeys)
        print("PASS normal Codex input defaults to draft even with an enabled send button")
        field.text = "怪了，"
        var mid = CFRange(location:0,length:1)
        field.attributes[kAXSelectedTextRangeAttribute] = AXValueCreate(.cfRange,&mid)
        let manual = try ChatDelivery(expected:1900,allowDraft:true)
        let appended = try await manual.deliver("还能接着说")
        precondition(appended == .draft && field.text == "怪了，还能接着说" && presses == initialPresses && keyEvents == initialKeys)
        print("PASS Codex preserves existing Chinese input and selection, extends it at end without submission")
        field.text = "  😀\n原文  "
        let spaced = try ChatDelivery(expected:1900,allowDraft:true)
        try await spaced.deliver("继续")
        precondition(field.text == "  😀\n原文  继续")
        print("PASS existing whitespace, multiline text and UTF-16 surrogate pair preserved")
        let edit = try ChatDelivery(expected:1900,allowDraft:true)
        field.text += "改动"
        do { try await edit.deliver("不能覆盖"); fatalError() } catch DictationError.draft {}
        precondition(field.text == "  😀\n原文  继续改动" && presses == initialPresses)
        print("PASS manual change after capturing a nonempty editor stops delivery")
        do { try await edit.trySample(.codex); fatalError() } catch DictationError.draft {}
        precondition(field.text == "  😀\n原文  继续改动")
        print("PASS fixed test samples never append to user content")
        field.text = ""
        let one = PreviewClip(rate:16000,samples:[1])
        let two = PreviewClip(rate:16000,samples:[2])
        var readOrder = [Int16]()
        var results = [ChatDelivery.Outcome]()
        var failures = 0
        let pending = DictationQueue { clip in
            try await Task.sleep(nanoseconds:30_000_000)
            let id = clip.samples[0]
            readOrder.append(id)
            if id == 0 { throw DictationError.empty }
            return id == 1 ? "第一句" : "下一句"
        }
        pending.onResult = { result in
            switch result {
            case .success(let (_,outcome)): results.append(outcome)
            case .failure: failures += 1
            }
        }
        @MainActor func drain() async throws {
            for _ in 0..<500 where pending.count > 0 { try await Task.sleep(nanoseconds:10_000_000) }
            precondition(pending.count == 0)
        }
        let nextCodex = try ChatDelivery(expected:1900)
        pending.enqueue(one,for:codex,sendCodex:false,sendSky:true)
        precondition(pending.continuation(for:1900) === codex)
        pending.enqueue(two,for:nextCodex,sendCodex:false,sendSky:true)
        try await drain()
        precondition(field.text == "第一句 下一句" && readOrder == [1,2] && results == [.draft,.draft] && failures == 0)
        precondition(presses == initialPresses && keyEvents == initialKeys)
        print("PASS rapid releases during local transcription append to the same Codex draft in order without submission")
        precondition(pending.continuation(for:1900) === nextCodex)
        pending.enqueue(two,for:codex,sendCodex:false,sendSky:true)
        try await drain()
        precondition(field.text == "第一句 下一句 下一句" && results.count == 3)
        print("PASS a later press continues an unchanged Codex draft")
        var selection = CFRange(location:1,length:1)
        field.attributes[kAXSelectedTextRangeAttribute] = AXValueCreate(.cfRange,&selection)
        precondition(pending.continuation(for:1900) == nil)
        precondition(field.text == "第一句 下一句 下一句")
        print("PASS moved caret or selection disarms draft continuation")
        field.text = ""
        placeCursor(0)
        pending.enqueue(one,for:codex,sendCodex:false,sendSky:false)
        try await drain()
        pending.enqueue(two,for:codex,sendCodex:false,sendSky:false)
        field.text = "手工修改"
        try await drain()
        precondition(failures == 1 && field.text == "手工修改" && pending.continuation(for:1900) == nil)
        print("PASS a manual edit during the second transcription blocks the append")
        field.text = ""
        for _ in 0..<8 { precondition(pending.enqueue(one,for:codex,sendCodex:false,sendSky:false)) }
        precondition(!pending.enqueue(two,for:codex,sendCodex:false,sendSky:false))
        pending.cancel()
        try await Task.sleep(nanoseconds:70_000_000)
        precondition(pending.count == 0 && field.text.isEmpty && presses == initialPresses && keyEvents == initialKeys)
        print("PASS bounded backlog and immediate cancellation leave no late writes")
        pending.enqueue(one,for:codex,sendCodex:false,sendSky:false)
        try await Task.sleep(nanoseconds:5_000_000)
        pending.frontChanged(to:1901)
        pending.frontChanged(to:1900)
        try await Task.sleep(nanoseconds:50_000_000)
        precondition(pending.count == 0 && field.text.isEmpty && presses == initialPresses)
        print("PASS a quick switch away and back during recognition cancels the earlier recording")
        pending.enqueue(one,for:codex,sendCodex:false,sendSky:false)
        pending.enqueue(two,for:codex,sendCodex:false,sendSky:false)
        page.attributes[kAXURLAttribute] = NSURL(string:"app://-/index.html#/thread/other")!
        try await drain()
        precondition(failures == 2 && field.text.isEmpty && presses == initialPresses)
        page.attributes[kAXURLAttribute] = NSURL(string:"app://-/index.html#/thread/demo")!
        print("PASS changing threads cancels the pending releases without writing to the new one")
        button.attributes[kAXTitleAttribute] = "运行命令" as NSString
        do { try await codex.deliver("核对文字",sendToCodex:true); fatalError() } catch DictationError.noCodexSendButton {}
        precondition(field.text == "核对文字" && presses == initialPresses && keyEvents == initialKeys)
        print("PASS no Codex Return fallback or arbitrary run button")
        field.text = ""
        button.attributes[kAXTitleAttribute] = "Send prompt" as NSString
        button.attributes[kAXEnabledAttribute] = NSNumber(value:false)
        do { try await codex.deliver("测试",sendToCodex:true); fatalError() } catch DictationError.noCodexSendButton {}
        precondition(field.text == "测试" && presses == initialPresses && keyEvents == initialKeys)
        field.text = ""
        button.attributes[kAXEnabledAttribute] = NSNumber(value:true)
        let submitResult = try await codex.deliver("请概括",sendToCodex:true)
        precondition(submitResult == .submitted && field.text.isEmpty && presses == initialPresses+1 && keyEvents == initialKeys)
        print("PASS explicit Codex opt-in only presses one enabled simulated send button")
        let terminal = AXUIElement("AXTextArea")
        terminal.attributes["AXDOMClassList"] = ["xterm-helper-textarea","composer"] as NSArray
        terminal.attributes[kAXParentAttribute] = group
        application.attributes[kAXFocusedUIElementAttribute] = terminal
        do { _ = try ChatDelivery(expected:1900); fatalError() } catch DictationError.noEditor {}
        application.attributes[kAXFocusedUIElementAttribute] = field
        page.attributes[kAXURLAttribute] = NSURL(string:"app://-/index.html#/thread/other")!
        do { try await codex.trySample(.codex); fatalError() } catch DictationError.unsafeTarget {}
        precondition(field.text.isEmpty && presses == initialPresses+1 && keyEvents == initialKeys)
        print("PASS Codex terminal focus and changed thread never redirect a sample to another prompt")
        NSWorkspace.shared.bundleIdentifier = ChatTarget.skyBundle
        let backdrop = AXUIElement("AXWindow")
        backdrop.attributes[kAXTitleAttribute] = "Skydive composer backdrop" as NSString
        win.attributes[kAXTitleAttribute] = "Skydive Launcher" as NSString
        win.attributes[kAXSubroleAttribute] = "AXSystemDialog" as NSString
        let scroll = AXUIElement("AXScrollArea",[field])
        let panel = AXUIElement("AXGroup",[scroll,button])
        panel.attributes[kAXParentAttribute] = win
        win.attributes[kAXChildrenAttribute] = [panel] as NSArray
        application.attributes[kAXWindowsAttribute] = [backdrop,win] as NSArray
        application.attributes[kAXFocusedWindowAttribute] = backdrop
        field.attributes[kAXDescriptionAttribute] = "Instructions" as NSString
        field.attributes[kAXPlaceholderValueAttribute] = "Control computer" as NSString
        button.attributes[kAXTitleAttribute] = "Speak to Skydive" as NSString
        let skyPresses = presses
        typed = []
        try ChatDelivery.focusSky(1900)
        var origin = CGPoint(x:100,y:50)
        var size = CGSize(width:200,height:20)
        field.attributes[kAXPositionAttribute] = AXValueCreate(.cgPoint,&origin)
        field.attributes[kAXSizeAttribute] = AXValueCreate(.cgSize,&size)
        let focus = try ChatDelivery.focusSky(1900)
        try focus.requestInsertionPoint()
        precondition(focusClicks.isEmpty && focus.isFocused())
        print("PASS already focused Skydive needs no click")
        let beforeRetry = skyRaises
        application.attributes[kAXFocusedUIElementAttribute] = button
        field.text = "用户正在修改"
        do { try focus.retryFocus(); fatalError() } catch DictationError.draft {}
        precondition(!focus.isFocused() && field.text == "用户正在修改" && skyRaises == beforeRetry)
        field.text = ""
        try focus.retryFocus()
        precondition(skyRaises == beforeRetry + 1)
        precondition(focus.isFocused() && focusClicks.isEmpty && presses == skyPresses && keyEvents == initialKeys)
        print("PASS Netflix retry focuses only the unchanged Skydive panel without entering or submitting text")
        application.attributes[kAXFocusedUIElementAttribute] = button
        hitField = button
        do { try focus.requestInsertionPoint(); fatalError() } catch DictationError.skyNotReady {}
        precondition(focusClicks.isEmpty)
        print("PASS an overlapping button blocks the Skydive focus attempt")
        hitField = field
        userDragging = true
        do { try focus.requestInsertionPoint(); fatalError() } catch DictationError.skyNotReady {}
        userDragging = false
        field.text = "existing"
        do { try focus.requestInsertionPoint(); fatalError() } catch DictationError.draft {}
        precondition(field.text == "existing" && focusClicks.isEmpty)
        print("PASS no focus click while dragging or when a draft appears")
        field.text = ""
        try focus.requestInsertionPoint()
        precondition(focus.isFocused() && focusClicks == [true,false] && presses == skyPresses && keyEvents == initialKeys)
        print("PASS one simulated click inside the confirmed empty Skydive field, no key or send")
        let sky = try ChatDelivery(expected:1900,skyPanel:true)
        precondition(sky.target == .skydive && sky.displayName == "Skydive")
        do { try await sky.trySample(.codex); fatalError() } catch DictationError.wrongSampleTarget {}
        try await sky.trySample(.skydive)
        precondition(field.text == "遥控器测试" && presses == skyPresses && keyEvents == initialKeys && typed.isEmpty)
        print("PASS Skydive launcher selected over backdrop, native sample never presses voice or Return")
        do { try ChatDelivery.focusSky(1900); fatalError() } catch DictationError.draft {}
        field.text = ""
        let skyDraft = try await sky.deliver("只填入",sendToCodex:true)
        precondition(skyDraft == .draft && field.text == "只填入" && presses == skyPresses && keyEvents == initialKeys)
        print("PASS Skydive draft protection and independent submit opt-in")
        field.text = ""
        application.attributes[kAXFocusedUIElementAttribute] = button
        do { try await sky.deliver("不应输入",sendToSky:true); fatalError() } catch DictationError.unsafeTarget {}
        precondition(field.text.isEmpty && presses == skyPresses && keyEvents == initialKeys)
        print("PASS Skydive focus change cancels before input")
        application.attributes[kAXFocusedUIElementAttribute] = field
        let skySent = try await sky.deliver("模拟提交",sendToSky:true)
        precondition(skySent == .submitted && field.text.isEmpty && presses == skyPresses && keyEvents == initialKeys+[true,false])
        print("PASS simulated Skydive explicit send targets a single Return pair, never the voice button")
        results = []
        readOrder = []
        pending.enqueue(one,for:sky,sendCodex:false,sendSky:true)
        pending.enqueue(PreviewClip(rate:16000,samples:[0]),for:sky,sendCodex:false,sendSky:true)
        pending.enqueue(two,for:sky,sendCodex:false,sendSky:true)
        try await drain()
        precondition(readOrder == [1,0,2] && results == [.submitted,.submitted] && failures == 3)
        precondition(field.text.isEmpty && presses == skyPresses && keyEvents == initialKeys + [true,false,true,false,true,false])
        print("PASS simulated Skydive releases stay ordered across an empty recording without duplicate sends")
        field.text = "手动输入"
        let skyFocus = try ChatDelivery.focusSky(1900,allowDraft:true)
        let manualSky = try ChatDelivery(expected:1900,skyPanel:true,allowDraft:true)
        precondition(skyFocus.matches(manualSky))
        let priorKeys = keyEvents
        let manualResult = try await manualSky.deliver("继续",sendToSky:true)
        precondition(manualResult == .draft && field.text == "手动输入继续" && keyEvents == priorKeys)
        print("PASS Skydive dictation extends a preexisting draft without Return")
        results = []
        field.text = "怪了，"
        let initialSky = try ChatDelivery(expected:1900,skyPanel:true,allowDraft:true)
        pending.enqueue(one,for:initialSky,sendCodex:false,sendSky:true)
        pending.enqueue(two,for:initialSky,sendCodex:false,sendSky:true)
        try await drain()
        precondition(field.text == "怪了，第一句 下一句" && results == [.draft,.draft] && keyEvents == priorKeys)
        print("PASS continuous speech after manual text appends twice and never submits")
        field.text = "编辑后，"
        let editedSky = try ChatDelivery(expected:1900,skyPanel:true,allowDraft:true)
        pending.enqueue(two,for:editedSky,sendCodex:false,sendSky:true)
        try await drain()
        precondition(field.text == "编辑后，下一句" && results == [.draft,.draft,.draft] && keyEvents == priorKeys)
        print("PASS fresh Skydive hold respects manual edits between dictations")
        field.text = ""
        let clearedSky = try ChatDelivery(expected:1900,skyPanel:true,allowDraft:true)
        pending.enqueue(one,for:clearedSky,sendCodex:false,sendSky:true)
        try await drain()
        precondition(field.text.isEmpty && results.last == .submitted && keyEvents == priorKeys+[true,false])
        print("PASS fresh empty Skydive editor resumes its original simulated send preference")
        field.text = "保留原文，"
        let noSelectionAPI = try ChatDelivery(expected:1900,skyPanel:true,allowDraft:true)
        rejectSelectedText = true
        let writesBefore = writes
        let fallback = try await noSelectionAPI.deliver("续写",sendToSky:true)
        rejectSelectedText = false
        precondition(fallback == .draft && field.text == "保留原文，续写" && writes == writesBefore)
        precondition(keyEvents == priorKeys+[true,false] && presses == skyPresses)
        print("PASS native foreground fallback types only the suffix, without replacement or submission")
        try await checkCenterDraft(.skydive)
        application.attributes[kAXWindowsAttribute] = [backdrop] as NSArray
        do { _ = try ChatDelivery(expected:1900,skyPanel:true); fatalError() } catch DictationError.skyUnavailable {}
        print("PASS a backdrop by itself is never a target")
        application.attributes[kAXWindowsAttribute] = nil
        win.attributes[kAXSubroleAttribute] = nil
        win.attributes[kAXTitleAttribute] = nil
        win.attributes[kAXChildrenAttribute] = [page] as NSArray
        application.attributes[kAXFocusedWindowAttribute] = win
        field.attributes[kAXParentAttribute] = group
        group.attributes[kAXParentAttribute] = page
        page.attributes[kAXParentAttribute] = win
        NSWorkspace.shared.bundleIdentifier = "com.google.Chrome"
        field.attributes[kAXDescriptionAttribute] = "输入" as NSString
        field.attributes[kAXPlaceholderValueAttribute] = nil
        field.attributes["AXDOMClassList"] = ["ProseMirror"] as NSArray
        button.attributes[kAXTitleAttribute] = "发送" as NSString
        button.attributes[kAXEnabledAttribute] = NSNumber(value:true)
        page.attributes[kAXURLAttribute] = NSURL(string:"https://chatgpt.com/c/demo")!
        try await checkCenterDraft(.chatGPT)
        page.attributes[kAXURLAttribute] = url
        field.attributes["AXDOMClassList"] = ["tiptap","ProseMirror"] as NSArray
        field.attributes[kAXDescriptionAttribute] = "发消息或按住空格说话..." as NSString
        try await checkCenterDraft(.doubao)
        NSWorkspace.shared.bundleIdentifier = ChatTarget.codexBundle
        page.attributes[kAXURLAttribute] = NSURL(string:"app://-/index.html#/thread/demo")!
        field.attributes[kAXDescriptionAttribute] = "描述任务" as NSString
        try await checkCenterDraft(.codex)
        presses = 0
        keyEvents = []
        for mode in ["hint","unmarked","delayed","readOnly","blocked","changed","hasText","mic","selected","unreadable","counted","decoration","https","nested","virtual","opaque","queued","dynamic","dynamicConflict","flicker","stale","gone","typedDuringHold","normalOpaque","child","dailyOpaque","readableBody","countedGhost","noHintDetails","grayFocusLoss","lineFiller","zeroWidthFiller","blankNoRange","offsetHint","embeddedHint","unreportedRange","selectedFiller","editedFiller"] {
            try await checkCodexCaret(mode)
        }
    }
}
#endif
