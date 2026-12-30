import Foundation

/// AppKit screen coordinates (bottom-left origin). Reserve room for the
/// expanded launcher even while it is a small orb, so the notice stays put.
enum IndicatorPlacement {
    static func origin(screen:CGRect, visible:CGRect, size:CGSize, sky:Bool, recording:Bool) -> CGPoint {
        let right=visible.maxX-size.width-16
        let regular=visible.midX-size.width/2 + min(260,visible.width*0.15)
        let x=max(visible.minX+12,min(right,regular))
        if !sky || recording {
            return CGPoint(x:x,y:visible.maxY-(recording ? 126 : max(72,size.height+20)))
        }
        // The native 244 pt composer is centered on the screen, 30 pt
        // below the menu bar. Leave 18 pt clear including the focus ring.
        let beside=screen.midX+122+18
        if beside <= right {
            let y = min(visible.maxY-30-size.height/2,visible.maxY-size.height-6)
            return CGPoint(x:beside.rounded(),y:y.rounded())
        }
        // Allow for the status chip below the orb on narrower displays.
        return CGPoint(x:x,y:max(visible.minY,visible.maxY-124-size.height))
    }
}
