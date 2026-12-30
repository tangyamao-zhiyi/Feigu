import Foundation
import CoreGraphics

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
    func pointerDestination(from pointer:CGPoint, in bounds:CGRect, step:CGFloat) -> CGPoint {
        let area = bounds.insetBy(dx:2,dy:2)
        let offset = self == .left || self == .up ? -step : step
        let x = pointer.x + (vertical ? 0 : offset)
        let y = pointer.y + (vertical ? offset : 0)
        return CGPoint(x:min(max(x,area.minX),area.maxX),y:min(max(y,area.minY),area.maxY))
    }
    static let pointerTapStep:CGFloat = 16
    // Leave the vertical feel unchanged. Start horizontal motion sooner
    // while still reserving a single step for a short tap.
    var pointerRepeatDelay:UInt64 { vertical ? 140_000_000 : 80_000_000 }
    static let pointerRepeatInterval:UInt64 = 20_000_000

    func pointerRepeatStep(elapsed:Double) -> CGFloat {
        let step = min(64, 16 + max(0,elapsed) * 80)
        return CGFloat(self == .left ? step * 1.5 : step)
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

/// Navigate by the positions of the native thumbnails. Their AX sizes can
/// reflect a larger window, so use an anchor near each visible corner.
enum MissionControlNavigation {
    static func anchor(in bounds:CGRect) -> CGPoint {
        CGPoint(x:bounds.minX + min(40,bounds.width / 2),
                y:bounds.minY + min(26,bounds.height / 2))
    }

    static let selectionOverlayID = "Feigu.MissionControl.SelectionOverlay"

    static func spaceWindow(_ id:String) -> (owner:String, space:Int)? {
        guard let suffix = id.range(of:".space.",options:.backwards),
              suffix.lowerBound != id.startIndex, let space = Int(id[suffix.upperBound...]) else { return nil }
        return (String(id[..<suffix.lowerBound]),space)
    }

    // WindowManager can expose several desktops under one mc.display. Its
    // buttons are in Space runs, *before* sorting by screen position. The
    // selected list index is an ordinal, not the ID in ".space.<id>".
    static func visibleIndices(_ ids:[String], selected:Int?, count:Int, activeOwner:String?) -> [Int] {
        let entries = ids.map(spaceWindow)
        var runs = [Int]()
        for case let entry? in entries where runs.last != entry.space {
            runs.append(entry.space)
        }
        // Older mc.windows groups have no IDs, or already contain one desktop.
        guard runs.count > 1 else { return Array(ids.indices) }
        let active:Int
        if let selected, runs.count == count, runs.indices.contains(selected), Set(runs).count == count {
            active = runs[selected]
        } else {
            // Empty desktops leave gaps. An app on several desktops cannot
            // disambiguate those gaps. Wait for a reliable snapshot instead.
            guard let activeOwner else { return [] }
            let spaces = Set(entries.compactMap { $0?.owner == activeOwner ? $0?.space : nil })
            guard spaces.count == 1, let only = spaces.first else { return [] }
            active = only
        }
        return entries.indices.filter { entries[$0]?.space == active }
    }

    // AX hit testing can land on another Space's invisible button. Recover
    // the starting point for an arrow press only when it is unambiguous.
    static func uniqueHover(at point:CGPoint, in frames:[CGRect]) -> Int? {
        let hits = frames.indices.filter { frames[$0].contains(point) }
        return hits.count == 1 ? hits.first : nil
    }

    static func isInternalThumbnail(identifier:String, title:String, bounds:CGRect,
                                    ownBundle:String?, ownWindowTitle:String?, overlayBounds:CGRect?) -> Bool {
        if identifier == selectionOverlayID || title == selectionOverlayID { return true }
        if let ownBundle, identifier == ownBundle || identifier.hasPrefix(ownBundle + ".space.") {
            return ownWindowTitle == nil || title != ownWindowTitle
        }
        guard title.isEmpty, let overlayBounds else { return false }
        // Some system versions surface an untitled proxy rather than expose
        // its bundle or window identifier. Reject only the exact overlay.
        return abs(bounds.minX-overlayBounds.minX) <= 3 && abs(bounds.minY-overlayBounds.minY) <= 3 &&
            abs(bounds.width-overlayBounds.width) <= 3 && abs(bounds.height-overlayBounds.height) <= 3
    }

    static func sameThumbnail(identifier:String, title:String, bounds:CGRect,
                              otherIdentifier:String, otherTitle:String, otherBounds:CGRect) -> Bool {
        // The identifier can be shared by several windows of one app in the
        // same Space. Require the title and essentially the same origin.
        !identifier.isEmpty && identifier == otherIdentifier && title == otherTitle &&
            abs(bounds.minX-otherBounds.minX) <= 3 && abs(bounds.minY-otherBounds.minY) <= 3
    }

    static func windowTitle(_ title:String, browserBundle:String) -> String {
        let suffixes:[String]
        switch browserBundle {
        case "com.google.Chrome": suffixes = [" - Google Chrome"," – Google Chrome"]
        case "com.microsoft.edgemac": suffixes = [" - Microsoft Edge"," – Microsoft Edge"]
        case "com.apple.Safari": suffixes = [" - Safari"," – Safari"]
        default: suffixes = []
        }
        if let suffix = suffixes.first(where:{ title.hasSuffix($0) }) { return String(title.dropLast(suffix.count)) }
        return title
    }

    // A thumbnail cannot extend into the Dock or onto a different screen.
    // Preserve its aspect ratio and the origin supplied by WindowManager.
    static func visibleThumbnail(_ frame:CGRect, on displays:[CGRect]) -> CGRect {
        guard let screen = displays.first(where:{ $0.contains(frame.origin) }),
              frame.width > 0, frame.height > 0 else { return frame }
        let scale = min(1,(screen.maxX-frame.minX)/frame.width,(screen.maxY-frame.minY)/frame.height)
        guard scale > 0, scale < 1 else { return frame }
        return CGRect(origin:frame.origin,size:CGSize(width:frame.width*scale,height:frame.height*scale))
    }

    // During Exposé, AX may pair thumbnail origins with full-size window
    // dimensions. Use the smallest shrink that separates each overlapping
    // pair. Never move an origin or change a target used for AXPress.
    private static func navigationFrames(_ frames:[CGRect], from current:Int, toward direction:RingDirection) -> [CGRect] {
        func origin(_ i:Int) -> CGFloat { direction.vertical ? frames[i].minY : frames[i].minX }
        let increasing = direction == .right || direction == .down
        var conflicts = [(scale:CGFloat, window:Int, neighbour:Int)]()
        for i in frames.indices {
            for j in frames.indices.dropFirst(i+1) where frames[i].intersects(frames[j]) {
                let a = frames[i], b = frames[j]
                let left = a.minX < b.minX ? i : j
                let top = a.minY < b.minY ? i : j
                let dx = abs(a.minX-b.minX), dy = abs(a.minY-b.minY)
                let sx = dx / frames[left].width, sy = dy / frames[top].height
                let scale = max(sx,sy)
                guard scale > 0, scale < 1 else { continue }
                let window = sx > sy ? left : top
                let neighbour = window == i ? j : i
                // The facing bottom/right edge belongs to the source on
                // Down/Right and the destination on Up/Left. A window behind
                // that origin cannot be used to infer where this edge ends.
                let facing = increasing ? window == current : origin(window) < origin(current)
                if facing && origin(neighbour) < origin(window) { continue }
                let extent = sx > sy ? frames[window].width : frames[window].height
                // Leave a small gutter so neighbouring rows don't touch.
                conflicts.append((scale - min(10/extent,scale*0.05),window,neighbour))
            }
        }
        // Resolve the tightest constraints first. One oversized frame may
        // account for many apparent overlaps in an otherwise correct row.
        var result = frames
        for (scale,i,j) in conflicts.sorted(by:{ $0.scale < $1.scale }) where result[i].intersects(result[j]) {
            let size = frames[i].size
            if size.width*scale < result[i].width {
                result[i].size = CGSize(width:size.width*scale,height:size.height*scale)
            }
        }
        return result
    }

    static func next(_ direction:RingDirection, from current:Int?, in points:[CGPoint], frames:[CGRect]? = nil) -> Int? {
        let sign:CGFloat = direction == .left || direction == .up ? -1 : 1
        func axis(_ point:CGPoint) -> CGFloat { direction.vertical ? point.y : point.x }
        func across(_ point:CGPoint) -> CGFloat { direction.vertical ? point.x : point.y }
        func first() -> Int? {
            points.indices.min {
                let a = sign * axis(points[$0]), b = sign * axis(points[$1])
                return a == b ? across(points[$0]) < across(points[$1]) : a < b
            }
        }
        guard let current, points.indices.contains(current) else {
            // No live selection is different from wrapping past an edge.
            // Group near-identical edges (e.g. two stacked windows) before
            // choosing the upper/left one, regardless of AX enumeration order.
            guard let edge = points.map(axis).min() else { return nil }
            return points.indices.filter { axis(points[$0]) <= edge + 12 }.min {
                across(points[$0]) < across(points[$1])
            }
        }
        let selected = points[current]
        let layout = frames.flatMap { $0.count == points.count ? navigationFrames($0,from:current,toward:direction) : nil }
        let candidates = points.indices.compactMap { index -> (index:Int, aligned:Bool, score:CGFloat)? in
            let forward = sign * (axis(points[index]) - axis(selected))
            guard forward > 12 else { return nil }
            let offset = abs(across(points[index]) - across(selected))
            guard let layout else { return (index,false,hypot(forward,offset * 2.4)) }
            let start = layout[current], candidate = layout[index]
            let shared = direction.vertical ?
                min(start.maxX,candidate.maxX) - max(start.minX,candidate.minX) :
                min(start.maxY,candidate.maxY) - max(start.minY,candidate.minY)
            let span = direction.vertical ? min(start.width,candidate.width) : min(start.height,candidate.height)
            let gap = max(0,-shared)
            // A few points of corner contact must not outrank a window
            // facing the whole edge. Keep narrow thumbnails eligible too.
            let aligned = shared > min(8,span/4)
            let near = direction.vertical ? candidate.minY : candidate.minX
            let far = direction.vertical ? candidate.maxY : candidate.maxX
            let startNear = direction.vertical ? start.minY : start.minX
            let startFar = direction.vertical ? start.maxY : start.maxX
            let distance = max(0, sign > 0 ? near - startFar : startNear - far)
            let score = hypot(distance + forward * 0.25, gap * 2.4 + min(offset,120) * 0.25)
            // Prefer more shared edge at comparable distances. For a diagonal
            // choice use the smaller span, with distance always dominant.
            let bonus = min(score*0.5,(aligned ? shared : span)*0.15)
            return (index,aligned,score-bonus)
        }
        if let nearest = candidates.min(by:{ a,b in
            a.aligned == b.aligned ? a.score < b.score : a.aligned
        }) { return nearest.index }
        // Keep the existing horizontal wrap. Up/down stop at the edge.
        return direction.vertical ? current : first()
    }
}
