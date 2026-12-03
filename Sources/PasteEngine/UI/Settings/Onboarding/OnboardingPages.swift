import AppKit
import SwiftUI

// MARK: - 1 · Welcome

struct OnboardingWelcomePage: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            OnboardingFloatingIcon(size: 116)
                .padding(.bottom, Theme.Spacing.xl)

            OnboardingHeadline(
                title: AppEnvironment.appName,
                subtitle: "Your clipboard and AI prompts — encrypted on this Mac."
            )
            .padding(.bottom, Theme.Spacing.xl + Theme.Spacing.xs)

            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                OnboardingFeatureRow(symbol: "doc.on.clipboard.fill", tint: .indigo,
                                     title: "Every copy, instantly searchable",
                                     detail: "Text, links, images and files — find anything in a keystroke.")
                OnboardingFeatureRow(symbol: "sparkles", tint: .purple,
                                     title: "Prompts with smart variables",
                                     detail: "Fill in the blanks, then paste or send to your AI app.")
                OnboardingFeatureRow(symbol: "lock.shield.fill", tint: .green,
                                     title: SettingsHardwareBinding(model) == .unavailable
                                        ? "Sealed with strong encryption"
                                        : "Sealed with hardware-bound encryption",
                                     detail: "Only this Mac can open your history. Nothing leaves it.")
            }
            .padding(.horizontal, Theme.Spacing.xl)
            .padding(.vertical, Theme.Spacing.l + 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onboardingGlassCard(cornerRadius: 20)
            Spacer(minLength: 0)
        }
    }
}

private struct OnboardingFeatureRow: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: Theme.Spacing.m + 2) {
            IconTile(systemName: symbol, tint: tint, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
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

/// App icon with a gentle float and an occasional shine sweep (static with Reduce Motion).
private struct OnboardingFloatingIcon: View {
    let size: CGFloat

    @State private var isFloating = false
    @State private var shinePhase: CGFloat = -1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            OnboardingGlow(size: size * 2.1)
                .scaleEffect(isFloating ? 1.04 : 0.96)
            SettingsAppIcon(size: size)
                .overlay {
                    // Diagonal light band, clipped to the icon's own silhouette.
                    LinearGradient(colors: [.white.opacity(0), .white.opacity(0.42), .white.opacity(0)],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: size * 0.35, height: size * 1.6)
                        .rotationEffect(.degrees(24))
                        .offset(x: shinePhase * size * 0.95)
                        .blendMode(.plusLighter)
                        .mask { SettingsAppIcon(size: size) }
                        .allowsHitTesting(false)
                }
                .shadow(color: Theme.hex(0x2A1F7A).opacity(0.28), radius: 18, y: 10)
                .offset(y: isFloating ? -5 : 3)
        }
        .frame(width: size, height: size)
        .task {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 3.2).repeatForever(autoreverses: true)) { isFloating = true }
            try? await Task.sleep(for: .seconds(1.2))
            while !Task.isCancelled {
                var reset = Transaction()
                reset.disablesAnimations = true
                withTransaction(reset) { shinePhase = -1 }
                try? await Task.sleep(for: .milliseconds(60))   // let the reset render first
                withAnimation(.easeInOut(duration: 1.1)) { shinePhase = 1 }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}

// MARK: - Hero mark

/// Brand-gradient squircle with a soft glow — the art at the top of pages 2–4.
private struct OnboardingHeroMark: View {
    let systemName: String
    var size: CGFloat = 76

    var body: some View {
        ZStack {
            OnboardingGlow(size: size * 2.2)
            SettingsGradientMark(systemName: systemName, size: size)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - 2 · Privacy

struct OnboardingPrivacyPage: View {
    let model: AppModel

    var body: some View {
        let status = model.vaultStatus
        let binding = SettingsHardwareBinding(status: status, vault: model.vault)
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            OnboardingHeroMark(systemName: "lock.shield.fill")
                .padding(.bottom, Theme.Spacing.xl)

            OnboardingHeadline(
                title: "Private by design",
                subtitle: "Everything you copy is sealed in an encrypted vault the moment it's saved, with a key that never leaves this Mac."
            )
            .padding(.bottom, Theme.Spacing.xl)

            VStack(spacing: 0) {
                OnboardingStatusRow(symbol: "cpu", title: "Hardware-bound") {
                    switch binding {
                    case .bound:
                        SettingsStatusLabel("Secure Enclave", kind: .good)
                    case .pending:
                        SettingsStatusLabel("Activating…", kind: .neutral, symbol: "clock")
                            .help(SettingsHardwareBinding.pendingHelp)
                    case .unavailable:
                        SettingsStatusLabel("Keychain only", kind: .attention)
                    case .notSetUp:
                        SettingsStatusLabel("Setting up…", kind: .neutral)
                    }
                }
                HairlineDivider()
                OnboardingStatusRow(symbol: "lock.fill", title: "Encryption") {
                    Text(VaultStatus.algorithmDescription)
                        .foregroundStyle(.secondary)
                }
                HairlineDivider()
                OnboardingStatusRow(symbol: "key.fill", title: "Key") {
                    Text(status.keyProtectionDescription)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.xs)
            .onboardingGlassCard(cornerRadius: 18)
            .padding(.bottom, Theme.Spacing.l)

            Label("Nothing ever leaves your Mac.", systemImage: "icloud.slash.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.secure)
                .padding(.horizontal, Theme.Spacing.m)
                .frame(height: 28)
                .background(Capsule(style: .continuous).fill(Theme.secure.opacity(0.12)))
                .overlay(Capsule(style: .continuous).strokeBorder(Theme.secure.opacity(0.22), lineWidth: 0.5))
            Spacer(minLength: 0)
        }
    }
}

private struct OnboardingStatusRow<Value: View>: View {
    let symbol: String
    let title: String
    @ViewBuilder let value: () -> Value

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(title)
                .font(.system(size: 13, weight: .medium))
            Spacer(minLength: Theme.Spacing.m)
            value()
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(height: 40)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 3 · Permissions

struct OnboardingPermissionsPage: View {
    let model: AppModel
    let onSkip: () -> Void

    var body: some View {
        let pasteboard = SettingsPasteboardAccessInfo(model.pasteboardAccess)
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            OnboardingHeroMark(systemName: "hand.raised.fill")
                .padding(.bottom, Theme.Spacing.xl)
            OnboardingHeadline(
                title: "Two quick permissions",
                subtitle: "So Paste Engine can paste for you and keep your history. You can change these anytime."
            )
            .padding(.bottom, Theme.Spacing.xl + Theme.Spacing.xs)

            VStack(spacing: Theme.Spacing.m) {
                OnboardingPermissionCard(
                    symbol: "accessibility", tint: .blue,
                    title: "Paste into any app",
                    detail: "Allow Accessibility so a picked item lands right where you were typing.",
                    isGranted: model.isAccessibilityTrusted
                ) {
                    VStack(alignment: .trailing, spacing: 6) {
                        Button("Allow Accessibility") { model.requestAccessibility() }
                            .buttonStyle(.filledBrand)
                        Button("Open System Settings") { model.openAccessibilitySettings() }
                            .buttonStyle(.brandLink)
                            .font(.system(size: 11))
                    }
                }

                OnboardingPermissionCard(
                    symbol: "doc.on.clipboard.fill", tint: .indigo,
                    title: "Read what you copy",
                    detail: pasteboard.kind == .good
                        ? "Paste Engine can record copies without interrupting you."
                        : "When macOS asks, choose Always Allow.",
                    isGranted: pasteboard.kind == .good
                ) {
                    VStack(alignment: .trailing, spacing: 6) {
                        SettingsStatusLabel(pasteboard.title, kind: pasteboard.kind)
                            .font(.system(size: 12))
                        Button("Open Privacy Settings") { model.openPastePrivacySettings() }
                            .buttonStyle(.brandLink)
                            .font(.system(size: 11))
                    }
                }
            }

            Button("Skip for Now", action: onSkip)
                .buttonStyle(.brandLink(tint: .secondary))
                .font(.system(size: 12))
                .padding(.top, Theme.Spacing.l)
            Spacer(minLength: 0)
        }
    }
}

private struct OnboardingPermissionCard<Actions: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    let isGranted: Bool
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.m + 2) {
            IconTile(systemName: symbol, tint: tint, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                // Each piece carries its own transition so the checkmark draws itself in when granted.
                if isGranted {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 22))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Theme.success)
                        .transition(.symbolEffect(.drawOn))
                    Text("Allowed")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.success)
                        .transition(.opacity.combined(with: .offset(x: -6)))
                } else {
                    actions()
                        .transition(.opacity)
                }
            }
            .fixedSize()
        }
        .padding(Theme.Spacing.l)
        .frame(maxWidth: .infinity)
        .onboardingGlassCard(cornerRadius: 18)
        .animation(.snappy(duration: 0.35), value: isGranted)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - 4 · Shortcuts

struct OnboardingShortcutsPage: View {
    let model: AppModel

    @State private var loginItem = SettingsLoginItemState.current()

    var body: some View {
        let prefs = model.preferences
        let loginProblem = loginItem.problem
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            OnboardingHeroMark(systemName: "command")
                .padding(.bottom, Theme.Spacing.xl)
            OnboardingHeadline(
                title: "Ready when you are",
                subtitle: "Two shortcuts to remember. They work in every app, even in full screen."
            )
            .padding(.bottom, Theme.Spacing.xl + Theme.Spacing.xs)

            HStack(spacing: Theme.Spacing.m) {
                OnboardingShortcutCard(keys: prefs.clipboardHotKey.keyCaps, symbol: "doc.on.clipboard.fill",
                                       tint: .indigo, title: "Clipboard history",
                                       detail: "Everything you copied")
                OnboardingShortcutCard(keys: prefs.promptsHotKey.keyCaps, symbol: "sparkles",
                                       tint: .purple, title: "Prompts",
                                       detail: "Your AI prompt library")
            }
            .padding(.bottom, Theme.Spacing.m)

            HStack(spacing: Theme.Spacing.m + 2) {
                SettingsSymbolTile(systemName: "power", tint: .green, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Open at login")
                        .font(.system(size: 13, weight: .semibold))
                    // The switch shows macOS's real login-item state; when it can't follow the
                    // user's choice, say why right here (onboarding has no error banner).
                    Text(loginProblem?.message ?? "Starts quietly in the menu bar, so no copy is missed.")
                        .font(.system(size: 12))
                        .foregroundStyle(loginProblem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.warning))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Theme.Spacing.s)
                SettingsLoginItemControls(model: model, state: $loginItem)
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.m + 2)
            .onboardingGlassCard(cornerRadius: 18)
            .animation(Theme.Motion.snappy, value: loginProblem)
            .trackingLoginItem($loginItem)

            HStack(spacing: 6) {
                Image(systemName: "menubar.arrow.up.rectangle")
                Text("Paste Engine lives in your menu bar.")
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(.top, Theme.Spacing.l)
            Spacer(minLength: 0)
        }
    }
}

private struct OnboardingShortcutCard: View {
    let keys: [String]
    let symbol: String
    let tint: Color
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: Theme.Spacing.l) {
            HStack(spacing: 6) {
                ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                    OnboardingKeyCap(label: key)
                }
            }
            VStack(spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tint)
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                }
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, Theme.Spacing.xl)
        .padding(.horizontal, Theme.Spacing.m)
        .frame(maxWidth: .infinity)
        .onboardingGlassCard(cornerRadius: 18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(title): \(keys.map(KeyCap.spokenName(for:)).joined(separator: " "))"))
    }
}

/// Big physical-looking keycap for the onboarding shortcut cards.
private struct OnboardingKeyCap: View {
    let label: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Text(label)
            .font(.system(size: 19, weight: .medium, design: .rounded))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, label.count > 1 ? 10 : 0)
            .frame(minWidth: 44, minHeight: 44)
            .background {
                ZStack {
                    // Key "depth": a darker base peeking out under the cap.
                    shape.fill(Color.primary.opacity(colorScheme == .dark ? 0.30 : 0.14))
                        .offset(y: 2)
                    shape.fill(colorScheme == .dark ? Color(white: 0.26) : Color.white)
                    shape.fill(LinearGradient(colors: [.white.opacity(colorScheme == .dark ? 0.06 : 0), .clear],
                                              startPoint: .top, endPoint: .bottom))
                }
            }
            .overlay(shape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10), lineWidth: 0.5))
            .padding(.bottom, 2)
    }
}
