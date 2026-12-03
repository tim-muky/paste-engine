import AppKit
import SwiftUI

/// Settings › Privacy & Security — the showcase: live vault status, unlock / auto-lock, secret
/// handling, excluded apps, key rotation and crypto-shred.
struct SettingsPrivacyPane: View {
    let model: AppModel

    @State private var showsExplainer: Bool
    @State private var confirmRotate = false
    @State private var showsEraseSheet = false
    @State private var isApplyingUnlock = false
    @State private var confirmRemoveUnreadable = false
    /// Switched to "Don't save" while secrets are saved: offer to delete them (never silently).
    @State private var savedSecretsToDelete: Int?

    init(model: AppModel, explainerExpanded: Bool = false) {
        self.model = model
        _showsExplainer = State(initialValue: explainerExpanded)
    }

    var body: some View {
        @Bindable var prefs = model.preferences
        let status = model.vaultStatus
        let binding = SettingsHardwareBinding(status: status, vault: model.vault)

        SettingsPane {
            // Hero + live status
            VStack(spacing: 0) {
                SettingsVaultHero(model: model, status: status)
                HairlineDivider()
                    .padding(.horizontal, Theme.Spacing.m)
                SettingsVaultStatusRows(model: model, status: status, binding: binding)
                    .padding(.vertical, Theme.Spacing.xs)
            }
            .background(SettingsGroupBackground())

            if model.unreadableRecords > 0 {
                SettingsGroup {
                    SettingsRow(
                        model.unreadableRecords == 1
                            ? "1 item couldn't be decrypted"
                            : "\(Formatters.count(model.unreadableRecords)) items couldn't be decrypted",
                        subtitle: "They may be damaged or were sealed with a different key. They stay sealed and are skipped — everything else is fine.",
                        icon: "exclamationmark.triangle.fill",
                        iconTint: .orange
                    ) {
                        Button("Remove…") { confirmRemoveUnreadable = true }
                            .disabled(!model.isUnlocked)
                    }
                }
            }

            SettingsGroup {
                SettingsProtectionExplainer(binding: binding, isExpanded: $showsExplainer)
            }

            // Unlock — the lock options only exist once Touch ID is on (like the menu bar's Lock Now),
            // instead of three dimmed rows that look broken. No tiles here: the hero carries the imagery.
            SettingsGroup("Unlock", content: {
                SettingsToggleRow(
                    title: "Require Touch ID to open history",
                    subtitle: unlockSubtitle,
                    isOn: Binding(get: { prefs.requireUnlock }, set: { setRequireUnlock($0) })
                )
                .disabled(model.isBusy || isApplyingUnlock || !model.isUnlocked)

                if prefs.requireUnlock {
                    SettingsPickerRow("Auto-lock after idle", selection: $prefs.autoLockMinutes) {
                        ForEach(SettingsOptions.including(prefs.autoLockMinutes, in: SettingsOptions.autoLockMinutes), id: \.self) { minutes in
                            Text(SettingsOptions.minutes(minutes)).tag(minutes)
                        }
                    }

                    SettingsToggleRow(title: "Lock when Mac sleeps",
                                      subtitle: "Also locks when the screen locks or you switch users.",
                                      isOn: $prefs.lockOnSleep)

                    SettingsRow("Lock the vault", subtitle: lockNowSubtitle) {
                        Button("Lock Now") { model.lock() }
                    }
                    .disabled(!model.isUnlocked)
                }
            }, footer: {
                SettingsFooter(prefs.requireUnlock
                    ? "When locked, the decryption key is wiped from memory — nobody can read your history, not even Paste Engine. New copies are still saved, sealed, and appear the next time you unlock."
                    : "Turn on Touch ID to lock the vault automatically after idle or when your Mac sleeps. Until then, it opens by itself, but only on this Mac.")
            })
            .animation(Theme.Motion.snappy, value: prefs.requireUnlock)

            // Sensitive content
            SettingsGroup("Sensitive Content",
                          footer: "\(prefs.sensitivePolicy.explanation) Paste Engine recognizes API keys, tokens, private keys, card numbers, IBANs, one-time codes and password-like text.") {
                SettingsPickerRow("When a secret is copied", selection: $prefs.sensitivePolicy) {
                    ForEach(SensitivePolicy.allCases) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                if prefs.sensitivePolicy == .expire {
                    SettingsPickerRow("Delete secrets after", selection: $prefs.sensitiveExpiryMinutes) {
                        ForEach(SettingsOptions.including(prefs.sensitiveExpiryMinutes, in: SettingsOptions.sensitiveExpiryMinutes), id: \.self) { minutes in
                            Text(SettingsOptions.minutes(minutes)).tag(minutes)
                        }
                    }
                }
                SettingsPickerRow("Clear clipboard after pasting a secret",
                                  subtitle: "Wiped from the system clipboard unless you've copied something else.",
                                  selection: $prefs.clearSensitivePasteboardAfter) {
                    ForEach(SettingsOptions.including(prefs.clearSensitivePasteboardAfter, in: SettingsOptions.clearPasteboardSeconds), id: \.self) { seconds in
                        Text(SettingsOptions.seconds(seconds)).tag(seconds)
                    }
                }
                SettingsToggleRow(title: "Ignore copies from password managers",
                                  subtitle: prefs.ignoreConcealed
                                      ? "Skips anything 1Password, Bitwarden, Passwords and others mark as private."
                                      : "Copies they mark as private are saved hidden and handled like other secrets.",
                                  isOn: $prefs.ignoreConcealed)
            }
            .animation(Theme.Motion.snappy, value: prefs.sensitivePolicy)
            .onChange(of: prefs.sensitivePolicy) { _, policy in
                // Expiry / keep changes apply by themselves; "Don't save" never deletes without asking.
                if policy == .skip, model.isUnlocked, model.savedSecretCount > 0 {
                    savedSecretsToDelete = model.savedSecretCount
                }
            }

            // Excluded apps
            SettingsGroup("Excluded Apps", footer: "Paste Engine never records what you copy in these apps.") {
                SettingsExcludedAppsList(preferences: prefs)
            }

            // Advanced
            SettingsGroup("Advanced",
                          footer: "Rotating keys is a good idea if you think a backup of your Mac fell into the wrong hands. Your history stays exactly as it is.") {
                SettingsRow(
                    "Rotate encryption keys",
                    subtitle: model.isRotatingKeys ? "Re-sealing your vault…" : "Creates a new key and re-seals every item with it.",
                    icon: "arrow.triangle.2.circlepath",
                    iconTint: .blue
                ) {
                    HStack(spacing: Theme.Spacing.s) {
                        if model.isRotatingKeys {
                            ProgressView()
                                .controlSize(.small)
                                .transition(.opacity)
                        }
                        Button("Rotate Keys…") { confirmRotate = true }
                            .disabled(model.isBusy || !model.isUnlocked)
                    }
                }
                SettingsRow(
                    "Erase vault",
                    subtitle: "Destroys the key, then every clip and prompt. Settings are kept.",
                    icon: "trash.fill",
                    iconTint: .red
                ) {
                    Button("Erase Vault…", role: .destructive) { showsEraseSheet = true }
                        .foregroundStyle(Theme.danger)
                        .disabled(model.isBusy)
                }
            }
            .animation(Theme.Motion.snappy, value: model.isBusy)
        }
        .alert("Rotate encryption keys?", isPresented: $confirmRotate) {
            Button("Rotate Keys") { Task { await model.rotateKeys() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Paste Engine creates a brand-new key\(model.vaultStatus.hardwareBound ? ", locks it to the Secure Enclave" : ""), re-encrypts every clip and prompt, and only then retires the old key. If anything goes wrong, the old key stays in charge.")
        }
        .sheet(isPresented: $showsEraseSheet) {
            SettingsEraseVaultSheet(model: model, isPresented: $showsEraseSheet)
        }
        .alert(model.unreadableRecords == 1 ? "Remove the damaged item?" : "Remove \(Formatters.count(model.unreadableRecords)) damaged items?",
               isPresented: $confirmRemoveUnreadable) {
            Button("Remove", role: .destructive) { model.removeUnreadableRecords() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They can't be opened with this vault's key, so nothing readable is lost. This can't be undone.")
        }
        .alert(savedSecretsToDelete == 1 ? "Also delete the saved secret?" : "Also delete \(Formatters.count(savedSecretsToDelete ?? 0)) saved secrets?",
               isPresented: Binding(get: { savedSecretsToDelete != nil }, set: { if !$0 { savedSecretsToDelete = nil } })) {
            Button("Delete Secrets", role: .destructive) { model.deleteSavedSecrets() }
            Button("Keep Them", role: .cancel) {}
        } message: {
            Text("New secrets won't be saved from now on. Secrets already in your history stay hidden until you delete them.")
        }
        .onChange(of: model.isUnlocked) { _, unlocked in
            if !unlocked {
                confirmRemoveUnreadable = false
                savedSecretsToDelete = nil
            }
        }
        .onDisappear { SettingsAppInfo.purge() }   // fresh names next time (apps may be installed meanwhile)
    }

    private var unlockSubtitle: String {
        if isApplyingUnlock { return "Waiting for Touch ID…" }
        if !model.isUnlocked { return "Unlock the vault to change this." }
        return "Your Mac asks for Touch ID or your password before history is decrypted."
    }

    private var lockNowSubtitle: String {
        model.isUnlocked ? "Wipes the key from memory right away." : "The vault is locked."
    }

    private func setRequireUnlock(_ enabled: Bool) {
        guard !isApplyingUnlock else { return }
        isApplyingUnlock = true
        Task {
            await model.setRequireUnlock(enabled)
            isApplyingUnlock = false
        }
    }
}

// MARK: - Hero

private struct SettingsVaultHero: View {
    let model: AppModel
    let status: VaultStatus

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.l) {
            SettingsGradientMark(
                systemName: isFailed ? "exclamationmark.shield.fill" : "lock.shield.fill",
                size: 60,
                gradient: isFailed ? SettingsGradientMark.dangerGradient : Theme.brandTileGradient
            )
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    StatusPill(text: statePill.text, systemImage: statePill.symbol, tint: statePill.tint)
                    if status.hardwareBound {
                        StatusPill(text: "Secure Enclave", systemImage: "cpu", tint: Theme.brand)
                    }
                    if status.requiresUserPresence {
                        StatusPill(text: "Touch ID", systemImage: "touchid", tint: Theme.brandSecondary)
                    }
                }
                .padding(.top, 3)
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.Spacing.l + 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { heroBackground }
        .accessibilityElement(children: .combine)
    }

    private var heroBackground: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: Theme.Radius.card, topTrailingRadius: Theme.Radius.card,
                                           style: .continuous)
        let tint = isFailed ? Theme.danger : Theme.brand
        let tint2 = isFailed ? Theme.warning : Theme.promptAccent
        return shape
            .fill(LinearGradient(colors: [tint.opacity(0.12), tint2.opacity(0.04), .clear],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(alignment: .topTrailing) {
                // Faint oversized shield watermark for depth.
                Image(systemName: isFailed ? "exclamationmark.shield.fill" : "lock.shield.fill")
                    .font(.system(size: 132, weight: .regular))
                    .foregroundStyle(tint.opacity(0.05))
                    .offset(x: 22, y: -18)
                    .accessibilityHidden(true)
            }
            .clipShape(shape)
    }

    private var isFailed: Bool {
        if case .failed = model.phase { return true }
        return false
    }

    private var title: String {
        isFailed ? "Your vault couldn't be opened" : "Your vault is encrypted"
    }

    private var subtitle: String {
        if case let .failed(message) = model.phase {
            return "\(message) Your files stay sealed. Try again, or erase the vault to start fresh."
        }
        return "Every clip and prompt is sealed individually and can only be opened on this Mac."
    }

    /// States the protection, not a lock state: without Touch ID the vault opens by itself (only on
    /// this Mac), so a green open padlock under "encrypted" would read as "not protected".
    private var statePill: (text: String, symbol: String, tint: Color) {
        switch model.phase {
        case .unlocked where !status.requiresUserPresence: ("Opens only on this Mac", "checkmark.shield.fill", Theme.secure)
        case .unlocked: ("Unlocked", "lock.open.fill", .secondary)
        case .locked: ("Locked", "lock.fill", Theme.warning)
        case .unlocking: ("Unlocking…", "lock.rotation", Theme.warning)
        case .starting: ("Starting…", "hourglass", .secondary)
        case .failed: ("Unavailable", "exclamationmark.triangle.fill", Theme.danger)
        }
    }
}

// MARK: - Status rows

private struct SettingsVaultStatusRows: View {
    let model: AppModel
    let status: VaultStatus
    let binding: SettingsHardwareBinding

    var body: some View {
        VStack(spacing: 0) {
            rows
        }
    }

    @ViewBuilder
    private var rows: some View {
        row("Encryption", symbol: "lock.fill") {
            Text(VaultStatus.algorithmDescription)
                .textSelection(.enabled)
        }
        row("Key protection", symbol: "key.fill") {
            Text(status.keyProtectionDescription)
        }
        row("Hardware-bound", symbol: "cpu") {
            switch binding {
            case .bound:
                SettingsStatusLabel("Secure Enclave", kind: .good)
            case .pending:
                // Touch ID vaults are bound at their next authenticated unlock, others on screen unlock.
                SettingsStatusLabel(status.requiresUserPresence ? "Activates at your next unlock"
                                                                : "Activates when your Mac is unlocked",
                                    kind: .neutral, symbol: "clock")
                    .help(SettingsHardwareBinding.pendingHelp)
            case .unavailable:
                SettingsStatusLabel("Not available on this Mac", kind: .attention)
            case .notSetUp:
                SettingsStatusLabel("—", kind: .neutral)
            }
        }
        row("Key fingerprint", symbol: "number") {
            Text(status.keyFingerprint)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .textSelection(.enabled)
                .help("First 8 bytes of the SHA-256 hash of your vault's public key. It changes when keys are rotated.")
        }
        row("Key created", symbol: "calendar") {
            Text(status.keyCreatedAt.map {
                $0.formatted(.dateTime.day().month(.abbreviated).year().locale(Formatters.displayLocale))
                    .replacingOccurrences(of: ".", with: "")
            } ?? "—")
        }
        // Without Touch ID the vault is always open on this Mac; the hero pill already says so, and a
        // second green "Unlocked" would only repeat it. Locked / failed states keep their buttons.
        if status.requiresUserPresence || model.phase != .unlocked {
            vaultRow
        }
    }

    private var vaultRow: some View {
        row("Vault", symbol: model.isUnlocked ? "lock.open.fill" : "lock.fill") {
            switch model.phase {
            case .unlocked:
                SettingsStatusLabel("Unlocked", kind: .good)
            case .locked:
                HStack(spacing: Theme.Spacing.s) {
                    SettingsStatusLabel("Locked", kind: .attention)
                    Button("Unlock…") { Task { await model.unlock() } }
                        .controlSize(.small)
                }
            case .unlocking:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Unlocking…").foregroundStyle(.secondary)
                }
            case .starting:
                Text("Starting…").foregroundStyle(.secondary)
            case .failed:
                HStack(spacing: Theme.Spacing.s) {
                    SettingsStatusLabel("Unavailable", kind: .bad)
                    Button("Try Again") { Task { await model.reopenVault(interactive: true) } }
                        .controlSize(.small)
                }
            }
        }
    }

    private func row<Value: View>(_ title: String, symbol: String, @ViewBuilder value: () -> Value) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            Text(title)
                .font(.system(size: 13))
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: Theme.Spacing.m)
            value()
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, Theme.Spacing.m)
        .frame(minHeight: 32)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Explainer

private struct SettingsProtectionExplainer: View {
    let binding: SettingsHardwareBinding
    @Binding var isExpanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : Theme.Motion.smooth) { isExpanded.toggle() }
            } label: {
                HStack(spacing: Theme.Spacing.m) {
                    SettingsSymbolTile(systemName: "checkmark.shield.fill", tint: .green, size: 26)
                    Text("How your data is protected")
                        .font(.system(size: 13))
                        .foregroundStyle(.primary)
                    Spacer(minLength: Theme.Spacing.s)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.horizontal, Theme.Spacing.m)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(isExpanded ? "Expanded" : "Collapsed"))

            if isExpanded {
                HairlineDivider()
                    .padding(.horizontal, Theme.Spacing.m)
                points
                    .padding(.horizontal, Theme.Spacing.m)
                    .padding(.top, Theme.Spacing.m + 2)
                    .padding(.bottom, Theme.Spacing.l)
                    .transition(.opacity)
            }
        }
        .clipped()
    }

    private var points: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m + 2) {
            point("square.stack.3d.up.fill", .indigo, "Sealed one by one",
                  "Every clip, image and prompt is encrypted on its own before it touches the disk. Copied off this Mac, the files are just noise.")
            point("cpu.fill", .blue, binding == .bound ? "Bound to this Mac's hardware" : "Protected by this Mac",
                  hardwareDetail)
            point("key.fill", .orange, "Keychain, this Mac only",
                  "The \(binding == .bound ? "wrapped " : "")key lives in your Keychain, never syncs to iCloud and can't be used while your Mac is locked.")
            point("icloud.slash.fill", .teal, "No cloud, no network",
                  "No account, no servers, no analytics. Nothing you copy ever leaves this Mac.")
            point("eye.slash.fill", .red, "Secrets hidden and auto-deleted",
                  "Passwords, API keys and card numbers are masked in the app and erased automatically.")
        }
    }

    private var hardwareDetail: String {
        switch binding {
        case .bound:
            "The vault key is wrapped by the Secure Enclave — a chip that never lets keys out. Your vault only opens here."
        case .pending:
            "Your key moves into this Mac's Secure Enclave automatically as soon as your Mac is unlocked. Until then, the Keychain protects it."
        case .unavailable:
            "This Mac has no Secure Enclave, so the key is protected by the Keychain alone."
        case .notSetUp:
            "Your vault key is created on this Mac and never leaves it."
        }
    }

    private func point(_ symbol: String, _ tint: Color, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.m) {
            IconTile(systemName: symbol, tint: tint, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Erase sheet

struct SettingsEraseVaultSheet: View {
    let model: AppModel
    @Binding var isPresented: Bool
    @State private var understood = false

    var body: some View {
        VStack(spacing: Theme.Spacing.l) {
            SettingsGradientMark(systemName: "trash.fill", size: 56, gradient: SettingsGradientMark.dangerGradient,
                                 shadowTint: Theme.danger)
                .padding(.top, Theme.Spacing.xs)

            VStack(spacing: Theme.Spacing.s) {
                Text("Erase the entire vault?")
                    .font(.title3.weight(.semibold))
                Text("Deletes the key first — every clip and prompt becomes unreadable instantly, then removes the files. This cannot be undone.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if model.vaultStatus.requiresUserPresence || model.preferences.requireUnlock {
                    Label("You'll confirm with Touch ID or your login password. Touch ID stays on for the new vault.",
                          systemImage: "touchid")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if model.isUnlocked {
                Card(padding: Theme.Spacing.m) {
                    MetadataRow("Clips", value: Formatters.count(model.clips.items.count), systemImage: "doc.on.clipboard")
                    MetadataRow("Prompts", value: Formatters.count(model.prompts.prompts.count), systemImage: "sparkles")
                    MetadataRow("Encrypted data", value: Formatters.bytes(model.storageBytes), systemImage: "internaldrive")
                }
            }

            // The vault is bound to this Mac and excluded from backups: prompts are hand-written work.
            if model.isUnlocked, !model.prompts.prompts.isEmpty {
                VStack(spacing: Theme.Spacing.s) {
                    Text("Your vault can’t be moved to another Mac. Export your prompts first if you want to keep them.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Export Prompts First…") { model.exportPrompts() }
                        .controlSize(.large)
                }
            }

            Toggle(isOn: $understood) {
                Text("I understand this can’t be undone.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: Theme.Spacing.s) {
                Button("Cancel", role: .cancel) { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.large)
                Spacer(minLength: 0)
                Button("Erase Vault", role: .destructive) {
                    isPresented = false
                    Task { await model.eraseVault() }
                }
                .buttonStyle(.filledDestructive)
                .controlSize(.large)
                .disabled(!understood)
            }
        }
        .padding(Theme.Spacing.xl)
        .frame(width: 400)
    }
}
