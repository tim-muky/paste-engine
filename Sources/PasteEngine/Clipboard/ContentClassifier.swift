import Foundation

/// Classifies copied text into a `ClipCategory` and parses CSS-style colors.
///
/// Order: color → link → email → number → phone → path (single-line checks), then JSON → code,
/// then rich text (when RTF accompanied the text) or plain. Precision over recall: when in doubt the
/// answer is plain / rich text.
enum ContentClassifier {
    /// Longest text that the single-token checks (color, link, email, number, phone, path) consider.
    private static let maxTokenLength = 4_096
    /// Only this many leading characters are scored by the code heuristic (keeps 2 MB clips cheap).
    private static let codeAnalysisPrefix = 20_000

    /// - Parameter hasRTF: the clip keeps original formatting — RTF *or* HTML (pass
    ///   `rtf != nil || html != nil`); plain prose then becomes `.richText`.
    static func classify(_ text: String, hasRTF: Bool) -> ClipCategory {
        let fallback: ClipCategory = hasRTF ? .richText : .plain
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }

        let isSingleLine = !trimmed.contains(where: \.isNewline)
        if isSingleLine, trimmed.utf16.count <= maxTokenLength {
            if color(from: trimmed) != nil { return .color }
            if isLink(trimmed) { return .link }
            if isEmail(trimmed) { return .email }
            if isIPv4Address(trimmed) { return fallback }
            if isNumber(trimmed) { return .number }
            if isPhone(trimmed) { return .phone }
            if isPath(trimmed) { return .path }
        }
        if isJSON(trimmed) { return .json }
        if isCode(trimmed) { return .code }
        return fallback
    }

    // MARK: - Color

    /// Parses `#RGB`, `#RGBA`, `#RRGGBB`, `#RRGGBBAA`, `rgb()/rgba()` (comma and space syntax, numbers
    /// or percentages, `/ alpha`) and `hsl()/hsla()` (deg/rad/grad/turn hues). Components are 0…1.
    /// A single trailing semicolon is tolerated.
    static func color(from text: String) -> RGBAColor? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasSuffix(";") { s.removeLast(); s = s.trimmingCharacters(in: .whitespaces) }
        guard !s.isEmpty, s.count <= 80 else { return nil }
        if s.hasPrefix("#") { return hexColor(s.dropFirst()) }
        let lower = s.lowercased()
        if lower.hasPrefix("rgb") { return rgbColor(lower) }
        if lower.hasPrefix("hsl") { return hslColor(lower) }
        return nil
    }

    private static func hexColor(_ hex: Substring) -> RGBAColor? {
        guard [3, 4, 6, 8].contains(hex.count), hex.allSatisfy(\.isHexDigit),
              let value = UInt64(hex, radix: 16) else { return nil }
        func nibble(_ shift: UInt64) -> Double { Double((value >> shift) & 0xF) * 17 / 255 }
        func byte(_ shift: UInt64) -> Double { Double((value >> shift) & 0xFF) / 255 }
        switch hex.count {
        case 3: return RGBAColor(red: nibble(8), green: nibble(4), blue: nibble(0), alpha: 1)
        case 4: return RGBAColor(red: nibble(12), green: nibble(8), blue: nibble(4), alpha: nibble(0))
        case 6: return RGBAColor(red: byte(16), green: byte(8), blue: byte(0), alpha: 1)
        default: return RGBAColor(red: byte(24), green: byte(16), blue: byte(8), alpha: byte(0))
        }
    }

    /// Splits `name( a, b, c[, d] )` or `name( a b c [/ d] )` into exactly 3 color components plus an
    /// optional alpha. Returns nil for anything else (nested functions, wrong arity, mixed syntax).
    private static func colorArguments(_ s: String, names: Set<String>) -> (components: [String], alpha: String?)? {
        guard s.hasSuffix(")"), let open = s.firstIndex(of: "(") else { return nil }
        let name = s[..<open].trimmingCharacters(in: .whitespaces)
        guard names.contains(name) else { return nil }
        let inner = s[s.index(after: open)..<s.index(before: s.endIndex)]
        guard !inner.contains("("), !inner.contains(")") else { return nil }

        let slashParts = inner.split(separator: "/", omittingEmptySubsequences: false)
        guard slashParts.count <= 2 else { return nil }
        let trimmedPart = { (part: Substring) in part.trimmingCharacters(in: .whitespaces) }

        if slashParts[0].contains(",") {
            // Legacy comma syntax: 3 or 4 comma-separated values, no slash.
            guard slashParts.count == 1 else { return nil }
            let values = slashParts[0].split(separator: ",", omittingEmptySubsequences: false).map(trimmedPart)
            guard values.count == 3 || values.count == 4,
                  values.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isWhitespace) }) else { return nil }
            return (Array(values.prefix(3)), values.count == 4 ? values[3] : nil)
        }
        // Modern space syntax: exactly 3 values, alpha only after "/".
        let values = slashParts[0].split(whereSeparator: \.isWhitespace).map(String.init)
        guard values.count == 3 else { return nil }
        var alpha: String?
        if slashParts.count == 2 {
            let a = trimmedPart(slashParts[1])
            guard !a.isEmpty, !a.contains(where: \.isWhitespace) else { return nil }
            alpha = a
        }
        return (values, alpha)
    }

    /// "50%" → 0.5 (percent), "0.5" → 0.5 (scale 1), "128" with scale 255 → 0.502.
    private static func colorNumber(_ token: String, scale: Double) -> Double? {
        if token.hasSuffix("%") {
            guard let v = Double(token.dropLast()), v.isFinite else { return nil }
            return min(max(v / 100, 0), 1)
        }
        guard let v = Double(token), v.isFinite else { return nil }
        return min(max(v / scale, 0), 1)
    }

    private static func rgbColor(_ s: String) -> RGBAColor? {
        guard let args = colorArguments(s, names: ["rgb", "rgba"]) else { return nil }
        guard let r = colorNumber(args.components[0], scale: 255),
              let g = colorNumber(args.components[1], scale: 255),
              let b = colorNumber(args.components[2], scale: 255) else { return nil }
        var alpha = 1.0
        if let token = args.alpha {
            guard let a = colorNumber(token, scale: 1) else { return nil }
            alpha = a
        }
        return RGBAColor(red: r, green: g, blue: b, alpha: alpha)
    }

    private static func hslColor(_ s: String) -> RGBAColor? {
        guard let args = colorArguments(s, names: ["hsl", "hsla"]),
              let hue = hueDegrees(args.components[0]) else { return nil }
        // Saturation / lightness: percentages (the % is optional in the modern syntax).
        func percent(_ token: String) -> Double? {
            let raw = token.hasSuffix("%") ? String(token.dropLast()) : token
            guard let v = Double(raw), v.isFinite else { return nil }
            return min(max(v / 100, 0), 1)
        }
        guard let sat = percent(args.components[1]), let light = percent(args.components[2]) else { return nil }
        var alpha = 1.0
        if let token = args.alpha {
            guard let a = colorNumber(token, scale: 1) else { return nil }
            alpha = a
        }
        // CSS Color 4 hsl → rgb.
        let h = hue.truncatingRemainder(dividingBy: 360) + (hue < 0 ? 360 : 0)
        let a = sat * min(light, 1 - light)
        func f(_ n: Double) -> Double {
            let k = (n + h / 30).truncatingRemainder(dividingBy: 12)
            return light - a * max(-1, min(k - 3, 9 - k, 1))
        }
        return RGBAColor(red: f(0), green: f(8), blue: f(4), alpha: alpha)
    }

    private static func hueDegrees(_ token: String) -> Double? {
        let units: [(String, Double)] = [("deg", 1), ("grad", 0.9), ("rad", 180 / .pi), ("turn", 360)]
        for (suffix, factor) in units where token.hasSuffix(suffix) {
            guard let v = Double(token.dropLast(suffix.count)), v.isFinite else { return nil }
            return v * factor
        }
        guard let v = Double(token), v.isFinite else { return nil }
        return v
    }

    // MARK: - Link / email / phone / number / path

    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let phoneDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue)

    private static func fullRange(_ s: String) -> NSRange { NSRange(location: 0, length: (s as NSString).length) }

    private static func isLink(_ s: String) -> Bool {
        guard !s.contains(where: \.isWhitespace) else { return false }
        let lower = s.lowercased()
        let hasWebScheme = lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("ftp://")
        guard hasWebScheme || lower.hasPrefix("www.") else { return false }
        let range = fullRange(s)
        guard let detector = linkDetector,
              let match = detector.firstMatch(in: s, options: [], range: range),
              match.range == range, let url = match.url,
              let scheme = url.scheme?.lowercased() else { return false }
        return ["http", "https", "ftp"].contains(scheme) && url.host?.isEmpty == false
    }

    private static let emailRegex = ClipboardRegex(
        #"^[\p{L}\p{N}._%+\-]+@[\p{L}\p{N}](?:[\p{L}\p{N}\-]*[\p{L}\p{N}])?(?:\.[\p{L}\p{N}](?:[\p{L}\p{N}\-]*[\p{L}\p{N}])?)*\.\p{L}{2,}$"#
    )

    private static func isEmail(_ s: String) -> Bool {
        var candidate = Substring(s)
        if s.lowercased().hasPrefix("mailto:") {
            candidate = candidate.dropFirst("mailto:".count)
            if let query = candidate.firstIndex(of: "?") { candidate = candidate[..<query] }
            if let decoded = candidate.removingPercentEncoding { candidate = Substring(decoded) }
        }
        let address = String(candidate)
        guard address.count <= 320, !address.contains(".."), !address.hasPrefix(".") else { return false }
        if let at = address.firstIndex(of: "@"), address[..<at].hasSuffix(".") { return false }
        return emailRegex.matchesWhole(address)
    }

    private static let ipv4Regex = ClipboardRegex(#"^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$"#)

    private static func isIPv4Address(_ s: String) -> Bool {
        guard ipv4Regex.matchesWhole(s) else { return false }
        return s.split(separator: ".").allSatisfy { (Int($0) ?? 256) <= 255 }
    }

    private static let currency = #"(?:[$€£¥₹₽₩₺₪฿₫₴₦₱¢]|US\$|EUR|USD|GBP|CHF|JPY|CNY|CAD|AUD|NZD|SEK|NOK|DKK|PLN|CZK|HUF|INR|BRL|MXN|kr|Fr\.)"#
    private static let numberRegex = ClipboardRegex(
        "^(?:[+\\-−]\\s?)?(?:\(currency)\\s?)?(?:[+\\-−]\\s?)?"
            + "(?:"
            + "\\d{1,3}(?:,\\d{3})+(?:\\.\\d+)?"                          // 1,234,567.89 (EN)
            + "|\\d{1,3}(?:\\.\\d{3})+(?:,\\d+)?"                         // 1.234.567,89 (DE)
            + "|\\d{1,3}(?:'\\d{3})+(?:[.,]\\d+)?"                        // 1'234.50 (CH)
            + "|\\d{1,3}(?:[\\u00A0\\u202F\\u2009]\\d{3})+(?:[.,]\\d+)?"  // 1 234,5 (NBSP / thin space)
            + "|\\d+(?:[.,]\\d+)?(?:[eE][+\\-]?\\d+)?"                    // 1234 · 3.14 · 3,14 · 6.02e23
            + "|[.,]\\d+"                                                 // .5
            + ")"
            + "(?:[.,]-{1,2})?"                                           // 12,- (DE price)
            + "\\s?(?:%|‰|\(currency))?$",
        caseInsensitive: true
    )

    private static func isNumber(_ s: String) -> Bool {
        guard s.count <= 64 else { return false }
        // Long digit strings with a leading zero are phone numbers / IDs, not quantities.
        if s.count >= 7, s.first == "0", s.allSatisfy({ ("0"..."9").contains($0) }) { return false }
        return numberRegex.matchesWhole(s)
    }

    private static let phoneCharacters = CharacterSet(charactersIn: "0123456789+-().,/ \u{00A0}\u{2010}\u{2011}\u{2013}")
    private static let dateLikeRegex = ClipboardRegex(
        #"^(?:\d{4}[-/.]\d{1,2}[-/.]\d{1,2}|\d{1,2}[-/.]\d{1,2}[-/.]\d{2,4}|\d{1,2}:\d{2}(?::\d{2})?)$"#
    )

    private static func isPhone(_ raw: String) -> Bool {
        var s = raw
        if s.lowercased().hasPrefix("tel:") { s = String(s.dropFirst(4)) }
        guard (7...40).contains(s.count) else { return false }
        let digits = s.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }.count
        guard (7...15).contains(digits) else { return false }
        guard s.unicodeScalars.allSatisfy({ phoneCharacters.contains($0) }) else { return false }
        guard !dateLikeRegex.matchesWhole(s) else { return false }
        let range = fullRange(s)
        guard let detector = phoneDetector,
              let match = detector.firstMatch(in: s, options: [], range: range) else { return false }
        return match.range == range
    }

    private static let windowsPathRegex = ClipboardRegex(#"^[A-Za-z]:\\(?:[^\\/:*?"<>|\r\n]+\\?)*$"#)

    private static func isPath(_ s: String) -> Bool {
        guard s.count <= 1_024, !s.contains("\t") else { return false }
        if s.lowercased().hasPrefix("file://") {
            guard !s.contains(" "), let url = URL(string: s) else { return false }
            return url.isFileURL && !url.path.isEmpty
        }
        let isUnix = s == "~" || s.hasPrefix("~/")
            || (s.hasPrefix("/") && !s.hasPrefix("//") && !s.hasPrefix("/*") && !s.hasPrefix("/ "))
        let isWindows = !isUnix && windowsPathRegex.matchesWhole(s)
        guard isUnix || isWindows else { return false }

        let separators = s.filter { $0 == "/" || $0 == "\\" }.count
        let spaces = s.filter { $0 == " " }.count
        if spaces > 0 {
            // "/Users/me/Application Support" is a path; "/imagine a cat in space" is not.
            guard separators >= 2, spaces <= separators else { return false }
            // Prose-like endings ("/usr/bin is great.") are not paths.
            if let last = s.last, ".!?,;:".contains(last) { return false }
        }
        return true
    }

    // MARK: - JSON

    private static func isJSON(_ s: String) -> Bool {
        guard let first = s.first, let last = s.last,
              (first == "{" && last == "}") || (first == "[" && last == "]") else { return false }
        guard let data = s.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: []) else { return false }
        return object is [Any] || object is [String: Any]
    }

    // MARK: - Code

    /// Heuristic: several independent code signals must agree (score ≥ 4 from ≥ 2 signal kinds).
    static func isCode(_ text: String) -> Bool {
        let analysis = codeAnalysis(text)
        return analysis.score >= 4 && analysis.signals >= 2
    }

    /// Exposed for tests / tuning: total score and number of distinct signal kinds.
    static func codeAnalysis(_ text: String) -> (score: Int, signals: Int) {
        let sample = text.count > codeAnalysisPrefix ? String(text.prefix(codeAnalysisPrefix)) : text
        var score = 0
        var signals = 0
        func add(_ points: Int) {
            guard points > 0 else { return }
            score += points
            signals += 1
        }

        let lines = sample.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline).map(String.init)
        let contentLines = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !contentLines.isEmpty else { return (0, 0) }
        let trimmedLines = contentLines.map { $0.trimmingCharacters(in: .whitespaces) }

        // 1. Line endings typical for code: ; { } ) ] , ( and `{}`/`};`/`):`
        let codeEndings = trimmedLines.filter { line in
            guard let last = line.last else { return false }
            if "{};".contains(last) { return true }
            if line.hasSuffix("):") || line.hasSuffix("->") || line.hasSuffix("=>") { return true }
            return false
        }.count
        if contentLines.count >= 2 {
            let ratio = Double(codeEndings) / Double(contentLines.count)
            add(ratio >= 0.5 ? 2 : (ratio >= 0.25 ? 1 : 0))
        } else if codeEndings == 1, let last = trimmedLines[0].last, last == "{" || last == ";" {
            add(1)
        }

        // 2. Curly braces pair.
        if sample.contains("{") && sample.contains("}") { add(1) }

        // 3. Indentation structure.
        if contentLines.count >= 2 {
            let indented = contentLines.filter { $0.hasPrefix("  ") || $0.hasPrefix("\t") }.count
            if indented >= 1, Double(indented) / Double(contentLines.count) >= 0.2 { add(1) }
        }

        // 4. Operators.
        let operators = ["=>", "->", "::", "==", "!=", "&&", "||", "+=", "-=", "*=", "/=", ":=", "<=", ">=",
                         "?.", "??", "</", "/>", "${", "#{", "<<", ">>", "++"]
        let operatorHits = operators.filter { sample.contains($0) }.count
        add(operatorHits >= 3 ? 2 : min(operatorHits, 1))   // prose borrows "=>"/"&&"; many kinds is code

        // 5. Function-call syntax: identifier( … ) — "file(s)" excluded.
        let calls = callRegex.matchCount(in: sample)
        let memberCalls = memberCallRegex.matchCount(in: sample)
        if calls > 0 { add(calls >= 3 || memberCalls > 0 ? 2 : 1) }

        // 6. Declarations / statements by language (strong, anchored at line starts).
        let declarationPoints = declarationPatterns.reduce(0) { $0 + ($1.regex.matches(sample) ? $1.points : 0) }
        add(min(declarationPoints, 5))

        // 7. Language idioms (console.log, println!, @State, self., …).
        let idiomHits = idiomRegexes.filter { $0.matches(sample) }.count
        add(idiomHits >= 2 ? 3 : (idiomHits == 1 ? 2 : 0))

        // 8. SQL.
        if sqlUpperRegex.matches(sample) || sqlLowerRegex.matches(sample) { add(3) }

        // 9. Shell commands, flags, pipes / variables, shebang.
        if shebangRegex.matches(sample) { add(3) }
        if shellSpecificCommandRegex.matches(sample) {
            add(3)
        } else if shellCommonCommandRegex.matches(sample) {
            add(2)
        }
        if shellFlagRegex.matches(sample) { add(1) }
        if shellPlumbingRegex.matches(sample) { add(1) }

        // 10. Markup.
        if htmlPairRegex.matches(sample) || htmlDoctypeRegex.matches(sample) {
            add(3)
        } else if htmlAttributeTagRegex.matches(sample) {
            add(2)
        }

        // 11. CSS.
        if (cssDeclarationRegex.matches(sample) && sample.contains("{")) || cssAtRuleRegex.matches(sample) { add(2) }

        // 12. Comments and fences.
        if commentRegex.matches(sample) { add(1) }
        if fenceRegex.matches(sample) { add(2) }

        // 13. Symbol density.
        let nonSpace = sample.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
        if !nonSpace.isEmpty {
            let symbols = nonSpace.filter { codeSymbols.contains($0) }.count
            let density = Double(symbols) / Double(nonSpace.count)
            add(density >= 0.12 ? 2 : (density >= 0.06 ? 1 : 0))
        }

        // Prose penalty: many function words, sentence punctuation (EN + DE).
        score -= prosePenalty(sample, trimmedLines: trimmedLines)
        return (score, signals)
    }

    private static let codeSymbols = CharacterSet(charactersIn: "{}[]();=<>|&$*\\")

    private static let stopWords: Set<String> = [
        "the", "a", "an", "and", "or", "of", "to", "in", "on", "at", "is", "are", "was", "were", "be", "been",
        "it", "that", "this", "for", "with", "you", "i", "we", "they", "he", "she", "my", "your", "our", "not",
        "but", "so", "if", "as", "have", "has", "will", "can", "please", "thanks", "me", "us", "from", "about",
        "der", "die", "das", "und", "oder", "ist", "sind", "ein", "eine", "einen", "nicht", "mit", "für", "ich",
        "du", "wir", "sie", "es", "zu", "von", "auf", "den", "dem", "des", "im", "bitte", "danke", "aber",
        "auch", "noch", "wie", "dass", "hast", "habe", "wird",
    ]

    private static func prosePenalty(_ sample: String, trimmedLines: [String]) -> Int {
        let words = sample.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        guard words.count >= 6 else { return 0 }
        let stopCount = words.filter { word in
            let w = word.lowercased().trimmingCharacters(in: .punctuationCharacters)
            return stopWords.contains(w)
        }.count
        let ratio = Double(stopCount) / Double(words.count)
        var penalty = ratio >= 0.35 ? 3 : (ratio >= 0.2 ? 2 : 0)
        let sentenceLines = trimmedLines.filter { line in
            guard let last = line.last, ".!?".contains(last) else { return false }
            return line.split(separator: " ").count >= 4
        }.count
        if Double(sentenceLines) / Double(trimmedLines.count) >= 0.5 { penalty += 1 }
        return penalty
    }

    private static let callRegex = ClipboardRegex(#"\b[A-Za-z_][A-Za-z0-9_]*\((?!s\))[^()\n]{0,200}\)"#)
    private static let memberCallRegex = ClipboardRegex(#"\b[A-Za-z_]\w*\.[A-Za-z_]\w*\("#)

    private static let declarationPatterns: [(regex: ClipboardRegex, points: Int)] = [
        (ClipboardRegex(#"^[ \t]*(?:export\s+)?(?:pub\s+)?(?:async\s+)?(?:func|function|def|fn)\s+[A-Za-z_$][\w$]*\s*[<(]"#, multiline: true), 3),
        (ClipboardRegex(#"^[ \t]*(?:let|var|const)\s+(?:mut\s+)?[A-Za-z_$][\w$]*\s*(?::\s*[^=\n]+)?=[^=]"#, multiline: true), 2),
        (ClipboardRegex(#"^[ \t]*(?:import\s+[\w.]+;?[ \t]*$|import\s+.+\s+from\s+['"]|from\s+[\w.]+\s+import\s+[\w*]|#include\s*[<"]|using\s+(?:namespace\s+)?[\w.]+;|package\s+[\w.]+;?[ \t]*$)"#, multiline: true), 3),
        (ClipboardRegex(#"^[ \t]*(?:public|private|protected|internal|fileprivate|open|static|final|override|abstract)\s+(?:(?:static|final|override|async|readonly)\s+)*(?:func|var|let|class|struct|enum|void|int|string|bool|def|fn|function|interface|protocol|extension|init|const|[A-Z]\w*)\b"#, multiline: true), 3),
        (ClipboardRegex(#"^[ \t]*(?:class|struct|enum|interface|protocol|extension|impl|trait|type|union|namespace|module)\s+[A-Za-z_]\w*(?:<[^>\n]*>)?\s*(?:\([^)\n]*\))?\s*(?::\s*[\w.<>, ]+)?\s*(?:\{|:[ \t]*$|extends\b|implements\b|where\b|=)"#, multiline: true), 2),
        (ClipboardRegex(#"^[ \t]*(?:if|else\s+if|elif|for|while|switch|guard|catch|except|with)\b[^\n]*(?:\{|:)[ \t]*$"#, multiline: true), 1),
        (ClipboardRegex(#"^[ \t]*(?:return\b[^\n]*;|break;|continue;|\}\s*else\s*\{|end|fi|done|esac)[ \t]*$"#, multiline: true), 1),
    ]

    private static let idiomRegexes: [ClipboardRegex] = [
        ClipboardRegex(#"\bconsole\.(?:log|error|warn|info|debug)\("#),
        ClipboardRegex(#"\bSystem\.out\.print"#),
        ClipboardRegex(#"\bprintln!?\(|\bprint\(|\bprintf\("#),
        ClipboardRegex(#"\bfmt\.\w+\(|\bstd::|\bString::|\bVec<"#),
        ClipboardRegex(#"\bself\.\w+|\bthis\.\w+"#),
        ClipboardRegex(#"@(?:State|Binding|Published|MainActor|Observable|ObservationIgnored|objc|escaping|available|main|Override|Test|property|staticmethod|classmethod|dataclass|Environment)\b"#),
        ClipboardRegex(#"#\[(?:derive|test|cfg)|\blet\s+mut\b|\bimpl\s+\w"#),
        ClipboardRegex(#"\b(?:if|guard)\s+let\s+\w+\s*="#),
        ClipboardRegex(#"\b__init__\b|\bif\s+__name__\s*=="#),
        ClipboardRegex(#"\bdocument\.\w+|\bwindow\.\w+|\$\(\s*['"]"#),
        ClipboardRegex(#"\bawait\s+[\w.]+\(|\basync\s+(?:def|function|fn)\b|\basync\s*\(|\)\s*async\b"#),
        ClipboardRegex(#"=>\s*\{|\bnew\s+[A-Z]\w*\(|\btypeof\s+\w|\binstanceof\b"#),
        ClipboardRegex(#"<\?php|\$[a-z_]\w*\s*=[^=]"#),
        ClipboardRegex(#"\b(?:true|false|null|nil|None|undefined)\s*[;,)\]}]"#),
    ]

    private static let sqlUpperRegex = ClipboardRegex(
        #"\b(?:SELECT\s+[\w*,.\s()"`]+?\s+FROM\s+[\w."`]+|INSERT\s+INTO\s+[\w."`]+|UPDATE\s+[\w."`]+\s+SET\s|DELETE\s+FROM\s+[\w."`]+|CREATE\s+(?:TABLE|INDEX|VIEW|DATABASE|UNIQUE\s+INDEX)\s|ALTER\s+TABLE\s|DROP\s+(?:TABLE|INDEX|VIEW)\s)"#
    )
    private static let sqlLowerRegex = ClipboardRegex(
        #"(?i)\bselect\s+(?:\*|[\w.]+(?:\s*,\s*[\w.]+)+)\s+from\s+[\w."`]+|\binsert\s+into\s+[\w."`]+\s*\(|\bcreate\s+table\s+(?:if\s+not\s+exists\s+)?[\w."`]+\s*\("#
    )

    private static let shebangRegex = ClipboardRegex(#"^#!\s*/"#)
    private static let shellSpecificCommandRegex = ClipboardRegex(
        #"^[ \t]*(?:\$\s+)?(?:sudo|git|npm|npx|yarn|pnpm|brew|docker|docker-compose|kubectl|xcrun|xcodebuild|swiftc|cargo|rustup|pip3?|python3|chmod|chown|mkdir|rmdir|rm|cp|mv|ls|cd|grep|rg|sed|awk|tar|unzip|launchctl|codesign|killall|ps|ln|vim|nano|gh|terraform|helm|aws|gcloud|ffmpeg|jq|plutil|ditto|hdiutil|diskutil|curl|wget|ssh|scp|rsync|defaults|systemctl|apt|apt-get|yum|dnf|pacman|chsh|xattr|mdfind|pbcopy|pbpaste)\s+\S"#,
        multiline: true
    )
    private static let shellCommonCommandRegex = ClipboardRegex(
        #"^[ \t]*(?:\$\s+)?(?:make|find|open|kill|touch|head|tail|source|export|history|man|alias|security|code|go|cat|echo|which|node|swift|python|deno|bun|zip|less|more|sort|uniq|wc|env|unset|xargs|tee|diff|du|df|top|ping)\s+\S"#,
        multiline: true
    )
    private static let shellFlagRegex = ClipboardRegex(#"(?:^|[ \t])--?[A-Za-z][\w-]*(?:=\S+)?(?=\s|$)"#, multiline: true)
    private static let shellPlumbingRegex = ClipboardRegex(
        #"[ \t]\|[ \t]*\w|[ \t]&&[ \t]|[ \t]\|\|[ \t]|[ \t]>{1,2}[ \t]*[\w/~.$]|2>&1|\$\([^)\n]+\)|\$\{\w+\}|\$[A-Z_][A-Z0-9_]+\b"#
    )

    private static let htmlPairRegex = ClipboardRegex(#"<([A-Za-z][\w:-]*)\b[^<>]*>[\s\S]*?</\1\s*>"#)
    private static let htmlDoctypeRegex = ClipboardRegex(#"(?i)<!DOCTYPE\s|<\?xml\s"#)
    private static let htmlAttributeTagRegex = ClipboardRegex(#"<[A-Za-z][\w:-]*(?:\s+[\w:@.-]+\s*=\s*(?:"[^"]*"|'[^']*'))+\s*/?>"#)

    private static let cssDeclarationRegex = ClipboardRegex(#"^[ \t]*-?[a-z][a-z-]*\s*:\s*[^;{}\n]+;[ \t]*$"#, multiline: true)
    private static let cssAtRuleRegex = ClipboardRegex(#"(?m)^[ \t]*@(?:media|import|keyframes|font-face|supports|tailwind|apply|layer|container)\b"#)

    private static let commentRegex = ClipboardRegex(#"^[ \t]*(?://|/\*|\*/|<!--)"#, multiline: true)
    private static let fenceRegex = ClipboardRegex(#"^[ \t]*```"#, multiline: true)

    /// Every regex used by the classifier (self tests check that each one compiled).
    static var allPatternsCompiled: Bool {
        var all: [ClipboardRegex] = [emailRegex, ipv4Regex, numberRegex, dateLikeRegex, windowsPathRegex, callRegex,
                                     memberCallRegex, sqlUpperRegex, sqlLowerRegex, shebangRegex,
                                     shellSpecificCommandRegex, shellCommonCommandRegex, shellFlagRegex,
                                     shellPlumbingRegex, htmlPairRegex, htmlDoctypeRegex, htmlAttributeTagRegex,
                                     cssDeclarationRegex, cssAtRuleRegex, commentRegex, fenceRegex]
        all += declarationPatterns.map(\.regex)
        all += idiomRegexes
        return all.allSatisfy(\.isValid) && linkDetector != nil && phoneDetector != nil
    }
}

/// Thin, failure-tolerant wrapper around NSRegularExpression (an invalid pattern never matches
/// instead of crashing). NSRegularExpression is immutable and thread-safe.
fileprivate struct ClipboardRegex: Sendable {
    private let regex: NSRegularExpression?

    init(_ pattern: String, multiline: Bool = false, caseInsensitive: Bool = false) {
        var options: NSRegularExpression.Options = []
        if multiline { options.insert(.anchorsMatchLines) }
        if caseInsensitive { options.insert(.caseInsensitive) }
        regex = try? NSRegularExpression(pattern: pattern, options: options)
    }

    var isValid: Bool { regex != nil }

    func matches(_ s: String) -> Bool {
        guard let regex else { return false }
        return regex.firstMatch(in: s, options: [], range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }

    func matchesWhole(_ s: String) -> Bool {
        guard let regex else { return false }
        let range = NSRange(location: 0, length: (s as NSString).length)
        guard let match = regex.firstMatch(in: s, options: [.anchored], range: range) else { return false }
        return match.range == range
    }

    func matchCount(in s: String) -> Int {
        guard let regex else { return 0 }
        return regex.numberOfMatches(in: s, options: [], range: NSRange(location: 0, length: (s as NSString).length))
    }
}
