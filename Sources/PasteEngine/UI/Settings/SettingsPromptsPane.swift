import SwiftUI

/// Settings › Prompts: suggestions from copied text, default AI app, library import / export and
/// automatic encrypted backups.
struct SettingsPromptsPane: View {
    let model: AppModel

    /// A recovery key just created: shown once in a sheet, then dropped.
    @State private var newRecoveryKey: SettingsRecoveryKey?
    @State private var confirmTurnOff = false

    var body: some View {
        @Bindable var prefs = model.preferences
        let store = model.prompts

        SettingsPane {
            SettingsPaneHeader(tab: .prompts, description: "Smart suggestions, your AI app and your prompt library.")

            SettingsGroup(footer: "Copy a prompt from anywhere and Paste Engine offers to save it — with a title, tags, and [PLACEHOLDERS] turned into fill-in {{variables}}. Detection runs entirely on this Mac.") {
                SettingsToggleRow(
                    title: "Suggest prompts from copied text",
                    subtitle: "Spots AI prompts among the things you copy.",
                    icon: "sparkles",
                    iconTint: .purple,
                    isOn: $prefs.suggestPrompts
                )
            }

            SettingsGroup("Open in AI",
                          footer: "Press ⌥↩ on a prompt to copy it, open your AI app and paste it in — the Mac app when it's installed, otherwise the website.") {
                SettingsAIPickerRow(selection: $prefs.defaultAITarget, title: "Default AI app")
            }

            SettingsGroup("Library",
                          footer: "Exports are plain JSON so you can back up or share prompts. Exported files are not encrypted — keep secrets out of prompts you share.") {
                SettingsPromptStats(
                    isUnlocked: model.isUnlocked,
                    prompts: store.prompts.count,
                    collections: store.collections.count,
                    favorites: store.prompts.lazy.filter(\.isFavorite).count
                )
                SettingsRow("Import or export",
                            subtitle: "Import skips prompts you already have and merges collections with the same name.") {
                    HStack(spacing: Theme.Spacing.s) {
                        Button("Import…") { model.importPrompts() }
                        Button("Export…") { model.exportPrompts() }
                            .disabled(store.prompts.isEmpty)
                    }
                }
                .disabled(!model.isUnlocked)
                SettingsRow("Manage prompts", subtitle: "Edit, organize and tag prompts in the Library.") {
                    Button("Open Library") { model.windows.showLibrary(.prompts(.all)) }
                }
                .disabled(!model.isUnlocked)
            }

            backupGroup
        }
        .sheet(item: $newRecoveryKey) { key in
            SettingsRecoveryKeySheet(model: model, key: key) { saved in
                if !saved { model.promptBackup.disable() }  // never leave backups on with a key nobody has
                newRecoveryKey = nil
            }
            .interactiveDismissDisabled()
        }
        .alert("Turn off automatic backups?", isPresented: $confirmTurnOff) {
            Button("Turn Off") { model.promptBackup.disable() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Existing backups stay in the Backups folder. Turning backups on again creates a new recovery key.")
        }
    }

    // MARK: Automatic backups

    private var backupGroup: some View {
        let backup = model.promptBackup
        return SettingsGroup("Automatic Backups",
                             footer: "Your vault opens only on this Mac. Backups hold your prompts — never your clipboard history — encrypted with a recovery key only you have, so you can restore them on a new Mac. Paste Engine can write backups but can't read them.") {
            SettingsToggleRow(
                title: "Back up prompts weekly",
                subtitle: backupSubtitle(backup),
                isOn: Binding(get: { backup.isEnabled }, set: { setBackups($0) })
            )
            .disabled(!model.isUnlocked && !backup.isEnabled)
            .help(backup.recoveryKeyFingerprint.map { "Recovery key \($0)" } ?? "")
            SettingsRow("Backups folder", subtitle: "Next to the vault, included in Time Machine. The newest 4 are kept.") {
                HStack(spacing: Theme.Spacing.s) {
                    Button("Restore…") { model.restorePromptsFromBackup() }
                        .disabled(!model.isUnlocked)
                    Button("Show in Finder") { model.showPromptBackups() }
                }
            }
        }
        .animation(Theme.Motion.snappy, value: backup.isEnabled)
    }

    private func backupSubtitle(_ backup: PromptBackup) -> String {
        if let error = backup.lastError, backup.isEnabled { return "Last backup failed: \(error)" }
        guard backup.isEnabled else {
            return "Encrypted copies of your prompts, restorable on any Mac with your recovery key."
        }
        guard let last = backup.lastBackupAt else { return "On — the first backup is written once you have prompts." }
        return "On — last backup \(RelativeTime.ago(last)). Only when something changed."
    }

    private func setBackups(_ enabled: Bool) {
        if enabled {
            guard model.isUnlocked else { return }
            let key = model.enablePromptBackups()
            newRecoveryKey = SettingsRecoveryKey(display: key.displayString, fingerprint: key.fingerprint)
        } else {
            confirmTurnOff = true
        }
    }
}

/// What the recovery key sheet shows (the key's text and fingerprint — not the key object).
struct SettingsRecoveryKey: Identifiable {
    let id = UUID()
    let display: String
    let fingerprint: String
}

/// Shows a new backup recovery key exactly once: Copy (concealed, auto-cleared), Print, and an
/// "I saved it" check before Done. Cancel turns backups off again.
struct SettingsRecoveryKeySheet: View {
    let model: AppModel
    let key: SettingsRecoveryKey
    let onClose: (_ saved: Bool) -> Void
    @State private var saved = false

    var body: some View {
        VStack(spacing: Theme.Spacing.l) {
            SettingsGradientMark(systemName: "key.fill", size: 56)
                .padding(.top, Theme.Spacing.xs)
            VStack(spacing: Theme.Spacing.s) {
                Text("Save your recovery key")
                    .font(.title3.weight(.semibold))
                Text("Backups are encrypted with this key. It is shown only now — Paste Engine keeps no copy. You need it to restore your prompts, for example on a new Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Not selectable: ⌘C would put the key on the clipboard unprotected. Copy writes it concealed.
            Text(key.display)
                .font(.system(size: 15, weight: .medium, design: .monospaced))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(Theme.Spacing.m)
                .frame(maxWidth: .infinity)
                .cardBackground(cornerRadius: Theme.Radius.row + 2)
                .accessibilityLabel(Text("Recovery key \(key.display)"))
            HStack(spacing: Theme.Spacing.s) {
                Button("Copy", systemImage: "doc.on.doc") { model.copySecret(key.display, message: "Recovery key copied") }
                Button("Print…", systemImage: "printer") { print() }
                Spacer(minLength: 0)
                Text("Key \(key.fingerprint)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            Toggle(isOn: $saved) {
                Text("I saved my recovery key somewhere safe.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Theme.Spacing.s) {
                Button("Cancel", role: .cancel) { onClose(false) }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.large)
                Spacer(minLength: 0)
                Button("Done") { onClose(true) }
                    .buttonStyle(.brandFilled)
                    .controlSize(.large)
                    .disabled(!saved)
            }
        }
        .padding(Theme.Spacing.xl)
        .frame(width: 440)
    }

    private func print() {
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 220))
        text.string = """
            Paste Engine — prompt backup recovery key

            \(key.display)

            Key \(key.fingerprint) · \(Date().formatted(date: .abbreviated, time: .omitted))
            Keep this somewhere safe. Anyone with this key can read your prompt backups.
            """
        text.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        NSPrintOperation(view: text).run()
    }
}

/// Three big numbers: prompts · collections · favorites (or a locked note).
private struct SettingsPromptStats: View {
    let isUnlocked: Bool
    let prompts: Int
    let collections: Int
    let favorites: Int

    var body: some View {
        Group {
            if isUnlocked {
                HStack(spacing: 0) {
                    stat(prompts, "Prompts", "text.bubble.fill", .purple)
                    divider
                    stat(collections, "Collections", "folder.fill", .indigo)
                    divider
                    stat(favorites, "Favorites", "star.fill", .orange)
                }
                .padding(.vertical, Theme.Spacing.m)
            } else {
                SettingsRow("Library locked", subtitle: "Unlock the vault to see and manage your prompts.",
                            icon: "lock.fill", iconTint: .orange)
            }
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(width: Theme.Size.hairlineWidth, height: 34)
    }

    private func stat(_ value: Int, _ label: String, _ symbol: String, _ tint: Color) -> some View {
        VStack(spacing: 3) {
            Text(Formatters.count(value))
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(tint)
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
