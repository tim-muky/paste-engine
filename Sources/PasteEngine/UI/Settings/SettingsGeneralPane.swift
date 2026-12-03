import AppKit
import SwiftUI

/// Settings › General: startup, pasting, permissions, Quick Panel behavior.
struct SettingsGeneralPane: View {
    let model: AppModel

    @State private var loginItem = SettingsLoginItemState.current()

    var body: some View {
        @Bindable var prefs = model.preferences
        let loginProblem = loginItem.problem

        SettingsPane {
            SettingsPaneHeader(tab: .general, description: "Startup, pasting and how the Quick Panel behaves.")

            SettingsGroup(footer: "When the icon is hidden, open Paste Engine from Spotlight or press \(prefs.clipboardHotKey.displayString).") {
                // Shows what macOS will really do at login, not just the stored preference.
                SettingsRow(
                    "Open at login",
                    subtitle: loginProblem?.message ?? "Starts quietly in the menu bar, so your history never has gaps.",
                    subtitleTint: loginProblem == nil ? nil : Theme.warning
                ) {
                    SettingsLoginItemControls(model: model, state: $loginItem)
                        .controlSize(.small)
                }
                .animation(Theme.Motion.snappy, value: loginProblem)
                SettingsMenuBarIconRow(model: model)
            }
            .trackingLoginItem($loginItem)

            SettingsGroup("Pasting") {
                SettingsToggleRow(
                    title: "Paste directly into the active app",
                    subtitle: "Picked items land right where you were typing.",
                    isOn: $prefs.autoPaste
                )
                SettingsToggleRow(
                    title: "Paste as plain text by default",
                    subtitle: "Drops fonts, colors and links. Images and files still paste as themselves; ⇧↩ pastes with formatting.",
                    isOn: $prefs.pastePlainTextByDefault
                )
            }

            // Both rows carry a tile, so their titles line up (rows in one group either all have a
            // tile or none do).
            SettingsGroup("Permissions",
                          footer: "Accessibility is only needed to paste for you. macOS also asks before an app reads what you copy — Always Allow lets Paste Engine keep your history without interrupting you. Everything it reads stays encrypted on this Mac.") {
                SettingsAccessibilityRow(model: model)
                SettingsPasteboardAccessRow(model: model)
            }

            SettingsGroup("Quick Panel") {
                SettingsToggleRow(
                    title: "Reset panel when opened",
                    subtitle: "Clears the search and starts on Clipboard every time.",
                    isOn: $prefs.panelResetsOnOpen
                )
                SettingsToggleRow(
                    title: "Play sounds",
                    subtitle: "A soft pop when something is pasted.",
                    isOn: $prefs.playSounds
                )
                SettingsAIPickerRow(selection: $prefs.defaultAITarget, title: "Open prompts in")
            }
        }
    }
}

// MARK: - Menu bar icon row

/// "Show menu bar icon", plus what macOS really does with it: when the menu bar is too full (on a
/// MacBook the icon then sits behind the camera notch) it says so and offers to move the icon next
/// to the system items.
struct SettingsMenuBarIconRow: View {
    let model: AppModel
    /// Snapshots only: render the "hidden by a full menu bar" state.
    var previewHidden = false

    var body: some View {
        @Bindable var prefs = model.preferences
        let hidden = prefs.showMenuBarIcon && (model.isMenuBarIconObscured || previewHidden)
        SettingsRow(
            "Show menu bar icon",
            subtitle: hidden
                ? "Hidden — the menu bar is full. ⌘-drag other icons out of the way, or press \(prefs.clipboardHotKey.displayString)."
                : "Click it for your dashboard; right-click for quick actions.",
            subtitleTint: hidden ? Theme.warning : nil
        ) {
            HStack(spacing: Theme.Spacing.s) {
                if hidden {
                    Button("Move Next to Clock") { model.statusBar?.moveNextToSystemItems() }
                        .controlSize(.small)
                        .help("Places the icon right beside the system icons, where a full menu bar hides it last")
                        .transition(.opacity)
                }
                Toggle("Show menu bar icon", isOn: $prefs.showMenuBarIcon)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
        }
        .animation(Theme.Motion.snappy, value: hidden)
    }
}

// MARK: - Accessibility row

/// Live Accessibility status with one-click fixes. Flips to "Allowed" the moment the user grants it
/// (AppModel polls while untrusted). Stays enabled when direct pasting is off — granting it early is
/// harmless — but then reads as optional instead of as a warning.
struct SettingsAccessibilityRow: View {
    let model: AppModel

    var body: some View {
        let trusted = model.isAccessibilityTrusted
        let needed = model.preferences.autoPaste
        SettingsRow(
            "Accessibility",
            subtitle: subtitle(trusted: trusted, needed: needed),
            subtitleTint: trusted || !needed ? nil : Theme.warning,
            icon: "accessibility",
            iconTint: .blue
        ) {
            if trusted {
                SettingsStatusLabel("Allowed", kind: .good)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            } else {
                HStack(spacing: Theme.Spacing.s) {
                    Button("Open System Settings") { model.openAccessibilitySettings() }
                        .buttonStyle(.brandLink)
                        .font(.system(size: 11))
                    Button("Allow…") { model.requestAccessibility() }
                        .controlSize(.small)
                }
                .transition(.opacity)
            }
        }
        .animation(Theme.Motion.snappy, value: trusted)
    }

    private func subtitle(trusted: Bool, needed: Bool) -> String {
        if trusted { return "Lets Paste Engine press ⌘V when pasting directly into the active app." }
        if needed { return "Not allowed yet — you'll press ⌘V yourself." }
        return "Only needed to paste directly into the active app."
    }
}

// MARK: - Clipboard access row

struct SettingsPasteboardAccessRow: View {
    let model: AppModel

    var body: some View {
        let info = SettingsPasteboardAccessInfo(model.pasteboardAccess)
        SettingsRow("Paste from other apps", subtitle: info.detail, icon: "doc.on.clipboard.fill", iconTint: .indigo) {
            HStack(spacing: Theme.Spacing.s) {
                if info.needsAction {
                    Button("Open Privacy Settings") { model.openPastePrivacySettings() }
                        .controlSize(.small)
                }
                SettingsStatusLabel(info.title, kind: info.kind)
            }
        }
        .animation(Theme.Motion.snappy, value: info.title)
    }
}

// MARK: - AI target picker

struct SettingsAIPickerRow: View {
    @Binding var selection: AITarget
    var title = "Open prompts in"

    var body: some View {
        SettingsPickerRow(title, subtitle: SettingsAIPickerRow.destination(for: selection), selection: $selection) {
            ForEach(AITarget.allCases) { target in
                Label(target.title, systemImage: target.systemImage)
                    .tag(target)
            }
        }
    }

    /// "Opens the Claude app" / "Opens gemini.google.com in your browser".
    @MainActor
    static func destination(for target: AITarget) -> String {
        if let bundleID = target.bundleIdentifier,
           NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil {
            return "Opens the \(target.title) app and pastes for you."
        }
        let host = target.webURL.host()?.replacingOccurrences(of: "www.", with: "") ?? target.title
        return "Opens \(host) in your browser."
    }
}
