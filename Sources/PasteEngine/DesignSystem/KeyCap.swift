import SwiftUI

/// Small keyboard key, e.g. `KeyCap("⌘")`, `KeyCap("↩")`, `KeyCap("⇧⌘V")`.
struct KeyCap: View {
    let label: String

    init(_ label: String) {
        self.label = label
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.keycap, style: .continuous)
        Text(label)
            .font(Theme.Typography.keycap)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .frame(minWidth: Theme.Size.keycapHeight)
            .frame(height: Theme.Size.keycapHeight)
            .background(shape.fill(Color.primary.opacity(0.07)))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            .accessibilityLabel(Text(KeyCap.spokenName(for: label)))
    }

    /// VoiceOver-friendly names for modifier glyphs.
    static func spokenName(for label: String) -> String {
        let names: [Character: String] = [
            "⌘": "Command", "⇧": "Shift", "⌥": "Option", "⌃": "Control", "↩": "Return", "⌅": "Enter",
            "⇥": "Tab", "⎋": "Escape", "⌫": "Delete", "⌦": "Forward Delete", "↑": "Up", "↓": "Down",
            "←": "Left", "→": "Right", "␣": "Space",
        ]
        // Glyph combos like "⇧⌘V" → "Shift Command V"; words like "Esc" stay as they are.
        guard label.count <= 4, label.contains(where: { names[$0] != nil }) else { return label }
        return label.map { names[$0] ?? String($0) }.joined(separator: " ")
    }
}

/// Keycaps followed by a short caption: `ShortcutHint(keys: ["⇧", "↩"], label: "Plain")`.
struct ShortcutHint: View {
    let keys: [String]
    let label: String

    init(keys: [String], label: String) {
        self.keys = keys
        self.label = label
    }

    var body: some View {
        HStack(spacing: 5) {
            HStack(spacing: 2) {
                ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                    KeyCap(key)
                }
            }
            if !label.isEmpty {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(label), \(keys.map(KeyCap.spokenName(for:)).joined(separator: " "))"))
    }
}
