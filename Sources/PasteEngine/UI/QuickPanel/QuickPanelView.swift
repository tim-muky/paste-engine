import AppKit
import SwiftUI

/// The Quick Panel: Spotlight-style floating glass panel (⇧⌘V clipboard, ⌃⌘P prompts).
///
/// Hosted by `WindowManager` in a `FloatingPanel` of `WindowManager.panelSize` (780 × 500). The view
/// stays alive while the panel is hidden, so it reacts to `state.openCount` (focus search, select the
/// first row, scroll to top) instead of `onAppear`.
struct QuickPanelView: View {
    let model: AppModel
    let state: QuickPanelState

    @State private var controller: QuickPanelController
    @FocusState private var focus: QuickPanelFocus?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: AppModel, state: QuickPanelState) {
        self.model = model
        self.state = state
        _controller = State(initialValue: QuickPanelController(model: model, state: state))
    }

    var body: some View {
        VStack(spacing: 0) {
            QuickPanelHeader(controller: controller, focus: $focus)
            QuickPanelChipBar(controller: controller)
            HairlineDivider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HairlineDivider()
            QuickPanelFooter(controller: controller)
        }
        .frame(width: Theme.Size.quickPanel.width, height: Theme.Size.quickPanel.height)
        .background { surface }
        .clipShape(panelShape)
        .overlay { rim }
        .environment(\.controlActiveState, .key)
        .onAppear {
            controller.installKeyMonitor()
            controller.viewDidAppear()
        }
        .onDisappear { controller.removeKeyMonitor() }
        .onChange(of: state.openCount) { _, _ in controller.panelDidOpen() }
        .onChange(of: state.isVisible) { _, visible in
            if !visible { controller.panelDidHide() }
        }
        .onChange(of: state.fillingPromptID) { _, id in
            if id == nil { controller.fillDidEnd() }
        }
        .onChange(of: focus) { _, newValue in controller.focusDidChange(to: newValue) }
        .onChange(of: controller.focusToken) { _, _ in focus = controller.focusRequest }
        .onChange(of: model.phase) { _, phase in
            if phase == .unlocked {
                controller.reconcileSelection()
                controller.requestFocus(.search)
            } else {
                controller.dropVaultState()
            }
        }
    }

    private var panelShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
    }

    // MARK: Content by vault phase

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .unlocked:
            unlockedContent
        case .locked, .unlocking:
            QuickPanelLockedView(model: model, isUnlocking: model.phase == .unlocking)
        case let .failed(message):
            QuickPanelFailedView(model: model, message: message)
        case .starting:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var unlockedContent: some View {
        ZStack {
            switch state.tab {
            case .clipboard:
                QuickPanelClipboardPane(controller: controller, focus: $focus)
                    .transition(.opacity)
            case .prompts:
                QuickPanelPromptsPane(controller: controller, focus: $focus)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : Theme.Motion.snappy, value: state.tab)
    }

    // MARK: Surface

    /// Liquid Glass, plus a faint tint so text stays legible over busy or bright wallpapers.
    /// The glass sits *behind* the content (not around it): content inside a glass effect gets
    /// backdrop-adaptive vibrancy, which can flip label colors against the panel's own tint.
    private var surface: some View {
        ZStack {
            if SnapshotRunner.isEnabled {
                // Offscreen renders can't sample a backdrop for glass (it comes out opaque black);
                // approximate the frosted panel with a denser tint so snapshots stay representative.
                panelShape.fill(colorScheme == .dark ? Color(white: 0.12).opacity(0.80) : Color.white.opacity(0.72))
            } else {
                Color.clear.glassEffect(.regular, in: panelShape)
                panelShape.fill(colorScheme == .dark ? Color.black.opacity(0.34) : Color.white.opacity(0.55))
            }
            // Soft top sheen: lifts the header like light falling on glass.
            panelShape.fill(LinearGradient(
                colors: [Color.white.opacity(colorScheme == .dark ? 0.035 : 0.25), .clear],
                startPoint: .top, endPoint: .init(x: 0.5, y: 0.35)))
        }
    }

    /// 0.5 pt rim: brighter at the top edge in dark mode, a quiet line in light mode.
    private var rim: some View {
        panelShape
            .strokeBorder(
                LinearGradient(
                    colors: colorScheme == .dark
                        ? [Color.white.opacity(0.22), Color.white.opacity(0.07)]
                        : [Color.black.opacity(0.10), Color.black.opacity(0.14)],
                    startPoint: .top, endPoint: .bottom),
                lineWidth: Theme.Size.hairlineWidth)
            .allowsHitTesting(false)
    }
}

// MARK: - Clipboard pane (list | preview)

struct QuickPanelClipboardPane: View {
    let controller: QuickPanelController
    var focus: FocusState<QuickPanelFocus?>.Binding

    private var model: AppModel { controller.model }
    private var state: QuickPanelState { controller.state }

    var body: some View {
        let sections = controller.clipSections()
        let ids = sections.flatMap { $0.items.map(\.id) }
        Group {
            if sections.isEmpty {
                QuickPanelClipEmptyState(controller: controller)
            } else {
                HStack(spacing: 0) {
                    QuickPanelClipList(controller: controller, sections: sections)
                        .frame(width: QuickPanelMetrics.listWidth)
                    HairlineDivider(axis: .vertical)
                    QuickPanelClipDetail(controller: controller, focus: focus)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onChange(of: ids) { _, _ in controller.reconcileSelection() }
        .onChange(of: resetKey) { _, _ in controller.resultsDidReset() }
        .onAppear { controller.reconcileSelection() }
    }

    private var resetKey: String { "\(state.clipFilter.rawValue)|\(controller.trimmedQuery)" }
}

/// Right side of the clipboard pane: the selected clip's preview.
private struct QuickPanelClipDetail: View {
    let controller: QuickPanelController
    var focus: FocusState<QuickPanelFocus?>.Binding

    var body: some View {
        if let clip = controller.selectedClip {
            // Instant swap (crisp under key repeat, like Spotlight).
            QuickPanelClipPreview(controller: controller, clip: clip, focus: focus)
                .id(clip.id)
                .transition(.identity)
        } else {
            Color.clear
        }
    }
}

// MARK: - Prompts pane (list | preview or fill form)

struct QuickPanelPromptsPane: View {
    let controller: QuickPanelController
    var focus: FocusState<QuickPanelFocus?>.Binding
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var model: AppModel { controller.model }
    private var state: QuickPanelState { controller.state }

    var body: some View {
        let prompts = controller.visiblePrompts()
        let suggestions = controller.visibleSuggestions()
        let ids = prompts.map(\.id)
        Group {
            if prompts.isEmpty && suggestions.isEmpty {
                QuickPanelPromptEmptyState(controller: controller)
            } else {
                HStack(spacing: 0) {
                    QuickPanelPromptList(controller: controller, prompts: prompts, suggestions: suggestions)
                        .frame(width: QuickPanelMetrics.listWidth)
                    HairlineDivider(axis: .vertical)
                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onChange(of: ids) { _, _ in controller.reconcileSelection() }
        .onChange(of: resetKey) { _, _ in controller.resultsDidReset() }
        .onAppear { controller.reconcileSelection() }
    }

    @ViewBuilder
    private var detail: some View {
        ZStack {
            if let prompt = controller.fillingPrompt {
                QuickPanelFillForm(controller: controller, prompt: prompt, focus: focus)
                    .id("fill-\(prompt.id)")
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 12)))
            } else if let prompt = controller.selectedPrompt {
                QuickPanelPromptPreview(controller: controller, prompt: prompt)
                    .id(prompt.id)
                    .transition(.identity)
            } else if let suggestion = controller.visibleSuggestions().first {
                QuickPanelSuggestionPreview(controller: controller, clip: suggestion)
            }
        }
    }

    private var resetKey: String {
        let filter: String
        switch state.promptFilter {
        case .all: filter = "all"
        case .favorites: filter = "fav"
        case .recent: filter = "recent"
        case let .collection(id): filter = id.uuidString
        case let .tag(tag): filter = "tag:\(tag)"
        }
        return "\(filter)|\(controller.trimmedQuery)"
    }
}
