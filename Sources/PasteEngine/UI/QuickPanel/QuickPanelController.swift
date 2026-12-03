import AppKit
import Observation
import SwiftUI

// MARK: - Focus

/// Logical focus targets inside the Quick Panel.
enum QuickPanelFocus: Hashable {
    case search
    case rename
    case field(String)
}

// MARK: - List data

struct QuickPanelClipSection: Identifiable {
    let id: String
    let title: String
    let items: [ClipItem]
    /// Index of the first item in the flat (keyboard) order — drives the ⌘1…⌘9 keycaps.
    let startIndex: Int
}

// MARK: - Controller

/// Brain of the Quick Panel: derived lists, selection, focus requests, fill-form values and every
/// action (shared by mouse and keyboard). Lives as long as the panel's view (which stays alive while
/// the panel is hidden), owns the local key monitor.
@MainActor @Observable
final class QuickPanelController {
    let model: AppModel
    let state: QuickPanelState

    /// Mirror of the SwiftUI focus (actual first responder among our fields).
    private(set) var focus: QuickPanelFocus?
    /// Focus push channel → the view applies `focusRequest` whenever `focusToken` changes.
    private(set) var focusRequest: QuickPanelFocus?
    private(set) var focusToken = 0
    /// Bumped to scroll the list back to the top (open, query/filter change).
    private(set) var scrollToTopToken = 0

    // Rename (clip preview title)
    private(set) var renamingClipID: UUID?
    var renameText = ""

    // Fill form
    private(set) var fillPromptID: UUID?
    var fillValues: [String: String] = [:]
    private(set) var fillContext = TemplateContext()
    /// The clipboard holds something that must not go into a prompt (a secret, a concealed or transient
    /// copy, a copy from an excluded app): `{{clipboard}}` is left out and shown masked.
    private(set) var fillClipboardWithheld = false
    /// Logical active field in the fill form (choice fields can be active without being first responder).
    private(set) var activeFieldKey: String?
    /// What the open fill form submits on ↩ (last field), ⇧↩ (single-line field) and its filled button:
    /// the action that opened it — ↩ / Fill In → Paste, ⌘↩ / Copy → Copy, ⌥↩ / Open in … → Open in AI.
    /// Stored on the panel state, so the Library can open the form with an action preset.
    private(set) var fillAction: PromptAction {
        get { state.fillAction }
        set { state.fillAction = newValue }
    }

    /// Sensitive clip revealed via the Reveal button (keyboard-reachable alternative to hovering).
    var revealedSensitiveID: UUID?

    /// The clip the panel itself selected (open / reset), while that is still the selection: when a new
    /// copy lands at the top of the list, the selection follows it. Nil once the user (or anything else)
    /// picks a row.
    @ObservationIgnored private var automaticSelectionID: UUID?

    /// A pinned clip armed for deletion: a second delete within `pinnedDeleteWindow` removes it.
    @ObservationIgnored private var armedPinnedDelete: (id: UUID, until: Date)?
    static let pinnedDeleteWindow: TimeInterval = 2

    @ObservationIgnored private var keyMonitor: Any?

    init(model: AppModel, state: QuickPanelState) {
        self.model = model
        self.state = state
    }

    // MARK: Derived data

    var trimmedQuery: String { state.query.trimmingCharacters(in: .whitespacesAndNewlines) }

    func clipSections() -> [QuickPanelClipSection] {
        let items = model.clips.filtered(state.clipFilter, query: trimmedQuery)
        guard !items.isEmpty else { return [] }
        if !trimmedQuery.isEmpty {
            return [QuickPanelClipSection(id: "results", title: "Results", items: items, startIndex: 0)]
        }
        guard state.clipFilter == .all else {
            return [QuickPanelClipSection(id: "filter", title: state.clipFilter.title, items: items, startIndex: 0)]
        }
        let pinned = items.filter(\.isPinned)
        let recent = pinned.isEmpty ? items : items.filter { !$0.isPinned }
        var sections: [QuickPanelClipSection] = []
        if !pinned.isEmpty {
            sections.append(QuickPanelClipSection(id: "pinned", title: "Pinned", items: pinned, startIndex: 0))
        }
        if !recent.isEmpty {
            sections.append(QuickPanelClipSection(id: "recent", title: "Recent", items: recent, startIndex: pinned.count))
        }
        return sections
    }

    func visibleClips() -> [ClipItem] { clipSections().flatMap(\.items) }

    func visiblePrompts() -> [Prompt] { model.prompts.filtered(state.promptFilter, query: trimmedQuery) }

    /// Clipboard texts that look like prompts (max 2 inline; the rest live in the Library).
    func visibleSuggestions() -> [ClipItem] {
        guard trimmedQuery.isEmpty, state.promptFilter == .all else { return [] }
        return Array(model.clips.suggestions.prefix(2))
    }

    var promptSectionTitle: String {
        if !trimmedQuery.isEmpty { return "Results" }
        switch state.promptFilter {
        case .all: return "All Prompts"
        case .favorites: return "Favorites"
        case .recent: return "Recently Used"
        case let .collection(id): return model.prompts.collection(id)?.name ?? "Collection"
        case let .tag(tag): return "#\(tag)"
        }
    }

    var selectedClip: ClipItem? { model.clips.item(state.selectedClipID) }
    var selectedPrompt: Prompt? { model.prompts.prompt(state.selectedPromptID) }
    var fillingPrompt: Prompt? { model.prompts.prompt(state.fillingPromptID) }

    /// Variables the user has to type (non built-in), in order of appearance.
    static func userVariables(in body: String) -> [PromptVariable] {
        PromptTemplate.variables(in: body).filter { !$0.isBuiltin }
    }

    /// True when running the prompt needs the fill form first (it has variables only the user can fill).
    static func needsFill(_ prompt: Prompt) -> Bool {
        !userVariables(in: prompt.body).isEmpty
    }

    /// Clipboard filters offered as chips: Hidden only appears when something is hidden (or it's active).
    var clipFilters: [ClipFilter] {
        let hasSensitive = model.clips.items.contains(where: \.isSensitive)
        return ClipFilter.allCases.filter { $0 != .sensitive || hasSensitive || state.clipFilter == .sensitive }
    }

    /// Prompt filters in chip order: All, Favorites, Recent, the active #tag (if any), collections.
    var promptFilters: [PromptFilter] {
        var filters: [PromptFilter] = [.all, .favorites, .recent]
        if case .tag = state.promptFilter { filters.append(state.promptFilter) }
        return filters + model.prompts.collections.map { .collection($0.id) }
    }

    // MARK: Motion

    var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    func animate(_ animation: Animation = Theme.Motion.selection, _ body: () -> Void) {
        if reduceMotion { body() } else { withAnimation(animation, body) }
    }

    // MARK: Focus

    func requestFocus(_ target: QuickPanelFocus?) {
        focusRequest = target
        focusToken &+= 1
    }

    /// Called by the view whenever the SwiftUI focus changes.
    func focusDidChange(to newFocus: QuickPanelFocus?) {
        let old = focus
        focus = newFocus
        if case let .field(key) = newFocus { activeFieldKey = key }
        if old == .rename, newFocus != .rename, renamingClipID != nil { commitRename() }
    }

    /// Focuses the search field and puts the caret at the end (instead of selecting everything).
    func focusSearchKeepingText(in window: NSWindow?) {
        requestFocus(.search)
        moveCaretToEnd(in: window, attempt: 0)
    }

    private func moveCaretToEnd(in window: NSWindow?, attempt: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 0 : 0.05)) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let editor = window?.firstResponder as? NSTextView, editor.isEditable {
                    editor.moveToEndOfDocument(nil)
                } else if attempt < 3 {
                    self.moveCaretToEnd(in: window, attempt: attempt + 1)
                }
            }
        }
    }

    // MARK: Lifecycle

    /// First appearance: keep a valid preconfigured selection, focus the right field.
    func viewDidAppear() {
        reconcileSelection()
        if state.pendingPreselect {
            applyPreselect()
            return
        }
        if let prompt = fillingPrompt {
            prepareFill(for: prompt, focusFirstField: true)
        } else {
            requestFocus(.search)
        }
    }

    /// Every time the panel is shown (`state.openCount` changed).
    func panelDidOpen() {
        renamingClipID = nil
        revealedSensitiveID = nil
        if state.pendingPreselect {
            applyPreselect()
            return
        }
        if let prompt = fillingPrompt {
            // A fill form left open survives the reopen ("Reset on open" off): typed values stay, the
            // built-ins (clipboard, date, app) are read again.
            prepareFill(for: prompt, focusFirstField: true)
            return
        }
        selectFirst()
        scrollToTopToken &+= 1
        requestFocus(.search)
    }

    /// Opened by `showPanel(_:preselectPrompt:fill:)` (Library › Use in Panel): keep that prompt
    /// selected and open its fill form with the preset action, fresh values and context.
    private func applyPreselect() {
        if let prompt = fillingPrompt {
            beginFill(prompt, action: state.fillAction)
        } else {
            requestFocus(.search)
        }
        // The open itself may still reset the results (previous session's query / chip): give it a
        // moment before `resultsDidReset` may cancel the form or move the selection again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.state.pendingPreselect = false
        }
    }

    /// The vault locked (or failed): drop everything the panel derived from decrypted content — form
    /// values and context (they may hold clipboard text), a rename in progress, a revealed secret.
    func dropVaultState() {
        fillValues = [:]
        fillContext = TemplateContext()
        fillClipboardWithheld = false
        fillPromptID = nil
        activeFieldKey = nil
        renamingClipID = nil
        renameText = ""
        revealedSensitiveID = nil
        armedPinnedDelete = nil
    }

    /// Panel ordered out: finish a pending rename and re-mask any revealed secret.
    func panelDidHide() {
        if renamingClipID != nil { commitRename() }
        revealedSensitiveID = nil
        armedPinnedDelete = nil
    }

    /// Query, filter or tab changed: jump to the top hit.
    func resultsDidReset() {
        guard !state.pendingPreselect else { return }  // the open itself; keep the preselected prompt
        // The list under the form changed (typing, filter chip): the form no longer matches it.
        if state.fillingPromptID != nil { cancelFill(refocus: focus != .search) }
        renamingClipID = nil
        selectFirst()
        scrollToTopToken &+= 1
    }

    // MARK: Selection

    func reconcileSelection() {
        switch state.tab {
        case .clipboard:
            let ids = visibleClips().map(\.id)
            // A copy made while the panel is open lands on top: follow it unless a row was picked since.
            if let automatic = automaticSelectionID, state.selectedClipID == automatic, renamingClipID == nil,
               let first = ids.first, first != automatic {
                state.selectedClipID = first
                automaticSelectionID = first
                return
            }
            if let selected = state.selectedClipID, ids.contains(selected) { return }
            state.selectedClipID = ids.first
        case .prompts:
            let ids = visiblePrompts().map(\.id)
            if let selected = state.selectedPromptID, ids.contains(selected) { return }
            state.selectedPromptID = ids.first
        }
    }

    func selectFirst() {
        switch state.tab {
        case .clipboard:
            state.selectedClipID = visibleClips().first?.id
            automaticSelectionID = state.selectedClipID
        case .prompts: state.selectedPromptID = visiblePrompts().first?.id
        }
    }

    func select(clip id: UUID) {
        automaticSelectionID = nil
        guard state.selectedClipID != id else { return }
        if renamingClipID != nil { commitRename() }
        animate { state.selectedClipID = id }
        revealedSensitiveID = nil
    }

    func select(prompt id: UUID) {
        if let filling = state.fillingPromptID, filling != id { cancelFill(refocus: true) }
        guard state.selectedPromptID != id else { return }
        animate { state.selectedPromptID = id }
    }

    func moveSelection(by delta: Int) {
        if state.tab == .clipboard { automaticSelectionID = nil }
        switch state.tab {
        case .clipboard:
            let ids = visibleClips().map(\.id)
            guard let next = Self.step(ids, from: state.selectedClipID, by: delta) else { return }
            select(clip: next)
        case .prompts:
            let ids = visiblePrompts().map(\.id)
            guard let next = Self.step(ids, from: state.selectedPromptID, by: delta) else { return }
            select(prompt: next)
        }
    }

    func selectEdge(last: Bool) {
        switch state.tab {
        case .clipboard:
            if let id = last ? visibleClips().last?.id : visibleClips().first?.id { select(clip: id) }
        case .prompts:
            if let id = last ? visiblePrompts().last?.id : visiblePrompts().first?.id { select(prompt: id) }
        }
    }

    private static func step(_ ids: [UUID], from current: UUID?, by delta: Int) -> UUID? {
        guard !ids.isEmpty else { return nil }
        guard let current, let index = ids.firstIndex(of: current) else { return ids.first }
        return ids[min(max(index + delta, 0), ids.count - 1)]
    }

    func switchTab(to tab: PanelTab? = nil) {
        let target = tab ?? (state.tab == .clipboard ? .prompts : .clipboard)
        guard target != state.tab else { return }
        if state.fillingPromptID != nil { cancelFill(refocus: false) }
        renamingClipID = nil
        animate(Theme.Motion.snappy) { state.tab = target }
        requestFocus(.search)
    }

    /// ← / → with an empty search: steps through the current tab's filter chips (wrapping around).
    func cycleFilter(by delta: Int) {
        switch state.tab {
        case .clipboard:
            guard let next = Self.cycled(clipFilters, from: state.clipFilter, by: delta) else { return }
            animate(Theme.Motion.snappy) { state.clipFilter = next }
        case .prompts:
            guard let next = Self.cycled(promptFilters, from: state.promptFilter, by: delta) else { return }
            animate(Theme.Motion.snappy) { state.promptFilter = next }
        }
    }

    static func cycled<T: Equatable>(_ items: [T], from current: T, by delta: Int) -> T? {
        guard !items.isEmpty else { return nil }
        let index = items.firstIndex(of: current) ?? 0
        let count = items.count
        return items[((index + delta) % count + count) % count]
    }

    // MARK: Clip actions

    /// ↩ pastes the way the user set as default ("Paste as plain text by default" applies to text clips
    /// only — files stay files, images stay images). ⇧↩ (`alternate`) pastes the other way: plain text
    /// ↔ with formatting, a file's paths, an image's recognized text. See `alternatePaste(for:)`.
    func paste(_ clip: ClipItem, alternate: Bool = false) {
        let plain = Self.pastesPlainText(clip, alternate: alternate && Self.hasAlternatePaste(clip),
                                         plainByDefault: model.preferences.pastePlainTextByDefault)
        Task { await model.paste(clip, plainText: plain) }
    }

    /// Whether a paste of `clip` drops formatting / pastes text instead of the file or image.
    static func pastesPlainText(_ clip: ClipItem, alternate: Bool, plainByDefault: Bool) -> Bool {
        let defaultPlain = plainByDefault && clip.contentType == .text
        return alternate ? !defaultPlain : defaultPlain
    }

    /// Whether ⇧↩ pastes something different from ↩ for this clip (else no hint / menu item is shown).
    static func hasAlternatePaste(_ clip: ClipItem) -> Bool {
        switch clip.contentType {
        case .text: return QuickPanelClipFormat.isFormatted(clip)
        case .file: return true
        case .image: return clip.ocrText?.isEmpty == false
        }
    }

    /// Wording of the ⇧↩ paste: footer hint, context-menu title and symbol.
    func alternatePaste(for clip: ClipItem) -> (hint: String, menuTitle: String, systemImage: String) {
        switch clip.contentType {
        case .text:
            return model.preferences.pastePlainTextByDefault
                ? ("With Formatting", "Paste with Formatting", "textformat")
                : ("Plain Text", "Paste as Plain Text", "textformat")
        case .file:
            return ("As Paths", "Paste as File Paths", "text.alignleft")
        case .image:
            return ("Image Text", "Paste Text from Image", "text.viewfinder")
        }
    }

    func copy(_ clip: ClipItem) {
        Task { await model.copy(clip) }
    }

    func togglePin(_ clip: ClipItem) {
        animate(Theme.Motion.snappy) { model.togglePin(clip) }
    }

    func saveAsPrompt(_ clip: ClipItem) {
        guard canSaveAsPrompt(clip) else { return }
        model.saveAsPrompt(clip)
    }

    func canSaveAsPrompt(_ clip: ClipItem) -> Bool {
        clip.contentType == .text && !clip.isSensitive && !(clip.text ?? "").isEmpty
            && [.plain, .richText, .code, .json].contains(clip.category)
    }

    /// Removes a clip (⌘⌫, trash button, menu). Pinned clips are "keep" items, so the first delete only
    /// arms it and a second one within `pinnedDeleteWindow` removes it. ⌘Z brings a deleted clip back
    /// while the app's undo window is open (`undoDelete()`).
    func delete(_ clip: ClipItem) {
        if clip.isPinned {
            let now = Date()
            guard let armed = armedPinnedDelete, armed.id == clip.id, armed.until > now else {
                armedPinnedDelete = (clip.id, now.addingTimeInterval(Self.pinnedDeleteWindow))
                HUD.show("Pinned — delete again to remove it", systemImage: "pin.fill")
                return
            }
        }
        armedPinnedDelete = nil
        let ids = visibleClips().map(\.id)
        if state.selectedClipID == clip.id, let index = ids.firstIndex(of: clip.id) {
            let neighbor = index + 1 < ids.count ? ids[index + 1] : (index > 0 ? ids[index - 1] : nil)
            state.selectedClipID = neighbor
        }
        if renamingClipID == clip.id { renamingClipID = nil }
        animate(Theme.Motion.snappy) { model.delete([clip]) }
    }

    /// ⌘Z: restores the clip(s) removed by the last delete and selects the first one. Returns false
    /// when there is nothing to undo (then ⌘Z keeps its text-editing meaning).
    func undoDelete() -> Bool {
        let restored = model.undoLastDelete()
        guard let first = restored.first else { return false }
        armedPinnedDelete = nil
        if state.tab != .clipboard { switchTab(to: .clipboard) }
        automaticSelectionID = nil
        animate(Theme.Motion.snappy) { state.selectedClipID = first }
        return true
    }

    /// "Copy Text from Image": a screenshot whose text holds a secret is copied concealed and wiped later.
    func copyRecognizedText(_ clip: ClipItem) {
        model.copyRecognizedText(clip)
    }

    /// "Don't Record from <App>" (adds the clip's source app to the excluded apps; existing clips stay).
    func excludeSourceApp(_ clip: ClipItem) {
        guard let source = ClipActions.excludableSource(of: clip, model: model) else { return }
        ClipActions.stopRecording(from: source.bundleID, name: source.name, model: model)
    }

    func beginRename(_ clip: ClipItem) {
        if state.selectedClipID != clip.id { state.selectedClipID = clip.id }
        renameText = ClipText.renameText(for: clip)  // never prefills a secret's content
        renamingClipID = clip.id
        requestFocus(.rename)
    }

    func commitRename() {
        guard let id = renamingClipID, let clip = model.clips.item(id) else {
            renamingClipID = nil
            return
        }
        renamingClipID = nil
        let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Unchanged auto title → keep it automatic (no custom title).
        if trimmed != ClipText.renameText(for: clip) || clip.customTitle != nil {
            model.rename(clip, to: trimmed.isEmpty ? nil : trimmed)
        }
        if focus == .rename || focus == nil { requestFocus(.search) }
    }

    func cancelRename() {
        renamingClipID = nil
        requestFocus(.search)
    }

    func openInLibrary() {
        switch state.tab {
        case .clipboard:
            model.windows.showLibrary(state.selectedClipID.map { .clip($0) } ?? .clipboard(state.clipFilter))
        case .prompts:
            model.windows.showLibrary(state.selectedPromptID.map { .prompt($0) } ?? .prompts(state.promptFilter))
        }
    }

    // MARK: Prompt actions

    /// Where a prompt action goes: straight to the app when there is nothing to type, otherwise to the
    /// fill form with the action preset as what ↩ submits.
    enum PromptRoute: Equatable {
        case run(PromptAction)
        case fill(PromptAction)
    }

    static func route(_ action: PromptAction, for prompt: Prompt) -> PromptRoute {
        needsFill(prompt) ? .fill(action) : .run(action)
    }

    /// Every prompt action (↩ / ⌘↩ / ⌥↩, buttons, menus) goes through here, so a prompt with variables
    /// is never sent with blanks: it opens the fill form instead, with `action` as its default.
    func perform(_ action: PromptAction, on prompt: Prompt) {
        switch Self.route(action, for: prompt) {
        case let .run(action):
            Task { await model.run(prompt, values: [:], action: action) }
        case let .fill(action):
            beginFill(prompt, action: action)
        }
    }

    /// ↩ / double-click on a prompt: fill form when it has user variables, else pastes right away.
    func primaryAction(for prompt: Prompt) {
        perform(.paste, on: prompt)
    }

    /// Button / menu title of a prompt action, e.g. "Open in Claude".
    func title(for action: PromptAction) -> String {
        switch action {
        case .paste: state.hasPasteTarget ? "Paste" : "Copy"  // nowhere to paste: it is only copied
        case .copy: "Copy"
        case let .openInAI(target): "Open in \((target ?? model.preferences.defaultAITarget).title)"
        }
    }

    func systemImage(for action: PromptAction) -> String {
        switch action {
        case .paste: "arrow.turn.down.left"
        case .copy: "doc.on.doc"
        case let .openInAI(target): (target ?? model.preferences.defaultAITarget).systemImage
        }
    }

    func toggleFavorite(_ prompt: Prompt) {
        animate(Theme.Motion.snappy) { model.prompts.toggleFavorite(prompt.id) }
    }

    func edit(_ prompt: Prompt) {
        model.windows.showLibrary(.prompt(prompt.id))
    }

    func saveSuggestion(_ clip: ClipItem) {
        animate(Theme.Motion.snappy) { _ = model.saveAsPrompt(clip) }
    }

    func dismissSuggestion(_ clip: ClipItem) {
        animate(Theme.Motion.snappy) { model.dismissSuggestion(clip) }
    }

    // MARK: Fill form

    /// Opens the fill form; `action` is what ↩ on the last field (and the form's filled button) does.
    func beginFill(_ prompt: Prompt, action: PromptAction = .paste) {
        state.selectedPromptID = prompt.id
        fillAction = action
        prepareFill(for: prompt, focusFirstField: true, force: true)
        animate(Theme.Motion.smooth) { state.fillingPromptID = prompt.id }
    }

    func prepareFill(for prompt: Prompt, focusFirstField: Bool, force: Bool = false) {
        let variables = PromptTemplate.variables(in: prompt.body)
        let resolved = model.resolveTemplateContext()  // never a secret / concealed / excluded copy
        fillContext = resolved.context
        fillClipboardWithheld = resolved.clipboardWithheld
        if force || fillPromptID != prompt.id {
            fillValues = PromptTemplate.initialValues(for: variables, context: resolved.context)
            fillPromptID = prompt.id
            activeFieldKey = variables.first { !$0.isBuiltin }?.key
        } else {
            // Same form again (reopened panel): refresh the built-ins, keep what the user typed.
            let builtins = PromptTemplate.initialValues(for: variables.filter(\.isBuiltin), context: resolved.context)
            for (key, value) in builtins { fillValues[key] = value }
        }
        if focusFirstField {
            let first = Self.userVariables(in: prompt.body).first
            activeFieldKey = first?.key
            requestFocus(first.map { .field($0.key) } ?? .search)
        }
    }

    func cancelFill(refocus: Bool = true) {
        guard state.fillingPromptID != nil else { return }
        animate(Theme.Motion.smooth) { state.fillingPromptID = nil }
        activeFieldKey = nil
        fillAction = .paste
        if refocus { requestFocus(.search) }
    }

    /// The form went away without `cancelFill` (vault locked, panel reset on open): forget its preset.
    func fillDidEnd() {
        fillAction = .paste
        activeFieldKey = nil
    }

    func submitFill(_ action: PromptAction) {
        guard let prompt = fillingPrompt else { return }
        let keys = Set(Self.userVariables(in: prompt.body).map(\.key))
        let values = renderValues.filter { keys.contains($0.key) }
        let context = fillContext
        let withheld = fillClipboardWithheld
        Task {
            // Exactly the built-ins the preview showed (not re-read at submit time).
            await model.run(prompt, values: values, action: action, context: context, clipboardWithheld: withheld)
            // Copy keeps the form open (the panel stays up); paste / open in AI hide the panel.
            if action != .copy, !state.isVisible {
                state.fillingPromptID = nil
                activeFieldKey = nil
                fillAction = .paste
            }
        }
    }

    /// Form values as they are rendered and sent: a field cleared to nothing (or only spaces) whose
    /// variable has a default or options falls back to it — the value its placeholder shows — instead
    /// of rendering a blank.
    var renderValues: [String: String] {
        guard let prompt = fillingPrompt else { return fillValues }
        return Self.effectiveValues(fillValues, variables: PromptTemplate.variables(in: prompt.body))
    }

    static func effectiveValues(_ values: [String: String], variables: [PromptVariable]) -> [String: String] {
        var result = values
        for variable in variables where !variable.isBuiltin && variable.fallbackValue != nil {
            guard let value = result[variable.key],
                  value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            // No value → the template uses this token's own default / first option.
            result[variable.key] = nil
        }
        return result
    }

    /// Whether a user variable will render non-empty with the current values (drives "2 of 3").
    func isFilled(_ variable: PromptVariable) -> Bool {
        let value = renderValues[variable.key] ?? variable.fallbackValue ?? ""
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func activateField(_ key: String) {
        activeFieldKey = key
        requestFocus(.field(key))
    }

    func focusAdjacentField(forward: Bool) {
        guard let prompt = fillingPrompt else { return }
        let keys = Self.userVariables(in: prompt.body).map(\.key)
        guard !keys.isEmpty else { return }
        let index = activeFieldKey.flatMap { keys.firstIndex(of: $0) } ?? (forward ? -1 : keys.count)
        let next = (index + (forward ? 1 : -1) + keys.count) % keys.count
        activateField(keys[next])
    }

    var isActiveFieldLast: Bool {
        guard let prompt = fillingPrompt else { return true }
        let keys = Self.userVariables(in: prompt.body).map(\.key)
        guard let active = activeFieldKey else { return true }
        return keys.last == active
    }

    var activeVariable: PromptVariable? {
        guard let prompt = fillingPrompt, let key = activeFieldKey else { return nil }
        return Self.userVariables(in: prompt.body).first { $0.key == key }
    }

    func cycleOption(of variable: PromptVariable, by delta: Int) {
        guard variable.isChoice else { return }
        let options = variable.options
        let current = fillValues[variable.key].flatMap { options.firstIndex(of: $0) } ?? 0
        let next = (current + delta + options.count) % options.count
        animate(Theme.Motion.snappy) { fillValues[variable.key] = options[next] }
    }

    func binding(for key: String) -> Binding<String> {
        Binding(get: { [weak self] in self?.fillValues[key] ?? "" },
                set: { [weak self] in self?.fillValues[key] = $0 })
    }

    // MARK: Keyboard

    func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return handled ? nil : event
        }
    }

    func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    private enum Key {
        static let returnKey: UInt16 = 36, enter: UInt16 = 76, tab: UInt16 = 48, escape: UInt16 = 53
        static let delete: UInt16 = 51, up: UInt16 = 126, down: UInt16 = 125, left: UInt16 = 123, right: UInt16 = 124
        static let pageUp: UInt16 = 116, pageDown: UInt16 = 121, home: UInt16 = 115, end: UInt16 = 119
        /// Physical number row (layout independent): 1…9.
        static let digits: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]
    }

    /// Returns true when the event was consumed.
    private func handle(_ event: NSEvent) -> Bool {
        guard state.isVisible, let window = event.window, window is FloatingPanel, window.isKeyWindow else { return false }
        let editor = window.firstResponder as? NSTextView
        if editor?.hasMarkedText() == true { return false }  // IME composition owns the keys
        let isEditingText = editor?.isEditable == true
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let code = event.keyCode
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // ⌘Z right after deleting a clip restores it — unless the search field has text to undo, or a
        // rename / fill-in field is being edited (their own undo wins).
        if flags == .command, chars == "z", model.phase == .unlocked, focus == .search || focus == nil,
           !(isEditingText && !state.query.isEmpty), undoDelete() {
            return true
        }

        // Standard editing shortcuts always reach the text system.
        if flags == .command, ["a", "c", "v", "x", "z"].contains(chars) { return false }
        if flags == [.command, .shift], chars == "z" { return false }

        // Window-level shortcuts.
        if flags == .command {
            switch chars {
            case ",": model.windows.showSettings(nil); return true
            case "o": openInLibrary(); return true
            case "w": model.windows.hidePanel(); return true
            default: break
            }
        }

        guard model.phase == .unlocked else { return handleLocked(code: code, flags: flags) }
        if renamingClipID != nil, focus == .rename { return handleRename(code: code, flags: flags) }
        if state.fillingPromptID != nil, focus != .search {
            return handleFill(code: code, flags: flags, editor: isEditingText ? editor : nil)
        }
        return handleList(event, code: code, flags: flags, chars: chars, isEditingText: isEditingText, window: window)
    }

    private func handleLocked(code: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        switch code {
        case Key.returnKey, Key.enter:
            if model.phase == .locked { Task { await model.unlock() } }
            return true
        case Key.escape:
            model.windows.hidePanel()
            return true
        case Key.tab where flags.isEmpty || flags == .shift:
            switchTab()
            return true
        default:
            return false
        }
    }

    private func handleRename(code: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        switch code {
        case Key.returnKey, Key.enter: commitRename(); return true
        case Key.escape: cancelRename(); return true
        default: return false
        }
    }

    private func handleFill(code: UInt16, flags: NSEvent.ModifierFlags, editor: NSTextView?) -> Bool {
        switch code {
        case Key.escape:
            cancelFill()
            return true
        case Key.tab where flags.isEmpty || flags == .shift:
            focusAdjacentField(forward: flags.isEmpty)
            return true
        case Key.returnKey, Key.enter:
            if flags == .command { submitFill(.copy); return true }
            if flags == .option { submitFill(.openInAI(nil)); return true }
            if flags == .shift {
                if let editor, activeVariable?.isMultiline == true {
                    editor.insertNewlineIgnoringFieldEditor(nil)
                } else {
                    submitFill(fillAction)
                }
                return true
            }
            guard flags.isEmpty else { return false }
            if isActiveFieldLast { submitFill(fillAction) } else { focusAdjacentField(forward: true) }
            return true
        case Key.left, Key.right:
            guard flags.isEmpty, editor == nil, let variable = activeVariable, variable.isChoice else { return false }
            cycleOption(of: variable, by: code == Key.right ? 1 : -1)
            return true
        default:
            return false
        }
    }

    private func handleList(_ event: NSEvent, code: UInt16, flags: NSEvent.ModifierFlags, chars: String,
                            isEditingText: Bool, window: NSWindow) -> Bool {
        switch code {
        case Key.up where flags.isEmpty:
            moveSelection(by: -1); return true
        case Key.down where flags.isEmpty:
            moveSelection(by: 1); return true
        case Key.up where flags == .command, Key.home where flags.isEmpty:
            selectEdge(last: false); return true
        case Key.down where flags == .command, Key.end where flags.isEmpty:
            selectEdge(last: true); return true
        case Key.pageUp:
            moveSelection(by: -8); return true
        case Key.pageDown:
            moveSelection(by: 8); return true
        case Key.left where flags.isEmpty && state.query.isEmpty, Key.right where flags.isEmpty && state.query.isEmpty:
            // No search text → no caret to move: the arrows step through the filter chips.
            cycleFilter(by: code == Key.right ? 1 : -1); return true
        case Key.returnKey, Key.enter:
            performReturn(flags: flags); return true
        case Key.tab where flags.isEmpty || flags == .shift:
            switchTab(); return true
        case Key.escape:
            if !state.query.isEmpty {
                state.query = ""
                requestFocus(.search)
            } else {
                model.windows.hidePanel()
            }
            return true
        case Key.delete where flags == .command:
            // With a query in the search field ⌘⌫ keeps its text-editing meaning (delete to line start).
            guard state.tab == .clipboard, !(isEditingText && focus == .search && !state.query.isEmpty),
                  let clip = selectedClip else { return false }
            delete(clip)
            return true
        default:
            break
        }

        if flags == .control {
            if chars == "p" { moveSelection(by: -1); return true }
            if chars == "n" { moveSelection(by: 1); return true }
        }

        if flags == .command {
            if let digit = Key.digits[code] {
                activateRow(at: digit - 1)
                return true
            }
            switch chars {
            case "p":
                if state.tab == .clipboard, let clip = selectedClip { togglePin(clip) }
                if state.tab == .prompts, let prompt = selectedPrompt { toggleFavorite(prompt) }
                return true
            case "s":
                if state.tab == .clipboard, let clip = selectedClip { saveAsPrompt(clip) }
                if state.tab == .prompts, let suggestion = visibleSuggestions().first { saveSuggestion(suggestion) }
                return true
            case "e":
                if state.tab == .prompts, let prompt = selectedPrompt { edit(prompt) }
                if state.tab == .clipboard, let clip = selectedClip { beginRename(clip) }
                return true
            case "f":
                requestFocus(.search)
                return true
            default:
                break
            }
        }

        // Printable typing while focus is elsewhere goes to the search field.
        if !isEditingText, flags.isDisjoint(with: [.command, .control]),
           let typed = event.characters, Self.isPrintable(typed) {
            state.query += typed
            focusSearchKeepingText(in: window)
            return true
        }
        return false
    }

    private func performReturn(flags: NSEvent.ModifierFlags) {
        switch state.tab {
        case .clipboard:
            guard let clip = selectedClip else { return }
            if flags == .command { copy(clip) } else if flags.isEmpty || flags == .shift {
                paste(clip, alternate: flags == .shift)
            }
        case .prompts:
            guard let prompt = selectedPrompt else { return }
            switch flags {
            case .command: perform(.copy, on: prompt)
            case .option: perform(.openInAI(nil), on: prompt)
            case [], .shift: primaryAction(for: prompt)
            default: break
            }
        }
    }

    private func activateRow(at index: Int) {
        switch state.tab {
        case .clipboard:
            let clips = visibleClips()
            guard clips.indices.contains(index) else { return }
            paste(clips[index])
        case .prompts:
            let prompts = visiblePrompts()
            guard prompts.indices.contains(index) else { return }
            primaryAction(for: prompts[index])
        }
    }

    private static func isPrintable(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            !(scalar.value < 0x20 || scalar.value == 0x7F || (0xF700...0xF8FF).contains(scalar.value))
        }
    }
}
