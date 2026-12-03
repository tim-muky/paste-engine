import SwiftUI

// MARK: - Sidebar

/// Library sidebar: Clipboard filters, the apps clips come from, prompt filters, collections (rename /
/// restyle / delete / reorder / drop prompts onto), top tags, and a vault status footer.
struct LibrarySidebar: View {
    let model: AppModel
    @Binding var selection: LibrarySection?

    @State private var renamingID: UUID?
    @State private var renameText = ""
    @FocusState private var renameFocused: Bool
    @State private var stylingID: UUID?
    @State private var deletingCollection: PromptCollection?
    @State private var showsApps = true

    var body: some View {
        // The List must be the column's root view: only then does the split view inset it below the
        // title bar and traffic lights. The footer is a bottom safe-area bar, so rows scrolling under
        // it get the system's scroll-edge effect instead of showing through.
        sidebarList
            .safeAreaBar(edge: .bottom, spacing: 0) {
                LibraryVaultFooter(model: model)
            }
        .alert(
            "Delete “\(deletingCollection?.name ?? "")”?",
            isPresented: Binding(get: { deletingCollection != nil }, set: { if !$0 { deletingCollection = nil } })
        ) {
            Button("Delete", role: .destructive) {
                if let collection = deletingCollection { deleteCollection(collection) }
                deletingCollection = nil
            }
            Button("Cancel", role: .cancel) { deletingCollection = nil }
        } message: {
            let count = deletingCollection.map { model.prompts.count(in: $0.id) } ?? 0
            Text(count == 0
                 ? "The collection is empty."
                 : "Its \(Formatters.count(count, unit: "prompt")) will be kept as uncategorized.")
        }
    }

    private var sidebarList: some View {
        List(selection: $selection) {
            Section("Clipboard") {
                // Built from ClipFilter.allCases so the sidebar always offers the panel's filter chips.
                let hidden = model.clips.items.lazy.filter(\.isSensitive).count
                ForEach(ClipFilter.allCases) { filter in
                    clipboardRow(filter, hiddenCount: hidden)
                }
            }

            Section("Prompts") {
                LibrarySidebarRow(title: "All Prompts", systemImage: "text.bubble",
                                  count: model.prompts.prompts.count)
                    .tag(LibrarySection.prompts(.all))
                LibrarySidebarRow(title: "Favorites", systemImage: "star")
                    .tag(LibrarySection.prompts(.favorites))
                LibrarySidebarRow(title: "Recent", systemImage: "clock")
                    .tag(LibrarySection.prompts(.recent))
                LibrarySuggestedRow(count: model.clips.suggestions.count)
                    .tag(LibrarySection.suggestions)
            }

            Section("Collections") {
                ForEach(model.prompts.collections) { collection in
                    collectionRow(collection)
                        .tag(LibrarySection.prompts(.collection(collection.id)))
                }
                .onMove { source, destination in
                    model.prompts.moveCollections(fromOffsets: source, toOffset: destination)
                }
                Button(action: createCollection) {
                    Label {
                        Text("New Collection")
                    } icon: {
                        Image(systemName: "plus")
                            .fontWeight(.medium)
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Create a collection")
            }

            // A tag that only repeats a collection's name (older libraries, imports) isn't listed twice.
            let collectionNames = Set(model.prompts.collections.map { $0.name.lowercased() })
            let tags = Array(model.prompts.allTags.lazy.filter { !collectionNames.contains($0.tag.lowercased()) }.prefix(8))
            if !tags.isEmpty {
                Section("Tags") {
                    ForEach(tags, id: \.tag) { entry in
                        LibrarySidebarRow(title: entry.tag, systemImage: "number", tint: .secondary, count: entry.count)
                            .tag(LibrarySection.prompts(.tag(entry.tag)))
                    }
                }
            }

            // Clips by source app — secondary to the filters above, so it sits last and can be collapsed.
            let apps = LibrarySourceApp.top(in: model.clips.items, limit: 5, keeping: selectedSourceApp)
            if apps.count > 1 || selectedSourceApp != nil {
                Section("Copied From", isExpanded: $showsApps) {
                    ForEach(apps) { app in
                        sourceAppRow(app)
                            .tag(LibrarySection.sourceApp(app.bundleID))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .onChange(of: renameFocused) {
            // Clicking elsewhere commits the inline rename.
            if !renameFocused, renamingID != nil { commitRename() }
        }
    }

    // MARK: Clipboard rows

    @ViewBuilder
    private func clipboardRow(_ filter: ClipFilter, hiddenCount: Int) -> some View {
        switch filter {
        case .all:
            LibrarySidebarRow(title: "History", systemImage: "clock.arrow.circlepath", count: model.clips.items.count)
                .tag(LibrarySection.clips(.all))
        case .sensitive:
            if hiddenCount > 0 || selection == .clips(.sensitive) {
                LibrarySidebarRow(title: filter.title, systemImage: filter.systemImage, count: hiddenCount)
                    .tag(LibrarySection.clips(.sensitive))
            }
        default:
            LibrarySidebarRow(title: filter.title, systemImage: filter.systemImage)
                .tag(LibrarySection.clips(filter))
        }
    }

    // MARK: App rows

    private var selectedSourceApp: String? {
        if case let .sourceApp(bundleID) = selection { return bundleID }
        return nil
    }

    private func sourceAppRow(_ app: LibrarySourceApp) -> some View {
        Label {
            Text(app.name)
                .lineLimit(1)
        } icon: {
            AppIconView(bundleID: app.bundleID, size: 17)
        }
        .badge(app.count)
        .contextMenu {
            let excludable = app.bundleID != Bundle.main.bundleIdentifier
                && !model.preferences.isExcluded(bundleID: app.bundleID)
            if excludable {
                Button("Don't Record from \(app.name)", systemImage: "hand.raised") {
                    LibraryClipActions.stopRecording(from: app.bundleID, name: app.name, model: model)
                }
            } else if model.preferences.isExcluded(bundleID: app.bundleID) {
                Button("Not Recorded — Manage Excluded Apps…", systemImage: "hand.raised.slash") {
                    model.windows.showSettings(.privacy)
                }
            }
        }
        .help(model.preferences.isExcluded(bundleID: app.bundleID)
              ? "\(app.name) · new copies are not recorded"
              : app.name)
        .accessibilityLabel(Text("\(app.name), \(Formatters.count(app.count, unit: "clip"))"))
    }

    // MARK: Collection rows

    @ViewBuilder
    private func collectionRow(_ collection: PromptCollection) -> some View {
        let isRenaming = renamingID == collection.id
        Label {
            if isRenaming {
                TextField("Collection Name", text: $renameText)
                    .textFieldStyle(.plain)
                    .focused($renameFocused)
                    .onSubmit { commitRename() }
                    .onExitCommand { cancelRename() }
            } else {
                Text(collection.name)
                    .lineLimit(1)
            }
        } icon: {
            Image(systemName: collection.systemImage)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(collection.color.color)
        }
        .badge(isRenaming ? 0 : model.prompts.count(in: collection.id))
        .popover(isPresented: stylingBinding(for: collection.id), arrowEdge: .trailing) {
            LibraryCollectionStylePopover(collection: collection) { updated in
                model.prompts.saveCollection(updated)
            }
        }
        .contextMenu {
            Button("Rename", systemImage: "pencil") { beginRename(collection) }
            Button("Icon & Color…", systemImage: "paintpalette") { stylingID = collection.id }
            Divider()
            Button("Delete Collection…", systemImage: "trash", role: .destructive) {
                deletingCollection = collection
            }
        }
        .dropDestination(for: String.self) { items, _ in
            movePrompts(items, to: collection.id)
        }
        .accessibilityLabel(Text("\(collection.name), \(Formatters.count(model.prompts.count(in: collection.id), unit: "prompt"))"))
    }

    private func stylingBinding(for id: UUID) -> Binding<Bool> {
        Binding(get: { stylingID == id }, set: { if !$0, stylingID == id { stylingID = nil } })
    }

    // MARK: Collection actions

    private func createCollection() {
        let collection = model.prompts.createCollection(name: "New Collection")
        selection = .prompts(.collection(collection.id))
        beginRename(collection)
    }

    private func beginRename(_ collection: PromptCollection) {
        renameText = collection.name
        renamingID = collection.id
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            renameFocused = true
        }
    }

    private func commitRename() {
        guard let id = renamingID else { return }
        renamingID = nil
        renameFocused = false
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, var collection = model.prompts.collection(id), collection.name != name else { return }
        collection.name = name
        model.prompts.saveCollection(collection)
    }

    private func cancelRename() {
        renamingID = nil
        renameFocused = false
    }

    private func deleteCollection(_ collection: PromptCollection) {
        if selection == .prompts(.collection(collection.id)) { selection = .prompts(.all) }
        model.prompts.deleteCollection(collection.id)
    }

    /// Drop of prompt IDs (dragged from the prompt list) onto a collection.
    private func movePrompts(_ items: [String], to collectionID: UUID) {
        let ids = items.compactMap(UUID.init(uuidString:))
        for id in ids {
            guard var prompt = model.prompts.prompt(id), prompt.collectionID != collectionID else { continue }
            prompt.collectionID = collectionID
            model.prompts.save(prompt)
        }
    }
}

// MARK: - Source apps

/// An app clips were copied from, with how many clips in the history came from it.
struct LibrarySourceApp: Identifiable, Equatable {
    let bundleID: String
    let name: String
    let count: Int
    var id: String { bundleID }

    /// The `limit` apps with the most clips (ties: most recent first), plus `selected` so a selected
    /// row never vanishes from under the user when counts change. One pass over the history.
    @MainActor
    static func top(in clips: [ClipItem], limit: Int, keeping selected: String?) -> [LibrarySourceApp] {
        var counts: [String: Int] = [:]
        var names: [String: String] = [:]
        var recency: [String] = []  // first occurrence = newest clip, since the history is newest first
        for clip in clips {
            guard let bundleID = clip.sourceBundleID, !bundleID.isEmpty else { continue }
            if counts[bundleID] == nil {
                recency.append(bundleID)
                if let name = clip.sourceAppName, !name.isEmpty { names[bundleID] = name }
            }
            counts[bundleID, default: 0] += 1
        }
        var ids = Array(recency.enumerated()
            .sorted { lhs, rhs in
                let l = counts[lhs.element] ?? 0, r = counts[rhs.element] ?? 0
                return l != r ? l > r : lhs.offset < rhs.offset
            }
            .prefix(limit)
            .map(\.element))
        if let selected, !ids.contains(selected) { ids.append(selected) }
        return ids.map { bundleID in
            LibrarySourceApp(
                bundleID: bundleID,
                name: names[bundleID] ?? AppIconView.appName(forBundleID: bundleID) ?? bundleID,
                count: counts[bundleID] ?? 0)
        }
    }
}

// MARK: - Sidebar row

/// Standard sidebar label with an optional count badge.
private struct LibrarySidebarRow: View {
    let title: String
    let systemImage: String
    var tint: Color?
    var count: Int = 0

    var body: some View {
        Label {
            Text(title)
                .lineLimit(1)
        } icon: {
            if let tint {
                Image(systemName: systemImage)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(tint)
            } else {
                Image(systemName: systemImage)
            }
        }
        .badge(count)
    }
}

/// "Suggested" with an accent count capsule — the one actionable count in the sidebar.
private struct LibrarySuggestedRow: View {
    let count: Int

    var body: some View {
        HStack(spacing: 0) {
            Label {
                Text("Suggested")
                    .lineLimit(1)
            } icon: {
                Image(systemName: "sparkles")
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Theme.promptAccent)
            }
            Spacer(minLength: Theme.Spacing.s)
            if count > 0 {
                Text(Formatters.count(count))
                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 18, minHeight: 16)
                    .background(Capsule(style: .continuous).fill(Theme.promptAccent))
                    .accessibilityLabel(Text("\(count) new"))
            }
        }
    }
}

// MARK: - Vault footer

/// Compact vault status at the bottom of the sidebar. Click → Settings › Privacy & Security.
private struct LibraryVaultFooter: View {
    let model: AppModel

    var body: some View {
        let status = model.vaultStatus
        Button {
            model.windows.showSettings(.privacy)
        } label: {
            HStack(spacing: Theme.Spacing.s) {
                IconTile(systemName: "lock.shield.fill", tint: Theme.secure, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(status.hardwareBound ? "Encrypted · Secure Enclave" : "Encrypted · Keychain")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .minimumScaleFactor(0.85)
                    Text("\(Formatters.bytes(model.storageBytes)) on this Mac")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, Theme.Spacing.s)
            .padding(.vertical, 7)
            .hoverHighlight(cornerRadius: Theme.Radius.row)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Theme.Spacing.s)
        .padding(.vertical, Theme.Spacing.s)
        .overlay(alignment: .top) { HairlineDivider(inset: Theme.Spacing.m) }
        .help("Vault: \(status.keyProtectionDescription) · \(VaultStatus.algorithmDescription)")
        .accessibilityLabel(Text("Vault encrypted with \(status.hardwareBound ? "Secure Enclave" : "Keychain"), \(Formatters.bytes(model.storageBytes)) used. Opens privacy settings."))
    }
}

// MARK: - Icon & color popover

/// Restyle a collection: live preview, color palette and a grid of curated symbols.
struct LibraryCollectionStylePopover: View {
    let collection: PromptCollection
    let onChange: (PromptCollection) -> Void

    @State private var draft: PromptCollection

    init(collection: PromptCollection, onChange: @escaping (PromptCollection) -> Void) {
        self.collection = collection
        self.onChange = onChange
        _draft = State(initialValue: collection)
    }

    static let symbols: [String] = [
        "folder", "tray.full", "sparkles", "wand.and.stars", "lightbulb", "brain.head.profile",
        "pencil.and.scribble", "doc.text", "book.closed", "graduationcap", "chevron.left.forwardslash.chevron.right", "terminal",
        "hammer", "chart.bar.xaxis", "megaphone", "envelope", "bubble.left.and.bubble.right", "checklist",
        "calendar", "briefcase", "person.2", "globe", "paintbrush.pointed", "heart",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            HStack(spacing: Theme.Spacing.m) {
                IconTile(systemName: draft.systemImage, tint: draft.color.color, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(draft.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text("Icon & Color")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Text("Color")
                    .font(Theme.Typography.sectionHeader)
                    .foregroundStyle(.secondary)
                HStack(spacing: 0) {
                    ForEach(Array(CollectionColor.allCases.enumerated()), id: \.element) { index, color in
                        if index > 0 { Spacer(minLength: 4) }
                        colorButton(color)
                    }
                }
                .padding(.horizontal, 3)
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Text("Icon")
                    .font(Theme.Typography.sectionHeader)
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 6), count: 8), spacing: 6) {
                    ForEach(Self.symbols, id: \.self) { symbol in
                        symbolButton(symbol)
                    }
                }
            }
        }
        .padding(Theme.Spacing.l)
        .frame(width: 8 * 34 + 7 * 6 + 2 * Theme.Spacing.l)
        .onChange(of: draft) { onChange(draft) }
    }

    private func colorButton(_ color: CollectionColor) -> some View {
        let isSelected = draft.color == color
        return Button {
            withAnimation(Theme.Motion.snappy) { draft.color = color }
        } label: {
            Circle()
                .fill(color.color.gradient)
                .frame(width: 20, height: 20)
                .overlay(Circle().strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
                .overlay {
                    Circle()
                        .strokeBorder(isSelected ? color.color : .clear, lineWidth: 2)
                        .padding(-3.5)
                }
                .contentShape(Circle().inset(by: -3))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(color.rawValue.capitalized))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func symbolButton(_ symbol: String) -> some View {
        let isSelected = draft.systemImage == symbol
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous)
        return Button {
            withAnimation(Theme.Motion.snappy) { draft.systemImage = symbol }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isSelected ? draft.color.color : Color.secondary)
                .frame(width: 34, height: 30)
                .background(shape.fill(isSelected ? draft.color.color.opacity(0.16) : .clear))
                .overlay(shape.strokeBorder(isSelected ? draft.color.color.opacity(0.35) : .clear, lineWidth: 0.5))
                .hoverHighlight(cornerRadius: Theme.Radius.chip)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(symbol.replacingOccurrences(of: ".", with: " ")))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
