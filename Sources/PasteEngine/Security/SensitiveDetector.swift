import Foundation
import os

/// Recognises secrets in copied text. Precision over recall: a false positive hides and expires a
/// harmless clip, so every rule is anchored on strong structure (known prefixes, checksums, decoded
/// headers, an explicit "password:" style label) and the unlabelled password heuristic only fires
/// for printable-ASCII tokens with letters, digits AND a typical password symbol.
///
/// Size tiers (a copied `.env`, config file, JSON export or source file is often far above 10 KB):
/// * PEM private-key blocks are found at **any** size by a linear-time byte scanner.
/// * Structured rules — other private keys, JWTs, known token prefixes, credentials inside URLs and
///   labelled secrets — run on the whole text up to `maximumStructuredScanBytes`.
/// * The whole-text and heuristic rules (one-time code, card number, IBAN, embedded card / IBAN,
///   password-like token) only run up to `maximumScanBytes`: in long texts they carry the most
///   false-positive risk.
/// * Above `maximumStructuredScanBytes`, the token and JWT rules still run, but only on short
///   windows that start at a fixed token prefix (`sk-ant-`, `AKIA`, `ghp_`, `eyJ` …) found by a
///   single linear byte pass; at most `maximumLargeTextWindowBytes` of windows are examined.
///
/// `scan` can take up to ~100 ms on a 256 KB text: call `detect` from the main actor, which moves
/// anything above `maximumScanBytes` to a background task.
enum SensitiveDetector {
    /// Largest text the whole-text and heuristic rules (OTP, card, IBAN, password-like) look at.
    static let maximumScanBytes = 10 * 1024
    /// Largest text the structured rules (keys, tokens, JWTs, credential URLs, labelled secrets)
    /// scan in full.
    static let maximumStructuredScanBytes = 256 * 1024
    /// Above `maximumStructuredScanBytes`: upper bound on the bytes of token windows examined.
    static let maximumLargeTextWindowBytes = 256 * 1024

    static func scan(_ text: String) -> SensitiveKind? {
        if SensitiveDetectorRules.containsPEMPrivateKey(text) { return .privateKey }
        let byteCount = text.utf8.count
        guard byteCount <= maximumStructuredScanBytes else {
            return SensitiveDetectorRules.prefixedSecretKind(inLargeText: text)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let isShort = byteCount <= maximumScanBytes

        if isShort {
            if SensitiveDetectorRules.isOneTimeCode(trimmed) { return .oneTimeCode }
            if SensitiveDetectorRules.isPaymentCard(trimmed) { return .creditCard }
            if SensitiveDetectorRules.isIBAN(trimmed) { return .iban }
        }
        if SensitiveDetectorRules.containsOtherPrivateKey(trimmed) { return .privateKey }
        if SensitiveDetectorRules.containsJWT(trimmed) { return .jwt }
        if let kind = SensitiveDetectorRules.tokenKind(in: trimmed) { return kind }
        if SensitiveDetectorRules.containsCredentialURL(trimmed) { return .password }
        if let kind = SensitiveDetectorRules.labelledSecretKind(in: trimmed) { return kind }
        if isShort {
            if SensitiveDetectorRules.containsIBAN(trimmed) { return .iban }
            if SensitiveDetectorRules.containsPaymentCard(trimmed) { return .creditCard }
            if SensitiveDetectorRules.looksLikePassword(trimmed) { return .password }
        }
        return nil
    }

    /// Detection for a captured copy; safe to call from the main actor (texts above
    /// `maximumScanBytes` are scanned on a background task).
    ///
    /// - Parameter markedConcealed: the source app marked the copy as concealed
    ///   (`org.nspasteboard.ConcealedType`, set by password managers). Such a copy is a secret by
    ///   definition — `.password`, unless a rule recognises a more specific kind — even when its
    ///   text looks harmless ("correct horse battery staple").
    static func detect(_ text: String, markedConcealed: Bool = false) async -> SensitiveKind? {
        let kind: SensitiveKind?
        if text.utf8.count > maximumScanBytes {
            kind = await Task.detached(priority: .userInitiated) { scan(text) }.value
        } else {
            kind = scan(text)
        }
        return kind ?? (markedConcealed ? .password : nil)
    }
}

// MARK: - Rules

enum SensitiveDetectorRules {
    // MARK: Regex helpers

    /// Patterns that failed to compile (a programming error; surfaced by the self tests).
    static let compileFailures = OSAllocatedUnfairLock<[String]>(initialState: [])
    /// Matches nothing; stands in for a pattern that failed to compile.
    private static let neverMatching: NSRegularExpression = {
        // A constant, valid pattern: this cannot fail.
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: "(?!)")
    }()

    private static func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern, options: options)
        } catch {
            compileFailures.withLock { $0.append(pattern) }
            return neverMatching
        }
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func fullMatch(_ regex: NSRegularExpression, _ text: String) -> Bool {
        guard let match = regex.firstMatch(in: text, options: [.anchored], range: NSRange(text.startIndex..., in: text)) else {
            return false
        }
        return match.range.length == (text as NSString).length
    }

    // MARK: PEM / private keys

    /// Upper bound on `-----BEGIN ` markers inspected per text (defence in depth; the scan is
    /// linear anyway because every body scan stops at the next `-----`).
    static let maximumPEMMarkers = 10_000
    private static let pemBeginMarker = Array("-----BEGIN ".utf8)
    private static let pemPrivateKeyLabel = Array("PRIVATE KEY".utf8)

    /// `-----BEGIN … PRIVATE KEY-----` (PKCS#1/#8, EC, DSA, OPENSSH, ENCRYPTED, PGP … KEY BLOCK)
    /// followed, before `-----END`, by a base64 token of ≥ 40 characters. Body tokens may be
    /// separated by real line breaks, spaces (keys pasted as one line) or the two-character escapes
    /// `\n` / `\r` (keys inside JSON, e.g. Google service-account files).
    ///
    /// Works on UTF-8 bytes in linear time, so multi-megabyte (and crafted) texts are cheap.
    static func containsPEMPrivateKey(_ text: String) -> Bool {
        var text = text
        return text.withUTF8 { scanPEM($0) }
    }

    private static func scanPEM(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        guard let base = bytes.baseAddress, bytes.count > pemBeginMarker.count else { return false }
        let count = bytes.count
        var offset = 0
        var markers = 0
        while offset < count {
            let found: UnsafeMutableRawPointer? = pemBeginMarker.withUnsafeBytes { needle in
                memmem(base.advanced(by: offset), count - offset, needle.baseAddress, needle.count)
            }
            guard let found else { return false }
            markers += 1
            guard markers <= maximumPEMMarkers else { return false }
            let labelStart = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(found)) + pemBeginMarker.count
            // The label is closed by "-----" within 64 bytes.
            var close = -1
            var index = labelStart
            while index + 5 <= min(count, labelStart + 64 + 5) {
                if isDashRun(bytes, at: index) { close = index; break }
                index += 1
            }
            guard close >= 0 else { offset = labelStart; continue }
            offset = close + 5
            guard containsSequence(bytes, labelStart..<close, pemPrivateKeyLabel) else { continue }
            if pemBodyHasBase64Token(bytes, from: close + 5) { return true }
        }
        return false
    }

    private static func isDashRun(_ bytes: UnsafeBufferPointer<UInt8>, at index: Int) -> Bool {
        guard index + 5 <= bytes.count else { return false }
        for offset in 0..<5 where bytes[index + offset] != 0x2D { return false }
        return true
    }

    private static func containsSequence(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>, _ needle: [UInt8]) -> Bool {
        guard range.count >= needle.count else { return false }
        var start = range.lowerBound
        while start + needle.count <= range.upperBound {
            var matched = true
            for offset in 0..<needle.count where bytes[start + offset] != needle[offset] {
                matched = false
                break
            }
            if matched { return true }
            start += 1
        }
        return false
    }

    /// Scans at most 4 KiB after the header, stopping at the next `-----` (END or another BEGIN).
    private static func pemBodyHasBase64Token(_ bytes: UnsafeBufferPointer<UInt8>, from start: Int) -> Bool {
        let end = min(bytes.count, start + 4_096)
        var run = 0
        var clean = true
        var index = start
        while index < end {
            let byte = bytes[index]
            if byte == 0x2D, isDashRun(bytes, at: index) { break }
            var separatorLength = 0
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
                separatorLength = 1
            } else if byte == 0x5C, index + 1 < bytes.count, bytes[index + 1] == 0x6E || bytes[index + 1] == 0x72 {
                separatorLength = 2 // literal "\n" / "\r"
            }
            if separatorLength > 0 {
                if clean && run >= 40 { return true }
                run = 0
                clean = true
                index += separatorLength
                continue
            }
            if isBase64Byte(byte) { run += 1 } else { clean = false }
            index += 1
        }
        return clean && run >= 40
    }

    private static func isBase64Byte(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte)
            || byte == 0x2B || byte == 0x2F || byte == 0x3D
    }

    private static let otherPrivateKeyRegexes: [NSRegularExpression] = [
        regex(#"AGE-SECRET-KEY-1[0-9A-Z]{58}"#),
        regex(#"PuTTY-User-Key-File-\d+:"#),
    ]

    static func containsOtherPrivateKey(_ text: String) -> Bool {
        otherPrivateKeyRegexes.contains { matches($0, text) }
    }

    // MARK: One-time codes

    private static let oneTimeCodeRegex = regex(#"^(?:\d{6}|\d{3}[ -]\d{3})$"#)

    static func isOneTimeCode(_ trimmed: String) -> Bool {
        trimmed.count <= 7 && fullMatch(oneTimeCodeRegex, trimmed)
    }

    // MARK: Payment cards

    private static let cardFormatRegex = regex(#"^\d(?:[ -]?\d){12,18}$"#)

    static func isPaymentCard(_ trimmed: String) -> Bool {
        guard trimmed.count >= 13, trimmed.count <= 23, fullMatch(cardFormatRegex, trimmed) else { return false }
        let digits = trimmed.compactMap { $0.wholeNumberValue }
        guard (13...19).contains(digits.count) else { return false }
        guard Set(digits).count > 1 else { return false }
        return luhnValid(digits) && hasKnownIssuerPrefix(digits)
    }

    static func luhnValid(_ digits: [Int]) -> Bool {
        var sum = 0
        for (offset, digit) in digits.reversed().enumerated() {
            if offset % 2 == 1 {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += digit
            }
        }
        return sum % 10 == 0
    }

    /// Major networks' IIN ranges with their valid lengths.
    static func hasKnownIssuerPrefix(_ digits: [Int]) -> Bool {
        func prefix(_ n: Int) -> Int { digits.prefix(n).reduce(0) { $0 * 10 + $1 } }
        let length = digits.count
        let p1 = prefix(1), p2 = prefix(2), p3 = prefix(3), p4 = prefix(4), p6 = prefix(6)
        // Visa
        if p1 == 4 { return [13, 16, 19].contains(length) }
        // American Express
        if p2 == 34 || p2 == 37 { return length == 15 }
        // Mastercard (51–55, 2221–2720)
        if (51...55).contains(p2) || (2221...2720).contains(p4) { return length == 16 }
        // Mir
        if (2200...2204).contains(p4) { return (16...19).contains(length) }
        // Discover
        if p4 == 6011 || (644...649).contains(p3) || p2 == 65 || (622126...622925).contains(p6) {
            return (16...19).contains(length)
        }
        // UnionPay
        if p2 == 62 { return (16...19).contains(length) }
        // JCB
        if (3528...3589).contains(p4) { return (16...19).contains(length) }
        // Diners Club
        if (300...305).contains(p3) || p4 == 3095 || p2 == 36 || p2 == 38 || p2 == 39 {
            return (14...19).contains(length)
        }
        // Maestro
        if [5018, 5020, 5038, 5893, 6304, 6759, 6761, 6762, 6763].contains(p4) { return (13...19).contains(length) }
        return false
    }

    // MARK: IBAN

    /// Lengths per country (ISO 13616 registry, common countries).
    static let ibanLengths: [String: Int] = [
        "AD": 24, "AE": 23, "AL": 28, "AT": 20, "AZ": 28, "BA": 20, "BE": 16, "BG": 22, "BH": 22, "BR": 29,
        "CH": 21, "CR": 22, "CY": 28, "CZ": 24, "DE": 22, "DK": 18, "DO": 28, "EE": 20, "EG": 29, "ES": 24,
        "FI": 18, "FO": 18, "FR": 27, "GB": 22, "GE": 22, "GI": 23, "GL": 18, "GR": 27, "GT": 28, "HR": 21,
        "HU": 28, "IE": 22, "IL": 23, "IS": 26, "IT": 27, "JO": 30, "KW": 30, "KZ": 20, "LB": 28, "LI": 21,
        "LT": 20, "LU": 20, "LV": 21, "MC": 27, "MD": 24, "ME": 22, "MK": 19, "MR": 27, "MT": 31, "MU": 30,
        "NL": 18, "NO": 15, "PK": 24, "PL": 28, "PS": 29, "PT": 25, "QA": 29, "RO": 24, "RS": 22, "SA": 24,
        "SE": 24, "SI": 19, "SK": 24, "SM": 27, "TN": 24, "TR": 26, "UA": 29, "VA": 22, "VG": 24, "XK": 20,
    ]

    private static let ibanLabelRegex = regex(#"^IBAN:?\s*"#, [.caseInsensitive])

    static func isIBAN(_ trimmed: String) -> Bool {
        guard trimmed.count <= 50 else { return false }
        var candidate = trimmed
        if let label = ibanLabelRegex.firstMatch(in: candidate, range: NSRange(candidate.startIndex..., in: candidate)),
           let range = Range(label.range, in: candidate) {
            candidate.removeSubrange(range)
        }
        guard candidate.allSatisfy({ ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == " " }) else { return false }
        let compact = candidate.replacingOccurrences(of: " ", with: "").uppercased()
        let chars = Array(compact)
        guard chars.count >= 15, chars.count <= 34,
              chars[0].isLetter, chars[1].isLetter, chars[2].isNumber, chars[3].isNumber,
              let expected = ibanLengths[String(chars[0...1])], expected == chars.count
        else { return false }
        return ibanChecksumValid(chars)
    }

    /// ISO 7064 mod-97 = 1 over the rearranged IBAN (uppercase ASCII letters and digits only).
    static func ibanChecksumValid(_ chars: [Character]) -> Bool {
        guard chars.count >= 5 else { return false }
        let rearranged = chars[4...] + chars[0..<4]
        var remainder = 0
        for char in rearranged {
            if let digit = char.wholeNumberValue, char.isASCII {
                remainder = (remainder * 10 + digit) % 97
            } else if let ascii = char.asciiValue, (65...90).contains(ascii) {
                remainder = (remainder * 100 + Int(ascii) - 55) % 97
            } else {
                return false
            }
        }
        return remainder == 1
    }

    /// Candidate IBANs inside longer text ("IBAN DE89 3704 … , BIC …", "an DE89370400440532013000
    /// überweisen"). Each candidate is cut to its country's exact length, must end on a group
    /// boundary and pass mod-97 — about as precise as the whole-text rule.
    private static let embeddedIBANRegex = regex(#"(?<![A-Za-z0-9])[A-Z]{2}[0-9]{2}(?: ?[A-Z0-9]){11,32}"#)

    static func containsIBAN(_ text: String) -> Bool {
        let ns = text as NSString
        for match in embeddedIBANRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let candidate = Array(ns.substring(with: match.range))
            guard candidate.count >= 4, let expected = ibanLengths[String(candidate[0...1])] else { continue }
            var compact: [Character] = []
            var index = 0
            while index < candidate.count, compact.count < expected {
                if candidate[index] != " " { compact.append(candidate[index]) }
                index += 1
            }
            guard compact.count == expected else { continue }
            if index < candidate.count, candidate[index] != " " { continue }
            if ibanChecksumValid(compact) { return true }
        }
        return false
    }

    // MARK: Payment cards inside text

    /// 4-4-4-4(-1…3) with one consistent separator, Amex 4-6-5, or 13–19 contiguous digits.
    private static let embeddedCardRegex = regex(
        #"(?<![0-9+.,])(?:[0-9]{4}([ -])[0-9]{4}\1[0-9]{4}\1[0-9]{4}(?:\1[0-9]{1,3})?|[0-9]{4}([ -])[0-9]{6}\2[0-9]{5}|[0-9]{13,19})(?![0-9])"#
    )
    /// Card vocabulary or an expiry date ("12/28") next to an unseparated number.
    private static let cardContextRegex = regex(
        #"\b(?:cards?|karte|kreditkarte|visa|master ?card|amex|american express|cvv2?|cvc2?|card ?number|kartennummer|expiry|expires|exp|valid thru|gültig bis|ablaufdatum)\b|\b(?:0[1-9]|1[0-2]) ?/ ?(?:[0-9]{2}|20[0-9]{2})\b"#,
        [.caseInsensitive]
    )

    /// A Luhn-valid number with a known issuer prefix inside longer text. Grouped numbers count on
    /// their own; an unseparated digit run additionally needs card context in the same text (long
    /// IDs and timestamps are often 13–19 digits).
    static func containsPaymentCard(_ text: String) -> Bool {
        let ns = text as NSString
        var hasContext: Bool?
        for match in embeddedCardRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let candidate = ns.substring(with: match.range)
            let digits = candidate.compactMap { $0.isASCII ? $0.wholeNumberValue : nil }
            guard (13...19).contains(digits.count), Set(digits).count > 1, luhnValid(digits), hasKnownIssuerPrefix(digits)
            else { continue }
            if candidate.contains(" ") || candidate.contains("-") { return true }
            if hasContext == nil { hasContext = matches(cardContextRegex, text) }
            if hasContext == true { return true }
        }
        return false
    }

    // MARK: JWT

    private static let jwtRegex = regex(#"(?<![A-Za-z0-9_-])(eyJ[A-Za-z0-9_-]{8,})\.([A-Za-z0-9_-]{8,})\.([A-Za-z0-9_-]*)(?![A-Za-z0-9_-])"#)

    /// Three base64url segments whose header decodes to a JSON object with `"alg"` and whose payload
    /// decodes to a JSON object.
    static func containsJWT(_ text: String) -> Bool {
        let ns = text as NSString
        for match in jwtRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let header = ns.substring(with: match.range(at: 1))
            let payload = ns.substring(with: match.range(at: 2))
            guard let headerJSON = decodeBase64URLJSONObject(header), headerJSON["alg"] is String,
                  decodeBase64URLJSONObject(payload) != nil
            else { continue }
            return true
        }
        return false
    }

    static func decodeBase64URLJSONObject(_ segment: String) -> [String: Any]? {
        var base64 = segment.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 { base64 += String(repeating: "=", count: 4 - remainder) }
        guard let data = Data(base64Encoded: base64),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object
    }

    // MARK: API keys & access tokens

    private struct TokenRule {
        let regex: NSRegularExpression
        let kind: SensitiveKind
        /// Require letters AND digits inside the match (for the generic patterns).
        let requiresLettersAndDigits: Bool
    }

    private static func rule(_ body: String, _ kind: SensitiveKind, mixed: Bool = false, caseInsensitive: Bool = false) -> TokenRule {
        TokenRule(
            regex: regex(#"(?<![A-Za-z0-9])"# + body + #"(?![A-Za-z0-9])"#, caseInsensitive ? [.caseInsensitive] : []),
            kind: kind,
            requiresLettersAndDigits: mixed
        )
    }

    private static let tokenRules: [TokenRule] = [
        // AI providers
        rule(#"sk-ant-[A-Za-z0-9_-]{32,}"#, .apiKey),                               // Anthropic
        rule(#"sk-(?:proj|svcacct|admin|None)-[A-Za-z0-9_-]{32,}"#, .apiKey),        // OpenAI project / service
        rule(#"sk-or-v1-[a-f0-9]{64}"#, .apiKey),                                    // OpenRouter
        rule(#"sk-[A-Za-z0-9]{32,}"#, .apiKey, mixed: true),                         // OpenAI (legacy) & compatibles
        rule(#"xai-[A-Za-z0-9]{60,}"#, .apiKey),                                     // xAI
        rule(#"gsk_[A-Za-z0-9]{48,}"#, .apiKey),                                     // Groq
        rule(#"pplx-[A-Za-z0-9]{48}"#, .apiKey),                                     // Perplexity
        rule(#"r8_[A-Za-z0-9]{37}"#, .apiKey),                                       // Replicate
        rule(#"hf_[A-Za-z0-9]{34,}"#, .accessToken),                                 // Hugging Face
        rule(#"GOCSPX-[A-Za-z0-9_-]{28}"#, .apiKey),                                 // Google OAuth client secret
        rule(#"hvs\.[A-Za-z0-9_-]{24,}"#, .accessToken),                             // HashiCorp Vault
        rule(#"dapi[a-f0-9]{32}"#, .accessToken),                                    // Databricks
        rule(#"sbp_[a-f0-9]{40}"#, .accessToken),                                    // Supabase
        rule(#"ATATT3[A-Za-z0-9_=-]{100,}"#, .apiKey),                               // Atlassian
        // Cloud
        rule(#"(?:AKIA|ASIA|ABIA|ACCA)[0-9A-Z]{16}"#, .apiKey),                      // AWS access key ID
        rule(#"(?:aws_secret_access_key|aws_secret_key)\s*[=:]\s*["']?[A-Za-z0-9/+]{40}"#, .apiKey, caseInsensitive: true),
        rule(#"AIza[0-9A-Za-z_-]{35}"#, .apiKey),                                    // Google API key
        rule(#"ya29\.[0-9A-Za-z_-]{30,}"#, .accessToken),                            // Google OAuth access token
        rule(#"AccountKey=[A-Za-z0-9+/]{86}=="#, .apiKey),                           // Azure storage
        rule(#"dop_v1_[a-f0-9]{64}"#, .accessToken),                                 // DigitalOcean
        // Code hosting & registries
        rule(#"(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{36,255}"#, .accessToken),         // GitHub
        rule(#"github_pat_[A-Za-z0-9_]{50,}"#, .accessToken),                        // GitHub fine-grained PAT
        rule(#"(?:glpat|glptt|gldt|glrt|glcbt|glsoat)-[A-Za-z0-9_-]{20,}"#, .accessToken), // GitLab
        rule(#"npm_[A-Za-z0-9]{36}"#, .accessToken),                                 // npm
        rule(#"pypi-AgEIcHlwaS5vcmc[A-Za-z0-9_-]{50,}"#, .accessToken),              // PyPI
        // Messaging & SaaS
        rule(#"xox[abprs]-[A-Za-z0-9-]{20,}"#, .accessToken),                        // Slack
        rule(#"xapp-\d-[A-Za-z0-9-]{20,}"#, .accessToken),                           // Slack app-level
        rule(#"hooks\.slack\.com/services/T[A-Z0-9]{6,}/B[A-Z0-9]{6,}/[A-Za-z0-9]{20,}"#, .accessToken),
        rule(#"\d{8,10}:AA[A-Za-z0-9_-]{33}"#, .accessToken),                        // Telegram bot
        rule(#"(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{20,}"#, .apiKey),                 // Stripe secret / restricted
        rule(#"whsec_[A-Za-z0-9+/=]{24,}"#, .apiKey),                                // Stripe webhook secret
        rule(#"SG\.[A-Za-z0-9_-]{22}\.[A-Za-z0-9_-]{43}"#, .apiKey),                 // SendGrid
        rule(#"SK[0-9a-fA-F]{32}"#, .apiKey),                                        // Twilio API key
        rule(#"key-[0-9a-f]{32}"#, .apiKey),                                         // Mailgun
        rule(#"shp(?:at|ca|pa|ss)_[a-fA-F0-9]{32}"#, .accessToken),                  // Shopify
        rule(#"sq0csp-[0-9A-Za-z_-]{43}"#, .apiKey),                                 // Square
        rule(#"lin_api_[A-Za-z0-9]{40}"#, .apiKey),                                  // Linear
        rule(#"ntn_[A-Za-z0-9]{40,}"#, .accessToken),                                // Notion
        rule(#"secret_[A-Za-z0-9]{43}"#, .accessToken),                              // Notion (legacy)
        rule(#"figd_[A-Za-z0-9_-]{40,}"#, .accessToken),                             // Figma
        rule(#"PMAK-[a-f0-9]{24}-[a-f0-9]{34}"#, .apiKey),                           // Postman
        rule(#"xkeysib-[a-f0-9]{64}-[A-Za-z0-9]{16}"#, .apiKey),                     // Brevo
        rule(#"discord(?:app)?\.com/api/webhooks/[0-9]{17,20}/[A-Za-z0-9_-]{60,}"#, .accessToken), // Discord webhook
        rule(#"[MNO][A-Za-z0-9]{23,25}\.[A-Za-z0-9_-]{6}\.[A-Za-z0-9_-]{27,}"#, .accessToken, mixed: true), // Discord bot
        // Generic bearer header
        rule(#"bearer\s+[A-Za-z0-9._~+/-]{24,}=*"#, .accessToken, mixed: true, caseInsensitive: true),
    ]

    // MARK: Tokens inside very large texts

    /// A fixed prefix that starts one of the `tokenRules` / the JWT / `otherPrivateKeyRegexes`.
    private struct LargeTextPrefix {
        let bytes: [UInt8]
        /// The byte before the prefix must not be one of these (the rule's own lookbehind).
        let excludesUnderscoreAndDash: Bool
    }

    /// Prefixes bucketed by their first byte (index = byte value).
    private static let largeTextPrefixes: [[LargeTextPrefix]] = {
        let plain = [
            // AI providers
            "sk-ant-", "sk-proj-", "sk-svcacct-", "sk-admin-", "sk-None-", "sk-or-v1-", "sk-", "xai-", "gsk_", "pplx-",
            "r8_", "hf_", "GOCSPX-", "hvs.", "dapi", "sbp_", "ATATT3",
            // Cloud
            "AKIA", "ASIA", "ABIA", "ACCA", "aws_secret_access_key", "aws_secret_key", "AWS_SECRET_ACCESS_KEY",
            "AWS_SECRET_KEY", "AIza", "ya29.", "AccountKey=", "dop_v1_",
            // Code hosting & registries
            "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_", "glpat-", "glptt-", "gldt-", "glrt-", "glcbt-",
            "glsoat-", "npm_", "pypi-",
            // Messaging & SaaS
            "xoxa-", "xoxb-", "xoxp-", "xoxr-", "xoxs-", "xapp-", "hooks.slack.com/services/", "discord.com/api/webhooks/",
            "discordapp.com/api/webhooks/", "sk_live_", "sk_test_", "rk_live_", "rk_test_", "whsec_", "SG.", "SK",
            "key-", "shpat_", "shpca_", "shppa_", "shpss_", "sq0csp-", "lin_api_", "ntn_", "secret_", "figd_", "PMAK-",
            "xkeysib-", "Bearer", "bearer", "BEARER",
            // Other private keys
            "AGE-SECRET-KEY-1", "PuTTY-User-Key-File-",
        ].map { LargeTextPrefix(bytes: Array($0.utf8), excludesUnderscoreAndDash: false) }
        let jwt = LargeTextPrefix(bytes: Array("eyJ".utf8), excludesUnderscoreAndDash: true)
        var table = [[LargeTextPrefix]](repeating: [], count: 256)
        for prefix in plain + [jwt] { table[Int(prefix.bytes[0])].append(prefix) }
        return table
    }()

    /// Bytes a token, JWT or bearer value can continue with (windows are extended over them).
    private static func isTokenByte(_ byte: UInt8) -> Bool {
        isAlphanumericByte(byte) || byte == 0x5F || byte == 0x2D || byte == 0x2E || byte == 0x2B || byte == 0x2F
            || byte == 0x3D || byte == 0x7E
    }

    private static func isAlphanumericByte(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte)
    }

    /// Bytes examined from a prefix on before the window is extended to the end of the token it
    /// ends in (covers `aws_secret_access_key = "…"` and `Bearer …`, whose matches span spaces).
    static let largeTextWindowBytes = 128
    /// Longest token (e.g. a JWT) a window is extended over.
    static let largeTextMaximumTokenBytes = 8_192

    /// Token / JWT / other-private-key detection for texts above `maximumStructuredScanBytes`.
    ///
    /// One linear pass finds every fixed rule prefix that starts on a word boundary. Each hit opens
    /// a window from the prefix to 128 bytes later (extended to the end of the token it is in, up
    /// to 8 KB); overlapping windows are merged. The windows — at most
    /// `SensitiveDetector.maximumLargeTextWindowBytes` in total, so crafted input stays cheap — are
    /// joined with line breaks and run through the regular rules. Each window starts exactly at a
    /// boundary that was checked in the original text, so the rules' lookbehinds stay truthful.
    static func prefixedSecretKind(inLargeText text: String) -> SensitiveKind? {
        var text = text
        let joined: String? = text.withUTF8 { bytes -> String? in
            let windows = largeTextWindows(bytes, budget: SensitiveDetector.maximumLargeTextWindowBytes)
            guard !windows.isEmpty else { return nil }
            var buffer: [UInt8] = []
            buffer.reserveCapacity(windows.reduce(0) { $0 + $1.count + 1 })
            for window in windows {
                buffer.append(contentsOf: UnsafeBufferPointer(rebasing: bytes[window]))
                buffer.append(0x0A)
            }
            return String(decoding: buffer, as: UTF8.self)
        }
        guard let joined else { return nil }
        if containsOtherPrivateKey(joined) { return .privateKey }
        if containsJWT(joined) { return .jwt }
        return tokenKind(in: joined)
    }

    /// Merged byte ranges around every prefix hit, at most `budget` bytes in total.
    private static func largeTextWindows(_ bytes: UnsafeBufferPointer<UInt8>, budget: Int) -> [Range<Int>] {
        let count = bytes.count
        var windows: [Range<Int>] = []
        var total = 0
        var index = 0
        scanning: while index < count {
            let candidates = largeTextPrefixes[Int(bytes[index])]
            guard !candidates.isEmpty else { index += 1; continue }
            let previous: UInt8? = index > 0 ? bytes[index - 1] : nil
            var hit = false
            for prefix in candidates where index + prefix.bytes.count <= count {
                if let previous {
                    if isAlphanumericByte(previous) { continue }
                    if prefix.excludesUnderscoreAndDash && (previous == 0x5F || previous == 0x2D) { continue }
                }
                var matches = true
                for offset in 1..<prefix.bytes.count where bytes[index + offset] != prefix.bytes[offset] {
                    matches = false
                    break
                }
                if matches { hit = true; break }
            }
            guard hit else { index += 1; continue }

            // Window: from the prefix, ≥ `largeTextWindowBytes`, extended to the end of the token it
            // ends in. Extension resumes where the previous window stopped, so every byte is
            // extended over at most once (linear even for one huge run of token characters).
            var end = min(count, index + largeTextWindowBytes)
            if let last = windows.last, last.upperBound > end { end = last.upperBound }
            let extensionLimit = min(count, index + largeTextMaximumTokenBytes)
            while end < extensionLimit, isTokenByte(bytes[end - 1]), isTokenByte(bytes[end]) { end += 1 }

            if let last = windows.last, index <= last.upperBound {
                let merged = last.lowerBound..<max(last.upperBound, end)
                total += merged.count - last.count
                windows[windows.count - 1] = merged
            } else {
                windows.append(index..<end)
                total += end - index
            }
            if total >= budget { break scanning }
            // Hits inside this window are already covered; continue after the prefix so that a
            // later prefix extends the window when it runs past the end.
            index += 1
        }
        return windows
    }

    static func tokenKind(in text: String) -> SensitiveKind? {
        let range = NSRange(text.startIndex..., in: text)
        for rule in tokenRules {
            if rule.requiresLettersAndDigits {
                let ns = text as NSString
                for match in rule.regex.matches(in: text, range: range) {
                    let value = ns.substring(with: match.range)
                    if value.contains(where: \.isLetter), value.contains(where: \.isNumber),
                       value.contains(where: \.isUppercase) || value.contains(where: \.isLowercase) {
                        return rule.kind
                    }
                }
            } else if rule.regex.firstMatch(in: text, range: range) != nil {
                return rule.kind
            }
        }
        return nil
    }

    // MARK: Credentials inside URLs

    private static let credentialURLRegex = regex(
        #"(?<![A-Za-z0-9+.-])(?:postgres(?:ql)?|mysql|mariadb|mongodb(?:\+srv)?|rediss?|amqps?|mssql|sqlserver|ftps?|sftp|smtps?|https?)://[^\s:/@]+:([^\s@/]{3,})@[^\s]+"#,
        [.caseInsensitive]
    )

    private static let placeholderPasswords: Set<String> = [
        "password", "passwort", "pass", "secret", "pwd", "changeme", "xxx", "xxxx", "***", "****",
    ]

    static func containsCredentialURL(_ text: String) -> Bool {
        let ns = text as NSString
        for match in credentialURLRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let password = ns.substring(with: match.range(at: 1))
            let lowered = password.lowercased()
            if placeholderPasswords.contains(lowered) || password.hasPrefix("<") || password.hasPrefix("$")
                || password.hasPrefix("{") || password.hasPrefix("%") || password.allSatisfy({ $0 == "*" || $0 == "x" }) {
                continue
            }
            return true
        }
        return false
    }

    // MARK: Labelled secrets

    /// `Password: …`, `Passwort ist …`, `DB_PASSWORD=…`, `"client_secret": "…"`, `api_key: …`,
    /// `private_key = 0x…` — a credential word, optional identifier suffix, then `:` / `=` /
    /// "is" / "ist" / "lautet", then the value.
    /// The label must start a word: `1password` (the app's bundle ID) is not a label.
    private static let labelledSecretRegex = regex(
        #"(?<![A-Za-z0-9])(passwor[dt]|passwd|passphrase|kennwort|pwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|client[_-]?secret|auth[_-]?key)[A-Za-z0-9_.-]{0,24}["']?(?:[ \t]*[:=]|[ \t]+(?:is|ist|lautet)[ \t]*:?)[ \t]*["'`]?([^\s"'`,;]{6,256})"#,
        [.caseInsensitive]
    )
    /// `user.password`, `process.env.TOKEN`, `self.secret` — code, not a value.
    private static let memberPathRegex = regex(#"^[a-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)+$"#)
    /// `Curve25519.KeyAgreement.PrivateKey?`, `Config.Secrets.apiKey2` — a qualified type or member
    /// name in code (`privateKey: P256.KeyAgreement.PrivateKey`), never a key or token value.
    private static let qualifiedNameRegex = regex(#"^[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)+[?!]?$"#)
    private static let placeholderValues: Set<String> = [
        "password", "passwort", "secret", "changeme", "required", "optional", "string", "null", "none", "nil",
        "undefined", "true", "false", "hidden", "redacted", "unknown", "example", "sample", "default",
    ]

    /// The kind of the first labelled secret whose value looks real (letters AND digits, not a
    /// placeholder, template, path, code expression, date or version). Token / key values must
    /// also be ≥ 16 characters and random-looking (hex, or high entropy).
    static func labelledSecretKind(in text: String) -> SensitiveKind? {
        let ns = text as NSString
        for match in labelledSecretRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let label = ns.substring(with: match.range(at: 1)).lowercased()
            var value = ns.substring(with: match.range(at: 2))
            while value.count > 6, let last = value.last, last == "." || last == ")" { value.removeLast() }
            let kind: SensitiveKind
            switch label {
            case "token": kind = .accessToken
            case let l where l.hasPrefix("private"): kind = .privateKey
            case let l where l.hasPrefix("pass") || l.hasPrefix("pwd") || l.hasPrefix("kennwort"): kind = .password
            default: kind = .apiKey
            }
            if isPlausibleLabelledSecret(value, kind: kind) { return kind }
        }
        return nil
    }

    private static func isPlausibleLabelledSecret(_ value: String, kind: SensitiveKind) -> Bool {
        guard let first = value.first, value.count <= 128 else { return false }
        // Code / templates / env references / paths / masks.
        if "=([{<$%/~.*&|\\".contains(first) { return false }
        if value.contains("://") || value.contains("(") || value.contains("[") || value.contains("{") { return false }
        let lowered = value.lowercased()
        if placeholderValues.contains(lowered) || Set(value).count <= 2 { return false }
        for marker in ["your", "example", "placeholder", "changeme", "redacted", "xxxx"] where lowered.contains(marker) {
            return false
        }
        if fullMatch(memberPathRegex, value) || fullMatch(versionRegex, value) || fullMatch(dateTimeRegex, value)
            || fullMatch(amountRegex, value) || fullMatch(emailRegex, value) {
            return false
        }
        guard value.contains(where: \.isLetter), value.contains(where: \.isNumber) else { return false }
        // Relative paths ending in a file name ("models/v2-0/tokenizer.pat").
        if value.contains("/"), let last = value.split(separator: "/").last, fullMatch(fileNameRegex, String(last)) {
            return false
        }
        if kind == .password { return true }
        if fullMatch(qualifiedNameRegex, value) || fullMatch(fileNameRegex, value) { return false }
        guard value.count >= 16 else { return false }
        if value.allSatisfy(\.isHexDigit) { return true }
        let entropy = shannonEntropy(value)
        return entropy >= 3.8 || (entropy >= 3.0 && !isIdentifierLike(value))
    }

    // MARK: Password heuristic

    /// ASCII punctuation typical for passwords. Identifier, path, time and list separators
    /// (`_ - . / : , '`) are deliberately not included.
    private static let passwordSymbols: Set<Character> = Set("!\"#$%&()*+;<=>?@[\\]^`{|}~")
    /// `Sheet1!A1:B20`, `'Q3 Sales'!$B$2` (spreadsheet references).
    private static let spreadsheetReferenceRegex = regex(#"^(?:'[^']+'|[A-Za-z0-9_.]+)!\$?[A-Z]{1,3}\$?[0-9]+(?::\$?[A-Z]{1,3}\$?[0-9]+)?$"#)
    /// Base64 data (`SGVsbG8gV29ybGQ=`): encoded content, not a typed password.
    private static let base64BlobRegex = regex(#"^[A-Za-z0-9+/]+={0,2}$"#)

    private static let uuidRegex = regex(#"^\{?[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\}?$"#)
    private static let emailRegex = regex(#"^[^@\s]+@[^@\s]+\.[A-Za-z]{2,}$"#)
    private static let domainRegex = regex(#"^(?:[A-Za-z0-9-]+\.)+[A-Za-z]{2,}(?::\d+)?(?:[/?#].*)?$"#)
    private static let versionRegex = regex(#"^[vV]?\d+(?:\.\d+){1,3}(?:[-+][0-9A-Za-z.+-]+)?$"#)
    private static let dateTimeRegex = regex(#"^\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}(?::\d{2}(?:[.,]\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?)?$|^\d{1,2}:\d{2}(?::\d{2}(?:[.,]\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?$"#)
    private static let amountRegex = regex(#"^(?:[A-Z]{3})?[$€£¥₹₽]?[+-]?\d[\d.,'’]*(?:[$€£¥₹₽%]|[A-Z]{3})?$"#)
    private static let fileNameRegex = regex(#"^[A-Za-z0-9_\-.]+\.[a-z][a-z0-9]{0,4}$"#)
    private static let appleGeneratedPasswordRegex = regex(#"^[A-Za-z0-9]{6}-[A-Za-z0-9]{6}-[A-Za-z0-9]{6}$"#)
    private static let assignmentRegex = regex(#"^[A-Za-z_][A-Za-z0-9_]*=(.+)$"#)

    private static let codeMarkers = ["=>", "->", "::", "==", "!=", "+=", "&&", "||", "</", "/>", "${", "();"]
    private static let imagePrefixes = ["data:", "iVBORw0KGgo", "/9j/", "R0lGOD", "UklGR", "PHN2Zy"]

    /// Single printable-ASCII token, 10–64 characters, with letters, a digit AND a password symbol
    /// (`! # $ % & * + = ? @ ^ ~ …`), ≥ 3 of 4 character classes, Shannon entropy ≥ 3.3 bits/char,
    /// and not something structured that merely looks random (URL, e-mail, path, UUID, hash,
    /// identifier, version, date, amount, file name, code, markup, base64, spreadsheet reference).
    /// Random alphanumeric IDs (YouTube / Spotify / Stripe object IDs, document keys) are therefore
    /// not flagged — precision over recall; labelled values are handled by `labelledSecretKind`.
    static func looksLikePassword(_ token: String) -> Bool {
        // `NAME=value` (e.g. a line from a .env file): judge the value.
        if let match = assignmentRegex.firstMatch(in: token, options: [.anchored], range: NSRange(token.startIndex..., in: token)),
           let valueRange = Range(match.range(at: 1), in: token) {
            return looksLikePasswordValue(String(token[valueRange]))
        }
        return looksLikePasswordValue(token)
    }

    private static func looksLikePasswordValue(_ token: String) -> Bool {
        let length = token.count
        guard (10...64).contains(length) else { return false }
        guard !token.contains(where: { $0.isWhitespace || $0.isNewline }) else { return false }
        // Printable ASCII only: words, prices, coordinates and symbol soup (ü, €, °, Ω) are not
        // typed passwords.
        guard token.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) }) else { return false }

        // Apple Passwords' generated format ("abcdef-ghij1k-lMnopq"): strong signal on its own.
        if fullMatch(appleGeneratedPasswordRegex, token),
           token.contains(where: \.isUppercase), token.contains(where: \.isNumber) {
            return true
        }

        if isStructuredNonSecret(token) { return false }

        var lower = false, upper = false, digit = false, symbol = false, passwordSymbol = false
        var letters = 0
        for char in token {
            if char.isLetter {
                letters += 1
                if char.isUppercase { upper = true } else if char.isLowercase { lower = true }
            } else if char.isNumber {
                digit = true
            } else {
                symbol = true
                if passwordSymbols.contains(char) { passwordSymbol = true }
            }
        }
        guard letters >= 2, digit, passwordSymbol else { return false }
        let classes = [lower, upper, digit, symbol].filter { $0 }.count
        guard classes >= 3 else { return false }
        return shannonEntropy(token) >= 3.3
    }

    static func isStructuredNonSecret(_ token: String) -> Bool {
        let lowered = token.lowercased()
        // URLs, e-mail, domains
        if lowered.contains("://") || lowered.hasPrefix("www.") || lowered.hasPrefix("mailto:") { return true }
        if fullMatch(emailRegex, token) || fullMatch(domainRegex, token) { return true }
        // Paths
        if token.hasPrefix("/") || token.hasPrefix("~/") || token.hasPrefix("./") || token.hasPrefix("../") { return true }
        if token.filter({ $0 == "/" }).count >= 2 || token.filter({ $0 == "\\" }).count >= 2 { return true }
        if token.count > 2, Array(token)[1] == ":", Array(token)[2] == "\\" { return true }
        // Identifiers / hashes / versions / dates / amounts / files
        if fullMatch(uuidRegex, token) { return true }
        let hexBody = lowered.hasPrefix("0x") ? String(lowered.dropFirst(2)) : lowered
        if hexBody.count >= 7, hexBody.allSatisfy(\.isHexDigit) { return true }
        if fullMatch(versionRegex, token) || fullMatch(dateTimeRegex, token) || fullMatch(amountRegex, token) { return true }
        if fullMatch(fileNameRegex, token) { return true }
        // Base64-encoded images and other base64 data; publishable (public) Stripe keys
        if imagePrefixes.contains(where: { token.hasPrefix($0) }) { return true }
        if token.count % 4 == 0, fullMatch(base64BlobRegex, token) { return true }
        // Spreadsheet references
        if fullMatch(spreadsheetReferenceRegex, token) { return true }
        if token.hasPrefix("pk_live_") || token.hasPrefix("pk_test_") { return true }
        // Hashtags & mentions
        if token.hasPrefix("#") || token.hasPrefix("@") { return true }
        // Markup & code
        if token.contains("<") && token.contains(">") { return true }
        if codeMarkers.contains(where: { token.contains($0) }) || token.hasSuffix(";") { return true }
        if hasBracketPair(token, "(", ")") || hasBracketPair(token, "[", "]") || hasBracketPair(token, "{", "}") { return true }
        // camelCase / snake_case / kebab-case identifiers made of word-like parts
        if isIdentifierLike(token) { return true }
        return false
    }

    private static func hasBracketPair(_ token: String, _ open: Character, _ close: Character) -> Bool {
        guard let openIndex = token.firstIndex(of: open), let closeIndex = token.lastIndex(of: close) else { return false }
        return openIndex < closeIndex
    }

    /// Characters that join word-like parts in identifiers, IDs, model names and shortcuts
    /// (`user_profile`, `Q3-2024`, `en_US.UTF-8`, `Ctrl+Shift+V`, `MacBookPro18,3`, `PR#12`).
    /// Symbols typical for passwords (`! @ $ % ^ & * = ? ~`) are deliberately not included.
    private static let identifierSeparators: Set<Character> = ["_", "-", ".", "/", ":", ",", "+", "#", "'", "’"]
    private static let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y", "ä", "ö", "ü"]
    /// Vowel-less abbreviations that are common inside identifiers.
    private static let abbreviations: Set<String> = [
        "html", "xml", "css", "scss", "sql", "pdf", "png", "jpg", "gif", "svg", "dns", "http", "https", "tcp",
        "ssh", "ssl", "tls", "cmd", "ctx", "msg", "btn", "str", "src", "pkg", "std", "mgr", "lst", "cfg", "pwd",
        "dst", "tmp", "txt", "rgb", "hsl", "jwt", "csv", "tsv", "md", "js", "ts", "py", "rb", "sh", "db", "fs",
        "vm", "kb", "mb", "gb", "tb", "px", "pt", "nr", "nd", "rd", "th", "st", "ws", "wss", "lldb", "gdb", "npm",
        "nvm", "brw", "xcfg", "frm", "vc", "ctrl", "cnt", "len", "fn", "rpc", "grpc", "crm", "cms", "sdk", "cdn",
        "mvp", "qr", "bmp", "mp", "mpg", "mkv", "wmv", "flv", "pkcs", "cbc", "gcm", "rsc", "dts", "rx", "tx",
    ]

    /// `getUserById`, `user_profile_v2`, `COVID-19-Impfung`, `iPhone15ProMax`, `Q3-2024-Report`…
    /// Every camel hump must be word-like (has a vowel / known abbreviation / digits / acronym).
    static func isIdentifierLike(_ token: String) -> Bool {
        guard token.allSatisfy({ $0.isLetter || ($0.isASCII && $0.isNumber) || identifierSeparators.contains($0) }) else {
            return false
        }
        let parts = token.split(whereSeparator: { identifierSeparators.contains($0) })
        guard !parts.isEmpty else { return false }
        var isFirstHump = true
        for part in parts {
            let humps = camelHumps(String(part))
            for (index, hump) in humps.enumerated() {
                let previous = index > 0 ? humps[index - 1] : nil
                let next = index + 1 < humps.count ? humps[index + 1] : nil
                guard isWordLike(hump, isFirst: isFirstHump, previous: previous, next: next) else { return false }
                isFirstHump = false
            }
        }
        return true
    }

    /// Splits "parseHTMLString2Doc" → ["parse", "HTML", "String", "2", "Doc"].
    static func camelHumps(_ part: String) -> [String] {
        var humps: [String] = []
        var current = ""
        let chars = Array(part)
        func kind(_ c: Character) -> Int { c.isNumber ? 0 : (c.isUppercase ? 1 : 2) }
        for (i, c) in chars.enumerated() {
            guard let last = current.last else { current.append(c); continue }
            let lastKind = kind(last), thisKind = kind(c)
            var split = false
            if lastKind == 0 || thisKind == 0 {
                split = lastKind != thisKind
            } else if lastKind == 2 && thisKind == 1 {
                split = true // fooBar
            } else if lastKind == 1 && thisKind == 1 {
                // "HTMLString": split before the last capital of a run if a lowercase follows.
                if i + 1 < chars.count, kind(chars[i + 1]) == 2 { split = true }
            }
            if split {
                humps.append(current)
                current = String(c)
            } else {
                current.append(c)
            }
        }
        if !current.isEmpty { humps.append(current) }
        return humps
    }

    private static func isWordLike(_ hump: String, isFirst: Bool, previous: String?, next: String?) -> Bool {
        guard let first = hump.first else { return true }
        if hump.allSatisfy(\.isNumber) { return true }
        if hump.allSatisfy(\.isUppercase) { return true } // acronyms, single capitals (Q3, getAValue)
        let lowered = hump.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        let hasVowel = lowered.contains(where: { vowels.contains($0) })
        func isDigits(_ s: String?) -> Bool { s.map { !$0.isEmpty && $0.allSatisfy(\.isNumber) } ?? false }
        if hump.count == 1 {
            // Single lowercase letter: "iPhone", "v2", "x86", "4o", "70b", or a whole part ("don't", "e.g.").
            return isFirst || isDigits(next) || isDigits(previous) || (previous == nil && next == nil)
        }
        if first.isUppercase {
            // Capitalized word: "By", "Id", "Mac", "Html"… but not random pairs like "Xk", "Rt".
            return hasVowel || abbreviations.contains(lowered)
        }
        // All-lowercase: short runs are abbreviations ("xl", "db", "cfg"); longer ones need a vowel.
        return hump.count <= 3 || hasVowel || abbreviations.contains(lowered)
    }

    static func shannonEntropy(_ text: String) -> Double {
        var counts: [Character: Int] = [:]
        for char in text { counts[char, default: 0] += 1 }
        let total = Double(text.count)
        guard total > 0 else { return 0 }
        return counts.values.reduce(0.0) { entropy, count in
            let p = Double(count) / total
            return entropy - p * log2(p)
        }
    }
}
