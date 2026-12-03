import AppKit
import Foundation
import Observation

// The menu bar dashboard's data: pure, testable derivations (stats, "needs attention") plus the
// observable `DashboardState` the view renders from.
//
// Privacy: everything here is derived from the unlocked, in-memory stores when the dashboard opens
// (and while it stays open) — never persisted, never logged — and dropped when it closes or the vault
// locks (SECURITY.md: decrypted data and what's derived from it only live while unlocked).

// MARK: - Stats

/// "At a glance" numbers. Pure value; computed by `DashboardStats.compute`.
struct DashboardStats: Equatable, Sendable {
    struct Day: Equatable, Identifiable, Sendable {
        /// Start of that calendar day (local midnight; DST-safe).
        var start: Date
        var count: Int
        var isToday: Bool
        /// One-letter weekday ("M"), shown under the chart's bars.
        var label: String
        var id: Date { start }
    }

    /// Clips first captured today (local calendar day).
    var today: Int
    /// The last seven calendar days (a rolling window, not the calendar week), oldest first; the
    /// last one is today.
    var week: [Day]
    var weekTotal: Int { week.reduce(0) { $0 + $1.count } }
    /// Secrets currently kept (hidden) in the vault.
    var hiddenSecrets: Int
    /// Secrets deleted automatically during this session (in-memory counter; 0 = nothing to show).
    var autoDeletedSecrets: Int
    var storageBytes: Int64

    static let empty = DashboardStats(today: 0, week: [], hiddenSecrets: 0, autoDeletedSecrets: 0, storageBytes: 0)

    /// Buckets clips by the calendar day they were captured (`createdAt`) using `calendar` — day
    /// boundaries come from `startOfDay` / `date(byAdding: .day)`, never from 86 400-second steps, so
    /// 23- and 25-hour days around DST changes count correctly.
    static func compute(clips: [ClipItem], autoDeletedSecrets: Int = 0, storageBytes: Int64 = 0,
                        now: Date = .now, calendar: Calendar = .autoupdatingCurrent,
                        locale: Locale = Formatters.displayLocale) -> DashboardStats {
        let startOfToday = calendar.startOfDay(for: now)
        // Day starts, oldest first: today − 6 … today.
        let starts: [Date] = (0..<7).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: startOfToday) }
        guard let windowStart = starts.first,
              let tomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) else { return .empty }

        var counts = Array(repeating: 0, count: starts.count)
        var hidden = 0
        for clip in clips {
            if clip.isSensitive { hidden += 1 }
            let created = clip.createdAt
            guard created >= windowStart, created < tomorrow else { continue }
            // Last day start that is ≤ created (7 entries: a linear scan is cheapest).
            if let index = starts.lastIndex(where: { $0 <= created }) { counts[index] += 1 }
        }
        let symbols = weekdaySymbols(calendar: calendar, locale: locale)
        let days = starts.enumerated().map { index, start in
            Day(start: start, count: counts[index], isToday: index == starts.count - 1,
                label: symbols[(calendar.component(.weekday, from: start) - 1) % symbols.count])
        }
        return DashboardStats(today: counts.last ?? 0, week: days, hiddenSecrets: hidden,
                              autoDeletedSecrets: autoDeletedSecrets, storageBytes: storageBytes)
    }

    /// The chart's bar height: linear, `count / peak` of `maxHeight`, at least 4 pt for any copy and a
    /// 2 pt stub for an empty day (so "none" and "one" never look alike). Pure.
    static func barHeight(_ count: Int, peak: Int, maxHeight: CGFloat) -> CGFloat {
        guard count > 0 else { return 2 }
        let scaled = maxHeight * CGFloat(count) / CGFloat(max(peak, 1))
        return min(maxHeight, max(4, scaled.rounded()))
    }

    private static func weekdaySymbols(calendar: Calendar, locale: Locale) -> [String] {
        var calendar = calendar
        calendar.locale = locale
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        return symbols.count == 7 ? symbols : ["S", "M", "T", "W", "T", "F", "S"]
    }
}

// MARK: - Needs attention

/// Something that keeps Paste Engine from working fully, with a one-click fix. Ordered by impact.
enum DashboardAttention: Hashable, Identifiable, Sendable {
    /// macOS "Paste from Other Apps" is set to Deny: nothing can be recorded.
    case clipboardBlocked
    /// Recording was paused by the user.
    case recordingPaused
    /// The vault is locked (Touch ID): the history is sealed until it is unlocked.
    case vaultLocked
    /// Direct pasting is on but Accessibility isn't granted.
    case accessibility
    /// Global shortcuts another app already uses (display strings, e.g. "⇧⌘V").
    case shortcutConflict([String])
    /// The vault key waits for the Mac to be unlocked to bind to the Secure Enclave.
    case secureEnclavePending

    var id: String {
        switch self {
        case .clipboardBlocked: "clipboardBlocked"
        case .recordingPaused: "recordingPaused"
        case .vaultLocked: "vaultLocked"
        case .accessibility: "accessibility"
        case .shortcutConflict: "shortcutConflict"
        case .secureEnclavePending: "secureEnclavePending"
        }
    }

    static func items(phase: VaultPhase, isCapturePaused: Bool, pasteboardAccessDenied: Bool,
                      accessibilityTrusted: Bool, autoPaste: Bool, conflictingShortcuts: [String],
                      secureEnclavePending: Bool) -> [DashboardAttention] {
        var items: [DashboardAttention] = []
        if pasteboardAccessDenied { items.append(.clipboardBlocked) }
        if isCapturePaused { items.append(.recordingPaused) }
        if phase == .locked { items.append(.vaultLocked) }
        if autoPaste, !accessibilityTrusted { items.append(.accessibility) }
        if !conflictingShortcuts.isEmpty { items.append(.shortcutConflict(conflictingShortcuts)) }
        if secureEnclavePending, phase == .unlocked { items.append(.secureEnclavePending) }
        return items
    }

    @MainActor
    static func items(for model: AppModel) -> [DashboardAttention] {
        let prefs = model.preferences
        let conflicts = HotKeyID.allCases.filter { model.hotKeyConflicts.contains($0) }.map { id -> String in
            switch id {
            case .clipboardPanel: prefs.clipboardHotKey.displayString
            case .promptsPanel: prefs.promptsHotKey.displayString
            }
        }
        return items(phase: model.phase, isCapturePaused: model.isCapturePaused,
                     pasteboardAccessDenied: model.pasteboardAccess == .alwaysDeny,
                     accessibilityTrusted: model.isAccessibilityTrusted, autoPaste: prefs.autoPaste,
                     conflictingShortcuts: conflicts,
                     secureEnclavePending: model.vaultStatus.isSecureEnclaveBindingPending)
    }
}

// MARK: - State

/// What the dashboard shows, cached: derived lists and stats are computed when it opens and again
/// when the stores change while it is open (coalesced) — never on every render and never while it
/// is closed. Owned by `StatusBarController`, rendered by `DashboardView`.
@MainActor @Observable
final class DashboardState {
    /// How many recent clips the dashboard holds; the list scrolls (trackpad / ↑ ↓) beyond the rows
    /// that fit its viewport. "Show All" opens the Library for the rest.
    static let recentLimit = 30
    /// Rows the recent list's viewport shows at once.
    static let recentViewportRows = 5
    /// Viewport rows while something else competes for the room (attention items, the suggestion banner).
    static let compactRecentViewportRows = 3
    static let favoriteLimit = 4
    static let clipResultLimit = 5
    static let promptResultLimit = 3

    /// Incremented on every open (focus the search field, replay the drop-down, scroll to top).
    var openCount = 0
    var isVisible = false
    var query = ""
    /// Keyboard selection: an index into `items(for:)` — the search results while searching, the
    /// visible recent clips and favorite prompts otherwise. nil = nothing selected.
    var selection: Int?

    /// Whether a pick can be pasted into another app: false when the dashboard was opened over one of
    /// Paste Engine's own windows (a pick is then only copied, like the Quick Panel). Captured on open.
    private(set) var hasPasteTarget = true
    /// Name of the app a pick is pasted into (captured on open; nil when unknown).
    private(set) var targetAppName: String?

    private(set) var stats: DashboardStats = .empty
    private(set) var recent: [ClipItem] = []
    private(set) var favorites: [Prompt] = []
    private(set) var collections: [UUID: PromptCollection] = [:]
    private(set) var suggestionCount = 0
    private(set) var clipResults: [ClipItem] = []
    private(set) var promptResults: [Prompt] = []

    /// Layout measurements reported by the view; the panel's height follows `totalHeight`.
    var headerHeight: CGFloat = 0
    var bodyHeight: CGFloat = 0
    var footerHeight: CGFloat = 0
    /// Upper bound for the panel's height on any screen.
    static let maxHeight: CGFloat = 860
    /// Room below the menu bar on the dashboard's screen (`DashboardPanel.maxHeight`), set by the
    /// controller before it lays the panel out. The scroll area shrinks so header and footer always fit.
    var availableHeight: CGFloat = DashboardState.maxHeight
    var heightLimit: CGFloat { min(Self.maxHeight, max(availableHeight, 1)) }
    var scrollHeight: CGFloat {
        Self.scrollHeight(body: bodyHeight, header: headerHeight, footer: footerHeight, limit: heightLimit)
    }
    var totalHeight: CGFloat { headerHeight + scrollHeight + footerHeight }

    /// Height of the scrolling middle part: all of the body when it fits, otherwise what is left of
    /// `limit` once header and footer have their (fixed) room. Pure.
    static func scrollHeight(body: CGFloat, header: CGFloat, footer: CGFloat, limit: CGFloat) -> CGFloat {
        max(0, min(body, limit - header - footer))
    }

    /// Snapshot overrides (`--snapshot` only): render a phase / attention list / setting the demo can't reach.
    var previewPhase: VaultPhase?
    var previewAttention: [DashboardAttention]?
    var previewRequireUnlock: Bool?

    @ObservationIgnored private var isTracking = false
    @ObservationIgnored private var refreshScheduled = false

    var isSearching: Bool { !trimmedQuery.isEmpty }
    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    struct Result: Identifiable, Hashable {
        enum Kind: Hashable { case clip(ClipItem), prompt(Prompt) }
        let kind: Kind
        var id: UUID {
            switch kind {
            case let .clip(clip): clip.id
            case let .prompt(prompt): prompt.id
            }
        }
    }

    /// Search results in display order: clips, then prompts.
    var results: [Result] {
        clipResults.map { Result(kind: .clip($0)) } + promptResults.map { Result(kind: .prompt($0)) }
    }

    /// How many recent rows the viewport shows at once: five, or three while attention items or the
    /// suggestion banner need the room (so favorite prompts stay above the fold). The rest scrolls.
    static func recentRowCount(attentionCount: Int, suggestionCount: Int) -> Int {
        attentionCount > 0 || suggestionCount > 0 ? compactRecentViewportRows : recentViewportRows
    }

    /// What "needs attention" lists right now (snapshots may override it).
    func attention(_ model: AppModel) -> [DashboardAttention] {
        previewAttention ?? DashboardAttention.items(for: model)
    }

    /// The recent clips the dashboard lists right now (all of them — the list scrolls).
    func visibleRecent(_ model: AppModel) -> [ClipItem] {
        recent
    }

    /// Rows the recent list's viewport is tall enough for right now.
    func recentViewportRows(_ model: AppModel) -> Int {
        let attention = attention(model).filter { $0 != .vaultLocked }.count
        return Self.recentRowCount(attentionCount: attention, suggestionCount: suggestionCount)
    }

    /// Everything ↑ ↓ ↩ walk through, in display order: search results while searching, otherwise
    /// the visible recent clips, then the favorite prompts.
    func items(for model: AppModel) -> [Result] {
        if isSearching { return results }
        return visibleRecent(model).map { Result(kind: .clip($0)) } + favorites.map { Result(kind: .prompt($0)) }
    }

    /// The selected item, if the selection still points at one.
    func selectedItem(_ model: AppModel) -> Result? {
        guard let selection else { return nil }
        let items = items(for: model)
        return items.indices.contains(selection) ? items[selection] : nil
    }

    // MARK: Lifecycle

    /// Called right before the dashboard is shown.
    func prepareForOpen(_ model: AppModel) {
        query = ""
        selection = nil
        clipResults = []
        promptResults = []
        let front = NSWorkspace.shared.frontmostApplication
        let isOwnApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        hasPasteTarget = !NSApp.isActive && front != nil && !isOwnApp
        targetAppName = hasPasteTarget ? front?.localizedName : nil
        refresh(model)
        isVisible = true
        openCount &+= 1
        isTracking = true
        track(model)
    }

    /// Called when the dashboard was hidden: stop following the stores and drop everything derived
    /// from decrypted content.
    func didClose() {
        isVisible = false
        isTracking = false
        dropDerivedData()
    }

    /// The vault locked (or was erased): nothing derived from decrypted content may stay.
    func dropDerivedData() {
        query = ""
        selection = nil
        stats = .empty
        recent = []
        favorites = []
        collections = [:]
        suggestionCount = 0
        clipResults = []
        promptResults = []
    }

    /// Re-derives everything the dashboard shows from the unlocked stores.
    func refresh(_ model: AppModel, now: Date = .now) {
        guard model.phase == .unlocked, model.clips.isLoaded else {
            dropDerivedData()
            return
        }
        let clips = model.clips.items
        let prompts = model.prompts.prompts
        stats = DashboardStats.compute(clips: clips, autoDeletedSecrets: model.clips.autoDeletedSecretCount,
                                       storageBytes: model.storageBytes, now: now)
        recent = Array(clips.prefix(Self.recentLimit))
        favorites = Self.favoritePrompts(prompts, limit: Self.favoriteLimit, now: now)
        collections = Dictionary(model.prompts.collections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        suggestionCount = model.clips.suggestions.count
        // The stores changed under an open dashboard: keep the keyboard selection where it is.
        updateResults(model)
        if let current = selection {
            let count = items(for: model).count
            selection = count == 0 ? nil : min(current, count - 1)
        }
    }

    /// Up to `limit` favorites (most used first); without favorites, the top prompts by frecency.
    static func favoritePrompts(_ prompts: [Prompt], limit: Int, now: Date = .now) -> [Prompt] {
        let favorites = prompts.filter(\.isFavorite)
        let pool = favorites.isEmpty ? prompts : favorites
        return Array(pool.sorted { lhs, rhs in
            let l = lhs.frecency(now: now), r = rhs.frecency(now: now)
            return l == r ? lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending : l > r
        }.prefix(limit))
    }

    /// The query changed: new live results, and the selection starts over — on the first result while
    /// searching, nothing once the search is cleared.
    func refreshResults(_ model: AppModel) {
        updateResults(model)
        selection = isSearching && !results.isEmpty ? 0 : nil
    }

    /// Top clips and prompts for the current query (the stores' own ranking and caches).
    private func updateResults(_ model: AppModel) {
        let needle = trimmedQuery
        guard !needle.isEmpty, model.phase == .unlocked else {
            clipResults = []
            promptResults = []
            return
        }
        clipResults = Array(model.clips.filtered(.all, query: needle).prefix(Self.clipResultLimit))
        promptResults = Array(model.prompts.filtered(.all, query: needle).prefix(Self.promptResultLimit))
    }

    /// ↑ / ↓ over `count` items. From no selection, ↓ starts at the first item and ↑ at the last.
    func moveSelection(by delta: Int, count: Int) {
        guard count > 0 else {
            selection = nil
            return
        }
        selection = Self.movedSelection(selection, by: delta, count: count)
    }

    /// Pure: the selection after moving it by `delta` (clamped, no wrap-around).
    static func movedSelection(_ current: Int?, by delta: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let start = current.map { min(max($0, 0), count - 1) } ?? (delta > 0 ? -1 : count)
        return min(max(start + delta, 0), count - 1)
    }

    // MARK: Store tracking (only while open)

    private func track(_ model: AppModel) {
        guard isTracking else { return }
        withObservationTracking {
            _ = model.clips.items
            _ = model.prompts.prompts
            _ = model.prompts.collections
            _ = model.storageBytes
            _ = model.phase
        } onChange: { [weak self, weak model] in
            Task { @MainActor [weak self, weak model] in
                guard let self, let model else { return }
                self.scheduleRefresh(model)
            }
        }
    }

    /// Coalesces bursts (a sweep deleting many clips, an import) into one recompute.
    private func scheduleRefresh(_ model: AppModel) {
        guard isTracking, !refreshScheduled else { return }
        refreshScheduled = true
        Task { @MainActor [weak self, weak model] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, let model else { return }
            self.refreshScheduled = false
            guard self.isTracking else { return }
            self.refresh(model)
            self.track(model)
        }
    }
}
