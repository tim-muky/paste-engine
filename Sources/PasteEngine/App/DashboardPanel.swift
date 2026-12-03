import AppKit

/// The borderless, arrowless glass panel the dashboard lives in: hangs directly under the menu bar
/// icon (right-aligned to it, kept inside the screen's visible frame), grows and shrinks with its
/// content while the top edge stays put. Non-activating like the Quick Panel: it becomes key so the
/// search field takes typing, but the app you were in stays active.
///
/// The content must fit the room below the menu bar: `availableHeight(anchor:visibleFrame:)` is handed
/// to `DashboardState.availableHeight`, whose scroll area shrinks so header and footer always show.
final class DashboardPanel: FloatingPanel {
    static let width: CGFloat = 380
    /// Space between the menu bar and the panel's top edge.
    static let topGap: CGFloat = 6
    /// Minimum distance from the visible frame's edges.
    static let margin: CGFloat = 8

    /// The status item's window frame the panel hangs from (nil: top-trailing corner of the screen).
    private(set) var anchor: NSRect?
    private var visibleFrame: NSRect = .zero

    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        keepsFrameOnPresent = true
        isMovableByWindowBackground = false
        level = .popUpMenu
        appearScale = 1             // the content plays its own drop-down (scale from the top edge)
        fadeInDuration = 0.14
        fadeOutDuration = 0.12
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        setAccessibilityLabel("\(AppEnvironment.appName) Dashboard")
    }

    convenience init() {
        self.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 480),
                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    }

    /// Places the panel for `anchor` on `screen` with `height`, before it is presented. Returns the
    /// room below the menu bar there (the most the content may use).
    @discardableResult
    func place(anchor: NSRect?, on screen: NSScreen?, height: CGFloat) -> CGFloat {
        self.anchor = anchor
        let target = screen ?? anchor.flatMap { a in NSScreen.screens.first { $0.frame.intersects(a) } } ?? NSScreen.main
        visibleFrame = target?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        setFrame(Self.frame(anchor: anchor, visibleFrame: visibleFrame, contentHeight: height), display: false)
        return Self.availableHeight(anchor: anchor, visibleFrame: visibleFrame)
    }

    /// Follows a new content height, keeping the top edge where it is.
    func setContentHeight(_ height: CGFloat, animated: Bool) {
        let target = Self.frame(anchor: anchor, visibleFrame: visibleFrame, contentHeight: height)
        guard abs(target.height - frame.height) > 0.5 || abs(target.minX - frame.minX) > 0.5 else { return }
        if animated, isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
                animator().setFrame(target, display: true)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated { self?.refreshShadow() }
            }
        } else {
            setFrame(target, display: isVisible)
            refreshShadow()
        }
    }

    /// The panel frame: `width` wide, top edge just below the menu bar item (or the menu bar), right
    /// edge aligned with the item's right edge, clamped into `visibleFrame` with a margin; the height
    /// never exceeds the room below the menu bar. Pure, pixel-aligned.
    static func frame(anchor: NSRect?, visibleFrame: NSRect, contentHeight: CGFloat, width: CGFloat = DashboardPanel.width) -> NSRect {
        let top = top(anchor: anchor, visibleFrame: visibleFrame).rounded()
        // Whole points, rounded up (content measured at 509.5 pt needs 510) — then the top edge stays put.
        let height = min(max(contentHeight, 1).rounded(.up), availableHeight(anchor: anchor, visibleFrame: visibleFrame))
        var x = (anchor?.maxX ?? (visibleFrame.maxX - margin)) - width
        x = min(max(x, visibleFrame.minX + margin), visibleFrame.maxX - margin - width)
        return NSRect(x: x.rounded(), y: top - height, width: width, height: height)
    }

    /// Room between the panel's top edge and the bottom of the visible frame (minus the margin): the
    /// tallest the panel may be on that screen. Pure, whole points.
    static func availableHeight(anchor: NSRect?, visibleFrame: NSRect) -> CGFloat {
        max(120, top(anchor: anchor, visibleFrame: visibleFrame) - visibleFrame.minY - margin).rounded(.down)
    }

    /// The panel's top edge: just below the menu bar item (or the menu bar).
    private static func top(anchor: NSRect?, visibleFrame: NSRect) -> CGFloat {
        let menuBarBottom = anchor.map { min($0.minY, visibleFrame.maxY) } ?? visibleFrame.maxY
        return menuBarBottom - topGap
    }
}
