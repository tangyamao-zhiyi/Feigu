import Foundation

/// Window sizes are content sizes. The two columns share the space inside the outer padding.
enum GuideLayout {
    static let initial = CGSize(width:896, height:728)
    static let face = CGSize(width:140, height:375)
    static let gap:CGFloat = 18
    static let inset:CGFloat = 20
    private static let narrow:CGFloat = 221
    private static let wide:CGFloat = 368

    static func panelGrowth(for width:CGFloat) -> CGFloat {
        min(1, max(0, (width - narrow) / (wide - narrow)))
    }

    static func panelWidth(in width:CGFloat) -> CGFloat {
        // Leave the controls their original minimum width, even in a restored narrow window.
        let desired = 252 + (width - (initial.width - 2*inset)) * 0.16
        return max(0, min(wide, desired.rounded(), width - gap - 545))
    }

    static func scale(in space:CGSize) -> CGFloat {
        // Use the actual space left by the title, description and pager.
        max(0, min(1.85, space.width / face.width, (space.height-8) / face.height))
    }
}
