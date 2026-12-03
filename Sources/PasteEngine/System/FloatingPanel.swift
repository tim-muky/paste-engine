import AppKit
import QuartzCore
import SwiftUI

/// Spotlight-style panel: borderless, non-activating (the frontmost app stays active so a later ⌘V
/// lands there), floats above normal and full-screen windows on every Space, yet becomes key so its
/// SwiftUI content receives typing. Content draws its own rounded glass background; the window
/// itself is clear and its shadow follows the content's alpha.
///
/// `present(on:)` fades (0 → 1, ~0.12 s) and gently scales (0.97 → 1) the content in — the SwiftUI
/// content should not add its own appear animation on top.
class FloatingPanel: NSPanel {
    /// Called after the panel resigns key (e.g. the user clicked into another app).
    var onResignKey: (() -> Void)?
    /// Called on ⎋ / ⌘. when no view in the panel handled `cancelOperation(_:)`. When nil, the event
    /// continues to AppKit's default handling.
    var onCancel: (() -> Void)?

    /// Top edge position, as a fraction of the visible frame's height measured from its top.
    var topOffsetFraction: CGFloat = 0.22
    var fadeInDuration: TimeInterval = 0.12
    var fadeOutDuration: TimeInterval = 0.1
    /// Starting scale of the appear animation (1 disables it). Skipped when Reduce Motion is on.
    var appearScale: CGFloat = 0.97
    /// When true, `present(on:)` keeps the frame the owner set (e.g. a panel anchored under a menu bar
    /// item) instead of centering it on the screen.
    var keepsFrameOnPresent = false

    private enum Phase { case hidden, presenting, shown, dismissing }
    private var phase: Phase = .hidden
    private var transitionToken = 0
    private var isOrderingOut = false
    private static let scaleAnimationKey = "app.pasteengine.floatingPanel.appear"

    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        configure()
    }

    /// Also covers AppKit-internal re-initialisation paths; always keeps the panel non-activating.
    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style.union(.nonactivatingPanel), backing: backingStoreType, defer: flag)
        configure()
    }

    private func configure() {
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        animationBehavior = .none
        isReleasedWhenClosed = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
    }

    // MARK: Key / main

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    override func cancelOperation(_ sender: Any?) {
        if let onCancel {
            onCancel()
        } else {
            super.cancelOperation(sender)
        }
    }

    // MARK: Content

    /// Installs `view` as the panel's content in an `NSHostingView` that fills the panel, never
    /// resizes it (`sizingOptions = []`) and has a clear background.
    @discardableResult
    func setContent<V: View>(_ view: V) -> NSHostingView<V> {
        let hostingView = NSHostingView(rootView: view)
        hostingView.sizingOptions = []
        hostingView.translatesAutoresizingMaskIntoConstraints = true
        hostingView.autoresizingMask = [.width, .height]
        hostingView.frame = NSRect(origin: .zero, size: contentRect(forFrameRect: frame).size)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        contentView = hostingView
        invalidateShadow()
        return hostingView
    }

    /// Recomputes the window shadow from the current content (call after the content's shape changes).
    func refreshShadow() {
        contentView?.displayIfNeeded()
        invalidateShadow()
    }

    // MARK: Presentation

    var isPresented: Bool { phase == .presenting || phase == .shown }

    /// Shows the panel on `screen` (default: the screen with the mouse): horizontally centered on the
    /// visible frame, top edge ~22 % below its top, fading/scaling in, and makes it key without
    /// activating the app. Calling it while shown just re-focuses it (moving it if the screen differs).
    func present(on screen: NSScreen?) {
        let target = screen ?? ScreenLocator.screenWithMouse()
        if isPresented, isVisible {
            if let target, self.screen != target, !keepsFrameOnPresent { moveToPresentationPosition(on: target) }
            makeKeyAndOrderFront(nil)
            return
        }
        transitionToken &+= 1
        let token = transitionToken

        let resumingFromDismiss = phase == .dismissing && isVisible
        if !resumingFromDismiss {
            if let target, !keepsFrameOnPresent { moveToPresentationPosition(on: target) }
            alphaValue = 0
        }
        phase = .presenting

        makeKeyAndOrderFront(nil)
        orderFrontRegardless()
        contentView?.layoutSubtreeIfNeeded()
        if !resumingFromDismiss { runAppearScale() }
        invalidateShadow()

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = fadeInDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.transitionToken == token else { return }
                self.phase = .shown
                self.refreshShadow()
            }
        })
        // SwiftUI renders the first frame asynchronously — refresh the shadow once it has.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.transitionToken == token else { return }
                self.refreshShadow()
            }
        }
    }

    /// Hides the panel (fade out ~0.1 s, then `orderOut`). Safe to call repeatedly or from `onResignKey`.
    func dismiss(animated: Bool) {
        guard !isOrderingOut else { return }
        switch phase {
        case .hidden:
            if isVisible { finishDismiss() }
            return
        case .dismissing where animated:
            return
        default:
            break
        }
        transitionToken &+= 1
        let token = transitionToken

        guard animated, isVisible, fadeOutDuration > 0 else {
            finishDismiss()
            return
        }
        phase = .dismissing
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = fadeOutDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.transitionToken == token else { return }
                self.finishDismiss()
            }
        })
    }

    private func finishDismiss() {
        phase = .hidden
        isOrderingOut = true
        orderOut(nil)
        isOrderingOut = false
        alphaValue = 1
        contentView?.layer?.removeAnimation(forKey: Self.scaleAnimationKey)
    }

    private func moveToPresentationPosition(on screen: NSScreen) {
        let origin = Self.presentationOrigin(size: frame.size, visibleFrame: screen.visibleFrame, topOffsetFraction: topOffsetFraction)
        setFrameOrigin(origin)
    }

    /// Scales the content layer from `appearScale` to 1 around its center. Presentation-only
    /// (the model transform stays identity), so AppKit/SwiftUI layout is unaffected.
    private func runAppearScale() {
        guard appearScale > 0, appearScale < 1,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let layer = contentView?.layer else { return }
        let bounds = layer.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        // Layer-backed views anchor at (0, 0): scale about the center explicitly.
        let toCenter = CATransform3DMakeTranslation(-bounds.midX, -bounds.midY, 0)
        let scale = CATransform3DMakeScale(appearScale, appearScale, 1)
        let back = CATransform3DMakeTranslation(bounds.midX, bounds.midY, 0)
        let from = CATransform3DConcat(CATransform3DConcat(toCenter, scale), back)

        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = NSValue(caTransform3D: from)
        animation.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        animation.duration = 0.2
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
        animation.isRemovedOnCompletion = true
        layer.add(animation, forKey: Self.scaleAnimationKey)
    }

    /// Origin that centers a panel of `size` horizontally in `visibleFrame` with its top edge at
    /// `topOffsetFraction` of the height below the top, kept on screen and pixel-aligned.
    static func presentationOrigin(size: NSSize, visibleFrame: NSRect, topOffsetFraction: CGFloat = 0.22) -> NSPoint {
        let fraction = min(max(topOffsetFraction, 0), 1)
        var x = visibleFrame.midX - size.width / 2
        if size.width <= visibleFrame.width {
            x = min(max(x, visibleFrame.minX), visibleFrame.maxX - size.width)
        }
        let top = visibleFrame.maxY - visibleFrame.height * fraction
        var y = top - size.height
        if size.height <= visibleFrame.height {
            y = min(max(y, visibleFrame.minY), visibleFrame.maxY - size.height)
        } else {
            y = visibleFrame.maxY - size.height
        }
        return NSPoint(x: x.rounded(), y: y.rounded())
    }
}
