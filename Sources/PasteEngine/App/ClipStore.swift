import AppKit
import CryptoKit
import Foundation
import ImageIO
import Observation

/// In-memory clipboard history (only while the vault is unlocked) backed by encrypted records.
///
/// Capture keeps working while the vault is locked: new clips are sealed with the vault's public
/// key and written to disk without ever being held in `items`; they are merged on the next unlock.
/// Secrets still expire on time while locked: the store keeps their IDs and deadlines (never their
/// content) in memory and deletes the sealed records when they are due.
@MainActor @Observable
final class ClipStore {
    /// Newest first (by `lastUsedAt`).
    private(set) var items: [ClipItem] = [] {
        didSet {
            filterCache.removeAll(keepingCapacity: true)
            revision &+= 1
        }
    }
    private(set) var isLoaded = false
    /// Bumped on every change of `items`; a cheap cache key for views that derive lists from it.
    @ObservationIgnored private(set) var revision = 0
    /// Bumped by `invalidateGeneration()` when the vault is erased. Work that started for the old
    /// vault (an image still being processed, OCR, a capture scheduled before the erase) checks it
    /// and is dropped instead of being sealed into the new vault.
    @ObservationIgnored private(set) var generation = 0
    /// Copies recorded (new clips and re-copies of known ones) since launch. The menu bar icon
    /// pulses when it changes; it is a count only.
    @ObservationIgnored private(set) var recordedCount = 0
    /// Secrets deleted on schedule since launch (also while locked). In memory only — a count, never
    /// persisted (a plaintext record of secret activity would leak what the vault hides).
    @ObservationIgnored private(set) var autoDeletedSecretCount = 0
    /// Bumped by every `load` / `unload`: a preview that finishes decoding after the vault locked
    /// (or re-opened) is dropped instead of landing in the cache.
    @ObservationIgnored private var loadGeneration = 0

    /// Asked for text that scores as an AI prompt: true when the prompt library already contains it,
    /// so the clip is recorded as `.accepted` instead of being suggested again. Wired by AppModel.
    @ObservationIgnored var isKnownPrompt: ((String) -> Bool)?

    @ObservationIgnored private let records: RecordStore
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let queue: PersistQueue
    @ObservationIgnored private var searchIndex: [UUID: IndexEntry] = [:]
    /// Last few `filtered` results. The Quick Panel and the Library ask for the same list several
    /// times per state change (body, selection reconciling, keyboard navigation); cleared whenever
    /// `items` changes.
    @ObservationIgnored private var filterCache: [(key: FilterKey, result: [ClipItem])] = []
    @ObservationIgnored private let imageCache = NSCache<NSUUID, NSImage>()
    /// Clips captured while an unlock is in flight (between draining writes and installing the
    /// decrypted records). Merged by `load` so they never go missing until the next launch.
    @ObservationIgnored private var pendingDuringUnlock: [ClipItem]?
    /// Deadline of every secret the store has written (clip ID → expiry + image blob). IDs and dates
    /// only, in memory only (a plaintext sidecar would reveal which records are secrets).
    @ObservationIgnored private var expirySchedule: [UUID: Expiry] = [:]

    /// Long side of the decoded image previews (covers the 380 pt Library preview at 2×).
    static let previewMaxPixelSize = 2_048

    private struct IndexEntry {
        /// Lower-cased row title (what the user sees, e.g. collapsed JSON); never a secret's content.
        let title: String
        /// Lower-cased search haystack; for secrets only what they are, never their content.
        let haystack: String
    }

    private struct FilterKey: Equatable {
        let filter: ClipFilter
        let query: String
    }

    private struct Expiry {
        let date: Date
        let blobID: UUID?
    }

    init(records: RecordStore, preferences: Preferences, queue: PersistQueue) {
        self.records = records
        self.preferences = preferences
        self.queue = queue
        imageCache.countLimit = 16
        imageCache.totalCostLimit = 64 * 1_024 * 1_024
    }

    // MARK: Queries

    var pinned: [ClipItem] { items.filter(\.isPinned) }

    /// Clips that look like AI prompts and are waiting for a Save / Dismiss decision.
    var suggestions: [ClipItem] {
        items.filter { $0.promptSuggestion == .suggested && !$0.isSensitive }
    }

    var latestText: String? {
        items.first { $0.contentType == .text && !$0.isSensitive }?.text
    }

    /// Saved secrets (for "Also delete N saved secrets?" when the policy becomes "Don't save").
    var sensitiveCount: Int { items.lazy.filter(\.isSensitive).count }

    func item(_ id: UUID?) -> ClipItem? {
        guard let id else { return nil }
        return items.first { $0.id == id }
    }

    /// The clips with these IDs, in history order — one pass, for multi-selections of any size.
    func items(in ids: Set<UUID>) -> [ClipItem] {
        guard !ids.isEmpty else { return [] }
        return items.filter { ids.contains($0.id) }
    }

    /// Filtered + searched list. Without a query, order is recency. With a query, every
    /// whitespace-separated token must match; title-prefix hits rank first, then title hits, then
    /// the rest, each group in recency order.
    func filtered(_ filter: ClipFilter, query: String) -> [ClipItem] {
        let all = items  // read even on a cache hit, so observing views still re-render on changes
        let key = FilterKey(filter: filter, query: query)
        if let hit = filterCache.first(where: { $0.key == key }) { return hit.result }
        let result = computeFiltered(all, filter: filter, query: query)
        filterCache.insert((key, result), at: 0)
        if filterCache.count > 6 { filterCache.removeLast() }
        return result
    }

    private func computeFiltered(_ all: [ClipItem], filter: ClipFilter, query: String) -> [ClipItem] {
        let base = filter == .all ? all : all.filter(filter.matches)
        let tokens = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return base }
        let needle = query.lowercased().trimmingCharacters(in: .whitespaces)
        // Each hit is ranked once (ranking inside the sort comparator re-derived titles O(n log n) times).
        var hits: [(rank: Int, offset: Int, item: ClipItem)] = []
        for (offset, item) in base.enumerated() {
            let entry = searchIndex[item.id] ?? Self.indexEntry(item)
            guard tokens.allSatisfy({ entry.haystack.contains($0) }) else { continue }
            let rank = entry.title.hasPrefix(needle) ? 2 : (entry.title.contains(needle) ? 1 : 0)
            hits.append((rank, offset, item))
        }
        hits.sort { $0.rank != $1.rank ? $0.rank > $1.rank : $0.offset < $1.offset }
        return hits.map(\.item)
    }

    // MARK: Loading

    func beginAwaitingLoad() {
        if !isLoaded { pendingDuringUnlock = [] }
    }

    func endAwaitingLoad() {
        pendingDuringUnlock = nil
    }

    /// IDs of clips captured while the current unlock is in flight (merged by `load`).
    var pendingIDs: Set<UUID> { Set((pendingDuringUnlock ?? []).map(\.id)) }

    /// Installs decrypted records, merging duplicates captured while locked.
    func load(_ loaded: [ClipItem]) {
        var byID: [UUID: ClipItem] = [:]
        for item in loaded { byID[item.id] = item }
        for item in pendingDuringUnlock ?? [] { byID[item.id] = item }  // newer in-memory version wins
        pendingDuringUnlock = nil
        var byHash: [String: ClipItem] = [:]
        var duplicates: [ClipItem] = []
        var absorbed = Set<UUID>()
        for item in byID.values.sorted(by: { $0.lastUsedAt > $1.lastUsedAt }) {
            guard var kept = byHash[item.contentHash] else {
                byHash[item.contentHash] = item
                continue
            }
            Self.absorb(item, into: &kept)
            byHash[item.contentHash] = kept
            duplicates.append(item)
            absorbed.insert(kept.id)  // stable: the newest record is always the one kept
        }
        loadGeneration &+= 1
        items = byHash.values.sorted { $0.lastUsedAt > $1.lastUsedAt }
        searchIndex = Dictionary(uniqueKeysWithValues: items.map { ($0.id, Self.indexEntry($0)) })
        expirySchedule = Dictionary(uniqueKeysWithValues: items.compactMap { item in
            item.expiresAt.map { (item.id, Expiry(date: $0, blobID: item.imageBlobID)) }
        })
        isLoaded = true
        if !duplicates.isEmpty {
            let keptBlobIDs = Set(items.compactMap(\.imageBlobID))
            for dup in duplicates { removeFromDisk(dup, keepBlob: dup.imageBlobID.map(keptBlobIDs.contains) ?? false) }
            // Only the records that absorbed a duplicate changed; everything else is on disk as is.
            for item in items where absorbed.contains(item.id) { persist(item) }
            Log.clipboard.info("Merged \(duplicates.count) duplicate clips on load")
        }
        applySensitivePolicy()  // covers policy changes made while locked
        sweep()
        rescanRecognizedText()
    }

    /// Merges an older copy of the same content into the newest one.
    private static func absorb(_ older: ClipItem, into kept: inout ClipItem) {
        kept.copyCount += older.copyCount
        kept.pasteCount += older.pasteCount
        kept.isPinned = kept.isPinned || older.isPinned
        kept.customTitle = kept.customTitle ?? older.customTitle
        kept.ocrText = kept.ocrText ?? older.ocrText
        kept.createdAt = min(kept.createdAt, older.createdAt)
        // A copy made while locked is scored afresh as `.suggested`; a decision the user already made
        // (accepted / dismissed) must survive the merge, as it does for a copy made while unlocked.
        kept.promptSuggestion = mergedSuggestion(kept.promptSuggestion, older.promptSuggestion)
        kept.promptScore = max(kept.promptScore, older.promptScore)
        if kept.sensitiveKind == nil, let kind = older.sensitiveKind {
            // e.g. the older copy's recognized text was already found to hold a secret
            kept.sensitiveKind = kind
            kept.expiresAt = kept.expiresAt ?? older.expiresAt
        }
        if kept.isSensitive {
            kept.rtfData = nil
            kept.htmlData = nil
            kept.promptSuggestion = .none
        } else {
            if kept.rtfData == nil { kept.rtfData = older.rtfData }
            if kept.htmlData == nil { kept.htmlData = older.htmlData }
        }
    }

    /// accepted > dismissed > suggested > none.
    static func mergedSuggestion(_ a: PromptSuggestionState, _ b: PromptSuggestionState) -> PromptSuggestionState {
        func rank(_ state: PromptSuggestionState) -> Int {
            switch state {
            case .accepted: 3
            case .dismissed: 2
            case .suggested: 1
            case .none: 0
            }
        }
        return rank(a) >= rank(b) ? a : b
    }

    /// Drops all decrypted content from memory (vault locked). Secret deadlines stay scheduled, so a
    /// secret that was mid-countdown when the vault locked is still deleted on time.
    func unload() {
        loadGeneration &+= 1
        items = []
        searchIndex = [:]
        imageCache.removeAllObjects()
        isLoaded = false
    }

    /// The vault is being erased: forget scheduled deadlines and turn every in-flight capture, image
    /// processing and OCR result of the old vault into a no-op.
    func invalidateGeneration() {
        generation &+= 1
        expirySchedule = [:]
        if pendingDuringUnlock != nil { pendingDuringUnlock = [] }
    }

    // MARK: Capture

    /// - Parameter expected: the `generation` at capture time; a capture made before an erase is dropped.
    func ingest(_ content: CapturedContent, generation expected: Int? = nil) async {
        let generation = expected ?? self.generation
        guard generation == self.generation else { return }
        switch content.payload {
        case let .text(text, rtf, html):
            await ingestText(text, rtf: rtf, html: html, content: content, generation: generation)
        case let .image(data, uti):
            await ingestImage(data, uti: uti, content: content, generation: generation)
        case let .files(urls):
            ingestFiles(urls, content: content)
        }
    }

    private func ingestText(_ text: String, rtf: Data?, html: Data?, content: CapturedContent, generation: Int) async {
        guard !text.replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        // Texts above 10 KB are scanned off the main actor. A copy a password manager marked
        // concealed (recorded because "Ignore copies from password managers" is off) is a secret.
        let sensitive = await SensitiveDetector.detect(text, markedConcealed: content.isConcealed)
        guard generation == self.generation else { return }  // vault erased meanwhile
        if sensitive != nil, preferences.sensitivePolicy == .skip {
            Log.clipboard.info("Skipped a sensitive clip (policy: don't save)")
            return
        }
        let keepFormatting = sensitive == nil
        let hash = Self.hash("t:", Data(text.utf8))
        if bumpExisting(hash: hash, content: content, rtf: keepFormatting ? rtf : nil, html: keepFormatting ? html : nil,
                        sensitive: sensitive) {
            return
        }

        let category = ContentClassifier.classify(text, hasRTF: rtf != nil || html != nil)
        var item = ClipItem(
            contentType: .text, category: category, text: text,
            rtfData: keepFormatting ? rtf : nil, htmlData: keepFormatting ? html : nil,
            sourceBundleID: content.sourceBundleID, sourceAppName: content.sourceAppName,
            createdAt: content.capturedAt, lastUsedAt: content.capturedAt, contentHash: hash
        )
        if category == .color { item.color = ContentClassifier.color(from: text) }
        if let sensitive {
            item.sensitiveKind = sensitive
            if preferences.sensitivePolicy == .expire {
                item.expiresAt = content.capturedAt.addingTimeInterval(secretLifetime)
            }
        } else if preferences.suggestPrompts, !Self.isOwnApp(content.sourceBundleID),
                  Self.mayBePrompt(text, category: category) {
            // Copies made inside Paste Engine (e.g. ⌘C in the prompt editor) stay in the history but
            // are never suggested: they already are prompts.
            let score = PromptIntelligence.promptScore(for: text, sourceBundleID: content.sourceBundleID)
            item.promptScore = score
            if score >= PromptIntelligence.suggestionThreshold {
                item.promptSuggestion = isKnownPrompt?(text) == true ? .accepted : .suggested
            }
        }
        insert(item)
    }

    private func ingestFiles(_ urls: [URL], content: CapturedContent) {
        let paths = urls.map(\.path)
        guard !paths.isEmpty else { return }
        let joined = paths.joined(separator: "\n")
        let hash = Self.hash("f:", Data(joined.utf8))
        if bumpExisting(hash: hash, content: content, rtf: nil, html: nil) { return }
        let item = ClipItem(
            contentType: .file, category: .file, text: joined, filePaths: paths,
            sourceBundleID: content.sourceBundleID, sourceAppName: content.sourceAppName,
            createdAt: content.capturedAt, lastUsedAt: content.capturedAt, contentHash: hash
        )
        insert(item)
    }

    private func ingestImage(_ data: Data, uti: String, content: CapturedContent, generation: Int) async {
        let hash = await Task.detached(priority: .userInitiated) { Self.hash("i:", data) }.value
        guard generation == self.generation else { return }
        if bumpExisting(hash: hash, content: content, rtf: nil, html: nil) { return }

        let processed = await Task.detached(priority: .userInitiated) { () -> (Data, String, Data?, (width: Int, height: Int)?) in
            let normalized = ImageProcessing.normalized(data, uti: uti)
            return (normalized.data, normalized.uti,
                    ImageProcessing.thumbnailPNG(normalized.data),
                    ImageProcessing.pixelSize(normalized.data))
        }.value
        guard generation == self.generation else { return }
        // The same image may have finished processing for another capture meanwhile.
        if bumpExisting(hash: hash, content: content, rtf: nil, html: nil) { return }
        let (imageData, imageUTI, thumbnail, size) = processed

        let blobID = UUID()
        let item = ClipItem(
            contentType: .image, category: .image, imageBlobID: blobID, imageUTType: imageUTI,
            thumbnailPNG: thumbnail, imageWidth: size?.width, imageHeight: size?.height,
            sourceBundleID: content.sourceBundleID, sourceAppName: content.sourceAppName,
            createdAt: content.capturedAt, lastUsedAt: content.capturedAt, contentHash: hash
        )
        let records = records
        queue.enqueue {
            do { try await records.saveBlob(imageData, id: blobID) } catch {
                Log.vault.error("Saving image blob failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        insert(item)

        guard preferences.recognizeTextInImages else { return }
        Task { [weak self] in
            // Recognize and check for secrets off the main thread: a screenshot of recovery codes,
            // a card or an API-key page must be hidden and expire like the same text copied as text.
            let result = await Task.detached(priority: .utility) { () -> (String, SensitiveKind?)? in
                guard let text = await ImageProcessing.recognizeText(imageData), !text.isEmpty else { return nil }
                return (text, SensitiveDetector.scan(text))
            }.value
            guard let self, let result, generation == self.generation else { return }
            self.applyRecognizedText(result.0, sensitiveKind: result.1, to: item)
        }
    }

    /// Stores an image's recognized text. When it holds a secret the clip is hidden and expires like
    /// any other secret — or, for a new capture under "Don't save", is deleted right away.
    /// - Parameters:
    ///   - original: the clip as captured (used when it is not in memory: captured while locked).
    ///   - isNewCapture: false for a screenshot captured before recognized text was checked; it then
    ///     gets the full expiry from now and is never dropped without the user confirming.
    func applyRecognizedText(_ text: String, sensitiveKind kind: SensitiveKind?, to original: ClipItem,
                             isNewCapture: Bool = true, now: Date = .now) {
        let id = original.id
        let policy = preferences.sensitivePolicy
        if kind != nil, isNewCapture, policy == .skip {
            Log.clipboard.info("Dropped an image containing a secret (policy: don't save)")
            if isLoaded {
                if items.contains(where: { $0.id == id }) { delete([id]) }
            } else {
                pendingDuringUnlock?.removeAll { $0.id == id }
                removeFromDisk(original, keepBlob: false)
            }
            return
        }
        let deadline = (isNewCapture ? original.createdAt : now).addingTimeInterval(secretLifetime)
        let apply: (inout ClipItem) -> Void = { clip in
            clip.ocrText = text
            guard let kind else { return }
            clip.sensitiveKind = kind
            clip.promptSuggestion = .none
            if policy == .expire { clip.expiresAt = deadline }
        }
        if isLoaded {
            update(id, apply)  // re-indexes: the recognized text of a secret leaves the search index
        } else {
            // Captured while locked: the clip was never in memory, update the sealed record directly.
            var updated = original
            apply(&updated)
            persist(updated)
            // Keep an in-flight unlock's copy in sync, otherwise `load` lets the stale copy win.
            if let index = pendingDuringUnlock?.firstIndex(where: { $0.id == id }) { apply(&pendingDuringUnlock![index]) }
        }
    }

    /// Screenshots recognized before their text was checked for secrets are checked once loaded
    /// (off the main thread; only images with recognized text that aren't flagged yet).
    private func rescanRecognizedText() {
        let candidates = items.compactMap { item -> (UUID, String)? in
            guard item.contentType == .image, !item.isSensitive, let ocr = item.ocrText, !ocr.isEmpty else { return nil }
            return (item.id, ocr)
        }
        guard !candidates.isEmpty else { return }
        let generation = generation
        Task { [weak self] in
            let flagged = await Task.detached(priority: .utility) { () -> [(UUID, SensitiveKind)] in
                candidates.compactMap { id, text in SensitiveDetector.scan(text).map { (id, $0) } }
            }.value
            guard let self, !flagged.isEmpty, self.isLoaded, generation == self.generation else { return }
            for (id, kind) in flagged {
                guard let item = self.item(id), !item.isSensitive, let text = item.ocrText else { continue }
                self.applyRecognizedText(text, sensitiveKind: kind, to: item, isNewCapture: false)
            }
            Log.clipboard.info("Hid \(flagged.count) screenshots whose recognized text holds a secret")
        }
    }

    /// If the content already exists, move it to its place by recency. Returns true when handled.
    private func bumpExisting(hash: String, content: CapturedContent, rtf: Data?, html: Data?,
                              sensitive: SensitiveKind? = nil) -> Bool {
        guard isLoaded, let index = items.firstIndex(where: { $0.contentHash == hash }) else { return false }
        var item = items[index]
        item.lastUsedAt = max(item.lastUsedAt, content.capturedAt)
        item.copyCount += 1
        if let bundleID = content.sourceBundleID {
            item.sourceBundleID = bundleID
            item.sourceAppName = content.sourceAppName
        }
        if !item.isSensitive, let sensitive {
            // First captured unmarked, now copied again marked concealed: hide it like any secret.
            item.sensitiveKind = sensitive
            item.rtfData = nil
            item.htmlData = nil
            item.promptSuggestion = .none
            if preferences.sensitivePolicy == .expire {
                item.expiresAt = content.capturedAt.addingTimeInterval(secretLifetime)
            }
        }
        if !item.isSensitive {
            if item.rtfData == nil, let rtf { item.rtfData = rtf }
            if item.htmlData == nil, let html { item.htmlData = html }
        }
        if let expires = item.expiresAt, item.isSensitive, preferences.sensitivePolicy == .expire {
            item.expiresAt = max(expires, content.capturedAt.addingTimeInterval(secretLifetime))
        }
        items.remove(at: index)
        insertByRecency(item)
        searchIndex[item.id] = Self.indexEntry(item)
        persist(item)
        recordedCount &+= 1
        return true
    }

    private func insert(_ item: ClipItem) {
        persist(item)
        recordedCount &+= 1
        guard isLoaded else {
            // Locked: written sealed, never kept in memory — unless an unlock is in flight.
            pendingDuringUnlock?.append(item)
            return
        }
        insertByRecency(item)
        searchIndex[item.id] = Self.indexEntry(item)
        sweep()
    }

    /// Keeps `items` newest first by `lastUsedAt`: a slow image capture that finishes after a later
    /// text copy lands below it, so ⌘1 / ↩ always paste the latest copy.
    private func insertByRecency(_ item: ClipItem) {
        let index = items.firstIndex { $0.lastUsedAt <= item.lastUsedAt } ?? items.endIndex
        items.insert(item, at: index)
    }

    // MARK: Mutations

    func update(_ id: UUID, _ mutate: (inout ClipItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[index]
        mutate(&item)
        items[index] = item
        searchIndex[id] = Self.indexEntry(item)
        persist(item)
    }

    /// Records a copy/paste from history and moves the clip to the top.
    func markUsed(_ id: UUID, pasted: Bool) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items.remove(at: index)
        item.lastUsedAt = .now
        if pasted { item.pasteCount += 1 }
        items.insert(item, at: 0)
        persist(item)
    }

    func togglePin(_ id: UUID) {
        update(id) { $0.isPinned.toggle() }
    }

    func rename(_ id: UUID, to title: String?) {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        update(id) { $0.customTitle = (trimmed?.isEmpty ?? true) ? nil : trimmed }
    }

    func setSuggestion(_ id: UUID, _ state: PromptSuggestionState) {
        update(id) { $0.promptSuggestion = state }
    }

    /// Removes clips from memory and deletes their sealed records. Returns the removed clips.
    /// - Parameter keepBlobs: keep their image blobs on disk (an undo window is open; the caller
    ///   deletes them with `purgeBlobs` once it closes — or `restore` brings the clips back).
    @discardableResult
    func delete(_ ids: Set<UUID>, keepBlobs: Bool = false) -> [ClipItem] {
        guard !ids.isEmpty else { return [] }
        let removed = items.filter { ids.contains($0.id) }
        guard !removed.isEmpty else { return [] }
        items.removeAll { ids.contains($0.id) }
        for item in removed {
            searchIndex[item.id] = nil
            removeFromDisk(item, keepBlob: keepBlobs)
        }
        return removed
    }

    /// Undo of a delete: puts the clips back in their place by recency and re-seals them (same IDs,
    /// same expiry). A clip whose content was copied again meanwhile is skipped — the new copy stays.
    @discardableResult
    func restore(_ removed: [ClipItem]) -> (restored: [ClipItem], skipped: [ClipItem]) {
        guard isLoaded else { return ([], removed) }
        var restored: [ClipItem] = []
        var skipped: [ClipItem] = []
        for item in removed.sorted(by: { $0.lastUsedAt > $1.lastUsedAt }) {
            if items.contains(where: { $0.id == item.id || $0.contentHash == item.contentHash }) {
                skipped.append(item)
                continue
            }
            insertByRecency(item)
            searchIndex[item.id] = Self.indexEntry(item)
            persist(item)
            restored.append(item)
        }
        return (restored, skipped)
    }

    /// Deletes image blobs kept for an undo window that has closed.
    func purgeBlobs(_ blobIDs: [UUID]) {
        guard !blobIDs.isEmpty else { return }
        for id in blobIDs { imageCache.removeObject(forKey: id as NSUUID) }
        let records = records
        queue.enqueue {
            for id in blobIDs { await records.delete(kind: .blob, id: id) }
        }
    }

    /// Deletes the clips held in memory (all, or all but the pinned ones). Returns how many.
    @discardableResult
    func clear(keepPinned: Bool) -> Int {
        let ids = Set(items.filter { !keepPinned || !$0.isPinned }.map(\.id))
        delete(ids)
        return ids.count
    }

    /// "Clear everything": deletes every clip and also wipes the clip and image folders on disk, so
    /// sealed records that never reached memory (unreadable ones) go too. The queue is FIFO: saves
    /// for copies made after this call run after the wipe and survive. Returns the clips removed.
    @discardableResult
    func clearAll() -> Int {
        let count = items.count
        delete(Set(items.map(\.id)))
        expirySchedule = [:]
        let records = records
        queue.enqueue {
            await records.deleteAll(kind: .clip)
            await records.deleteAll(kind: .blob)
        }
        return count
    }

    /// Deletes every saved secret (after the user confirmed, e.g. when switching to "Don't save").
    @discardableResult
    func deleteSecrets() -> Int {
        let ids = Set(items.filter(\.isSensitive).map(\.id))
        delete(ids)
        return ids.count
    }

    /// Brings saved secrets in line with the current policy. Idempotent; runs on every unlock and
    /// whenever the policy or the expiry setting changes (also when that happened while locked).
    /// - `.expire`: secrets without a deadline get one (now + expiry); no deadline is ever further
    ///   away than now + expiry, so a shortened setting pulls existing ones in. (Capping at "now" rather
    ///   than "last use" keeps the grace period a policy switch just granted across lock / unlock.)
    /// - `.keep`: deadlines are removed, so "Save hidden" means kept.
    /// - `.skip`: nothing is deleted silently; `deleteSecrets()` does that after the user confirms.
    func applySensitivePolicy(now: Date = .now) {
        guard isLoaded else { return }
        let policy = preferences.sensitivePolicy
        guard policy != .skip else { return }
        let lifetime = secretLifetime
        for item in items where item.isSensitive {
            let target: Date?
            if policy == .keep {
                target = nil
            } else if let existing = item.expiresAt {
                target = min(existing, now.addingTimeInterval(lifetime))
            } else {
                target = now.addingTimeInterval(lifetime)
            }
            if target != item.expiresAt { update(item.id) { $0.expiresAt = target } }
        }
    }

    /// Expiry (secrets), retention period and history limit. Pinned clips are exempt from retention
    /// and the limit, but secrets always expire — while locked too (by ID, without decrypting).
    func sweep(now: Date = .now) {
        guard isLoaded else {
            sweepWhileLocked(now: now)
            return
        }
        var doomed = Set<UUID>()
        for item in items {
            if let expires = item.expiresAt, expires <= now { doomed.insert(item.id) }
        }
        let expiredSecrets = items.lazy.filter { $0.isSensitive && doomed.contains($0.id) }.count
        if let interval = preferences.retention.interval {
            for item in items where !item.isPinned && now.timeIntervalSince(item.lastUsedAt) > interval {
                doomed.insert(item.id)
            }
        }
        let unpinned = items.filter { !$0.isPinned && !doomed.contains($0.id) }
        let limit = max(10, preferences.historyLimit)
        if unpinned.count > limit {
            for item in unpinned[limit...] { doomed.insert(item.id) }
        }
        if !doomed.isEmpty {
            delete(doomed)
            autoDeletedSecretCount += expiredSecrets
            Log.clipboard.info("Swept \(doomed.count) clips")
        }
    }

    private func sweepWhileLocked(now: Date) {
        let due = expirySchedule.filter { $0.value.date <= now }
        guard !due.isEmpty else { return }
        for id in due.keys { expirySchedule[id] = nil }
        autoDeletedSecretCount += due.count
        let dueIDs = Set(due.keys)
        pendingDuringUnlock?.removeAll { dueIDs.contains($0.id) }
        let doomed = due.map { ($0.key, $0.value.blobID) }
        let records = records
        // Through the queue: runs after any save of the same record that is still pending.
        queue.enqueue {
            for (id, blobID) in doomed {
                await records.delete(kind: .clip, id: id)
                if let blobID { await records.delete(kind: .blob, id: blobID) }
            }
        }
        Log.clipboard.info("Swept \(due.count) expired secrets while locked")
    }

    // MARK: Images

    /// The original image bytes (paste / copy / save).
    func imageData(for item: ClipItem) async -> Data? {
        guard let blobID = item.imageBlobID else { return nil }
        if let data = try? await records.loadBlob(id: blobID) { return data }
        // The blob may still be queued behind other writes (read-after-write): wait once, retry.
        await queue.drain()
        do { return try await records.loadBlob(id: blobID) } catch {
            Log.vault.error("Loading image blob failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// A preview-sized image (long side ≤ `previewMaxPixelSize`), decoded off the main thread and
    /// cached by decoded size. Full-resolution bitmaps of large screenshots are never kept around.
    func previewImage(for item: ClipItem) async -> NSImage? {
        guard isLoaded, let blobID = item.imageBlobID else { return nil }
        if let cached = imageCache.object(forKey: blobID as NSUUID) { return cached }
        let loadGeneration = loadGeneration
        guard let data = await imageData(for: item), !Task.isCancelled else { return nil }
        let maxPixelSize = Self.previewMaxPixelSize
        let decoded = await Task.detached(priority: .userInitiated) {
            Self.displayImage(data, maxPixelSize: maxPixelSize)
        }.value
        // Locked (or re-opened) while decoding: never cache decrypted content after `unload`.
        guard let decoded, !Task.isCancelled, isLoaded, loadGeneration == self.loadGeneration else { return nil }
        let image = NSImage(cgImage: decoded, size: NSSize(width: decoded.width, height: decoded.height))
        imageCache.setObject(image, forKey: blobID as NSUUID, cost: decoded.bytesPerRow * decoded.height)
        return image
    }

    /// Kept for existing callers: previews now always get the downsampled image.
    func fullImage(for item: ClipItem) async -> NSImage? {
        await previewImage(for: item)
    }

    /// Frees decoded previews (the panel hid / the Library closed).
    func purgeImageCache() {
        imageCache.removeAllObjects()
    }

    /// Decodes `data` at most `maxPixelSize` on the long side, fully decoded right here (so the first
    /// draw on the main thread doesn't decode), honoring EXIF orientation. Never upscales.
    nonisolated static func displayImage(_ data: Data, maxPixelSize: Int) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,  // else JPEG/HEIC may return a tiny embedded thumbnail
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // MARK: Persistence

    private func persist(_ item: ClipItem) {
        if let expires = item.expiresAt {
            expirySchedule[item.id] = Expiry(date: expires, blobID: item.imageBlobID)
        } else {
            expirySchedule[item.id] = nil
        }
        let records = records
        queue.enqueue {
            do { try await records.save(item, kind: .clip, id: item.id) } catch {
                Log.vault.error("Saving clip failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func removeFromDisk(_ item: ClipItem, keepBlob: Bool) {
        expirySchedule[item.id] = nil
        let records = records
        let blobID = keepBlob ? nil : item.imageBlobID
        if let blobID { imageCache.removeObject(forKey: blobID as NSUUID) }
        queue.enqueue {
            await records.delete(kind: .clip, id: item.id)
            if let blobID { await records.delete(kind: .blob, id: blobID) }
        }
    }

    // MARK: Helpers

    private var secretLifetime: TimeInterval {
        TimeInterval(max(1, preferences.sensitiveExpiryMinutes) * 60)
    }

    nonisolated static func hash(_ prefix: String, _ data: Data) -> String {
        var hasher = SHA256()
        hasher.update(data: Data(prefix.utf8))
        hasher.update(data: data)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Secrets are findable by what they are ("api key", "hidden", the app) but never by their content,
    /// so typing part of a key can't reveal that it is in the history. Their title rank comes from
    /// the same title the rows show (custom title or kind), never from the content either.
    private static func indexEntry(_ item: ClipItem) -> IndexEntry {
        let title = ClipText.title(for: item).lowercased()
        if let kind = item.sensitiveKind {
            let haystack = [kind.label, "hidden", item.customTitle, item.sourceAppName]
                .compactMap { $0 }.joined(separator: "\n").lowercased()
            return IndexEntry(title: title, haystack: haystack)
        }
        return IndexEntry(title: title, haystack: item.searchText + "\n" + title)
    }

    nonisolated static func isOwnApp(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return bundleID == AppEnvironment.bundleIdentifier || bundleID == Bundle.main.bundleIdentifier
    }

    // MARK: Prompt gate

    /// Whether a text clip of this category is worth scoring as an AI prompt. Code-classified clips
    /// are scored too when the parts outside code fences read as prose (structured prompts with a
    /// ```swift sample, XML sections, {{variables}}); the scorer's own code penalty still applies.
    nonisolated static func mayBePrompt(_ text: String, category: ClipCategory) -> Bool {
        switch category {
        case .plain, .richText: true
        case .code: codeClipMayBePrompt(text)
        default: false
        }
    }

    /// True only when the lines outside code fences, XML section tags and lone `{{variables}}` read
    /// as prose: the first one is not code and under 30 % of them look like code.
    nonisolated static func codeClipMayBePrompt(_ text: String) -> Bool {
        var inFence = false
        var prose: [String] = []
        for raw in text.prefix(PromptIntelligence.maximumLength).split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            if inFence || line.isEmpty { continue }
            let detemplated = line.replacingOccurrences(of: #"\{\{[^{}]*\}\}"#, with: "X", options: .regularExpression)
            let untagged = detemplated
                .replacingOccurrences(of: #"</?[A-Za-z][\w-]*>"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            // <instructions>, </document>, <document>{{clipboard}}</document>
            if untagged.isEmpty || untagged == "X" { continue }
            // Prose wrapped in tags is judged without them; short tagged values (`<to>Tove</to>`,
            // XML data) are judged with them and count as code.
            let words = untagged.split(whereSeparator: \.isWhitespace).count
            prose.append(words >= 4 ? untagged : detemplated)
        }
        guard let first = prose.first, !isCodeLine(first), !isAssignmentLine(first) else { return false }
        let code = prose.filter { isCodeLine($0) || isAssignmentLine($0) }.count
        return Double(code) / Double(prose.count) < 0.3
    }

    private nonisolated static let codeLinePrefixes = [
        "import ", "#include", "#import", "#!/", "func ", "def ", "class ", "struct ", "enum ", "protocol ",
        "interface ", "let ", "var ", "const ", "return ", "public ", "private ", "fileprivate ", "internal ",
        "static ", "async ", "await ", "print(", "console.", "fn ", "package ", "using ", "namespace ",
        "//", "/*", "*/", "if (", "for (", "while (", "} else", "elif ", "else:", "try:", "except ",
        "SELECT ", "INSERT ", "UPDATE ", "DELETE FROM", "CREATE TABLE",
    ]

    private nonisolated static func isCodeLine(_ line: String) -> Bool {
        if line.hasSuffix(";") || line.hasSuffix("{") || line == "}" || line.hasSuffix(");") || line.hasSuffix("})")
            || line.hasSuffix("=>") || line == "]" || line == "};" || line == ")" {
            return true
        }
        if line.hasPrefix("\""), line.contains("\":") { return true }  // JSON
        let symbols = line.reduce(0) { $0 + ("{}();=<>[]".contains($1) ? 1 : 0) }
        if line.count >= 8, Double(symbols) / Double(line.count) >= 0.12 { return true }
        for op in ["=>", "->", "==", "!=", "&&", "||", ":="] where line.contains(op) {
            if line.contains("(") || line.contains("{") { return true }
        }
        if codeLinePrefixes.contains(where: { line.hasPrefix($0) }) { return true }
        if line.hasPrefix("from "), line.contains(" import ") { return true }
        return false
    }

    /// `prompt = f"""…`, `x: Int = 3` — an assignment opening the clip means a prompt embedded in code.
    private nonisolated static func isAssignmentLine(_ line: String) -> Bool {
        line.range(of: #"^[A-Za-z_][\w.]*\s*(?::\s*[\w.<>\[\]?]+\s*)?=[^=]"#, options: .regularExpression) != nil
    }
}
