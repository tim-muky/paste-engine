import Foundation

/// One wording for clips on every surface (Quick Panel, Library, menu bar), so the same clip reads the
/// same everywhere: "API key" + Hidden badge, `{ "plan": "pro", … }` instead of a bare "{",
/// "Safari · 35m · developer.apple.com", "Deletes in 9 min".
@MainActor
enum ClipText {
    /// Badge shown next to a secret's title.
    static let hiddenBadge = "Hidden"
    /// Row detail / pill for images whose text was recognized (OCR).
    static let textRecognized = "Text recognized"

    /// Row / header title. A custom title wins; secrets show only their kind ("API key"), never their
    /// content; text whose first line is just brackets (pretty-printed JSON, code) is collapsed onto one line.
    static func title(for item: ClipItem) -> String {
        if let custom = item.customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        if let kind = item.sensitiveKind { return kind.label }
        let title = item.displayTitle
        guard item.contentType == .text, title.count <= 3,
              title.allSatisfy({ "{}[]()<>;,".contains($0) || $0.isWhitespace }),
              let text = item.text, text.count > title.count else { return title }
        let collapsed = text.prefix(400).split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return String(collapsed.prefix(200))
    }

    /// The title a clip gets without a custom one (what "rename to empty" goes back to).
    static func automaticTitle(for item: ClipItem) -> String {
        var copy = item
        copy.customTitle = nil
        return title(for: copy)
    }

    /// Initial text of a rename field: the custom title, else the automatic one — never a secret's
    /// content (`displayTitle` of a secret is its first line), so secrets start empty.
    static func renameText(for item: ClipItem) -> String {
        if let custom = item.customTitle, !custom.isEmpty { return custom }
        return item.isSensitive ? "" : automaticTitle(for: item)
    }

    /// Short type-specific detail for row subtitles: "developer.apple.com", "7 lines", "84 chars", "PDF",
    /// "2 files", "Text recognized", "Email". Secrets return their expiry ("Deletes in 9 min") or nothing.
    static func rowDetail(for item: ClipItem, now: Date = .now) -> String? {
        if item.isSensitive {
            return item.expiresAt.map { expiry(until: $0, now: now) }
        }
        switch item.contentType {
        case .image:
            return item.ocrText?.isEmpty == false ? textRecognized : nil
        case .file:
            let count = item.filePaths?.count ?? 0
            if count == 1, let ext = item.fileURLs.first?.pathExtension, !ext.isEmpty { return ext.uppercased() }
            return Formatters.count(count, unit: "file")
        case .text:
            switch item.category {
            case .color:
                return nil  // the swatch says it all
            case .link:
                return item.text.flatMap(host(of:)) ?? item.category.displayName
            case .email, .phone:
                return item.category.displayName
            case .code, .json:
                return Formatters.count(stats(for: item).lines, unit: "line")
            default:
                return Formatters.count(stats(for: item).characters, unit: "char")
            }
        }
    }

    /// "Deletes in 40 s", "Deletes in 9 min", "Deletes in 3 h".
    static func expiry(until date: Date, now: Date = .now) -> String {
        let remaining = max(0, date.timeIntervalSince(now))
        if remaining < 60 { return "Deletes in \(Int(remaining.rounded(.up))) s" }
        let minutes = Int((remaining / 60).rounded(.up))
        if minutes < 120 { return "Deletes in \(minutes) min" }
        return "Deletes in \(Int((remaining / 3_600).rounded())) h"
    }

    /// Host of a URL-looking string without "www." ("developer.apple.com"), or nil.
    static func host(of text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let host = url.host(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    // MARK: Text statistics

    struct Stats {
        let characters: Int
        let words: Int
        let lines: Int
    }

    /// Character / word / line counts, cached per clip (a clip's content never changes, and counting a
    /// 2 MB text on every render of a list row would be wasteful).
    static func stats(for item: ClipItem) -> Stats {
        guard item.text != nil else { return Stats(characters: 0, words: 0, lines: 0) }
        let key = item.id.uuidString as NSString
        if let cached = statsCache.object(forKey: key) { return cached.stats }
        let stats = Stats(characters: item.characterCount, words: item.wordCount, lines: max(1, item.lineCount))
        statsCache.setObject(StatsBox(stats), forKey: key)
        return stats
    }

    private final class StatsBox {
        let stats: Stats
        init(_ stats: Stats) { self.stats = stats }
    }

    private static let statsCache: NSCache<NSString, StatsBox> = {
        let cache = NSCache<NSString, StatsBox>()
        cache.countLimit = 2_000
        return cache
    }()
}
