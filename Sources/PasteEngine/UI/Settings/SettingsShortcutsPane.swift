import SwiftUI

/// Settings › Shortcuts: the two global hot keys (recordable) and a reference of the panel's keys.
struct SettingsShortcutsPane: View {
    let model: AppModel

    var body: some View {
        SettingsPane {
            SettingsPaneHeader(tab: .shortcuts,
                               description: "Open Paste Engine from anywhere, then drive it with your keyboard.")

            SettingsGroup("Global Shortcuts",
                          footer: "These work in every app, even in full screen. Click a shortcut and type a new one — Esc cancels.") {
                hotKeyRow(.clipboardPanel)
                hotKeyRow(.promptsPanel)
            }

            ForEach(SettingsShortcutReference.groups) { group in
                SettingsGroup(group.title) {
                    ForEach(group.items) { item in
                        HStack(spacing: Theme.Spacing.m) {
                            Text(item.title)
                                .font(.system(size: 13))
                                .lineLimit(1)
                            Spacer(minLength: Theme.Spacing.m)
                            SettingsKeySequence(alternatives: item.keys)
                        }
                        .padding(.horizontal, Theme.Spacing.m)
                        .frame(minHeight: 36)
                    }
                }
            }
        }
    }

    // MARK: Hot key rows

    @ViewBuilder
    private func hotKeyRow(_ id: HotKeyID) -> some View {
        let conflict = model.hotKeyConflicts.contains(id)
        let isClipboard = id == .clipboardPanel
        SettingsRow(
            isClipboard ? "Clipboard history" : "Prompts",
            subtitle: conflict
                ? "Another app already uses this shortcut. Pick a different one."
                : (isClipboard ? "Opens the Quick Panel on your history." : "Opens the Quick Panel on your prompts."),
            subtitleTint: conflict ? Theme.warning : nil,
            icon: isClipboard ? "doc.on.clipboard.fill" : "sparkles",
            iconTint: isClipboard ? .indigo : .purple
        ) {
            HStack(spacing: Theme.Spacing.s) {
                if conflict {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .help("Taken by another app")
                        .accessibilityLabel(Text("Shortcut conflict"))
                }
                HotKeyRecorder(
                    combo: binding(for: id),
                    defaultCombo: isClipboard ? .defaultClipboard : .defaultPrompts,
                    validator: { combo in
                        combo == otherCombo(for: id) ? "Already used" : nil
                    }
                )
            }
        }
        .animation(Theme.Motion.snappy, value: conflict)
    }

    private func binding(for id: HotKeyID) -> Binding<KeyCombo> {
        Binding(
            get: { id == .clipboardPanel ? model.preferences.clipboardHotKey : model.preferences.promptsHotKey },
            set: { model.setHotKey($0, for: id) }
        )
    }

    private func otherCombo(for id: HotKeyID) -> KeyCombo {
        id == .clipboardPanel ? model.preferences.promptsHotKey : model.preferences.clipboardHotKey
    }
}

// MARK: - Key sequence

/// One or more key combinations ("⇥  or  ⇧ ⇥"), each drawn as keycaps.
struct SettingsKeySequence: View {
    let alternatives: [[String]]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(alternatives.enumerated()), id: \.offset) { index, keys in
                if index > 0 {
                    Text("or")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                HStack(spacing: 2) {
                    ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                        KeyCap(key)
                    }
                }
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(alternatives
            .map { $0.map(KeyCap.spokenName(for:)).joined(separator: " ") }
            .joined(separator: ", or ")))
    }
}

// MARK: - Reference (SPEC §2 keyboard map)

enum SettingsShortcutReference {
    struct Item: Identifiable {
        let title: String
        let keys: [[String]]
        var id: String { title }
    }

    struct KeyGroup: Identifiable {
        let title: String
        let items: [Item]
        var id: String { title }
    }

    static let groups: [KeyGroup] = [
        KeyGroup(title: "Quick Panel · Paste", items: [
            Item(title: "Paste into the active app", keys: [["↩"]]),
            Item(title: "Paste the other way (plain ↔ formatted, file paths, image text)", keys: [["⇧", "↩"]]),
            Item(title: "Copy without pasting", keys: [["⌘", "↩"]]),
            Item(title: "Open prompt in AI app", keys: [["⌥", "↩"]]),
            Item(title: "Paste item 1 to 9", keys: [["⌘", "1–9"]]),
        ]),
        KeyGroup(title: "Quick Panel · Navigate", items: [
            Item(title: "Move selection", keys: [["↑"], ["↓"]]),
            Item(title: "Switch filters (empty search)", keys: [["←"], ["→"]]),
            Item(title: "Switch Clipboard and Prompts", keys: [["⇥"], ["⇧", "⇥"]]),
            Item(title: "Next field when filling a prompt", keys: [["⇥"]]),
            Item(title: "Clear search, then close", keys: [["Esc"]]),
        ]),
        KeyGroup(title: "Quick Panel · Organize", items: [
            Item(title: "Pin clip or favorite prompt", keys: [["⌘", "P"]]),
            Item(title: "Save clip as prompt", keys: [["⌘", "S"]]),
            Item(title: "Delete (pinned: press twice)", keys: [["⌘", "⌫"]]),
            Item(title: "Undo delete", keys: [["⌘", "Z"]]),
            Item(title: "Open Library", keys: [["⌘", "O"]]),
            Item(title: "Open Settings", keys: [["⌘", ","]]),
        ]),
    ]
}
