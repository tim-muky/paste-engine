import AppKit
import SwiftUI

// MARK: - Prompt editor

/// Apple-Notes-clean prompt editor with live variable detection and debounced autosave.
///
/// Edits live in `draft` and are saved ~400 ms after the last change, immediately for structural
/// changes (favorite, collection), and always on disappear / selection change / window close / lock /
/// quit / "Use", "Copy", "Open in" (`.flushPendingEdits`). The editor observes that notification with a
/// block observer on no queue, which NotificationCenter runs synchronously inside `post` — so when
/// `AppModel.lock()` or `applicationShouldTerminate` post it, the draft is saved before the vault is
/// locked / the store unloaded / the persist queue drained, whatever SwiftUI's own update timing is.
/// Changes made elsewhere (e.g. favorite from the list's context menu) are merged field by field so
/// neither side's edits are lost.
struct LibraryPromptEditor: View {
    let model: AppModel
    let promptID: UUID
    let focusTitleOnAppear: Bool
    let onDelete: (Prompt) -> Void
    let onSelect: (UUID) -> Void

    @State private var draft: Prompt
    /// The stored version the draft was last synced with.
    @State private var baseline: Prompt
    @State private var saveTask: Task<Void, Never>?
    @State private var mode: LibraryEditorMode = .edit
    @State private var tagInput = ""
    /// Synchronous `.flushPendingEdits` registration while the editor is on screen.
    @State private var flushObserver: (any NSObjectProtocol)?
    @FocusState private var focus: LibraryEditorField?

    private static let saveDelay: Duration = .milliseconds(400)

    init(model: AppModel, promptID: UUID, focusTitleOnAppear: Bool,
         onDelete: @escaping (Prompt) -> Void, onSelect: @escaping (UUID) -> Void) {
        self.model = model
        self.promptID = promptID
        self.focusTitleOnAppear = focusTitleOnAppear
        self.onDelete = onDelete
        self.onSelect = onSelect
        let prompt = model.prompts.prompt(promptID) ?? Prompt(id: promptID, title: "", body: "")
        _draft = State(initialValue: prompt)
        _baseline = State(initialValue: prompt)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topBar
                .padding(.top, Theme.Spacing.m)
                .padding(.bottom, Theme.Spacing.m)
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    titleField
                    tagsRow
                }
                bodyCard
                variablesStrip
                notesField
                statsLine
            }
            .padding(.bottom, Theme.Spacing.l)
        }
        .padding(.horizontal, Theme.Spacing.xl + Theme.Spacing.xs)
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: draft) { scheduleSave() }
        .onChange(of: model.prompts.prompt(promptID)) { _, stored in merge(stored) }
        .onAppear { observeFlushRequests() }
        .onDisappear {
            flush()
            stopObservingFlushRequests()
        }
        .task {
            guard focusTitleOnAppear else { return }
            try? await Task.sleep(for: .milliseconds(120))
            focus = .title
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: Theme.Spacing.s) {
            collectionMenu
                .layoutPriority(1)
            Button {
                draft.isFavorite.toggle()
                flush()
            } label: {
                Image(systemName: draft.isFavorite ? "star.fill" : "star")
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.hoverIcon(size: 28, tint: draft.isFavorite ? .orange : nil))
            .help(draft.isFavorite ? "Remove from Favorites" : "Add to Favorites")
            .accessibilityLabel(Text(draft.isFavorite ? "Remove from Favorites" : "Add to Favorites"))

            Spacer(minLength: Theme.Spacing.s)

            ViewThatFits(in: .horizontal) {
                actions(.full)
                actions(.icons)
                actions(.minimal)
            }
        }
        .controlSize(.large)
    }

    private enum ActionDensity { case full, icons, minimal }

    private func actions(_ density: ActionDensity) -> some View {
        let target = model.preferences.defaultAITarget
        return HStack(spacing: Theme.Spacing.s) {
            if density != .minimal {
                Button(action: copyPrompt) {
                    Label("Copy", systemImage: "doc.on.doc")
                        .labelStyle(LibraryAdaptiveLabelStyle(compact: density == .icons))
                }
                .buttonStyle(.subtle)
                .help("Copy (fill in variables first)")
                .accessibilityLabel(Text("Copy"))

                LibrarySplitButton(title: "Open in \(target.title)", systemImage: "arrow.up.forward.app",
                                   compact: density == .icons, action: { openInAI(target) }) {
                    aiTargetButtons
                }
            }

            Button {
                flush()
                LibraryPromptActions.useInPanel(draft, model: model)
            } label: {
                Label("Use", systemImage: "text.insert")
            }
            .buttonStyle(.filledPrompt)
            .keyboardShortcut(.return, modifiers: .command)
            .help("Fill in and paste from the Quick Panel (⌘↩)")

            Menu {
                if density == .minimal {
                    Button("Copy", systemImage: "doc.on.doc", action: copyPrompt)
                    Menu("Open in", systemImage: "arrow.up.forward.app") { aiTargetButtons }
                    Divider()
                }
                Button("Duplicate", systemImage: "plus.square.on.square") {
                    flush()
                    if let copy = model.prompts.duplicate(promptID) { onSelect(copy.id) }
                }
                Divider()
                Button("Delete Prompt…", systemImage: "trash", role: .destructive) {
                    flush()
                    onDelete(draft)
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.button)
            .buttonStyle(.hoverIcon(size: 28))
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
            .accessibilityLabel(Text("More actions"))
        }
    }

    @ViewBuilder
    private var aiTargetButtons: some View {
        ForEach(AITarget.allCases) { target in
            Button(target.title, systemImage: target.systemImage) { openInAI(target) }
        }
    }

    private func copyPrompt() {
        flush()
        LibraryPromptActions.copy(draft, model: model)
    }

    private func openInAI(_ target: AITarget) {
        flush()
        LibraryPromptActions.openInAI(draft, target: target, model: model)
    }

    private var collectionMenu: some View {
        let collection = model.prompts.collection(draft.collectionID)
        return Menu {
            Picker("Collection", selection: Binding(
                get: { draft.collectionID },
                set: { newValue in
                    draft.collectionID = newValue
                    flush()
                }
            )) {
                Label("No Collection", systemImage: "tray").tag(UUID?.none)
                Divider()
                ForEach(model.prompts.collections) { item in
                    Label(item.name, systemImage: item.systemImage).tag(UUID?.some(item.id))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: collection?.systemImage ?? "tray")
                    .font(.system(size: 11, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(collection?.color.color ?? Color.secondary)
                Text(collection?.name ?? "No Collection")
                    .foregroundStyle(collection == nil ? Color.secondary : Color.primary)
                    .lineLimit(1)
                    .frame(maxWidth: 150, alignment: .leading)
                    .fixedSize()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.tertiary)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.subtle)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Collection")
        .accessibilityLabel(Text("Collection: \(collection?.name ?? "None")"))
    }

    // MARK: Title & tags

    private var titleField: some View {
        TextField("Untitled Prompt", text: $draft.title, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.title2.weight(.semibold))
            .lineLimit(1...2)
            .focused($focus, equals: .title)
            .onSubmit { focus = .body }
            .accessibilityLabel(Text("Prompt title"))
    }

    private var tagsRow: some View {
        LibraryFlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(draft.tags, id: \.self) { tag in
                TagChip(tag) { removeTag(tag) }
            }
            tagInputField
            ForEach(tagSuggestions, id: \.self) { tag in
                Button {
                    addTag(tag)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus")
                            .font(.system(size: 7.5, weight: .bold))
                        Text(tag)
                    }
                    .font(Theme.Typography.pill)
                    .foregroundStyle(Theme.promptAccent)
                    .padding(.horizontal, 8)
                    .frame(height: Theme.Size.pillHeight)
                    .background(Capsule(style: .continuous).fill(Theme.promptAccent.opacity(0.10)))
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .help("Add tag “\(tag)” (⇥ adds the first)")
            }
        }
        .animation(Theme.Motion.snappy, value: draft.tags)
        .animation(Theme.Motion.snappy, value: tagSuggestions)
    }

    private var tagInputField: some View {
        let isActive = focus == .tag
        return HStack(spacing: 4) {
            Image(systemName: "number")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)
            TextField(draft.tags.isEmpty ? "Add tags" : "Add tag", text: $tagInput)
                .textFieldStyle(.plain)
                .font(Theme.Typography.pill)
                .frame(width: 78)
                .focused($focus, equals: .tag)
                .onSubmit { addTag(tagInput); focus = .tag }
                .onKeyPress(.tab) {
                    guard let first = tagSuggestions.first else { return .ignored }
                    addTag(first)
                    return .handled
                }
                .onKeyPress(.delete) {
                    guard tagInput.isEmpty, let last = draft.tags.last else { return .ignored }
                    removeTag(last)
                    return .handled
                }
                .accessibilityLabel(Text("Add tag"))
        }
        .padding(.horizontal, 8)
        .frame(height: Theme.Size.pillHeight)
        .background {
            Capsule(style: .continuous)
                .strokeBorder(isActive ? Theme.promptAccent.opacity(0.5) : Theme.hairlineStrong,
                              style: StrokeStyle(lineWidth: isActive ? 1 : 0.75, dash: isActive ? [] : [2.5, 2]))
        }
    }

    private var tagSuggestions: [String] {
        let needle = Self.normalizedTag(tagInput)
        guard !needle.isEmpty else { return [] }
        return model.prompts.allTags
            .lazy
            .map(\.tag)
            .filter { $0.hasPrefix(needle) && $0 != needle && !draft.tags.contains($0) }
            .prefix(4)
            .map { $0 }
    }

    private func addTag(_ raw: String) {
        let tags = raw.split(separator: ",").map { Self.normalizedTag(String($0)) }.filter { !$0.isEmpty }
        var updated = draft.tags
        for tag in tags where !updated.contains(tag) { updated.append(tag) }
        tagInput = ""
        if updated != draft.tags { draft.tags = updated }
    }

    private func removeTag(_ tag: String) {
        draft.tags.removeAll { $0 == tag }
    }

    /// Same rule as everywhere else (import, auto-tags): `PromptStore.normalizedTag`.
    static func normalizedTag(_ raw: String) -> String { PromptStore.normalizedTag(raw) }

    // MARK: Body

    private var bodyCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(mode == .edit ? "Prompt" : "Preview")
                    .font(Theme.Typography.sectionHeader)
                    .foregroundStyle(.secondary)
                Spacer()
                SegmentedTabs(selection: $mode, items: [
                    (.edit, "Edit", "pencil"),
                    (.preview, "Preview", "eye"),
                ], style: .inset, tint: Theme.promptAccent)
                .controlSize(.small)
            }
            .padding(.leading, Theme.Spacing.l)
            .padding(.trailing, Theme.Spacing.s)
            .padding(.top, Theme.Spacing.s)

            Group {
                switch mode {
                case .edit:
                    TextEditor(text: $draft.body)
                        .font(.system(size: 14))
                        .lineSpacing(5)
                        .scrollContentBackground(.hidden)
                        .textEditorStyle(.plain)
                        .focused($focus, equals: .body)
                        .padding(.horizontal, Theme.Spacing.m - 1)
                        .padding(.top, Theme.Spacing.xs)
                        .overlay(alignment: .topLeading) {
                            if draft.body.isEmpty {
                                Text("Write your prompt… Use {{clipboard}} for what you copied, or {{topic}} for a value you fill in.")
                                    .font(.system(size: 14))
                                    .lineSpacing(5)
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, Theme.Spacing.l)
                                    .padding(.top, Theme.Spacing.xs)
                                    .allowsHitTesting(false)
                            }
                        }
                case .preview:
                    ScrollView {
                        TemplateHighlightedText(draft.body.isEmpty ? " " : draft.body, font: .system(size: 14))
                            .lineSpacing(5)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, Theme.Spacing.l)
                            .padding(.top, Theme.Spacing.xs)
                            .padding(.bottom, Theme.Spacing.m)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 120, maxHeight: .infinity, alignment: .topLeading)
            .padding(.bottom, Theme.Spacing.xs)
        }
        .cardBackground()
        .overlay {
            if focus == .body {
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .strokeBorder(Theme.promptAccent.opacity(0.35), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .animation(Theme.Motion.hover, value: focus == .body)
    }

    // MARK: Variables

    private var variablesStrip: some View {
        let variables = PromptTemplate.variables(in: draft.body)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Theme.Spacing.s) {
                Text("Variables")
                    .font(Theme.Typography.sectionHeader)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                if variables.isEmpty {
                    Text("None yet")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(variables) { variable in
                                LibraryVariableChip(variable: variable)
                            }
                        }
                        .padding(.vertical, 1)
                        .padding(.trailing, Theme.Spacing.l)
                    }
                    .mask {
                        HStack(spacing: 0) {
                            Rectangle()
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: Theme.Spacing.l)
                        }
                    }
                }
            }
            .frame(height: 24)
            Text("Use {{name}}, {{name:default}} or {{name|A|B}}")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help("{{clipboard}}, {{date}}, {{time}}, {{weekday}} and {{app}} fill in automatically.")
        }
    }

    // MARK: Notes & stats

    private var notesField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Notes")
                .font(Theme.Typography.sectionHeader)
                .foregroundStyle(.secondary)
            TextField("When to use it, what works best…", text: $draft.notes, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.callout)
                .lineLimit(1...4)
                .focused($focus, equals: .notes)
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.vertical, 9)
                .cardBackground(cornerRadius: Theme.Radius.row)
                .accessibilityLabel(Text("Notes"))
        }
    }

    private var statsLine: some View {
        var parts: [String] = []
        if draft.useCount > 0 {
            parts.append("Used \(Formatters.count(draft.useCount))×")
            if let last = draft.lastUsedAt { parts.append("last used \(LibraryText.ago(last))") }
        } else {
            parts.append("Never used")
        }
        parts.append("created \(LibraryText.day(draft.createdAt))")
        if draft.updatedAt.timeIntervalSince(draft.createdAt) > 60 {
            parts.append("edited \(LibraryText.ago(draft.updatedAt))")
        }
        return Text(parts.joined(separator: " · "))
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
    }

    // MARK: Autosave

    private var hasPendingEdits: Bool { !Self.sameEditableFields(draft, baseline) }

    /// Registers for `.flushPendingEdits` without SwiftUI in between: with `queue: nil` the block runs
    /// synchronously on the posting thread, before `post` returns (`onReceive` only happened to).
    private func observeFlushRequests() {
        guard flushObserver == nil else { return }
        flushObserver = NotificationCenter.default.addObserver(
            forName: .flushPendingEdits, object: nil, queue: nil
        ) { _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { flush() }
            } else {
                // Every poster is on the main actor today; never trap if that ever changes.
                Task { @MainActor in flush() }
            }
        }
    }

    private func stopObservingFlushRequests() {
        if let flushObserver { NotificationCenter.default.removeObserver(flushObserver) }
        flushObserver = nil
    }

    private func scheduleSave() {
        saveTask?.cancel()
        guard hasPendingEdits else { return }
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            flush()
        }
    }

    /// Saves pending edits now. Never resurrects a prompt that was deleted meanwhile.
    private func flush() {
        saveTask?.cancel()
        saveTask = nil
        guard hasPendingEdits, let stored = model.prompts.prompt(promptID) else { return }
        var toSave = draft
        toSave.useCount = stored.useCount
        toSave.lastUsedAt = stored.lastUsedAt
        model.prompts.save(toSave)
        guard let saved = model.prompts.prompt(promptID) else { return }
        baseline = saved
        var synced = draft
        synced.tags = saved.tags
        synced.updatedAt = saved.updatedAt
        synced.useCount = saved.useCount
        synced.lastUsedAt = saved.lastUsedAt
        if synced != draft { draft = synced }
    }

    /// Three-way merge of a change made elsewhere: fields the user hasn't touched take the stored value.
    private func merge(_ stored: Prompt?) {
        guard let stored, stored != baseline else { return }
        var merged = draft
        if draft.title == baseline.title { merged.title = stored.title }
        if draft.body == baseline.body { merged.body = stored.body }
        if draft.collectionID == baseline.collectionID { merged.collectionID = stored.collectionID }
        if draft.tags == baseline.tags { merged.tags = stored.tags }
        if draft.isFavorite == baseline.isFavorite { merged.isFavorite = stored.isFavorite }
        if draft.notes == baseline.notes { merged.notes = stored.notes }
        merged.useCount = stored.useCount
        merged.lastUsedAt = stored.lastUsedAt
        merged.updatedAt = stored.updatedAt
        merged.createdAt = stored.createdAt
        baseline = stored
        if merged != draft { draft = merged }
    }

    private static func sameEditableFields(_ a: Prompt, _ b: Prompt) -> Bool {
        a.title == b.title && a.body == b.body && a.collectionID == b.collectionID && a.tags == b.tags
            && a.isFavorite == b.isFavorite && a.notes == b.notes
    }
}

enum LibraryEditorMode: Hashable {
    case edit, preview
}

enum LibraryEditorField: Hashable {
    case title, tag, body, notes
}

// MARK: - Variable chip

/// "{{name}}"-style capsule: name, default / options, or "auto" for built-ins.
private struct LibraryVariableChip: View {
    let variable: PromptVariable

    var body: some View {
        HStack(spacing: 5) {
            if let builtin = variable.builtin {
                Image(systemName: builtin.systemImage)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Theme.promptAccent)
            }
            Text(variable.displayName)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.promptAccent)
            if let detail {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 160, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if variable.isBuiltin {
                Text("auto")
                    .font(Theme.Typography.badge)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .frame(height: 14)
                    .background(RoundedRectangle(cornerRadius: 3.5, style: .continuous).fill(Color.primary.opacity(0.07)))
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Capsule(style: .continuous).fill(Theme.promptAccent.opacity(0.09)))
        .overlay(Capsule(style: .continuous).strokeBorder(Theme.promptAccent.opacity(0.18), lineWidth: 0.5))
        .fixedSize()
        .help(help)
        .accessibilityElement(children: .combine)
    }

    private var detail: String? {
        if variable.isChoice { return variable.options.prefix(4).joined(separator: " · ") }
        if let value = variable.defaultValue, !value.isEmpty, !variable.isBuiltin {
            return "= \(value.replacingOccurrences(of: "\n", with: " "))"
        }
        return nil
    }

    private var help: String {
        if let builtin = variable.builtin { return builtin.explanation }
        if variable.isChoice { return "Choice: \(variable.options.joined(separator: ", "))" }
        if let value = variable.defaultValue { return "Default: \(value)" }
        return "Filled in when you use the prompt"
    }
}
