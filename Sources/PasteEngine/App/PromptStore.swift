import Foundation
import Observation

/// Prompt library (prompts + collections), decrypted in memory while the vault is unlocked.
@MainActor @Observable
final class PromptStore {
    private(set) var prompts: [Prompt] = [] {
        didSet { bodyIndexCache = nil }
    }
    private(set) var collections: [PromptCollection] = []
    private(set) var isLoaded = false

    @ObservationIgnored private let records: RecordStore
    @ObservationIgnored private let queue: PersistQueue
    /// Normalized body → prompt ID (first wins), built lazily; cleared whenever `prompts` changes.
    @ObservationIgnored private var bodyIndexCache: [String: UUID]?

    /// What an import did.
    struct ImportResult: Equatable, Sendable {
        /// Prompts that were new and got added.
        var added: Int
        /// Prompts already in the library (same text); their favorite flag, use count and tags were merged.
        var merged: Int
    }

    init(records: RecordStore, queue: PersistQueue) {
        self.records = records
        self.queue = queue
    }

    // MARK: Loading

    func load(prompts: [Prompt], collections: [PromptCollection]) {
        self.collections = collections.sorted { ($0.sortIndex, $0.createdAt) < ($1.sortIndex, $1.createdAt) }
        self.prompts = prompts
        isLoaded = true
    }

    func unload() {
        prompts = []
        collections = []
        isLoaded = false
    }

    /// Installs the starter library (first run only).
    func seed() {
        let seedCollections = PromptSeedLibrary.collections()
        let seedPrompts = PromptSeedLibrary.prompts(for: seedCollections)
        for collection in seedCollections where !collections.contains(where: { $0.name == collection.name }) {
            collections.append(collection)
            persist(collection)
        }
        for prompt in seedPrompts {
            prompts.append(prompt)
            persist(prompt)
        }
        Log.prompts.info("Seeded \(seedPrompts.count) starter prompts")
    }

    // MARK: Queries

    func prompt(_ id: UUID?) -> Prompt? {
        guard let id else { return nil }
        return prompts.first { $0.id == id }
    }

    func collection(_ id: UUID?) -> PromptCollection? {
        guard let id else { return nil }
        return collections.first { $0.id == id }
    }

    func count(in collectionID: UUID) -> Int {
        prompts.lazy.filter { $0.collectionID == collectionID }.count
    }

    /// All tags with usage counts, most used first.
    var allTags: [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        for prompt in prompts { for tag in prompt.tags { counts[tag, default: 0] += 1 } }
        return counts.map { ($0.key, $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.tag < $1.tag }
    }

    /// The prompt a copied text already is: the one saved from that clip, or one with the same text
    /// (ignoring surrounding whitespace, line endings and placeholder style). nil when it's new.
    func existingPrompt(matching text: String, sourceClipID: UUID? = nil) -> Prompt? {
        if let sourceClipID, let saved = prompts.first(where: { $0.sourceClipID == sourceClipID }) { return saved }
        let raw = Self.bodyKey(text)
        guard !raw.isEmpty else { return nil }
        let index = bodyIndex()
        if let id = index[raw] { return prompt(id) }
        let normalized = Self.bodyKey(PromptIntelligence.normalizePlaceholders(raw))
        return index[normalized].flatMap(prompt)
    }

    func containsBody(_ text: String) -> Bool {
        existingPrompt(matching: text) != nil
    }

    /// Filtered + searched prompts. Without a query: favorites first, then frecency, then title.
    /// With a query, every token must match the title, body, notes, tags or collection name (a
    /// leading `#` is ignored, so "#code" finds the tag "code"); title hits rank first, then tag and
    /// collection hits, each by frecency.
    func filtered(_ filter: PromptFilter, query: String) -> [Prompt] {
        let base: [Prompt]
        switch filter {
        case .all: base = prompts
        case .favorites: base = prompts.filter(\.isFavorite)
        case .recent: base = prompts.filter { $0.lastUsedAt != nil }.sorted { ($0.lastUsedAt ?? .distantPast) > ($1.lastUsedAt ?? .distantPast) }
        case let .collection(id): base = prompts.filter { $0.collectionID == id }
        case let .tag(tag): base = prompts.filter { $0.tags.contains(tag) }
        }
        let tokens = query.lowercased().split(whereSeparator: \.isWhitespace)
            .map { String($0.drop(while: { $0 == "#" })) }
            .filter { !$0.isEmpty }
        let now = Date()
        if tokens.isEmpty {
            if filter == .recent { return base }
            return base.sorted { lhs, rhs in
                if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite }
                let l = lhs.frecency(now: now), r = rhs.frecency(now: now)
                if l != r { return l > r }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        }
        var needle = query.lowercased().trimmingCharacters(in: .whitespaces)
        while needle.hasPrefix("#") { needle.removeFirst() }
        let collectionNames = Dictionary(collections.map { ($0.id, $0.name.lowercased()) }, uniquingKeysWith: { first, _ in first })
        var hits: [(rank: Int, frecency: Double, prompt: Prompt)] = []
        for prompt in base {
            let collectionName = prompt.collectionID.flatMap { collectionNames[$0] }
            let haystack = collectionName.map { prompt.searchText + "\n" + $0 } ?? prompt.searchText
            guard tokens.allSatisfy({ haystack.contains($0) }) else { continue }
            hits.append((rank(prompt, needle, collectionName: collectionName), prompt.frecency(now: now), prompt))
        }
        hits.sort { $0.rank != $1.rank ? $0.rank > $1.rank : $0.frecency > $1.frecency }
        return hits.map(\.prompt)
    }

    private func rank(_ prompt: Prompt, _ needle: String, collectionName: String?) -> Int {
        let title = prompt.title.lowercased()
        if title.hasPrefix(needle) { return 3 }
        if title.contains(needle) { return 2 }
        if prompt.tags.contains(where: { $0.lowercased().contains(needle) }) { return 1 }
        if collectionName?.contains(needle) == true { return 1 }
        return 0
    }

    // MARK: Prompt mutations

    @discardableResult
    func create(title: String = "New Prompt", body: String = "", collectionID: UUID? = nil, tags: [String] = []) -> Prompt {
        let prompt = Prompt(title: title, body: body, collectionID: collectionID, tags: Self.cleanTags(tags))
        prompts.insert(prompt, at: 0)
        persist(prompt)
        return prompt
    }

    /// Insert or replace (bumps `updatedAt`).
    func save(_ prompt: Prompt) {
        var prompt = prompt
        prompt.updatedAt = .now
        prompt.tags = Self.cleanTags(prompt.tags)
        if let index = prompts.firstIndex(where: { $0.id == prompt.id }) {
            prompts[index] = prompt
        } else {
            prompts.insert(prompt, at: 0)
        }
        persist(prompt)
    }

    func delete(_ id: UUID) {
        prompts.removeAll { $0.id == id }
        let records = records
        queue.enqueue { await records.delete(kind: .prompt, id: id) }
    }

    @discardableResult
    func duplicate(_ id: UUID) -> Prompt? {
        guard let original = prompt(id) else { return nil }
        var copy = original
        copy.id = UUID()
        copy.title = original.title + " Copy"
        copy.createdAt = .now
        copy.updatedAt = .now
        copy.useCount = 0
        copy.lastUsedAt = nil
        copy.isFavorite = false
        copy.sourceClipID = nil
        prompts.insert(copy, at: 0)
        persist(copy)
        return copy
    }

    func toggleFavorite(_ id: UUID) {
        guard let index = prompts.firstIndex(where: { $0.id == id }) else { return }
        prompts[index].isFavorite.toggle()
        persist(prompts[index])
    }

    func markUsed(_ id: UUID) {
        guard let index = prompts.firstIndex(where: { $0.id == id }) else { return }
        prompts[index].useCount += 1
        prompts[index].lastUsedAt = .now
        persist(prompts[index])
    }

    /// Turns a copied text into a polished prompt: placeholders → variables, auto title, tags, collection.
    /// - Parameter title: a title the user gave the clip; used instead of the automatic one when not blank.
    @discardableResult
    func createFromText(_ text: String, title: String? = nil, sourceClipID: UUID? = nil) -> Prompt {
        let body = PromptIntelligence.normalizePlaceholders(text.trimmingCharacters(in: .whitespacesAndNewlines))
        let collection = PromptIntelligence.suggestedCollectionName(for: body).flatMap { name in
            collections.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }
        let custom = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let prompt = Prompt(
            title: custom.isEmpty ? PromptIntelligence.suggestedTitle(for: body) : custom,
            body: body,
            collectionID: collection?.id,
            // No tag that only repeats the collection's name (when the suggested collection was deleted,
            // the tag stays as the only marker).
            tags: Self.cleanTags(PromptIntelligence.suggestedTags(for: body, collectionName: collection?.name)),
            sourceClipID: sourceClipID
        )
        prompts.insert(prompt, at: 0)
        persist(prompt)
        return prompt
    }

    /// The title a clip gets when it's saved as a prompt (what suggestion rows should show): the clip's
    /// custom title, else the automatic title of the normalized text — exactly what `createFromText` uses.
    nonisolated static func promptTitle(for clip: ClipItem) -> String {
        if let custom = clip.customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        let body = PromptIntelligence.normalizePlaceholders((clip.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        return PromptIntelligence.suggestedTitle(for: body)
    }

    // MARK: Collections

    @discardableResult
    func createCollection(name: String, systemImage: String = "folder", color: CollectionColor = .indigo) -> PromptCollection {
        let collection = PromptCollection(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "New Collection" : name,
            systemImage: systemImage, color: color,
            sortIndex: (collections.map(\.sortIndex).max() ?? 0) + 1
        )
        collections.append(collection)
        persist(collection)
        return collection
    }

    func saveCollection(_ collection: PromptCollection) {
        if let index = collections.firstIndex(where: { $0.id == collection.id }) {
            collections[index] = collection
        } else {
            collections.append(collection)
        }
        persist(collection)
    }

    /// Deletes a collection; its prompts are kept and become uncategorized.
    func deleteCollection(_ id: UUID) {
        collections.removeAll { $0.id == id }
        for index in prompts.indices where prompts[index].collectionID == id {
            prompts[index].collectionID = nil
            persist(prompts[index])
        }
        let records = records
        queue.enqueue { await records.delete(kind: .collection, id: id) }
    }

    func moveCollections(fromOffsets source: IndexSet, toOffset destination: Int) {
        collections.move(fromOffsets: source, toOffset: destination)
        for index in collections.indices where collections[index].sortIndex != index {
            collections[index].sortIndex = index
            persist(collections[index])
        }
    }

    // MARK: Import / export

    func exportData() throws -> Data {
        try PromptExchange.export(prompts: prompts, collections: collections)
    }

    /// Imports a prompt file. Collections with an existing name are merged; a prompt whose text is
    /// already in the library (or earlier in the file) is merged into it — favorite, use count, last
    /// use and tags — instead of being added twice, so restoring a backup never duplicates anything.
    /// Imported tags are normalized like the editor's ("#Marketing " → "marketing").
    @discardableResult
    func importData(_ data: Data) throws -> ImportResult {
        let imported = try PromptExchange.`import`(data)

        var remap: [UUID: UUID] = [:]
        var newCollections: [PromptCollection] = []
        func sameName(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }
        for collection in imported.collections {
            if let existing = collections.first(where: { sameName($0.name, collection.name) })
                ?? newCollections.first(where: { sameName($0.name, collection.name) }) {
                remap[collection.id] = existing.id
            } else {
                newCollections.append(collection)
            }
        }
        let newCollectionIDs = Set(newCollections.map(\.id))
        let importedCounts = Dictionary(grouping: imported.prompts.compactMap(\.collectionID), by: { $0 }).mapValues(\.count)

        var byKey: [String: UUID] = [:]
        for prompt in prompts {
            let key = Self.bodyKey(prompt.body)
            if !key.isEmpty, byKey[key] == nil { byKey[key] = prompt.id }
        }
        var added = 0
        var merged = 0
        var usedCollections = Set<UUID>()
        for var prompt in imported.prompts {
            if let id = prompt.collectionID, let mapped = remap[id] { prompt.collectionID = mapped }
            prompt.tags = Self.cleanTags(prompt.tags)
            let key = Self.bodyKey(prompt.body)
            if !key.isEmpty, let existingID = byKey[key], let index = prompts.firstIndex(where: { $0.id == existingID }) {
                var existing = prompts[index]
                let before = existing
                existing.isFavorite = existing.isFavorite || prompt.isFavorite
                existing.useCount = max(existing.useCount, prompt.useCount)
                existing.lastUsedAt = [existing.lastUsedAt, prompt.lastUsedAt].compactMap { $0 }.max()
                existing.tags = Self.cleanTags(existing.tags + prompt.tags)
                if existing.collectionID == nil, let collectionID = prompt.collectionID {
                    existing.collectionID = collectionID
                }
                if let collectionID = existing.collectionID, newCollectionIDs.contains(collectionID) {
                    usedCollections.insert(collectionID)
                }
                if existing != before {
                    prompts[index] = existing
                    persist(existing)
                }
                merged += 1
            } else {
                if let collectionID = prompt.collectionID { usedCollections.insert(collectionID) }
                prompts.insert(prompt, at: 0)
                persist(prompt)
                if !key.isEmpty { byKey[key] = prompt.id }
                added += 1
            }
        }
        // New collections are created when something lands in them, or when they were empty in the
        // file too (kept as the user's structure) — not as empty shells of fully merged prompts.
        for var collection in newCollections
        where usedCollections.contains(collection.id) || importedCounts[collection.id] == nil {
            collection.sortIndex = (collections.map(\.sortIndex).max() ?? 0) + 1
            collections.append(collection)
            persist(collection)
        }
        Log.prompts.info("Imported prompts: \(added) added, \(merged) already present")
        return ImportResult(added: added, merged: merged)
    }

    // MARK: Persistence

    private func persist(_ prompt: Prompt) {
        // An unloaded store (vault locked or being erased) must never write: a late editor autosave
        // would otherwise seal an old prompt into a freshly erased vault.
        guard isLoaded else {
            Log.prompts.info("Dropped a prompt write while the library is not loaded")
            return
        }
        let records = records
        queue.enqueue {
            do { try await records.save(prompt, kind: .prompt, id: prompt.id) } catch {
                Log.vault.error("Saving prompt failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func persist(_ collection: PromptCollection) {
        guard isLoaded else {
            Log.prompts.info("Dropped a collection write while the library is not loaded")
            return
        }
        let records = records
        queue.enqueue {
            do { try await records.save(collection, kind: .collection, id: collection.id) } catch {
                Log.vault.error("Saving collection failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: Helpers

    /// Comparison key for prompt texts: line endings unified, surrounding whitespace trimmed.
    nonisolated static func bodyKey(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func bodyIndex() -> [String: UUID] {
        if let bodyIndexCache { return bodyIndexCache }
        var index: [String: UUID] = [:]
        for prompt in prompts {
            let key = Self.bodyKey(prompt.body)
            if !key.isEmpty, index[key] == nil { index[key] = prompt.id }
        }
        bodyIndexCache = index
        return index
    }

    /// One tag spelling everywhere (editor, import, suggestions): trimmed, lower-cased, no leading
    /// `#`, inner whitespace collapsed to single spaces.
    nonisolated static func normalizedTag(_ raw: String) -> String {
        var tag = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while tag.hasPrefix("#") { tag.removeFirst() }
        return tag.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Normalized, de-duplicated tags (at most 20).
    nonisolated static func cleanTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in tags {
            let tag = normalizedTag(raw)
            guard !tag.isEmpty, seen.insert(tag).inserted else { continue }
            result.append(tag)
            if result.count == 20 { break }
        }
        return result
    }
}
