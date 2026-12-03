import SwiftUI

// MARK: - Footer

/// 34 pt footer: context-aware keyboard hints, permission nudges (amber) and the tab-switch hint.
struct QuickPanelFooter: View {
    let controller: QuickPanelController

    private var model: AppModel { controller.model }
    private var state: QuickPanelState { controller.state }

    private struct Hint: Identifiable {
        let keys: [String]
        let label: String
        var id: String { keys.joined() + label }
    }

    var body: some View {
        let hints = leadingHints
        HStack(spacing: Theme.Spacing.m) {
            // Drop the least important hints first when space runs out.
            ViewThatFits(in: .horizontal) {
                ForEach((1...max(hints.count, 1)).reversed(), id: \.self) { count in
                    hintRow(Array(hints.prefix(count)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            nudge
            if let trailing = trailingHint {
                ShortcutHint(keys: trailing.keys, label: trailing.label)
            }
        }
        .padding(.leading, QuickPanelMetrics.contentInset)
        .padding(.trailing, 16)
        .frame(height: Theme.Size.footer)
        .animation(Theme.Motion.hover, value: hints.map(\.id))
    }

    private func hintRow(_ hints: [Hint]) -> some View {
        HStack(spacing: 14) {
            ForEach(hints) { hint in
                ShortcutHint(keys: hint.keys, label: hint.label)
            }
        }
        .fixedSize()
    }

    // MARK: Hints by context

    private var leadingHints: [Hint] {
        guard model.phase == .unlocked else {
            return model.phase == .locked ? [Hint(keys: ["↩"], label: "Unlock")] : []
        }
        if controller.renamingClipID != nil {
            return [Hint(keys: ["↩"], label: "Save Title"), Hint(keys: ["Esc"], label: "Cancel")]
        }
        if let prompt = controller.fillingPrompt {
            let action = controller.fillAction
            let isLast = controller.isActiveFieldLast
            var hints: [Hint] = []
            if controller.activeVariable?.isChoice == true {
                hints.append(Hint(keys: ["←", "→"], label: "Choose"))
            }
            // ↩ on the last field runs the action that opened the form (Paste, Copy or Open in …).
            hints.append(Hint(keys: ["↩"], label: isLast ? controller.title(for: action) : "Next"))
            if QuickPanelController.userVariables(in: prompt.body).count > 1 {
                hints.append(Hint(keys: ["⇥"], label: "Next Field"))
            }
            if !(isLast && controller.title(for: action) == "Copy") {
                hints.append(Hint(keys: ["⌘", "↩"], label: "Copy"))
            }
            let openInDefault = controller.title(for: .openInAI(nil))
            if !(isLast && controller.title(for: action) == openInDefault) {
                hints.append(Hint(keys: ["⌥", "↩"], label: openInDefault))
            }
            return hints
        }
        switch state.tab {
        case .clipboard:
            guard let clip = controller.selectedClip else { return [] }
            var hints = [Hint(keys: ["↩"], label: pasteLabel)]
            if QuickPanelController.hasAlternatePaste(clip) {
                hints.append(Hint(keys: ["⇧", "↩"], label: controller.alternatePaste(for: clip).hint))
            }
            hints.append(Hint(keys: ["⌘", "P"], label: clip.isPinned ? "Unpin" : "Pin"))
            if controller.canSaveAsPrompt(clip) {
                hints.append(Hint(keys: ["⌘", "S"], label: "Save as Prompt"))
            }
            hints.append(Hint(keys: ["⌘", "↩"], label: "Copy"))
            return hints
        case .prompts:
            guard let prompt = controller.selectedPrompt else {
                return controller.visibleSuggestions().isEmpty ? [] : [Hint(keys: ["⌘", "S"], label: "Save Suggestion")]
            }
            // With variables, ⌥↩ / ⌘↩ open the fill form first (with that action preset) — hence the "…".
            let more = QuickPanelController.needsFill(prompt) ? "…" : ""
            return [
                Hint(keys: ["↩"], label: more.isEmpty ? pasteLabel : "Fill In"),
                Hint(keys: ["⌥", "↩"], label: controller.title(for: .openInAI(nil)) + more),
                Hint(keys: ["⌘", "↩"], label: "Copy" + more),
                Hint(keys: ["⌘", "P"], label: prompt.isFavorite ? "Unfavorite" : "Favorite"),
            ]
        }
    }

    private var trailingHint: Hint? {
        if state.fillingPromptID != nil, model.phase == .unlocked { return Hint(keys: ["Esc"], label: "Back") }
        if controller.renamingClipID != nil { return nil }
        return Hint(keys: ["⇥"], label: state.tab == .clipboard ? "Prompts" : "Clipboard")
    }

    private var pasteLabel: String {
        // Opened over our own window with no other app to go back to: a pick is only copied.
        guard state.hasPasteTarget else { return "Copy" }
        if model.preferences.autoPaste, model.isAccessibilityTrusted, let app = state.targetAppName, !app.isEmpty {
            return "Paste in \(app)"
        }
        return "Paste"
    }

    // MARK: Nudges

    @ViewBuilder
    private var nudge: some View {
        if model.pasteboardAccess == .alwaysDeny {
            QuickPanelPillButton(title: "Clipboard Access Blocked — Open Settings",
                                 systemImage: "hand.raised.fill") {
                model.openPastePrivacySettings()
            }
            .help("Paste Engine can't see new copies. Allow “Paste from Other Apps” in System Settings.")
        } else if model.preferences.autoPaste, !model.isAccessibilityTrusted {
            QuickPanelPillButton(title: "Enable Auto-Paste", systemImage: "hand.tap.fill") {
                model.requestAccessibility()
            }
            .help("Allow Accessibility so picked items are pasted straight into \(state.targetAppName ?? "the app you were using").")
        }
    }
}
