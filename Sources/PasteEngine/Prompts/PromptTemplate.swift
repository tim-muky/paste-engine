import Foundation

// Prompt template engine.
//
// Grammar (whitespace inside the braces is tolerated):
//   {{name}}                    plain variable
//   {{name:default value}}      variable with a default (may span lines)
//   {{name|Option A|Option B}}  choice; the first option is the default
//
// Names may contain letters (incl. umlauts), digits, spaces, `_` and `-`. The lookup key is the
// name lower-cased, trimmed, with inner whitespace collapsed (and Unicode NFC-normalized).
// Anything that does not match the grammar (`{{a.b}}`, `{{#each}}`, `{{}}`, unbalanced braces …)
// is plain text and is never touched by `render`.

// MARK: - Built-in variables

/// Variables Paste Engine fills automatically. Matching is case-insensitive and accepts aliases
/// (English + German), e.g. `{{Zwischenablage}}`, `{{datum}}`, `{{Uhrzeit}}`.
enum BuiltinVariable: String, CaseIterable, Sendable {
    case clipboard, date, time, datetime, weekday, app

    /// Alternative names (already normalized: lower-case, single spaces). Excludes `rawValue`.
    var aliases: [String] {
        switch self {
        case .clipboard: ["clip", "zwischenablage", "pasteboard"]
        case .date: ["datum", "today", "heute"]
        case .time: ["uhrzeit", "zeit"]
        case .datetime: ["date time", "date and time", "timestamp", "now", "datum uhrzeit", "datum und uhrzeit",
                         "zeitstempel", "jetzt"]
        case .weekday: ["wochentag", "day of week", "day of the week"]
        case .app: ["application", "current app", "frontmost app", "anwendung"]
        }
    }

    /// Every accepted spelling: the canonical name followed by the aliases.
    var allNames: [String] { [rawValue] + aliases }

    var displayName: String {
        switch self {
        case .clipboard: "Clipboard"
        case .date: "Date"
        case .time: "Time"
        case .datetime: "Date & Time"
        case .weekday: "Weekday"
        case .app: "App"
        }
    }

    var systemImage: String {
        switch self {
        case .clipboard: "doc.on.clipboard"
        case .date: "calendar"
        case .time: "clock"
        case .datetime: "calendar.badge.clock"
        case .weekday: "calendar.day.timeline.left"
        case .app: "macwindow"
        }
    }

    /// Short explanation for tooltips / the fill form.
    var explanation: String {
        switch self {
        case .clipboard: "Filled with the text you copied last."
        case .date: "Filled with today's date."
        case .time: "Filled with the current time."
        case .datetime: "Filled with the current date and time."
        case .weekday: "Filled with today's weekday."
        case .app: "Filled with the name of the app you paste into."
        }
    }

    /// Resolves a variable name (as written or already normalized) to a built-in.
    /// `_` and `-` count as spaces here, so `{{date_time}}` and `{{Date-Time}}` match too.
    init?(variableName: String) {
        let key = PromptTemplate.normalizedKey(variableName)
        if let match = BuiltinVariable.lookup[key] {
            self = match
            return
        }
        let spaced = PromptTemplate.normalizedKey(
            key.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " "))
        guard let match = BuiltinVariable.lookup[spaced] else { return nil }
        self = match
    }

    /// The automatic value for this built-in.
    func value(in context: TemplateContext) -> String {
        switch self {
        case .clipboard: return context.clipboardText ?? ""
        case .app: return context.frontmostAppName ?? ""
        case .date: return Self.format(context, date: .long, time: .none)
        case .time: return Self.format(context, date: .none, time: .short)
        case .datetime: return Self.format(context, date: .long, time: .short)
        case .weekday:
            let formatter = Self.formatter(for: context)
            formatter.setLocalizedDateFormatFromTemplate("EEEE")
            return formatter.string(from: context.now)
        }
    }

    private static let lookup: [String: BuiltinVariable] = {
        var map: [String: BuiltinVariable] = [:]
        for builtin in BuiltinVariable.allCases {
            for name in builtin.allNames where map[name] == nil { map[name] = builtin }
        }
        return map
    }()

    private static func formatter(for context: TemplateContext) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = context.locale
        formatter.timeZone = context.timeZone
        return formatter
    }

    private static func format(_ context: TemplateContext, date: DateFormatter.Style,
                               time: DateFormatter.Style) -> String {
        let formatter = formatter(for: context)
        formatter.dateStyle = date
        formatter.timeStyle = time
        return formatter.string(from: context.now)
    }
}

// MARK: - Variables & context

struct PromptVariable: Identifiable, Hashable, Sendable {
    var id: String { key }
    /// Normalized lower-case name used as the key of the values dictionary.
    let key: String
    /// Name as written in the template (trimmed).
    let name: String
    /// Human label, e.g. "Target audience".
    let displayName: String
    let defaultValue: String?
    /// Non-empty → the variable is a choice; the first option is the default.
    let options: [String]
    let builtin: BuiltinVariable?
    /// Suggests a multi-line text editor in the fill form.
    let isMultiline: Bool

    var isChoice: Bool { !options.isEmpty }
    var isBuiltin: Bool { builtin != nil }
    /// Value used when the user enters nothing (built-ins excluded): default, else first option.
    var fallbackValue: String? { defaultValue ?? options.first }
}

/// Live values for the built-in variables.
struct TemplateContext: Sendable {
    var clipboardText: String?
    var frontmostAppName: String?
    var now: Date = .now
    /// Locale / time zone for the date built-ins. Defaults follow the user's system settings.
    var locale: Locale = .autoupdatingCurrent
    var timeZone: TimeZone = .autoupdatingCurrent

    init(clipboardText: String? = nil, frontmostAppName: String? = nil, now: Date = .now,
         locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent) {
        self.clipboardText = clipboardText
        self.frontmostAppName = frontmostAppName
        self.now = now
        self.locale = locale
        self.timeZone = timeZone
    }
}

// MARK: - Template engine

enum PromptTemplate {
    /// Unique variables (by key) in order of first appearance. When a variable appears several
    /// times, the first default / option list found among its occurrences is used.
    static func variables(in body: String) -> [PromptVariable] {
        mergedVariables(from: scan(body))
    }

    /// Pre-filled form values: built-ins get their live value (falling back to the token default
    /// when the live value is empty), others their default / first option / "".
    static func initialValues(for variables: [PromptVariable], context: TemplateContext) -> [String: String] {
        var values: [String: String] = [:]
        for variable in variables {
            if let builtin = variable.builtin {
                let live = builtin.value(in: context)
                values[variable.key] = live.isEmpty ? (variable.fallbackValue ?? live) : live
            } else {
                values[variable.key] = variable.fallbackValue ?? ""
            }
        }
        return values
    }

    /// Replaces every well-formed token with `values[key] ?? default ?? first option ?? ""`; a blank
    /// value (empty or whitespace only) counts as missing when the token has a default or options.
    /// Built-ins use their live value unless `values` overrides them. Substituted values are
    /// never re-scanned, so a clipboard containing `{{x}}` stays literal.
    static func render(_ body: String, values: [String: String], context: TemplateContext) -> String {
        let tokens = scan(body)
        guard !tokens.isEmpty else { return body }
        let merged = Dictionary(mergedVariables(from: tokens).map { ($0.key, $0) },
                                uniquingKeysWith: { first, _ in first })
        var liveValues: [BuiltinVariable: String] = [:]
        var output = ""
        output.reserveCapacity(body.utf8.count)
        var cursor = body.startIndex
        for token in tokens {
            output += body[cursor..<token.range.lowerBound]
            output += resolve(token, merged: merged[token.key], values: values, context: context,
                              liveValues: &liveValues)
            cursor = token.range.upperBound
        }
        output += body[cursor...]
        return output
    }

    /// Ranges of all well-formed tokens (including the braces), in order — for highlighting.
    static func tokenRanges(in body: String) -> [Range<String.Index>] {
        scan(body).map(\.range)
    }

    static func hasVariables(_ body: String) -> Bool {
        guard body.contains("{{") else { return false }
        return !scan(body, limit: 1).isEmpty
    }

    // MARK: Extra API

    /// The lookup key for a variable name: NFC, trimmed, inner whitespace collapsed, lower-cased.
    static func normalizedKey(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
    }

    /// "target_audience" / "target-audience" / "targetAudience" / "TARGET AUDIENCE" → "Target audience".
    static func displayName(for name: String) -> String {
        var spaced = ""
        var previous: Character?
        for character in name {
            if character == "_" || character == "-" {
                spaced.append(" ")
            } else {
                if let previous, previous.isLowercase, character.isUppercase { spaced.append(" ") }
                spaced.append(character)
            }
            previous = character
        }
        let words = spaced.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return name.trimmingCharacters(in: .whitespacesAndNewlines) }
        let letters = name.filter(\.isLetter)
        let shouting = letters.count > 1 && letters.allSatisfy { !$0.isLowercase }
        var result: [String] = []
        for (index, word) in words.enumerated() {
            var output: String
            let lower = word.lowercased()
            if let acronym = acronyms[lower] {
                output = acronym // "seo_keyword" / "SEO_KEYWORD" → "SEO keyword"
            } else if !shouting, word.dropFirst().contains(where: { $0.isUppercase }) {
                output = word // brand casing as written: JavaScript, iPhone
            } else {
                output = lower // "TARGET_AUDIENCE" / "Target_Audience" → "target audience"
            }
            if index == 0, let first = output.first {
                output = String(first).uppercased() + output.dropFirst()
            }
            result.append(output)
        }
        return result.joined(separator: " ")
    }

    /// Whether a name is a valid variable name under the template grammar.
    static func isValidVariableName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxNameLength else { return false }
        var hasWordCharacter = false
        for character in trimmed {
            if character.isLetter || character.isNumber {
                hasWordCharacter = true
            } else if !(character == " " || character == "\t" || character == "_" || character == "-") {
                return false
            }
        }
        return hasWordCharacter
    }

    // MARK: - Scanner

    fileprivate struct Token {
        let range: Range<String.Index>
        let name: String
        let key: String
        let defaultValue: String?
        let options: [String]
    }

    private static let maxNameLength = 64

    /// Words shown in their canonical casing inside display names.
    private static let acronyms: [String: String] = {
        var map: [String: String] = ["ios": "iOS", "macos": "macOS", "id": "ID"]
        for word in ["api", "seo", "url", "cta", "ui", "ux", "ai", "pr", "faq", "kpi", "sql", "css", "html",
                     "json", "csv", "pdf", "b2b", "b2c", "roi", "crm", "cv", "usp", "utm", "gpt", "llm", "okr"] {
            map[word] = word.uppercased()
        }
        return map
    }()
    /// Longest token body (bytes) we look at; bounds the scan on pathological input.
    private static let maxTokenBytes = 8_192

    private static let multilineKeywords = [
        "text", "content", "code", "input", "notes", "context", "body", "article", "email", "message",
        "draft", "transcript", "clipboard", "paste", "details", "description",
        // German equivalents
        "inhalt", "nachricht", "notizen", "entwurf", "beschreibung", "artikel", "zwischenablage",
    ]
    /// "zip code", "promo code" … are single-line even though they contain "code".
    private static let singleLineCodeQualifiers = [
        "zip", "post", "country", "area", "promo", "coupon", "discount", "voucher", "color", "colour",
        "currency", "language", "postleit", "rabatt", "gutschein",
    ]

    private static func scan(_ body: String, limit: Int = .max) -> [Token] {
        var tokens: [Token] = []
        let utf8 = body.utf8
        let open = UInt8(ascii: "{"), close = UInt8(ascii: "}")
        var index = utf8.startIndex
        let end = utf8.endIndex
        while index < end, tokens.count < limit {
            guard utf8[index] == open else {
                index = utf8.index(after: index)
                continue
            }
            let second = utf8.index(after: index)
            guard second < end, utf8[second] == open else {
                index = second
                continue
            }
            let contentStart = utf8.index(after: second)
            var cursor = contentStart
            var closeStart: String.Index?
            var scanned = 0
            while cursor < end, scanned <= maxTokenBytes {
                let byte = utf8[cursor]
                let next = utf8.index(after: cursor)
                if byte == close, next < end, utf8[next] == close {
                    closeStart = cursor
                    break
                }
                // A nested "{{" means this opening pair is not a token start.
                if byte == open, next < end, utf8[next] == open { break }
                cursor = next
                scanned += 1
            }
            if let closeStart,
               let token = makeToken(body, start: index, contentStart: contentStart, closeStart: closeStart) {
                tokens.append(token)
                index = utf8.index(closeStart, offsetBy: 2)
            } else {
                index = second // retry one brace later so "{{{x}}}" finds the inner token
            }
        }
        return tokens
    }

    private static func makeToken(_ body: String, start: String.Index, contentStart: String.Index,
                                  closeStart: String.Index) -> Token? {
        let content = body[contentStart..<closeStart]
        let separatorIndex = content.firstIndex(where: { $0 == ":" || $0 == "|" })
        let namePart = separatorIndex.map { content[..<$0] } ?? content[...]
        let name = namePart.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidVariableName(name) else { return nil }

        var defaultValue: String?
        var options: [String] = []
        if let separatorIndex {
            let rest = content[content.index(after: separatorIndex)...]
            if content[separatorIndex] == ":" {
                let value = rest.trimmingCharacters(in: .whitespacesAndNewlines)
                defaultValue = value.isEmpty ? nil : value
            } else {
                options = rest.split(separator: "|", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            }
        }
        let range = start..<body.utf8.index(closeStart, offsetBy: 2)
        return Token(range: range, name: name, key: normalizedKey(name), defaultValue: defaultValue,
                     options: options)
    }

    private static func mergedVariables(from tokens: [Token]) -> [PromptVariable] {
        var order: [String] = []
        var firstToken: [String: Token] = [:]
        var defaults: [String: String] = [:]
        var options: [String: [String]] = [:]
        for token in tokens {
            if firstToken[token.key] == nil {
                firstToken[token.key] = token
                order.append(token.key)
            }
            if defaults[token.key] == nil, let value = token.defaultValue { defaults[token.key] = value }
            if options[token.key] == nil, !token.options.isEmpty { options[token.key] = token.options }
        }
        return order.compactMap { key in
            guard let token = firstToken[key] else { return nil }
            let builtin = BuiltinVariable(variableName: key)
            let defaultValue = defaults[key]
            let choices = options[key] ?? []
            let multiline = builtin == .clipboard
                || isMultilineKey(key)
                || (defaultValue?.contains(where: \.isNewline) ?? false)
                || choices.contains(where: { $0.contains(where: \.isNewline) })
            return PromptVariable(
                key: key, name: token.name, displayName: displayName(for: token.name),
                defaultValue: defaultValue, options: choices, builtin: builtin, isMultiline: multiline)
        }
    }

    private static func isMultilineKey(_ key: String) -> Bool {
        let hits = multilineKeywords.filter { key.contains($0) }
        guard !hits.isEmpty else { return false }
        if hits == ["code"], singleLineCodeQualifiers.contains(where: { key.contains($0) }) { return false }
        return true
    }

    private static func resolve(_ token: Token, merged: PromptVariable?, values: [String: String],
                                context: TemplateContext, liveValues: inout [BuiltinVariable: String]) -> String {
        let fallback = token.defaultValue ?? token.options.first ?? merged?.fallbackValue
        if let value = values[token.key] {
            // A field cleared to nothing (or only spaces) falls back to the token's default / first
            // option — the value its placeholder showed — instead of rendering a blank.
            if let fallback, value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return fallback }
            return value
        }
        if let builtin = merged?.builtin ?? BuiltinVariable(variableName: token.key) {
            if let value = values[builtin.rawValue] { return value }
            let live: String
            if let cached = liveValues[builtin] {
                live = cached
            } else {
                live = builtin.value(in: context)
                liveValues[builtin] = live
            }
            return live.isEmpty ? (fallback ?? live) : live
        }
        return fallback ?? ""
    }
}
