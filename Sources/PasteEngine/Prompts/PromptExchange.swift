import Foundation

/// JSON import / export of the prompt library.
///
/// Export format (pretty-printed, sorted keys, ISO-8601 dates):
/// ```json
/// { "format": "paste-engine.prompts", "version": 1, "exportedAt": "2026-10-19T20:41:00Z",
///   "collections": [PromptCollection…], "prompts": [Prompt…] }
/// ```
/// Import accepts that format and a bare `[Prompt]` array, and is lenient with files from other
/// tools (`content`/`prompt`/`text` for the body, `name` for the title, comma-separated tags,
/// a `collection` name instead of an ID, Unix or ISO dates). Every imported prompt and collection
/// gets a fresh UUID (so importing never overwrites existing items) and collection references
/// are remapped. Clip references (`sourceClipID`) are never exported or imported.
enum PromptExchange {
    static let formatIdentifier = "paste-engine.prompts"
    static let currentVersion = 1
    static let fileExtension = "json"
    /// Larger files are rejected before parsing.
    static let maximumFileSize = 20 * 1024 * 1024
    static let maximumPrompts = 20_000
    static let maximumCollections = 1_000
    /// Prompt bodies longer than this are skipped on import.
    static let maximumBodyLength = 500_000

    enum ExchangeError: LocalizedError, Equatable {
        case empty
        case tooLarge
        case invalidJSON
        case unsupportedFormat
        case unsupportedVersion(Int)
        case nothingToImport
        case exportFailed

        var errorDescription: String? {
            switch self {
            case .empty: "The file is empty."
            case .tooLarge: "This file is too large to be a prompt library."
            case .invalidJSON: "This file isn't valid JSON."
            case .unsupportedFormat: "This file isn't a Paste Engine prompt library."
            case .unsupportedVersion: "This prompt library was exported by a newer version of Paste Engine."
            case .nothingToImport: "No prompts were found in this file."
            case .exportFailed: "The prompts couldn't be exported."
            }
        }

        var recoverySuggestion: String? {
            switch self {
            case .empty, .invalidJSON, .unsupportedFormat, .nothingToImport:
                "Choose a .json file exported from Paste Engine (Library → Export Prompts)."
            case .tooLarge:
                "Prompt libraries are usually a few hundred kilobytes. Check that you picked the right file."
            case .unsupportedVersion:
                "Update Paste Engine to the latest version, then import the file again."
            case .exportFailed:
                "Please try again. If it keeps failing, export fewer prompts at a time."
            }
        }
    }

    // MARK: - Export

    static func export(prompts: [Prompt], collections: [PromptCollection]) throws -> Data {
        let file = ExportFile(
            format: formatIdentifier,
            version: currentVersion,
            exportedAt: Date.now,
            collections: collections.sorted { ($0.sortIndex, $0.createdAt) < ($1.sortIndex, $1.createdAt) },
            prompts: prompts.map { prompt in
                var copy = prompt
                copy.sourceClipID = nil // refers to this Mac's clipboard history only
                return copy
            })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(file)
            Log.prompts.info("Exported \(prompts.count, privacy: .public) prompts, \(collections.count, privacy: .public) collections")
            return data
        } catch {
            Log.prompts.error("Prompt export failed (encoding error)")
            throw ExchangeError.exportFailed
        }
    }

    /// "Paste Engine Prompts 2026-10-19.json"
    static func suggestedFileName(date: Date = .now) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "\(AppEnvironment.appName) Prompts \(formatter.string(from: date)).\(fileExtension)"
    }

    // MARK: - Import

    static func `import`(_ data: Data) throws -> (prompts: [Prompt], collections: [PromptCollection]) {
        do {
            return try importThrowing(data)
        } catch let error as ExchangeError {
            Log.prompts.error("Prompt import rejected: \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    private static func importThrowing(_ data: Data) throws -> (prompts: [Prompt], collections: [PromptCollection]) {
        guard !data.isEmpty else { throw ExchangeError.empty }
        guard data.count <= maximumFileSize else { throw ExchangeError.tooLarge }
        var payload = data
        if payload.starts(with: [0xEF, 0xBB, 0xBF]) { payload = payload.dropFirst(3) } // UTF-8 BOM
        guard payload.contains(where: { !($0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09) }) else {
            throw ExchangeError.empty
        }
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: payload, options: [.fragmentsAllowed])
        } catch {
            throw ExchangeError.invalidJSON
        }

        let rawCollections: [Any]
        let rawPrompts: [Any]
        if let object = root as? [String: Any] {
            if let format = object["format"] {
                guard let name = format as? String, name == formatIdentifier else { throw ExchangeError.unsupportedFormat }
            } else if object["prompts"] == nil {
                throw ExchangeError.unsupportedFormat
            }
            if let version = object["version"] as? Int, version > currentVersion {
                throw ExchangeError.unsupportedVersion(version)
            }
            rawCollections = object["collections"] as? [Any] ?? []
            rawPrompts = object["prompts"] as? [Any] ?? []
        } else if let array = root as? [Any] {
            guard array.isEmpty || array.contains(where: { $0 is [String: Any] }) else {
                throw ExchangeError.unsupportedFormat
            }
            rawCollections = []
            rawPrompts = array
        } else {
            throw ExchangeError.unsupportedFormat
        }

        let dates = DateParser()
        var collections: [PromptCollection] = []
        var idMap: [String: UUID] = [:]
        var nameMap: [String: UUID] = [:]
        var skipped = 0

        for (index, raw) in rawCollections.prefix(maximumCollections).enumerated() {
            guard let item = raw as? [String: Any] else { skipped += 1; continue }
            let name = string(item, "name", "title")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let symbol = string(item, "systemImage", "icon", "symbol")?.trimmingCharacters(in: .whitespaces) ?? ""
            let collection = PromptCollection(
                id: UUID(),
                name: name.isEmpty ? "Imported" : String(name.prefix(80)),
                systemImage: symbol.isEmpty || symbol.count > 80 ? "folder" : symbol,
                color: string(item, "color").flatMap { CollectionColor(rawValue: $0.lowercased()) } ?? .indigo,
                sortIndex: int(item, "sortIndex", "order") ?? index,
                createdAt: dates.date(item["createdAt"]) ?? .now)
            if let oldID = string(item, "id").flatMap(UUID.init(uuidString:)) { idMap[oldID.uuidString] = collection.id }
            let key = collection.name.lowercased()
            if nameMap[key] == nil { nameMap[key] = collection.id }
            collections.append(collection)
        }

        var prompts: [Prompt] = []
        for raw in rawPrompts {
            guard prompts.count < maximumPrompts else { skipped += 1; continue }
            guard let item = raw as? [String: Any],
                  let body = string(item, "body", "content", "prompt", "text", "template"),
                  !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  body.count <= maximumBodyLength
            else { skipped += 1; continue }

            var title = string(item, "title", "name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if title.isEmpty { title = PromptIntelligence.suggestedTitle(for: body) }

            var collectionID: UUID?
            if let oldID = string(item, "collectionID", "collectionId", "collection_id").flatMap(UUID.init(uuidString:)) {
                collectionID = idMap[oldID.uuidString]
            }
            if collectionID == nil,
               let name = string(item, "collection", "folder", "category")?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty {
                if let existing = nameMap[name.lowercased()] {
                    collectionID = existing
                } else if collections.count < maximumCollections {
                    let created = PromptCollection(name: String(name.prefix(80)), sortIndex: collections.count)
                    collections.append(created)
                    nameMap[name.lowercased()] = created.id
                    collectionID = created.id
                }
            }

            let createdAt = dates.date(item["createdAt"]) ?? .now
            prompts.append(Prompt(
                id: UUID(),
                title: String(title.prefix(200)),
                body: body,
                collectionID: collectionID,
                tags: tags(item["tags"]),
                isFavorite: bool(item, "isFavorite", "favorite", "isFavourite", "starred") ?? false,
                notes: string(item, "notes", "description") ?? "",
                createdAt: createdAt,
                updatedAt: dates.date(item["updatedAt"]) ?? createdAt,
                lastUsedAt: dates.date(item["lastUsedAt"]),
                useCount: max(0, int(item, "useCount", "uses") ?? 0),
                sourceClipID: nil))
        }

        guard !prompts.isEmpty || !collections.isEmpty else { throw ExchangeError.nothingToImport }
        Log.prompts.info("Imported \(prompts.count, privacy: .public) prompts, \(collections.count, privacy: .public) collections, skipped \(skipped, privacy: .public)")
        return (prompts, collections)
    }

    // MARK: - Helpers

    private struct ExportFile: Encodable {
        let format: String
        let version: Int
        let exportedAt: Date
        let collections: [PromptCollection]
        let prompts: [Prompt]
    }

    private static func string(_ item: [String: Any], _ keys: String...) -> String? {
        for key in keys {
            if let value = item[key] as? String { return value }
        }
        return nil
    }

    private static func int(_ item: [String: Any], _ keys: String...) -> Int? {
        for key in keys {
            if let value = item[key] as? Int { return value }
            if let value = item[key] as? Double, value.isFinite, abs(value) < 1e12 { return Int(value) }
        }
        return nil
    }

    private static func bool(_ item: [String: Any], _ keys: String...) -> Bool? {
        for key in keys {
            if let value = item[key] as? Bool { return value }
        }
        return nil
    }

    /// `["a", "b"]` or `"a, b"` → trimmed, de-duplicated (case-insensitive), at most 20 tags of ≤ 40 chars.
    private static func tags(_ raw: Any?) -> [String] {
        let candidates: [String]
        if let list = raw as? [Any] {
            candidates = list.compactMap { $0 as? String }
        } else if let text = raw as? String {
            candidates = text.split(whereSeparator: { $0 == "," || $0 == ";" }).map(String.init)
        } else {
            return []
        }
        var seen: Set<String> = []
        var result: [String] = []
        for candidate in candidates {
            let tag = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            guard !tag.isEmpty, tag.count <= 40, seen.insert(tag.lowercased()).inserted else { continue }
            result.append(tag)
            if result.count == 20 { break }
        }
        return result
    }

    /// ISO-8601 strings (with or without fractional seconds) and numbers
    /// (Apple reference date, Unix seconds or Unix milliseconds).
    private final class DateParser {
        private let iso = ISO8601DateFormatter()
        private let isoFractional: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter
        }()
        private let dayOnly: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withFullDate]
            return formatter
        }()

        func date(_ raw: Any?) -> Date? {
            if let text = raw as? String {
                let trimmed = text.trimmingCharacters(in: .whitespaces)
                return iso.date(from: trimmed) ?? isoFractional.date(from: trimmed) ?? dayOnly.date(from: trimmed)
            }
            if raw is Bool { return nil }
            guard let number = raw as? Double, number.isFinite, number > 0 else { return nil }
            if number > 100_000_000_000 { return Date(timeIntervalSince1970: number / 1_000) } // Unix ms
            if number > 1_000_000_000 { return Date(timeIntervalSince1970: number) }           // Unix s
            return Date(timeIntervalSinceReferenceDate: number)                                 // Apple
        }
    }
}
