import SwiftUI

// MARK: - Prompt preview

/// Right pane of the prompts tab: title, collection + tags, highlighted template, variables, actions.
struct QuickPanelPromptPreview: View {
    let controller: QuickPanelController
    let prompt: Prompt

    private var model: AppModel { controller.model }

    var body: some View {
        let collection = model.prompts.collection(prompt.collectionID)
        let variables = PromptTemplate.variables(in: prompt.body)
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            header(collection: collection)

            ScrollView(.vertical) {
                TemplateHighlightedText(prompt.body, font: Theme.Typography.preview)
                    .lineSpacing(3.5)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .mask(QuickPanelBottomFade())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .cardBackground()

            if !variables.isEmpty {
                QuickPanelVariableSummary(variables: variables)
            }

            actions(needsFill: variables.contains { !$0.isBuiltin })

            HairlineDivider()
            meta
        }
        .padding(.horizontal, QuickPanelMetrics.previewPadding)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    // MARK: Header

    private func header(collection: PromptCollection?) -> some View {
        HStack(alignment: .center, spacing: Theme.Spacing.m) {
            IconTile(systemName: collection?.systemImage ?? "sparkles",
                     tint: collection?.color.color ?? Theme.promptAccent, size: 36)
            VStack(alignment: .leading, spacing: 5) {
                Text(prompt.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                // A tag that only repeats the collection's name (older libraries, imports) isn't shown twice.
                let visibleTags = PromptIntelligence.tags(prompt.tags, excludingCollectionNamed: collection?.name)
                HStack(spacing: 5) {
                    if let collection {
                        TagChip(collection.name, tint: collection.color.color)
                    }
                    ForEach(visibleTags.prefix(3), id: \.self) { tag in
                        TagChip(tag)
                    }
                    if visibleTags.count > 3 {
                        Text("+\(visibleTags.count - 3)")
                            .font(Theme.Typography.pill)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(height: Theme.Size.pillHeight)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button { controller.toggleFavorite(prompt) } label: {
                Label(prompt.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                      systemImage: prompt.isFavorite ? "star.fill" : "star")
            }
            .buttonStyle(.hoverIcon(size: 26, tint: prompt.isFavorite ? .orange : nil))
            .labelStyle(.iconOnly)
            .help(prompt.isFavorite ? "Unfavorite  ⌘P" : "Favorite  ⌘P")
        }
    }

    // MARK: Actions

    private func actions(needsFill: Bool) -> some View {
        let target = model.preferences.defaultAITarget
        return HStack(spacing: Theme.Spacing.s) {
            Button { controller.primaryAction(for: prompt) } label: {
                Label(needsFill ? "Fill In" : controller.title(for: .paste),
                      systemImage: needsFill ? "character.cursor.ibeam" : "arrow.turn.down.left")
            }
            .buttonStyle(.filledPrompt)
            .help(needsFill ? "Fill in the blanks  ↩" : "\(controller.title(for: .paste))  ↩")

            // With variables, Copy / Open in … open the fill form first, with that action preset.
            Button { controller.perform(.copy, on: prompt) } label: {
                Label(needsFill ? "Copy…" : "Copy", systemImage: "doc.on.doc")
            }
            .buttonStyle(.subtle)
            .help(needsFill ? "Fill in the blanks, then copy  ⌘↩" : "Copy  ⌘↩")

            QuickPanelAIButton(target: target, asksFirst: needsFill) { item in
                controller.perform(.openInAI(item), on: prompt)
            }
            .help(needsFill ? "Fill in the blanks, then open in \(target.title)  ⌥↩" : "Open in \(target.title)  ⌥↩")

            Spacer(minLength: 0)

            Button { controller.edit(prompt) } label: { Label("Edit", systemImage: "square.and.pencil") }
                .buttonStyle(.subtle)
                .help("Edit in Library  ⌘E")
        }
    }

    // MARK: Meta

    private var meta: some View {
        let _ = controller.state.openCount
        var parts: [String] = []
        if prompt.useCount > 0 {
            parts.append("Used \(prompt.useCount)×")
        } else {
            parts.append("Never used")
        }
        if let last = prompt.lastUsedAt { parts.append("Last used \(RelativeTime.ago(last))") }
        parts.append("Edited \(RelativeTime.ago(prompt.updatedAt))")
        return HStack(spacing: 6) {
            QuickPanelDotLine(parts: parts)
            Spacer(minLength: 0)
            Text(Formatters.count(prompt.body.count, unit: "char"))
        }
        .font(Theme.Typography.metadataLabel.monospacedDigit())
        .foregroundStyle(.secondary)
        .frame(height: 18)
    }
}

/// Soft fade at the bottom edge of a scrolling card so cut-off lines read as "more below".
struct QuickPanelBottomFade: View {
    var height: CGFloat = 18

    var body: some View {
        VStack(spacing: 0) {
            Color.black
            LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: height)
        }
    }
}

// MARK: - Variable summary

/// "Variables: [Clipboard] [Audience] [Tone ▾]" — built-ins quiet, user variables in the prompt accent.
struct QuickPanelVariableSummary: View {
    let variables: [PromptVariable]

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
            Text("Variables")
                .font(Theme.Typography.sectionHeader)
                .foregroundStyle(.secondary)
                .fixedSize()
            QuickPanelFlowLayout(spacing: 5, lineSpacing: 5) {
                ForEach(variables.prefix(8)) { variable in
                    QuickPanelVariableChip(variable: variable)
                }
                if variables.count > 8 {
                    Text("+\(variables.count - 8)")
                        .font(Theme.Typography.pill)
                        .foregroundStyle(.secondary)
                        .frame(height: Theme.Size.pillHeight)
                }
            }
        }
    }
}

struct QuickPanelVariableChip: View {
    let variable: PromptVariable

    var body: some View {
        let tint: Color = variable.isBuiltin ? .secondary : Theme.promptAccent
        HStack(spacing: 3) {
            if let builtin = variable.builtin {
                Image(systemName: builtin.systemImage)
                    .font(.system(size: 9, weight: .semibold))
            }
            Text(variable.builtin?.displayName ?? variable.displayName)
                .lineLimit(1)
            if variable.isChoice {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 7.5, weight: .bold))
                    .opacity(0.8)
            }
        }
        .font(Theme.Typography.pill)
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .frame(height: Theme.Size.pillHeight)
        .background(Capsule(style: .continuous).fill(tint.opacity(variable.isBuiltin ? 0.08 : 0.12)))
        .overlay(Capsule(style: .continuous).strokeBorder(tint.opacity(0.16), lineWidth: 0.5))
        .fixedSize()
        .help(variable.builtin?.explanation ?? (variable.isChoice
            ? "Choose: \(variable.options.joined(separator: ", "))"
            : "You fill this in"))
    }
}
