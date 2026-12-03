import Foundation
import CoreGraphics

// Shared data model. Every type here is persisted inside encrypted vault records, so
// decoding is tolerant: new fields must decode with `decodeIfPresent` + a default.

// MARK: - Clipboard

enum ClipContentType: String, Codable, Sendable, CaseIterable {
    case text
    case image
    case file
}

enum ClipCategory: String, Codable, Sendable, CaseIterable, Identifiable {
    case plain, richText, link, email, phone, color, code, json, number, path, image, file

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .plain: "Text"
        case .richText: "Rich Text"
        case .link: "Link"
        case .email: "Email"
        case .phone: "Phone"
        case .color: "Color"
        case .code: "Code"
        case .json: "JSON"
        case .number: "Number"
        case .path: "Path"
        case .image: "Image"
        case .file: "File"
        }
    }

    var systemImage: String {
        switch self {
        case .plain: "text.alignleft"
        case .richText: "textformat"
        case .link: "link"
        case .email: "envelope"
        case .phone: "phone"
        case .color: "paintpalette"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .json: "curlybraces"
        case .number: "number"
        case .path: "folder"
        case .image: "photo"
        case .file: "doc"
        }
    }
}

struct RGBAColor: Codable, Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double = 1
}

enum SensitiveKind: String, Codable, Sendable, CaseIterable {
    case privateKey, apiKey, accessToken, jwt, creditCard, iban, password, oneTimeCode

    var label: String {
        switch self {
        case .privateKey: "Private key"
        case .apiKey: "API key"
        case .accessToken: "Access token"
        case .jwt: "JSON Web Token"
        case .creditCard: "Card number"
        case .iban: "IBAN"
        case .password: "Password"
        case .oneTimeCode: "One-time code"
        }
    }

    var systemImage: String {
        switch self {
        case .privateKey: "key.horizontal.fill"
        case .apiKey: "key.fill"
        case .accessToken: "person.badge.key.fill"
        case .jwt: "checkmark.seal.fill"
        case .creditCard: "creditcard.fill"
        case .iban: "building.columns.fill"
        case .password: "ellipsis.rectangle.fill"  // the padlock is reserved for vault state
        case .oneTimeCode: "number.square.fill"
        }
    }
}

enum PromptSuggestionState: String, Codable, Sendable {
    case none, suggested, dismissed, accepted
}

struct ClipItem: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var contentType: ClipContentType
    var category: ClipCategory
    /// Plain text for text items. For file items: newline-joined paths.
    var text: String?
    /// Original RTF (only when "keep formatting" applies). Pasted unless plain-text paste is requested.
    var rtfData: Data?
    /// Original HTML bytes (Chromium / Electron apps describe formatted selections as HTML only).
    /// Stored and written back as-is, never parsed or rendered. Same rules as `rtfData`.
    var htmlData: Data?
    var filePaths: [String]?
    /// Full-resolution image lives in a separate encrypted blob record.
    var imageBlobID: UUID?
    var imageUTType: String?
    /// Small PNG preview (≤ 360 px) stored inline in the (encrypted) clip record.
    var thumbnailPNG: Data?
    var imageWidth: Int?
    var imageHeight: Int?
    var ocrText: String?
    var color: RGBAColor?
    var customTitle: String?
    var sourceBundleID: String?
    var sourceAppName: String?
    var createdAt: Date = .now
    /// Sort key: last time the item was copied or pasted.
    var lastUsedAt: Date = .now
    var copyCount: Int = 1
    var pasteCount: Int = 0
    var isPinned: Bool = false
    var sensitiveKind: SensitiveKind?
    /// Auto-delete moment (used for sensitive items).
    var expiresAt: Date?
    /// SHA-256 (hex) of the normalized primary content. Dedupe key.
    var contentHash: String
    /// 0…1 likelihood that this text is an AI prompt.
    var promptScore: Double = 0
    var promptSuggestion: PromptSuggestionState = .none

    init(
        id: UUID = UUID(), contentType: ClipContentType, category: ClipCategory, text: String? = nil,
        rtfData: Data? = nil, htmlData: Data? = nil, filePaths: [String]? = nil, imageBlobID: UUID? = nil, imageUTType: String? = nil,
        thumbnailPNG: Data? = nil, imageWidth: Int? = nil, imageHeight: Int? = nil, ocrText: String? = nil,
        color: RGBAColor? = nil, customTitle: String? = nil, sourceBundleID: String? = nil,
        sourceAppName: String? = nil, createdAt: Date = .now, lastUsedAt: Date = .now, copyCount: Int = 1,
        pasteCount: Int = 0, isPinned: Bool = false, sensitiveKind: SensitiveKind? = nil, expiresAt: Date? = nil,
        contentHash: String, promptScore: Double = 0, promptSuggestion: PromptSuggestionState = .none
    ) {
        self.id = id; self.contentType = contentType; self.category = category; self.text = text
        self.rtfData = rtfData; self.htmlData = htmlData; self.filePaths = filePaths; self.imageBlobID = imageBlobID
        self.imageUTType = imageUTType; self.thumbnailPNG = thumbnailPNG; self.imageWidth = imageWidth
        self.imageHeight = imageHeight; self.ocrText = ocrText; self.color = color; self.customTitle = customTitle
        self.sourceBundleID = sourceBundleID; self.sourceAppName = sourceAppName; self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt; self.copyCount = copyCount; self.pasteCount = pasteCount
        self.isPinned = isPinned; self.sensitiveKind = sensitiveKind; self.expiresAt = expiresAt
        self.contentHash = contentHash; self.promptScore = promptScore; self.promptSuggestion = promptSuggestion
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        contentType = try c.decodeIfPresent(ClipContentType.self, forKey: .contentType) ?? .text
        category = try c.decodeIfPresent(ClipCategory.self, forKey: .category) ?? .plain
        text = try c.decodeIfPresent(String.self, forKey: .text)
        rtfData = try c.decodeIfPresent(Data.self, forKey: .rtfData)
        htmlData = try c.decodeIfPresent(Data.self, forKey: .htmlData)
        filePaths = try c.decodeIfPresent([String].self, forKey: .filePaths)
        imageBlobID = try c.decodeIfPresent(UUID.self, forKey: .imageBlobID)
        imageUTType = try c.decodeIfPresent(String.self, forKey: .imageUTType)
        thumbnailPNG = try c.decodeIfPresent(Data.self, forKey: .thumbnailPNG)
        imageWidth = try c.decodeIfPresent(Int.self, forKey: .imageWidth)
        imageHeight = try c.decodeIfPresent(Int.self, forKey: .imageHeight)
        ocrText = try c.decodeIfPresent(String.self, forKey: .ocrText)
        color = try c.decodeIfPresent(RGBAColor.self, forKey: .color)
        customTitle = try c.decodeIfPresent(String.self, forKey: .customTitle)
        sourceBundleID = try c.decodeIfPresent(String.self, forKey: .sourceBundleID)
        sourceAppName = try c.decodeIfPresent(String.self, forKey: .sourceAppName)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? .now
        lastUsedAt = try c.decodeIfPresent(Date.self, forKey: .lastUsedAt) ?? createdAt
        copyCount = try c.decodeIfPresent(Int.self, forKey: .copyCount) ?? 1
        pasteCount = try c.decodeIfPresent(Int.self, forKey: .pasteCount) ?? 0
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        sensitiveKind = try c.decodeIfPresent(SensitiveKind.self, forKey: .sensitiveKind)
        expiresAt = try c.decodeIfPresent(Date.self, forKey: .expiresAt)
        contentHash = try c.decodeIfPresent(String.self, forKey: .contentHash) ?? id.uuidString
        promptScore = try c.decodeIfPresent(Double.self, forKey: .promptScore) ?? 0
        promptSuggestion = try c.decodeIfPresent(PromptSuggestionState.self, forKey: .promptSuggestion) ?? .none
    }
}

extension ClipItem {
    var isSensitive: Bool { sensitiveKind != nil }

    var fileURLs: [URL] { (filePaths ?? []).map { URL(fileURLWithPath: $0) } }

    /// One-line human title for lists.
    var displayTitle: String {
        if let customTitle, !customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return customTitle
        }
        switch contentType {
        case .image:
            if let w = imageWidth, let h = imageHeight { return "Image · \(w)×\(h)" }
            return "Image"
        case .file:
            let names = fileURLs.map(\.lastPathComponent)
            if names.count > 1 { return "\(names[0]) + \(names.count - 1) more" }
            return names.first ?? "File"
        case .text:
            // Looks only at a bounded head and stops at the first non-empty line, so a 2 MB clip costs
            // as much as a short one (an eager `split` over the whole text made search and rows slow).
            var rest = (text ?? "").prefix(8_192)
            while !rest.isEmpty {
                let end = rest.firstIndex(where: \.isNewline) ?? rest.endIndex
                let line = rest[..<end].trimmingCharacters(in: .whitespaces)
                if !line.isEmpty { return String(line.prefix(200)) }
                rest = end < rest.endIndex ? rest[rest.index(after: end)...] : ""
            }
            return "Empty text"
        }
    }

    /// Characters of text / recognized text that search looks at. Bounded before lower-casing, so
    /// indexing a 2 MB clip costs as much as indexing a 50 KB one.
    static let searchablePrefix = 50_000

    /// Text shown in previews (bounded so huge clips stay cheap to render).
    var previewText: String {
        switch contentType {
        case .text: String((text ?? "").prefix(4_000))
        case .file: (filePaths ?? []).joined(separator: "\n")
        case .image: ocrText.map { String($0.prefix(4_000)) } ?? ""
        }
    }

    /// Lower-cased haystack for search (title, the first `searchablePrefix` characters of the text and
    /// recognized text, source app, category, file paths).
    var searchText: String {
        var parts: [String] = [displayTitle]
        if let text { parts.append(String(text.prefix(Self.searchablePrefix))) }
        if let ocrText { parts.append(String(ocrText.prefix(Self.searchablePrefix))) }
        if let sourceAppName { parts.append(sourceAppName) }
        parts.append(category.displayName)
        if let filePaths { parts.append(contentsOf: filePaths) }
        return parts.joined(separator: "\n").lowercased()
    }

    var characterCount: Int { text?.count ?? 0 }
    var wordCount: Int { text?.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count ?? 0 }
    var lineCount: Int { text.map { $0.split(whereSeparator: \.isNewline).count } ?? 0 }
}

// MARK: - Prompts

struct Prompt: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var title: String
    var body: String
    var collectionID: UUID?
    var tags: [String] = []
    var isFavorite: Bool = false
    var notes: String = ""
    var createdAt: Date = .now
    var updatedAt: Date = .now
    var lastUsedAt: Date?
    var useCount: Int = 0
    /// Clip this prompt was created from, if any.
    var sourceClipID: UUID?

    init(
        id: UUID = UUID(), title: String, body: String, collectionID: UUID? = nil, tags: [String] = [],
        isFavorite: Bool = false, notes: String = "", createdAt: Date = .now, updatedAt: Date = .now,
        lastUsedAt: Date? = nil, useCount: Int = 0, sourceClipID: UUID? = nil
    ) {
        self.id = id; self.title = title; self.body = body; self.collectionID = collectionID; self.tags = tags
        self.isFavorite = isFavorite; self.notes = notes; self.createdAt = createdAt; self.updatedAt = updatedAt
        self.lastUsedAt = lastUsedAt; self.useCount = useCount; self.sourceClipID = sourceClipID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Untitled Prompt"
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        collectionID = try c.decodeIfPresent(UUID.self, forKey: .collectionID)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? .now
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        lastUsedAt = try c.decodeIfPresent(Date.self, forKey: .lastUsedAt)
        useCount = try c.decodeIfPresent(Int.self, forKey: .useCount) ?? 0
        sourceClipID = try c.decodeIfPresent(UUID.self, forKey: .sourceClipID)
    }
}

extension Prompt {
    var searchText: String {
        ([title, body, notes] + tags).joined(separator: "\n").lowercased()
    }

    /// Single-line excerpt of the body for list rows.
    var snippet: String {
        let collapsed = body.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
        return String(collapsed.prefix(180))
    }

    /// Frequency + recency ranking ("frecency"). Higher is better.
    func frecency(now: Date = .now) -> Double {
        let uses = Double(useCount)
        guard let lastUsedAt else { return uses }
        let ageDays = max(0, now.timeIntervalSince(lastUsedAt)) / 86_400
        return uses + 10 / (1 + ageDays)
    }
}

enum CollectionColor: String, Codable, Sendable, CaseIterable, Identifiable {
    case blue, indigo, purple, pink, red, orange, yellow, green, mint, teal, gray
    var id: String { rawValue }
}

struct PromptCollection: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var name: String
    var systemImage: String = "folder"
    var color: CollectionColor = .indigo
    var sortIndex: Int = 0
    var createdAt: Date = .now

    init(id: UUID = UUID(), name: String, systemImage: String = "folder", color: CollectionColor = .indigo,
         sortIndex: Int = 0, createdAt: Date = .now) {
        self.id = id; self.name = name; self.systemImage = systemImage; self.color = color
        self.sortIndex = sortIndex; self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Collection"
        systemImage = try c.decodeIfPresent(String.self, forKey: .systemImage) ?? "folder"
        color = try c.decodeIfPresent(CollectionColor.self, forKey: .color) ?? .indigo
        sortIndex = try c.decodeIfPresent(Int.self, forKey: .sortIndex) ?? 0
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? .now
    }
}

// MARK: - Shortcuts

/// A global keyboard shortcut in Carbon terms (virtual key code + Carbon modifier mask).
struct KeyCombo: Codable, Hashable, Sendable {
    /// Carbon virtual key code (kVK_*), layout-independent physical key.
    var keyCode: UInt32
    /// Carbon modifier mask: cmdKey 0x0100, shiftKey 0x0200, optionKey 0x0800, controlKey 0x1000.
    var carbonModifiers: UInt32

    static let cmd: UInt32 = 0x0100
    static let shift: UInt32 = 0x0200
    static let option: UInt32 = 0x0800
    static let control: UInt32 = 0x1000

    /// ⇧⌘V
    static let defaultClipboard = KeyCombo(keyCode: 9, carbonModifiers: cmd | shift)
    /// ⌃⌘P
    static let defaultPrompts = KeyCombo(keyCode: 35, carbonModifiers: cmd | control)
}

// MARK: - Preference enums

enum RetentionPeriod: String, Codable, Sendable, CaseIterable, Identifiable {
    case day, week, month, quarter, year, forever
    var id: String { rawValue }

    var title: String {
        switch self {
        case .day: "1 Day"
        case .week: "1 Week"
        case .month: "1 Month"
        case .quarter: "3 Months"
        case .year: "1 Year"
        case .forever: "Forever"
        }
    }

    var interval: TimeInterval? {
        switch self {
        case .day: 86_400
        case .week: 7 * 86_400
        case .month: 30 * 86_400
        case .quarter: 90 * 86_400
        case .year: 365 * 86_400
        case .forever: nil
        }
    }
}

/// What to do with clips that look like secrets (API keys, card numbers, …).
enum SensitivePolicy: String, Codable, Sendable, CaseIterable, Identifiable {
    case skip, expire, keep
    var id: String { rawValue }

    var title: String {
        switch self {
        case .skip: "Don't save"
        case .expire: "Save hidden, auto-delete"
        case .keep: "Save hidden"
        }
    }

    var explanation: String {
        switch self {
        case .skip: "Secrets are never written to the vault."
        case .expire: "Secrets are masked and erased automatically after a short time."
        case .keep: "Secrets are masked in the UI but kept like any other clip."
        }
    }
}

/// Where "Open in AI" sends a prompt.
enum AITarget: String, Codable, Sendable, CaseIterable, Identifiable {
    case claude, chatgpt, perplexity, gemini
    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: "Claude"
        case .chatgpt: "ChatGPT"
        case .perplexity: "Perplexity"
        case .gemini: "Gemini"
        }
    }

    /// Native Mac app, preferred when installed.
    var bundleIdentifier: String? {
        switch self {
        case .claude: "com.anthropic.claudefordesktop"
        case .chatgpt: "com.openai.chat"
        case .perplexity: "ai.perplexity.mac"
        case .gemini: nil
        }
    }

    var webURL: URL {
        switch self {
        case .claude: URL(string: "https://claude.ai/new")!
        case .chatgpt: URL(string: "https://chatgpt.com/")!
        case .perplexity: URL(string: "https://www.perplexity.ai/")!
        case .gemini: URL(string: "https://gemini.google.com/app")!
        }
    }

    var systemImage: String {
        switch self {
        case .claude: "sparkle"
        case .chatgpt: "bubble.left.and.text.bubble.right"
        case .perplexity: "magnifyingglass.circle"
        case .gemini: "wand.and.stars"
        }
    }
}

// MARK: - Self tests

/// Result of a built-in self test (`PasteEngine --self-test`).
struct SelfTestResult: Sendable {
    var module: String
    var name: String
    var passed: Bool
    var detail: String = ""
}

extension ClipItem {
    /// Has original formatting (RTF and/or HTML) that a plain-text paste would drop.
    var hasFormatting: Bool { rtfData != nil || htmlData != nil }
}
