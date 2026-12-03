import SwiftUI

// MARK: - Prompt list

/// Left column of the prompts tab: "Suggested from your clipboard" (when present) and the prompts.
struct QuickPanelPromptList: View {
    let controller: QuickPanelController
    let prompts: [Prompt]
    let suggestions: [ClipItem]

    @Namespace private var selectionNamespace

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id(QuickPanelScrollAnchor.top)
                    if !suggestions.isEmpty {
                        QuickPanelSuggestionsCard(controller: controller, suggestions: suggestions)
                            .padding(.top, Theme.Spacing.s)
                            .padding(.bottom, Theme.Spacing.xs)
                    }
                    if !prompts.isEmpty {
                        QuickPanelSectionHeader(title: controller.promptSectionTitle, count: prompts.count)
                        ForEach(Array(prompts.enumerated()), id: \.element.id) { index, prompt in
                            QuickPanelPromptRow(controller: controller, prompt: prompt, index: index,
                                                namespace: selectionNamespace)
                                .id(prompt.id)
                        }
                    }
                }
                .padding(.horizontal, QuickPanelMetrics.containerInset)
                .padding(.top, 2)
                .padding(.bottom, Theme.Spacing.s)
            }
            .background {
                QuickPanelScrollFollower(proxy: proxy, controller: controller) { $0.state.selectedPromptID }
            }
        }
    }
}

// MARK: - Prompt row

/// 44 pt prompt row: collection tile, title + snippet, favorite star, variable count, ⌘N.
struct QuickPanelPromptRow: View {
    let controller: QuickPanelController
    let prompt: Prompt
    let index: Int
    let namespace: Namespace.ID

    private var state: QuickPanelState { controller.state }

    var body: some View {
        let isSelected = state.selectedPromptID == prompt.id
        let collection = controller.model.prompts.collection(prompt.collectionID)
        let variableCount = QuickPanelController.userVariables(in: prompt.body).count
        HStack(spacing: 10) {
            IconTile(systemName: collection?.systemImage ?? "sparkles",
                     tint: collection?.color.color ?? Theme.promptAccent,
                     size: Theme.Size.iconTile)
                .padding(.trailing, 1)

            VStack(alignment: .leading, spacing: 1) {
                Text(QuickPanelHighlighter.highlight(prompt.title, query: controller.trimmedQuery, tint: Theme.promptAccent))
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .lineLimit(1)
                Text(prompt.snippet)
                    .font(Theme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Fixed trailing slots so stars, badges and keycaps line up from row to row; the ⌘N keycap
            // sits in the same column as on the Clipboard tab.
            HStack(spacing: 6) {
                if variableCount > 0 {
                    QuickPanelVariableCountBadge(count: variableCount)
                }
                Image(systemName: "star.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.orange)
                    .frame(width: 12)
                    .opacity(prompt.isFavorite ? 1 : 0)
                    .accessibilityHidden(!prompt.isFavorite)
                    .accessibilityLabel(Text("Favorite"))
                if index < 9 {
                    KeyCap("⌘\(index + 1)")
                        .opacity(isSelected ? 1 : 0.6)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.horizontal, QuickPanelMetrics.contentInset - QuickPanelMetrics.containerInset)
        .frame(height: QuickPanelMetrics.rowHeight)
        .quickPanelRowChrome(isSelected: isSelected, namespace: namespace)
        .quickPanelClickActions(
            select: { controller.select(prompt: prompt.id) },
            doubleAction: { controller.primaryAction(for: prompt) }
        )
        .contextMenu { QuickPanelPromptMenu(controller: controller, prompt: prompt) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(prompt.title))
        .accessibilityValue(Text(variableCount > 0 ? "\(Formatters.count(variableCount, unit: "variable")) to fill in. \(prompt.snippet)" : prompt.snippet))
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityHint(index < 9 ? Text("Command \(index + 1)") : Text(""))
        .accessibilityAction { controller.select(prompt: prompt.id) }
        .accessibilityAction(named: Text(variableCount > 0 ? "Fill In" : "Paste")) { controller.primaryAction(for: prompt) }
        .accessibilityAction(named: Text(variableCount > 0 ? "Fill In and Copy" : "Copy")) {
            controller.perform(.copy, on: prompt)
        }
    }
}

/// "{} 3" — how many variables a prompt asks for (same badge as the Library's prompt rows).
struct QuickPanelVariableCountBadge: View {
    let count: Int

    var body: some View {
        InlineBadge("\(count)", tint: Theme.promptAccent, systemImage: "curlybraces")
            .help(Formatters.count(count, unit: "variable") + " to fill in")
            .accessibilityLabel(Text(Formatters.count(count, unit: "variable")))
    }
}

struct QuickPanelPromptMenu: View {
    let controller: QuickPanelController
    let prompt: Prompt

    var body: some View {
        // With variables every action opens the fill form first (with that action preset): "…".
        let needsFill = QuickPanelController.needsFill(prompt)
        let more = needsFill ? "…" : ""
        Button { controller.primaryAction(for: prompt) } label: {
            Label(needsFill ? "Fill In…" : "Paste", systemImage: needsFill ? "character.cursor.ibeam" : "arrow.turn.down.left")
        }
        Button { controller.perform(.copy, on: prompt) } label: { Label("Copy" + more, systemImage: "doc.on.doc") }
        Menu {
            ForEach(QuickPanelAITargets.ordered(default: controller.model.preferences.defaultAITarget)) { target in
                Button { controller.perform(.openInAI(target), on: prompt) } label: {
                    Label(target.title + more, systemImage: target.systemImage)
                }
            }
        } label: {
            Label("Open in AI", systemImage: "arrow.up.forward.app")
        }
        Divider()
        Button { controller.toggleFavorite(prompt) } label: {
            Label(prompt.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                  systemImage: prompt.isFavorite ? "star.slash" : "star")
        }
        Button { controller.edit(prompt) } label: { Label("Edit in Library", systemImage: "square.and.pencil") }
    }
}

enum QuickPanelAITargets {
    /// Default target first, then the rest in their natural order.
    static func ordered(default target: AITarget) -> [AITarget] {
        [target] + AITarget.allCases.filter { $0 != target }
    }
}

// MARK: - Suggestions

/// Tinted card with clipboard texts that look like prompts, each with Save (⌘S on the first) / Dismiss.
struct QuickPanelSuggestionsCard: View {
    let controller: QuickPanelController
    let suggestions: [ClipItem]

    var body: some View {
        let total = controller.model.clips.suggestions.count
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Theme.promptAccent)
                Text("Suggested from your clipboard")
                    .font(Theme.Typography.sectionHeader)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if total > suggestions.count {
                    Button("\(total - suggestions.count) more") {
                        controller.model.windows.showLibrary(.suggestions)
                    }
                    .buttonStyle(.plain)
                    .font(Theme.Typography.sectionHeader)
                    .foregroundStyle(Theme.promptAccent)
                }
            }
            .padding(.horizontal, QuickPanelMetrics.contentInset - QuickPanelMetrics.containerInset)
            .frame(height: 26)

            ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, clip in
                QuickPanelSuggestionRow(controller: controller, clip: clip, isFirst: index == 0)
            }
        }
        .padding(.bottom, 4)
        .background {
            RoundedRectangle(cornerRadius: Theme.Radius.row + 2, style: .continuous)
                .fill(Theme.promptAccent.opacity(0.07))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row + 2, style: .continuous)
                    .strokeBorder(Theme.promptAccent.opacity(0.16), lineWidth: 0.5))
        }
    }
}

private struct QuickPanelSuggestionRow: View {
    let controller: QuickPanelController
    let clip: ClipItem
    let isFirst: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            IconTile(systemName: "sparkles", tint: Theme.promptAccent, size: Theme.Size.iconTile)
                .padding(.trailing, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(PromptStore.promptTitle(for: clip))  // the title it is saved with
                    .font(.system(size: 13))
                    .lineLimit(1)
                HStack(spacing: 10) {
                    QuickPanelDotLine(parts: [QuickPanelClipFormat.appName(for: clip), RelativeTime.short(clip.lastUsedAt)]
                        .compactMap { $0 })
                        .font(Theme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    QuickPanelLinkButton(title: "Dismiss", shortcut: nil, tint: .secondary) {
                        controller.dismissSuggestion(clip)
                    }
                    QuickPanelLinkButton(title: "Save", shortcut: isFirst ? "⌘S" : nil, tint: Theme.promptAccent) {
                        controller.saveSuggestion(clip)
                    }
                    .help("Save to Prompts — titled, tagged and filed automatically")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, QuickPanelMetrics.contentInset - QuickPanelMetrics.containerInset)
        .padding(.trailing, 10)
        .padding(.vertical, 7)
        .accessibilityElement(children: .contain)
    }
}

/// Compact text button ("Save ⌘S", "Dismiss") that brightens on hover.
struct QuickPanelLinkButton: View {
    let title: String
    let shortcut: String?
    let tint: Color
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(title).font(.system(size: 11, weight: .semibold))
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .opacity(0.7)
                }
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(Capsule(style: .continuous).fill(tint.opacity(isHovered ? 0.14 : 0)))
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .fixedSize()
        .padding(.horizontal, -6)
        .onHover { hovering in withAnimation(Theme.Motion.hover) { isHovered = hovering } }
    }
}

/// Shown in the right pane when the only thing in the prompts tab is a suggestion.
struct QuickPanelSuggestionPreview: View {
    let controller: QuickPanelController
    let clip: ClipItem

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack(spacing: Theme.Spacing.s) {
                Text(PromptStore.promptTitle(for: clip))
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                InlineBadge("Suggested", tint: Theme.promptAccent, systemImage: "sparkle")
            }
            ScrollView {
                TemplateHighlightedText(PromptIntelligence.normalizePlaceholders(clip.text ?? ""),
                                        font: Theme.Typography.preview)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .cardBackground()
            HStack {
                Button { controller.saveSuggestion(clip) } label: { Label("Save to Prompts", systemImage: "sparkles") }
                    .buttonStyle(.filledPrompt)
                Button("Dismiss") { controller.dismissSuggestion(clip) }
                    .buttonStyle(.subtle)
                Spacer()
            }
        }
        .padding(.horizontal, QuickPanelMetrics.previewPadding)
        .padding(.vertical, 14)
    }
}
