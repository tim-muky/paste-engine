import Foundation
import SwiftUI

/// Renders a prompt body with its `{{variables}}` as accent-tinted runs on a subtle background.
/// Grammar matches the prompt engine: `{{name}}`, `{{name:default}}`, `{{name|option A|option B}}`.
struct TemplateHighlightedText: View {
    let template: String
    let font: Font
    private let attributed: AttributedString

    init(_ template: String, font: Font = .body) {
        self.template = template
        self.font = font
        self.attributed = TemplateHighlightedText.highlighted(template, font: font)
    }

    var body: some View {
        Text(attributed)
            .font(font)
    }

    // MARK: Reusable pieces (prompt editor, previews)

    /// Attributed version of `template` with tokens styled. Use with `Text` or a rich `TextEditor`.
    static func highlighted(_ template: String, font: Font? = nil, tint: Color = Theme.promptAccent) -> AttributedString {
        var result = AttributedString()
        var cursor = template.startIndex
        for range in tokenRanges(in: template) {
            if cursor < range.lowerBound {
                result.append(AttributedString(String(template[cursor..<range.lowerBound])))
            }
            var token = AttributedString(String(template[range]))
            token.foregroundColor = tint
            token.backgroundColor = tint.opacity(0.13)
            if let font { token.font = font.weight(.medium) }
            result.append(token)
            cursor = range.upperBound
        }
        if cursor < template.endIndex {
            result.append(AttributedString(String(template[cursor...])))
        }
        return result
    }

    /// Ranges of `{{…}}` tokens in `template`, in order. A token's name must start with a letter,
    /// digit or underscore; `{{ }}`, unbalanced braces and multi-line tokens are ignored.
    static func tokenRanges(in template: String) -> [Range<String.Index>] {
        guard template.contains("{{"), let regex = TemplateTokenRegex.shared else { return [] }
        let ns = template as NSString
        return regex.matches(in: template, range: NSRange(location: 0, length: ns.length))
            .compactMap { Range($0.range, in: template) }
    }

    /// Token names (as written, trimmed; defaults/options stripped), in order of appearance.
    static func tokenNames(in template: String) -> [String] {
        tokenRanges(in: template).map { range in
            var inner = template[range].dropFirst(2).dropLast(2)[...]
            if let cut = inner.firstIndex(where: { $0 == ":" || $0 == "|" }) { inner = inner[..<cut] }
            return inner.trimmingCharacters(in: .whitespaces)
        }
    }
}

private enum TemplateTokenRegex {
    /// `{{` · optional spaces · name start char · anything but braces/newlines (lazy, ≤ 200) · `}}`
    static let shared: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\{\{[ \t]*[\p{L}\p{N}_][^{}\r\n]{0,200}?\}\}"#)
}
