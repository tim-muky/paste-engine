import SwiftUI

/// Settings › Clipboard: retention, what gets captured, pause, storage and clearing.
struct SettingsClipboardPane: View {
    let model: AppModel

    @State private var confirmClearHistory = false
    @State private var confirmClearEverything = false

    var body: some View {
        @Bindable var prefs = model.preferences
        let items = model.clips.items
        let pinnedCount = items.lazy.filter(\.isPinned).count
        let damagedClips = model.unreadableRecordIDs[.clip]?.count ?? 0

        SettingsPane {
            SettingsPaneHeader(tab: .clipboard, description: "What gets saved, for how long, and how much.")

            SettingsGroup("History",
                          footer: "Older clips are removed automatically. Pinned clips are kept forever and don't count toward the limit.") {
                SettingsPickerRow("Keep history for", selection: $prefs.retention) {
                    ForEach(RetentionPeriod.allCases) { period in
                        Text(period.title).tag(period)
                    }
                }
                SettingsPickerRow("Maximum clips", selection: $prefs.historyLimit) {
                    ForEach(SettingsOptions.including(prefs.historyLimit, in: SettingsOptions.historyLimits), id: \.self) { limit in
                        Text(Formatters.count(limit)).tag(limit)
                    }
                }
            }

            SettingsGroup("Capture") {
                SettingsToggleRow(title: "Images",
                                  subtitle: "Screenshots and copied pictures, up to 25 MB each.",
                                  isOn: $prefs.captureImages)
                SettingsToggleRow(title: "Recognize text in images",
                                  subtitle: "Find screenshots by the words in them. Runs entirely on this Mac.",
                                  isOn: $prefs.recognizeTextInImages)
                    .disabled(!prefs.captureImages)
                SettingsToggleRow(title: "Files",
                                  subtitle: "Remembers which files you copied in Finder.",
                                  isOn: $prefs.captureFiles)
                SettingsToggleRow(title: "Rich text",
                                  subtitle: "Keeps fonts and formatting (RTF and web formatting) for pasting into documents.",
                                  isOn: $prefs.captureRichText)
            }

            SettingsGroup {
                SettingsToggleRow(
                    title: "Pause recording",
                    subtitle: model.isCapturePaused
                        ? "Paused — nothing you copy is being saved."
                        : "Temporarily stop saving what you copy.",
                    icon: model.isCapturePaused ? "pause.fill" : "record.circle",
                    iconTint: model.isCapturePaused ? .orange : .red,
                    isOn: Binding(get: { model.isCapturePaused }, set: { model.setCapturePaused($0) })
                )
            }
            .animation(Theme.Motion.snappy, value: model.isCapturePaused)

            SettingsGroup("Storage", content: {
                SettingsStorageSummary(model: model, total: items.count, pinned: pinnedCount)
                SettingsRow("Clear history", subtitle: "Removes everything except pinned clips.") {
                    Button("Clear…") { confirmClearHistory = true }
                        .disabled(items.isEmpty || pinnedCount == items.count)
                }
                .disabled(!model.isUnlocked)
                SettingsRow("Clear everything",
                            subtitle: damagedClips > 0 ? "Removes all clips, including pinned and damaged ones."
                                                       : "Removes all clips, including pinned ones.") {
                    Button("Clear All…", role: .destructive) { confirmClearEverything = true }
                        .foregroundStyle(Theme.danger)
                        .disabled(items.isEmpty && damagedClips == 0)
                }
                .disabled(!model.isUnlocked)
            }, footer: {
                SettingsFooter(model.isUnlocked
                    ? "Clearing deletes clips from the encrypted vault on this Mac. It can't be undone. Prompts aren't affected. To make sure earlier copies of the vault on disk can't be opened either, rotate your keys afterwards (Privacy & Security)."
                    : "Unlock the vault to manage your history.")
            })
        }
        .confirmationDialog("Clear clipboard history?", isPresented: $confirmClearHistory) {
            Button("Clear History", role: .destructive) { model.clearHistory(keepPinned: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(clearHistoryMessage(total: items.count, pinned: pinnedCount))
        }
        .confirmationDialog("Clear everything?", isPresented: $confirmClearEverything) {
            Button("Clear Everything", role: .destructive) { model.clearHistory(keepPinned: false) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deletes all \(Formatters.count(items.count, unit: "clip")) from your history, including pinned ones. Your prompts are not affected.")
        }
        // A confirmation left open must not survive an (auto-)lock and then report a clear that can't happen.
        .onChange(of: model.isUnlocked) { _, unlocked in
            if !unlocked {
                confirmClearHistory = false
                confirmClearEverything = false
            }
        }
    }

    private func clearHistoryMessage(total: Int, pinned: Int) -> String {
        let start = "Deletes \(Formatters.count(total - pinned, unit: "clip")) from your history."
        switch pinned {
        case 0: return start
        case 1: return start + " Your pinned clip stays."
        default: return start + " Your \(Formatters.count(pinned)) pinned clips stay."
        }
    }
}

/// Vault size plus a proportional bar of what's in it.
private struct SettingsStorageSummary: View {
    let model: AppModel
    let total: Int
    let pinned: Int

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.m) {
            SettingsSymbolTile(systemName: "internaldrive.fill", tint: .gray, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text("Encrypted vault")
                    .font(.system(size: 13))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: Theme.Spacing.s)
            Text(Formatters.bytes(model.storageBytes))
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        guard model.isUnlocked else { return "Locked — unlock to see what's inside" }
        let clips = Formatters.count(total, unit: "clip")
        let prompts = Formatters.count(model.prompts.prompts.count, unit: "prompt")
        return pinned > 0 ? "\(clips) · \(Formatters.count(pinned)) pinned · \(prompts)" : "\(clips) · \(prompts)"
    }
}
