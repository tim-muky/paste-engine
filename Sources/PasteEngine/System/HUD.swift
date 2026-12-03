import AppKit
import Observation
import SwiftUI

/// Transient confirmation ("Pasted into Safari", "Copied — press ⌘V"): a Liquid Glass capsule near
/// the bottom-center of the screen with the mouse. Click-through, never takes focus, auto-hides
/// after ~1.4 s; a new message replaces the current one and restarts the timer.
@MainActor
enum HUD {
    /// How long a message stays fully visible.
    nonisolated static let displayDuration: TimeInterval = 1.4
    /// Capsule center height above the bottom of the visible frame, as a fraction of its height.
    nonisolated static let bottomOffsetFraction: CGFloat = 0.14
    /// The (transparent) panel hosting the capsule; larger than the capsule so glass/shadow never clip.
    nonisolated static let panelSize = NSSize(width: 640, height: 104)

    static func show(_ message: String, systemImage: String) {
        HUDPresenter.shared.show(message: message, systemImage: systemImage, duration: displayDuration)
    }

    /// A message that needs longer to read (a one-time hint): stays up for `duration` seconds.
    static func show(_ message: String, systemImage: String, duration: TimeInterval) {
        HUDPresenter.shared.show(message: message, systemImage: systemImage, duration: max(displayDuration, duration))
    }

    /// Hides the current message early (no-op when nothing is shown).
    static func hide() {
        HUDPresenter.shared.hide(animated: true)
    }

    /// Frame of the HUD panel on a screen with the given visible frame.
    static func panelFrame(visibleFrame: NSRect, panelSize: NSSize = HUD.panelSize) -> NSRect {
        let width = min(panelSize.width, max(visibleFrame.width - 32, 120))
        let height = panelSize.height
        let centerY = visibleFrame.minY + visibleFrame.height * bottomOffsetFraction
        let x = (visibleFrame.midX - width / 2).rounded()
        let y = max(visibleFrame.minY, (centerY - height / 2).rounded())
        return NSRect(x: x, y: y, width: width, height: height)
    }

    /// The capsule itself, fully visible — for previews and tests.
    static func capsule(message: String, systemImage: String) -> some View {
        HUDCapsuleView(message: message, systemImage: systemImage)
    }
}

// MARK: - Presenter

@MainActor @Observable
private final class HUDModel {
    var message = ""
    var systemImage = "checkmark.circle.fill"
    var isVisible = false
}

@MainActor
private final class HUDPresenter {
    static let shared = HUDPresenter()

    private let model = HUDModel()
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?
    private var generation = 0

    func show(message: String, systemImage: String, duration: TimeInterval) {
        generation &+= 1
        let current = generation
        hideTask?.cancel()

        let panel = self.panel ?? makePanel()
        if let screen = ScreenLocator.screenWithMouse() {
            panel.setFrame(HUD.panelFrame(visibleFrame: screen.visibleFrame), display: false)
        }

        if panel.isVisible, model.isVisible {
            // Replace in place: quick cross-fade of text/symbol, timer restarts below.
            withAnimation(.snappy(duration: 0.2)) {
                model.message = message
                model.systemImage = systemImage
            }
        } else {
            model.message = message
            model.systemImage = systemImage
            model.isVisible = false
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            panel.contentView?.layoutSubtreeIfNeeded()
            // Let SwiftUI commit the hidden state first so the entrance animates.
            Task { @MainActor [weak self] in
                guard let self, self.generation == current else { return }
                withAnimation(.snappy(duration: 0.24)) { self.model.isVisible = true }
            }
        }
        announce(message)

        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled, let self, self.generation == current else { return }
            self.hide(animated: true)
        }
    }

    func hide(animated: Bool) {
        generation &+= 1
        let current = generation
        hideTask?.cancel()
        hideTask = nil
        guard let panel, panel.isVisible else { return }
        guard animated else {
            model.isVisible = false
            panel.orderOut(nil)
            return
        }
        withAnimation(.easeOut(duration: 0.2)) { model.isVisible = false }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(260))
            guard let self, self.generation == current else { return }
            self.panel?.orderOut(nil)
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: HUD.panelSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false          // the glass capsule draws its own depth
        panel.hidesOnDeactivate = false  // our app is usually not active
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let hostingView = NSHostingView(rootView: HUDRootView(model: model))
        hostingView.sizingOptions = []
        hostingView.autoresizingMask = [.width, .height]
        hostingView.frame = NSRect(origin: .zero, size: HUD.panelSize)
        panel.contentView = hostingView
        self.panel = panel
        return panel
    }

    /// VoiceOver users get the message spoken (the panel itself is not focusable).
    private func announce(_ message: String) {
        NSAccessibility.post(
            element: NSApplication.shared,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
    }
}

// MARK: - Views

private struct HUDRootView: View {
    let model: HUDModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HUDCapsuleView(message: model.message, systemImage: model.systemImage)
            .scaleEffect(model.isVisible || reduceMotion ? 1 : 0.9)
            .opacity(model.isVisible ? 1 : 0)
            .frame(maxWidth: 560)   // long messages truncate; the capsule still hugs short ones
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
    }
}

private struct HUDCapsuleView: View {
    let message: String
    let systemImage: String

    /// Messages longer than one comfortable line (a one-time hint) wrap onto two lines in a rounded
    /// rectangle instead of being truncated in a capsule.
    private var isLong: Bool { message.count > 64 }

    var body: some View {
        HStack(spacing: isLong ? 10 : 8) {
            Image(systemName: systemImage)
                .font(.system(size: isLong ? 16 : 14, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .contentTransition(.symbolEffect(.replace))
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(isLong ? 2 : 1)
                .truncationMode(.middle)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: isLong)
                .contentTransition(.opacity)
        }
        .foregroundStyle(.primary)
        .padding(.vertical, isLong ? 11 : 10)
        .padding(.horizontal, isLong ? 18 : 16)
        .frame(maxWidth: isLong ? 460 : nil)
        .glassEffect(.regular, in: isLong ? AnyShape(RoundedRectangle(cornerRadius: 20, style: .continuous)) : AnyShape(Capsule()))
        .accessibilityElement(children: .combine)
    }
}
