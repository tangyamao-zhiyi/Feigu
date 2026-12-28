import Foundation

/// Chromecast A0 report 1. Values 7 (select) and 11 (back) are separate keys.
enum RingDirection:UInt8, CaseIterable {
    case up = 3, down, left, right
    var vertical:Bool { self == .up || self == .down }
    var symbol:String {
        switch self {
        case .up: return "↑"
        case .down: return "↓"
        case .left: return "←"
        case .right: return "→"
        }
    }
    // Core Graphics moves the document in the opposite direction to the viewport.
    func wheel(_ pixels:Int32) -> (vertical:Int32,horizontal:Int32) {
        let delta = self == .down || self == .right ? -pixels : pixels
        return vertical ? (delta,0) : (0,delta)
    }
    static let tapPixels:Int32 = 72
    static let repeatDelay = 0.32
    static let caretRepeatDelay = 0.25
    static let caretRepeatInterval = 0.08
    static let holdLimit = 8.0
    static func step(after seconds:Double) -> Int32? {
        guard seconds >= repeatDelay, seconds < holdLimit else { return nil }
        return Int32(min(25,10+(seconds-repeatDelay)*10))
    }
}

/// macOS virtual keys. PowerPoint handles builds, transitions and show exit.
enum SlideShowCommand:UInt16 {
    case previous = 123
    case next = 124
    case exit = 53
}

/// Use global Quartz coordinates, including desktops to the left of the main one.
/// A bottom editor identifies the transcript column in a split chat window.
struct RingArea {
    let window:CGRect
    let chat:Bool
    let composer:CGRect?
    func anchor(for direction:RingDirection, pointer:CGPoint) -> CGPoint? {
        guard window.width > 0, window.height > 0 else { return nil }
        guard chat else { return window.contains(pointer) ? pointer : nil }
        let field = composer?.intersection(window) ?? .null
        let bottom = field.width > 90 && field.midY > window.midY
        let x = bottom ? field.midX : window.midX + min(96,window.width*0.10)
        let height = bottom ? field.minY-window.minY : window.height
        let y = window.minY + height*0.55
        // Prefer the hovered table/code block within the conversation. Never
        // use a sidebar or the bottom composer as the horizontal target.
        let width = bottom ? field.width : window.width*0.54
        let column = CGRect(x:x-width/2,y:window.minY+height*0.18,width:width,height:height*0.80)
        if !direction.vertical && column.contains(pointer) { return pointer }
        return CGPoint(x:x,y:y)
    }
}
