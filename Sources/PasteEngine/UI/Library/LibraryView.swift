import AppKit
import QuickLook
import SwiftUI

// MARK: - Sidebar destinations

/// A destination in the Library sidebar.
enum LibrarySection: Hashable {
    case clips(ClipFilter)
    /// Clips copied from one app (bundle identifier).
    case sourceApp(String)
    case suggestions
    case prompts(PromptFilter)

    var isPrompts: Bool {
        if case .prompts = self { return true }
        return false
    }
}

// MARK: - LibraryView

/// The full-size management window: sidebar (clipboard filters, prompt filters, collections, tags) |
/// content list | detail (clip inspector or prompt editor). Hosted by `WindowManager.showLibrary`.
struct LibraryView: View {
    let model: AppModel

    @State private var section: LibrarySection? = .clips(.all)
    @State private var selectedClipIDs: Set<UUID> = []
    @State private var selectedPromptID: UUID?
    @State private var query = ""
    /// Prompt whose editor should focus its title when it appears (new prompts).
    @State private var titleFocusPromptID: UUID?
    /// Row the content list should scroll to (routing, new prompt).
    @State private var scrollTarget: UUID?
    @State private var pendingClipDeletion: Set<UUID>?
    @State private var pendingPromptDeletion: Prompt?
    @State private var renamingClip: ClipItem?
    @State private var renameText = ""
    /// The selected prompt stays listed, at its last row, while it is being edited — even after an edit
    /// makes it stop matching the filter or search (tag removed, un-starred, moved, search word edited
    /// away), so the editor never jumps to another prompt mid-typing. Released when the section, the
    /// search or the selection changes.
    @State private var heldPromptID: UUID?
    @State private var heldPromptIndex = 0
    /// Quick Look of a file clip's files (shown by the system preview panel).
    @State private var quickLookURL: URL?
    @State private var quickLookURLs: [URL] = []
    /// Image clip shown in the full-size viewer sheet.
    @State private var fullSizeClipID: UUID?
    /// The hosting window sets its own title after SwiftUI bridged ours; flip once on appear to re-apply.
    @State private var isTitleReady = false
    @FocusState private var isSearchFocused: Bool
    /// Errors are shown by whichever window is in front (Library or Settings), never by both.
    @Environment(\.appearsActive) private var appearsActive
    /// ⌘Z / Edit › Undo Delete Clip (the app keeps a short undo window after a delete).
    @Environment(\.undoManager) private var undoManager

    init(model: AppModel) {
        self.model = model
    }

    var body: some View {
        ZStack {
            if model.isUnlocked {
                splitView
                    .transition(.opacity)
            } else {
                LibraryLockView(model: model)
                    .transition(.opacity)
            }
        }
        .frame(minWidth: 820, minHeight: 520)
        .tint(Theme.brand)
        .animation(Theme.Motion.smooth, value: model.isUnlocked)
        .overlay(alignment: .bottom) { errorBanner }
        .animation(Theme.Motion.smooth, value: model.lastError)
        .onAppear {
            applyRoute()
            resetHeldPrompt()
        }
        .task {
            await Task.yield()
            isTitleReady = true
        }
        .onChange(of: model.navigation.libraryRoute) { applyRoute() }
        .onChange(of: model.phase) {
            guard model.isUnlocked else {
                // Locked: nothing derived from decrypted content stays around (dialogs, rename text, search).
                closePreviews()
                renamingClip = nil
                renameText = ""
                pendingPromptDeletion = nil
                pendingClipDeletion = nil
                query = ""
                return
            }
            applyRoute()
            resetHeldPrompt()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
            LibraryPromptActions.flushPendingEdits()
        }
    }

    // MARK: Split view

    private var currentSection: LibrarySection { section ?? .clips(.all) }

    private var splitView: some View {
        let clips = visibleClips
        let prompts = visiblePrompts
        let contentIDs = currentSection.isPrompts ? prompts.map(\.id) : clips.map(\.id)
        return NavigationSplitView {
            LibrarySidebar(model: model, selection: $section)
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 300)
        } content: {
            contentColumn(clips: clips, prompts: prompts)
                .navigationSplitViewColumnWidth(min: 250, ideal: 330, max: 480)
                .navigationTitle(isTitleReady ? title(for: currentSection) : AppEnvironment.appName)
                .navigationSubtitle(subtitle(clips: clips, prompts: prompts))
        } detail: {
            detailColumn
                .navigationSplitViewColumnWidth(min: 360, ideal: 530)
        }
        .searchable(text: $query, placement: .toolbar, prompt: Text(searchPrompt))
        .searchFocused($isSearchFocused)
        .toolbar { toolbarContent }
        .background {
            // ⌘F focuses the toolbar search field.
            Button("Find") { isSearchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .hidden()
                .accessibilityHidden(true)
        }
        .onChange(of: section) {
            if !query.isEmpty { query = "" }
            resetHeldPrompt()
        }
        // A new search must still drop a selection that no longer matches it.
        .onChange(of: query) { resetHeldPrompt() }
        .onChange(of: contentIDs) {
            if let id = heldPromptID, let index = contentIDs.firstIndex(of: id) { heldPromptIndex = index }
            reconcileSelection()
        }
        .onChange(of: selectedPromptID) {
            holdSelectedPrompt()
            if selectedPromptID != titleFocusPromptID { titleFocusPromptID = nil }
        }
        .onChange(of: selectedClipIDs) { followSelectionWithQuickLook() }
        .quickLookPreview($quickLookURL, in: quickLookURLs)
        .sheet(isPresented: isShowingFullSize) {
            if let id = fullSizeClipID, let clip = model.clips.item(id) {
                LibraryImageViewer(model: model, clip: clip) { fullSizeClipID = nil }
            } else {
                Color.clear.onAppear { fullSizeClipID = nil }  // the clip was deleted meanwhile
            }
        }
        .alert(deletionTitle, isPresented: isConfirmingClipDeletion) {
            Button("Delete", role: .destructive) {
                if let ids = pendingClipDeletion { deleteClips(ids, confirmed: true) }
                pendingClipDeletion = nil
            }
            Button("Cancel", role: .cancel) { pendingClipDeletion = nil }
        } message: {
            Text((pendingClipDeletion?.count ?? 0) == 1
                 ? "It is removed from the encrypted vault. Undo (⌘Z) brings it back for a few seconds."
                 : "They are removed from the encrypted vault. Undo (⌘Z) brings them back for a few seconds.")
        }
        .alert("Delete “\(pendingPromptDeletion.map(displayTitle) ?? "")”?", isPresented: isConfirmingPromptDeletion) {
            Button("Delete", role: .destructive) {
                if let prompt = pendingPromptDeletion { deletePrompt(prompt.id) }
                pendingPromptDeletion = nil
            }
            Button("Cancel", role: .cancel) { pendingPromptDeletion = nil }
        } message: {
            Text("The prompt is removed from your library. This can't be undone.")
        }
        .alert("Rename Clip", isPresented: isRenamingClip) {
            TextField("Title", text: $renameText)
            Button("Rename") {
                if let clip = renamingClip { model.rename(clip, to: renameText) }
                renamingClip = nil
            }
            .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) { renamingClip = nil }
        } message: {
            Text("Leave the title empty to use the automatic one.")
        }
    }

    // MARK: Content column

    @ViewBuilder
    private func contentColumn(clips: [ClipItem], prompts: [Prompt]) -> some View {
        switch currentSection {
        case .clips, .sourceApp:
            LibraryClipList(
                model: model,
                clips: clips,
                selection: $selectedClipIDs,
                scrollTarget: $scrollTarget,
                emptyState: clipEmptyState(),
                onDelete: { deleteClips($0, confirmed: false) },
                onRename: beginRename,
                onSaveAsPrompt: saveAsPrompt,
                onPreview: togglePreview
            )
        case .suggestions:
            LibrarySuggestionList(
                model: model,
                clips: clips,
                selection: $selectedClipIDs,
                isSearching: !trimmedQuery.isEmpty,
                onDelete: { deleteClips($0, confirmed: false) }
            )
        case let .prompts(filter):
            LibraryPromptList(
                model: model,
                prompts: prompts,
                selection: $selectedPromptID,
                scrollTarget: $scrollTarget,
                emptyState: promptEmptyState(filter),
                onDelete: { pendingPromptDeletion = $0 },
                onSelect: { selectedPromptID = $0 }
            )
        }
    }

    // MARK: Detail column

    @ViewBuilder
    private var detailColumn: some View {
        switch currentSection {
        case .clips, .sourceApp, .suggestions:
            // One pass over the history (a lookup per selected id was O(n) each: ⌘A on 5,000 clips
            // cost close to a second per render). Already in history order, newest first.
            let selected = model.clips.items(in: selectedClipIDs)
            if selected.count == 1, let clip = selected.first {
                LibraryClipDetail(
                    model: model,
                    clip: clip,
                    onDelete: { deleteClips([clip.id], confirmed: false) },
                    onSaveAsPrompt: { saveAsPrompt(clip) },
                    onPreview: { file in
                        // A file row's eye opens that file; ⌘Y / the action bar toggle like Finder.
                        if let file { preview(clip, file: file) } else { togglePreview(clip) }
                    }
                )
                .id(clip.id)
            } else if selected.count > 1 {
                LibraryMultiClipSummary(
                    model: model,
                    clips: selected,
                    onDelete: { deleteClips(Set(selected.map(\.id)), confirmed: false) }
                )
            } else {
                LibraryDetailPlaceholder(
                    systemImage: currentSection == .suggestions ? "sparkles" : "doc.on.clipboard",
                    title: "No clip selected",
                    message: "Pick a clip to see its full content, details and actions."
                )
            }
        case .prompts:
            if let id = selectedPromptID, model.prompts.prompt(id) != nil {
                LibraryPromptEditor(
                    model: model,
                    promptID: id,
                    focusTitleOnAppear: titleFocusPromptID == id,
                    onDelete: { pendingPromptDeletion = $0 },
                    onSelect: { selectedPromptID = $0; scrollTarget = $0 }
                )
                .id(id)
            } else {
                LibraryDetailPlaceholder(
                    systemImage: "text.bubble",
                    title: "No prompt selected",
                    message: "Pick a prompt to edit it, or press ⌘N to write a new one.",
                    actionTitle: "New Prompt",
                    action: newPrompt
                )
            }
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button(action: newPrompt) {
                Label("New Prompt", systemImage: "square.and.pencil")
            }
            .keyboardShortcut("n", modifiers: .command)
            .help("New Prompt (⌘N)")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Button("Import Prompts…", systemImage: "square.and.arrow.down") { model.importPrompts() }
                Button("Export Prompts…", systemImage: "square.and.arrow.up") { model.exportPrompts() }
            } label: {
                Label("Import & Export", systemImage: "arrow.up.arrow.down")
            }
            .help("Import or export prompts as JSON")
            if model.preferences.requireUnlock {
                Button {
                    model.lock()  // posts .flushPendingEdits first; open editors save synchronously
                } label: {
                    Label("Lock Vault", systemImage: "lock")
                }
                .help("Lock the vault")
            }
            Button {
                model.windows.showSettings()
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .help("Settings")
        }
    }

    // MARK: Error banner

    @ViewBuilder
    private var errorBanner: some View {
        if let message = model.lastError, appearsActive {
            LibraryErrorBanner(message: message) { model.lastError = nil }
                .padding(.bottom, Theme.Spacing.l)
                .padding(.horizontal, Theme.Spacing.xl)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: message) {
                    try? await Task.sleep(for: .seconds(8))
                    if model.lastError == message { model.lastError = nil }
                }
        }
    }

    // MARK: Data

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var visibleClips: [ClipItem] {
        switch currentSection {
        case let .clips(filter):
            return model.clips.filtered(filter, query: trimmedQuery)
        case let .sourceApp(bundleID):
            return model.clips.filtered(.all, query: trimmedQuery).filter { $0.sourceBundleID == bundleID }
        case .suggestions:
            let suggestions = model.clips.suggestions
            let tokens = trimmedQuery.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
            guard !tokens.isEmpty else { return suggestions }
            return suggestions.filter { item in
                let haystack = item.searchText
                return tokens.allSatisfy { haystack.contains($0) }
            }
        case .prompts:
            return []
        }
    }

    private var visiblePrompts: [Prompt] {
        guard case let .prompts(filter) = currentSection else { return [] }
        var list = model.prompts.filtered(filter, query: trimmedQuery)
        if let id = heldPromptID, id == selectedPromptID, !list.contains(where: { $0.id == id }),
           let held = model.prompts.prompt(id) {  // a deleted prompt is never brought back
            list.insert(held, at: min(heldPromptIndex, list.count))
        }
        return list
    }

    private var searchPrompt: String {
        switch currentSection {
        case .clips(.all): "Search History"
        case .clips: "Search \(title(for: currentSection))"
        case .sourceApp: "Search \(title(for: currentSection))"
        case .suggestions: "Search Suggestions"
        case .prompts(.all): "Search Prompts"
        case .prompts: "Search \(title(for: currentSection))"
        }
    }

    private func title(for section: LibrarySection) -> String {
        switch section {
        case let .clips(filter):
            return filter == .all ? "History" : filter.title
        case let .sourceApp(bundleID):
            return LibraryText.appName(forBundleID: bundleID, in: model.clips.items)
        case .suggestions:
            return "Suggested"
        case let .prompts(filter):
            switch filter {
            case .all: return "All Prompts"
            case .favorites: return "Favorites"
            case .recent: return "Recent"
            case let .collection(id): return model.prompts.collection(id)?.name ?? "Collection"
            case let .tag(tag): return "#\(tag)"
            }
        }
    }

    private func subtitle(clips: [ClipItem], prompts: [Prompt]) -> String {
        let searching = !trimmedQuery.isEmpty
        switch currentSection {
        case .clips, .sourceApp:
            let text = Formatters.count(clips.count, unit: "clip")
            return searching ? "\(text) found" : text
        case .suggestions:
            let text = Formatters.count(clips.count, unit: "suggestion")
            return searching ? "\(text) found" : text
        case .prompts:
            let text = Formatters.count(prompts.count, unit: "prompt")
            return searching ? "\(text) found" : text
        }
    }

    private func displayTitle(_ prompt: Prompt) -> String {
        let title = prompt.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "Untitled Prompt" : title
    }

    // MARK: Empty states

    private func clipEmptyState() -> LibraryEmptyContent {
        if !trimmedQuery.isEmpty {
            return LibraryEmptyContent(
                systemImage: "magnifyingglass",
                title: "No results",
                message: "Nothing in \(title(for: currentSection)) matches “\(trimmedQuery)”.")
        }
        let filter: ClipFilter
        switch currentSection {
        case let .clips(clipFilter):
            filter = clipFilter
        case .sourceApp:
            return LibraryEmptyContent(
                systemImage: "app.dashed", title: "No clips from \(title(for: currentSection))",
                message: "Clips copied in this app appear here.")
        case .suggestions, .prompts:
            filter = .all
        }
        switch filter {
        case .all:
            return LibraryEmptyContent(
                systemImage: "doc.on.clipboard", title: "Nothing copied yet",
                message: "Copy anything — text, links, images — and it lands here, encrypted on this Mac.")
        case .pinned:
            return LibraryEmptyContent(
                systemImage: "pin", title: "No pinned clips",
                message: "Pin the clips you reuse. Pinned clips never expire.")
        case .links:
            return LibraryEmptyContent(
                systemImage: "link", title: "No links yet", message: "Links and email addresses you copy appear here.")
        case .images:
            return LibraryEmptyContent(
                systemImage: "photo", title: "No images yet",
                message: "Copied screenshots and images appear here. Text inside them becomes searchable.")
        case .files:
            return LibraryEmptyContent(
                systemImage: "doc", title: "No files yet", message: "Files you copy in Finder appear here.")
        case .code:
            return LibraryEmptyContent(
                systemImage: "chevron.left.forwardslash.chevron.right", title: "No code yet",
                message: "Code snippets and JSON you copy appear here.")
        case .text:
            return LibraryEmptyContent(
                systemImage: "text.alignleft", title: "No text yet", message: "Plain text you copy appears here.")
        case .sensitive:
            return LibraryEmptyContent(
                systemImage: "eye.slash", title: "No hidden clips",
                message: "Passwords, keys and tokens are detected automatically and kept hidden here.")
        }
    }

    private func promptEmptyState(_ filter: PromptFilter) -> LibraryEmptyContent {
        if !trimmedQuery.isEmpty {
            return LibraryEmptyContent(
                systemImage: "magnifyingglass", title: "No results",
                message: "No prompt in \(title(for: currentSection)) matches “\(trimmedQuery)”.")
        }
        switch filter {
        case .all:
            return LibraryEmptyContent(
                systemImage: "text.bubble", title: "No prompts yet",
                message: "Write prompts you reuse with AI tools. Variables like {{clipboard}} fill in automatically.",
                actionTitle: "New Prompt", action: newPrompt)
        case .favorites:
            return LibraryEmptyContent(
                systemImage: "star", title: "No favorites yet",
                message: "Star the prompts you use most — they float to the top everywhere.")
        case .recent:
            return LibraryEmptyContent(
                systemImage: "clock", title: "Nothing used yet",
                message: "Prompts you use show up here.")
        case .collection:
            return LibraryEmptyContent(
                systemImage: "folder", title: "Empty collection",
                message: "Create a prompt here, or drag prompts onto the collection in the sidebar.",
                actionTitle: "New Prompt", action: newPrompt)
        case let .tag(tag):
            return LibraryEmptyContent(
                systemImage: "number", title: "No prompts tagged #\(tag)", message: "Add the tag to a prompt to see it here.")
        }
    }

    // MARK: Selection

    /// Checks the selected prompt against the real filter and search, then holds the result.
    private func resetHeldPrompt() {
        heldPromptID = nil
        reconcileSelection()
        holdSelectedPrompt()
    }

    /// Keeps the selected prompt listed at its current row while it is edited (see `heldPromptID`).
    private func holdSelectedPrompt() {
        heldPromptID = selectedPromptID
        heldPromptIndex = visiblePrompts.firstIndex { $0.id == selectedPromptID } ?? 0
    }

    /// Keeps the selection pointing at visible rows; selects the first row when nothing is selected.
    private func reconcileSelection() {
        guard model.isUnlocked else { return }
        if currentSection.isPrompts {
            let ids = visiblePrompts.map(\.id)
            if let selected = selectedPromptID, ids.contains(selected) { return }
            selectedPromptID = ids.first
        } else {
            let ids = visibleClips.map(\.id)
            let valid = selectedClipIDs.intersection(ids)
            if valid != selectedClipIDs { selectedClipIDs = valid }
            if selectedClipIDs.isEmpty, let first = ids.first { selectedClipIDs = [first] }
        }
    }

    // MARK: Routing

    /// Applies `model.navigation.libraryRoute` (set by the panel, menu bar, notifications…), then clears it.
    private func applyRoute() {
        guard let route = model.navigation.libraryRoute else { return }
        // Item routes need decrypted data; keep the request until the vault is open.
        guard model.isUnlocked else { return }
        model.navigation.libraryRoute = nil
        switch route {
        case let .clipboard(filter):
            show(.clips(filter))
        case let .clip(id):
            query = ""
            let item = model.clips.item(id)
            if case let .clips(filter) = currentSection, let item, filter.matches(item) {
                // Already visible in the current filter.
            } else if case let .sourceApp(bundleID) = currentSection, item?.sourceBundleID == bundleID {
                // Already visible in the current app.
            } else {
                section = .clips(.all)
            }
            selectedClipIDs = [id]
            scrollTarget = id
        case let .prompts(filter):
            show(.prompts(filter))
        case let .prompt(id):
            query = ""
            if case let .prompts(filter) = currentSection,
               model.prompts.filtered(filter, query: "").contains(where: { $0.id == id }) {
                // Already visible in the current filter.
            } else {
                section = .prompts(.all)
            }
            selectedPromptID = id
            scrollTarget = id
        case .suggestions:
            show(.suggestions)
        case .newPrompt:
            newPrompt()
        }
    }

    private func show(_ destination: LibrarySection) {
        if section != destination {
            query = ""
            section = destination
        }
    }

    // MARK: Actions

    private func newPrompt() {
        var collectionID: UUID?
        var tags: [String] = []
        var destination: LibrarySection = .prompts(.all)
        if case let .prompts(filter) = currentSection {
            switch filter {
            case let .collection(id):
                collectionID = id
                destination = .prompts(.collection(id))
            case let .tag(tag):
                tags = [tag]
                destination = .prompts(.tag(tag))
            case .all, .favorites, .recent:
                break
            }
        }
        query = ""
        let prompt = model.prompts.create(collectionID: collectionID, tags: tags)
        section = destination
        titleFocusPromptID = prompt.id
        selectedPromptID = prompt.id
        scrollTarget = prompt.id
    }

    private func saveAsPrompt(_ clip: ClipItem) {
        guard let prompt = model.saveAsPrompt(clip) else { return }
        // From the suggestion inbox we stay put (triage flow); elsewhere open the new prompt to refine it.
        guard currentSection != .suggestions else { return }
        query = ""
        section = .prompts(.all)
        selectedPromptID = prompt.id
        scrollTarget = prompt.id
    }

    private func beginRename(_ clip: ClipItem) {
        renameText = ClipText.renameText(for: clip)
        renamingClip = clip
    }

    /// Deletes clips, moving the selection to the neighbouring row. Asks first for more than 5 clips or
    /// when a pinned clip is among them (pinned means "keep"). Undo (⌘Z) restores them for a few seconds.
    private func deleteClips(_ ids: Set<UUID>, confirmed: Bool) {
        guard !ids.isEmpty else { return }
        if !confirmed, ids.count > 5 || model.clips.items(in: ids).contains(where: \.isPinned) {
            pendingClipDeletion = ids
            return
        }
        let list = visibleClips
        let next = Self.neighbour(of: ids, in: list.map(\.id))
        model.delete(ids: ids)  // one pass, not a lookup per id
        selectedClipIDs = next.map { [$0] } ?? []
        registerUndoDelete(count: ids.count)
    }

    private func registerUndoDelete(count: Int) {
        guard let undoManager, model.canUndoDelete else { return }
        let model = model
        undoManager.registerUndo(withTarget: model) { model in
            MainActor.assumeIsolated {
                let restored = model.undoLastDelete()
                if !restored.isEmpty { selectedClipIDs = Set(restored) }
            }
        }
        undoManager.setActionName(count == 1 ? "Delete Clip" : "Delete Clips")
    }

    private func deletePrompt(_ id: UUID) {
        let next = Self.neighbour(of: [id], in: visiblePrompts.map(\.id))
        model.prompts.delete(id)
        selectedPromptID = next
    }

    /// The first remaining row after the removed ones (or before them when they were last).
    private static func neighbour(of removed: Set<UUID>, in ids: [UUID]) -> UUID? {
        guard let lastIndex = ids.lastIndex(where: removed.contains) else { return nil }
        if let after = ids[(lastIndex + 1)...].first(where: { !removed.contains($0) }) { return after }
        return ids[..<lastIndex].last(where: { !removed.contains($0) })
    }

    // MARK: Previews

    /// Quick Look for a file clip (its existing files, starting at `file`), the full-size viewer for an
    /// image clip. Text and secrets have no bigger view.
    private func preview(_ clip: ClipItem, file: URL? = nil) {
        switch LibraryClipActions.preview(for: clip) {
        case let .files(urls)?:
            quickLookURLs = urls
            quickLookURL = file.flatMap { wanted in urls.first { $0.standardizedFileURL == wanted.standardizedFileURL } }
                ?? urls.first
        case .image?:
            fullSizeClipID = clip.id
        case nil:
            NSSound.beep()
        }
    }

    /// Space / ⌘Y / "Quick Look" in the list: opens the preview, or closes it when it is already open.
    private func togglePreview(_ clip: ClipItem) {
        if quickLookURL != nil {
            quickLookURL = nil
        } else {
            preview(clip)
        }
    }

    /// Like Finder: while Quick Look is open it follows the selection, and closes on anything it can't show.
    private func followSelectionWithQuickLook() {
        guard quickLookURL != nil else { return }
        if selectedClipIDs.count == 1, let id = selectedClipIDs.first, let clip = model.clips.item(id),
           case let .files(urls)? = LibraryClipActions.preview(for: clip) {
            if urls != quickLookURLs {
                quickLookURLs = urls
                quickLookURL = urls.first
            }
        } else {
            quickLookURL = nil
        }
    }

    private func closePreviews() {
        quickLookURL = nil
        fullSizeClipID = nil
    }

    // MARK: Alert bindings

    private var isShowingFullSize: Binding<Bool> {
        Binding(get: { fullSizeClipID != nil }, set: { if !$0 { fullSizeClipID = nil } })
    }

    private var deletionTitle: String {
        let ids = pendingClipDeletion ?? []
        let pinned = model.clips.items(in: ids).filter(\.isPinned).count
        switch (ids.count, pinned) {
        case (1, 1): return "Delete this pinned clip?"
        case (_, 0): return "Delete \(Formatters.count(ids.count, unit: "clip"))?"
        default: return "Delete \(Formatters.count(ids.count, unit: "clip")), \(Formatters.count(pinned)) pinned?"
        }
    }

    private var isConfirmingClipDeletion: Binding<Bool> {
        Binding(get: { pendingClipDeletion != nil }, set: { if !$0 { pendingClipDeletion = nil } })
    }

    private var isConfirmingPromptDeletion: Binding<Bool> {
        Binding(get: { pendingPromptDeletion != nil }, set: { if !$0 { pendingPromptDeletion = nil } })
    }

    private var isRenamingClip: Binding<Bool> {
        Binding(get: { renamingClip != nil }, set: { if !$0 { renamingClip = nil } })
    }
}
