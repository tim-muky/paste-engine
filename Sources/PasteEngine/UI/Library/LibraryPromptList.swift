import AppKit
import SwiftUI

// MARK: - Prompt list

/// Content column for prompt sections.
struct LibraryPromptList: View {
    let model: AppModel
    let prompts: [Prompt]
    @Binding var selection: UUID?
    @Binding var scrollTarget: UUID?
    let emptyState: LibraryEmptyContent
    let onDelete: (Prompt) -> Void
    let onSelect: (UUID) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            List(selection: $selection) {
                ForEach(prompts) { prompt in
                    LibraryPromptRow(prompt: prompt, collection: model.prompts.collection(prompt.collectionID))
                        .tag(prompt.id)
                        .id(prompt.id)
                        .draggable(prompt.id.uuidString)
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: UUID.self) { ids in
                if let id = ids.first, let prompt = model.prompts.prompt(id) {
                    LibraryPromptMenu(model: model, prompt: prompt, onDelete: onDelete, onSelect: onSelect)
                }
            }
            .onDeleteCommand {
                if let id = selection, let prompt = model.prompts.prompt(id) { onDelete(prompt) }
            }
            .overlay {
                if prompts.isEmpty { emptyState.view }
            }
            .onChange(of: scrollTarget) {
                guard let target = scrollTarget, prompts.contains(where: { $0.id == target }) else { return }
                proxy.scrollTo(target, anchor: .center)
                scrollTarget = nil
            }
        }
    }
}

// MARK: - Row

private struct LibraryPromptRow: View {
    let prompt: Prompt
    let collection: PromptCollection?

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.m) {
            IconTile(systemName: collection?.systemImage ?? "text.bubble",
                     tint: collection?.color.color ?? Theme.promptAccent, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.Spacing.xs) {
                    Text(title)
                        .font(Theme.Typography.rowTitle.weight(.medium))
                        .foregroundStyle(prompt.title.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                    if prompt.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.orange)
                            .accessibilityLabel(Text("Favorite"))
                    }
                    Spacer(minLength: Theme.Spacing.xs)
                    if variableCount > 0 {
                        InlineBadge("\(variableCount)", tint: Theme.promptAccent, systemImage: "curlybraces")
                            .help(Formatters.count(variableCount, unit: "variable"))
                    }
                }
                Text(snippet)
                    .font(Theme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
        .padding(.leading, Theme.Spacing.xxs)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        let trimmed = prompt.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled Prompt" : trimmed
    }

    private var snippet: String {
        let text = prompt.snippet.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? "Empty prompt" : text
    }

    private var variableCount: Int {
        guard PromptTemplate.hasVariables(prompt.body) else { return 0 }
        return PromptTemplate.variables(in: prompt.body).filter { !$0.isBuiltin }.count
    }
}

// MARK: - Actions

@MainActor
enum LibraryPromptActions {
    /// Saves every open editor's draft right now: editors observe `.flushPendingEdits` synchronously
    /// (see `LibraryPromptEditor`), so the store holds the latest text when this returns.
    static func flushPendingEdits() {
        NotificationCenter.default.post(name: .flushPendingEdits, object: nil)
    }

    /// Opens the Quick Panel on this prompt — on its fill form when it has variables to fill, with
    /// `action` as what the form submits.
    static func useInPanel(_ prompt: Prompt, model: AppModel, action: PromptAction = .paste) {
        flushPendingEdits()
        guard let current = model.prompts.prompt(prompt.id) else { return }
        // The panel pastes with ⌘V after it hides, and the Library window becomes key again when it was
        // the active window. End editing first, so a paste that ever lands back in Paste Engine can't type
        // the rendered prompt into this prompt's own text (and autosave it). The paste itself goes to the
        // last other app the user was in (or is only copied when there is none).
        NSApp.keyWindow?.makeFirstResponder(nil)
        model.windows.showPanel(.prompts, preselectPrompt: current.id, fill: hasUserVariables(current),
                                fillAction: action)
    }

    /// Copy / Open in … never send a prompt with blank variables: one that has some opens the panel's
    /// fill form with that action preset instead.
    static func copy(_ prompt: Prompt, model: AppModel) {
        flushPendingEdits()
        let current = model.prompts.prompt(prompt.id) ?? prompt
        if hasUserVariables(current) {
            useInPanel(current, model: model, action: .copy)
        } else {
            Task { await model.run(current, action: .copy) }
        }
    }

    static func openInAI(_ prompt: Prompt, target: AITarget, model: AppModel) {
        flushPendingEdits()
        let current = model.prompts.prompt(prompt.id) ?? prompt
        if hasUserVariables(current) {
            useInPanel(current, model: model, action: .openInAI(target))
        } else {
            Task { await model.run(current, action: .openInAI(target)) }
        }
    }

    private static func hasUserVariables(_ prompt: Prompt) -> Bool {
        PromptTemplate.variables(in: prompt.body).contains { !$0.isBuiltin }
    }

    static func move(_ prompt: Prompt, to collectionID: UUID?, model: AppModel) {
        guard var current = model.prompts.prompt(prompt.id), current.collectionID != collectionID else { return }
        current.collectionID = collectionID
        model.prompts.save(current)
    }
}

// MARK: - Context menu

struct LibraryPromptMenu: View {
    let model: AppModel
    let prompt: Prompt
    let onDelete: (Prompt) -> Void
    let onSelect: (UUID) -> Void

    var body: some View {
        Button("Use in Panel", systemImage: "rectangle.and.text.magnifyingglass") {
            LibraryPromptActions.useInPanel(prompt, model: model)
        }
        Button("Copy", systemImage: "doc.on.doc") { LibraryPromptActions.copy(prompt, model: model) }
        Menu("Open in", systemImage: "arrow.up.forward.app") {
            ForEach(AITarget.allCases) { target in
                Button(target.title, systemImage: target.systemImage) {
                    LibraryPromptActions.openInAI(prompt, target: target, model: model)
                }
            }
        }
        Divider()
        Button("Duplicate", systemImage: "plus.square.on.square") {
            if let copy = model.prompts.duplicate(prompt.id) { onSelect(copy.id) }
        }
        Button(prompt.isFavorite ? "Remove from Favorites" : "Add to Favorites",
               systemImage: prompt.isFavorite ? "star.slash" : "star") {
            model.prompts.toggleFavorite(prompt.id)
        }
        Menu("Move to", systemImage: "folder") {
            Picker("Collection", selection: Binding(
                get: { prompt.collectionID },
                set: { LibraryPromptActions.move(prompt, to: $0, model: model) }
            )) {
                Label("No Collection", systemImage: "tray").tag(UUID?.none)
                Divider()
                ForEach(model.prompts.collections) { collection in
                    Label(collection.name, systemImage: collection.systemImage).tag(UUID?.some(collection.id))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        Divider()
        Button("Delete…", systemImage: "trash", role: .destructive) { onDelete(prompt) }
    }
}
