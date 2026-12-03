import AppKit
import CryptoKit
import SwiftUI

// Shared building blocks for Settings, Onboarding and the menu bar extra.
// Everything is prefixed `Settings…` so it never clashes with the Quick Panel / Library UI.

// MARK: - Sidebar tiles

extension SettingsTab {
    /// System-Settings-style tile color for the sidebar.
    var settingsTint: Color {
        switch self {
        case .general: Color(nsColor: .systemGray)
        case .shortcuts: .blue
        case .clipboard: .indigo
        case .privacy: .green
        case .prompts: .purple
        case .about: Color(nsColor: .systemGray)
        }
    }

    /// Filled glyph used on the white-on-color tile.
    var settingsSymbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .shortcuts: "command"
        case .clipboard: "doc.on.clipboard.fill"
        case .privacy: "lock.shield.fill"
        case .prompts: "sparkles"
        case .about: "info"
        }
    }
}

/// Small colored rounded tile with a white glyph, exactly like the icons in System Settings.
struct SettingsSymbolTile: View {
    let systemName: String
    let tint: Color
    var size: CGFloat = 20

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
        ZStack {
            shape.fill(tint.gradient)
            shape.fill(LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0)],
                                      startPoint: .top, endPoint: .center))
            Image(systemName: systemName)
                .font(.system(size: size * 0.52, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.12), radius: 0.5, y: 0.5)
        }
        .frame(width: size, height: size)
        .overlay(shape.strokeBorder(Color.black.opacity(0.06), lineWidth: 0.5))
        .accessibilityHidden(true)
    }
}

// MARK: - Brand marks

/// Brand-gradient squircle with a white SF Symbol — the hero mark for security / onboarding moments.
struct SettingsGradientMark: View {
    let systemName: String
    let size: CGFloat
    var gradient: LinearGradient = Theme.brandTileGradient
    var shadowTint: Color = Theme.hex(0x2A1F7A)
    var glyphScale: CGFloat = 0.52

    var body: some View {
        let tile = RoundedRectangle(cornerRadius: size * 0.2245, style: .continuous)
        ZStack {
            tile.fill(gradient)
            tile.fill(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0)],
                                     startPoint: .top, endPoint: .center))
            Image(systemName: systemName)
                .font(.system(size: size * glyphScale, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.white)
                .shadow(color: Theme.hex(0x1B0F5C).opacity(0.28), radius: size * 0.03, y: size * 0.015)
            tile.strokeBorder(LinearGradient(colors: [.white.opacity(0.5), .white.opacity(0.06)],
                                             startPoint: .top, endPoint: .bottom),
                              lineWidth: max(0.5, size / 48))
        }
        .frame(width: size, height: size)
        .compositingGroup()
        .shadow(color: shadowTint.opacity(0.24), radius: size * 0.08, y: size * 0.04)
        .accessibilityHidden(true)
    }

    /// Red → orange variant for failure states.
    static let dangerGradient = LinearGradient(colors: [Theme.hex(0xF0453A), Theme.hex(0xF59E0B)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// The app icon (Info.plist icon when running from the bundle), falling back to the vector BrandMark
/// sized to the macOS icon grid (824 / 1024) so both read at the same visual size.
struct SettingsAppIcon: View {
    let size: CGFloat

    var body: some View {
        Group {
            if let icon = SettingsAppIcon.bundledIcon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                BrandMark(size: size * 0.805)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(Text(AppEnvironment.appName))
    }

    @MainActor static let bundledIcon: NSImage? = {
        let info = Bundle.main.infoDictionary ?? [:]
        guard info["CFBundleIconFile"] != nil || info["CFBundleIconName"] != nil else { return nil }
        return NSApp.applicationIconImage
    }()
}

// MARK: - Status

/// Semantic state of a permission / feature, rendered as "● Allowed" style text.
enum SettingsStatusKind {
    case good, attention, bad, neutral

    var tint: Color {
        switch self {
        case .good: Theme.success
        case .attention: Theme.warning
        case .bad: Theme.danger
        case .neutral: .secondary
        }
    }

    var symbol: String {
        switch self {
        case .good: "checkmark.circle.fill"
        case .attention: "exclamationmark.circle.fill"
        case .bad: "xmark.circle.fill"
        case .neutral: "circle.dashed"
        }
    }
}

/// Inline status: tinted symbol + secondary text ("✓ Allowed").
struct SettingsStatusLabel: View {
    let text: String
    let kind: SettingsStatusKind
    /// Replaces the kind's default glyph (e.g. a clock for "happens later on its own").
    let symbol: String?

    init(_ text: String, kind: SettingsStatusKind, symbol: String? = nil) {
        self.text = text
        self.kind = kind
        self.symbol = symbol
    }

    var body: some View {
        HStack(spacing: 5) {
            Group {
                if kind == .neutral {
                    Image(systemName: symbol ?? kind.symbol)
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: symbol ?? kind.symbol)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, kind.tint)
                }
            }
            .font(.system(size: 13))
            .contentTransition(.symbolEffect(.replace))
            Text(text)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Hardware binding (shared by Settings › Privacy and Onboarding)

/// Whether the vault key is bound to this Mac's Secure Enclave, in words people can trust.
///
/// A vault created while the Mac was locked (the Secure Enclave refuses to create keys then) starts
/// Keychain-only and is re-bound automatically once the Mac is unlocked. That is `.pending` — not
/// "no Secure Enclave on this Mac", which only `.unavailable` may claim.
enum SettingsHardwareBinding: Equatable {
    /// Wrapped by a Secure Enclave key — only this Mac can open the vault.
    case bound
    /// Keychain-only for now; moves into the Secure Enclave automatically.
    case pending
    /// No usable Secure Enclave (Intel Mac without T2, VM, or Secure Enclave disabled for this vault).
    case unavailable
    /// The vault has no key yet (first launch, or it couldn't be prepared).
    case notSetUp

    @MainActor
    init(status: VaultStatus, vault: KeyVault) {
        if status.hardwareBound {
            self = .bound
        } else if !status.isPrepared {
            self = .notSetUp
        } else if Self.secureEnclaveUsable(by: vault) {
            self = .pending
        } else {
            self = .unavailable
        }
    }

    @MainActor
    init(_ model: AppModel) {
        self.init(status: model.vaultStatus, vault: model.vault)
    }

    /// Same condition KeyVault uses before (re-)binding a key to the Secure Enclave.
    @MainActor
    static func secureEnclaveUsable(by vault: KeyVault) -> Bool {
        vault.secureEnclaveAllowed && hasSecureEnclave
    }

    /// The hardware doesn't change while the app runs; ask CryptoKit once.
    @MainActor private static let hasSecureEnclave = SecureEnclave.isAvailable

    /// Hardware binding is (or is about to be) in place — headline copy may say "hardware-bound".
    var isHardwareBacked: Bool { self == .bound || self == .pending }

    /// Tooltip for the pending state.
    static let pendingHelp = "Secure Enclave keys can only be created while your Mac is unlocked. "
        + "The key is in the Keychain for now and moves to the Secure Enclave automatically."
}

// MARK: - Permissions (shared by Settings › General and Onboarding)

/// Plain-language reading of the macOS "Paste from Other Apps" setting.
struct SettingsPasteboardAccessInfo {
    let title: String
    let detail: String
    let kind: SettingsStatusKind
    let needsAction: Bool

    init(_ access: NSPasteboard.AccessBehavior) {
        switch access {
        case .alwaysAllow:
            self.init(title: "Always allowed", detail: "Paste Engine records copies without interrupting you.",
                      kind: .good, needsAction: false)
        case .alwaysDeny:
            self.init(title: "Blocked", detail: "macOS blocks Paste Engine from reading what you copy.",
                      kind: .bad, needsAction: true)
        case .ask:
            self.init(title: "Ask", detail: "macOS asks before each read — choose Always Allow.",
                      kind: .attention, needsAction: true)
        case .default:
            self.init(title: "Not set", detail: "macOS will ask the first time — choose Always Allow.",
                      kind: .neutral, needsAction: false)
        @unknown default:
            self.init(title: "Unknown", detail: "Check Paste from Other Apps in System Settings.",
                      kind: .neutral, needsAction: true)
        }
    }

    private init(title: String, detail: String, kind: SettingsStatusKind, needsAction: Bool) {
        self.title = title
        self.detail = detail
        self.kind = kind
        self.needsAction = needsAction
    }
}

// MARK: - Option lists

enum SettingsOptions {
    static let historyLimits = [100, 250, 500, 1_000, 5_000]
    static let autoLockMinutes = [0, 5, 15, 30, 60]
    static let sensitiveExpiryMinutes = [1, 5, 10, 30, 60]
    static let clearPasteboardSeconds = [0, 30, 60, 120]

    /// Ensures a stored value that isn't one of the presets still shows up in the picker.
    static func including(_ value: Int, in options: [Int]) -> [Int] {
        options.contains(value) ? options : (options + [value]).sorted()
    }

    static func minutes(_ n: Int) -> String {
        n == 0 ? "Never" : (n % 60 == 0 && n >= 60 ? (n == 60 ? "1 hour" : "\(n / 60) hours")
                            : (n == 1 ? "1 minute" : "\(n) minutes"))
    }

    static func seconds(_ n: Int) -> String {
        switch n {
        case 0: "Never"
        case ..<60: "\(n) seconds"
        case 60: "1 minute"
        default: n % 60 == 0 ? "\(n / 60) minutes" : "\(n) seconds"
        }
    }
}

// MARK: - Layout: pane, group, rows (System-Settings style, pure SwiftUI)

/// Scrolling detail column with a readable max width.
struct SettingsPane<Content: View>: View {
    @ViewBuilder let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                content()
            }
            .padding(.horizontal, Theme.Spacing.xl)
            .padding(.top, 10)   // clear of the top fade at rest
            .padding(.bottom, Theme.Spacing.xxl)
            .frame(maxWidth: 660)
            .frame(maxWidth: .infinity)
        }
        .mask {
            // Soft top edge where content slides under the transparent titlebar.
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: 10)
                Color.black
            }
        }
    }
}

/// Big tile + title + one-line description at the top of a pane.
struct SettingsPaneHeader: View {
    let tab: SettingsTab
    let description: String

    var body: some View {
        HStack(spacing: Theme.Spacing.m + 2) {
            SettingsSymbolTile(systemName: tab.settingsSymbol, tint: tab.settingsTint, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(tab.title)
                    .font(.system(size: 20, weight: .bold))
                Text(description)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, Theme.Spacing.xs)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Grouped box of rows with an optional header above and footer below, separated by inset hairlines.
struct SettingsGroup<Content: View, Footer: View>: View {
    let title: String?
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    init(_ title: String? = nil, @ViewBuilder content: @escaping () -> Content,
         @ViewBuilder footer: @escaping () -> Footer) {
        self.title = title
        self.content = content
        self.footer = footer
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.leading, Theme.Spacing.xs)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) {
                Group(subviews: content()) { subviews in
                    ForEach(Array(subviews.enumerated()), id: \.element.id) { index, subview in
                        if index > 0 {
                            HairlineDivider()
                                .padding(.horizontal, Theme.Spacing.m)
                        }
                        subview
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SettingsGroupBackground())
            footer()
                .padding(.horizontal, Theme.Spacing.xs)
                .padding(.top, 1)
        }
    }
}

extension SettingsGroup where Footer == EmptyView {
    init(_ title: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title, content: content, footer: { EmptyView() })
    }
}

extension SettingsGroup where Footer == SettingsFooter {
    init(_ title: String? = nil, footer: String, @ViewBuilder content: @escaping () -> Content) {
        self.init(title, content: content, footer: { SettingsFooter(footer) })
    }
}

/// Fill + hairline of a settings group box (lighter than the window in light mode, raised in dark).
struct SettingsGroupBackground: View {
    var cornerRadius: CGFloat = Theme.Radius.card

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(SettingsColors.groupFill)
            .overlay(shape.strokeBorder(Theme.hairline, lineWidth: Theme.Size.hairlineWidth))
    }
}

enum SettingsColors {
    /// Group box fill: a quiet gray in light mode, a gentle lift in dark mode (Tahoe grouped style).
    static let groupFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.05)
            : NSColor.black.withAlphaComponent(0.035)
    })

    /// Sidebar column fill.
    static let sidebarFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.035)
            : NSColor.black.withAlphaComponent(0.025)
    })
}

/// One row: optional colored tile, title + subtitle, trailing accessory (control / status).
struct SettingsRow<Accessory: View>: View {
    let title: String
    let subtitle: String?
    let subtitleTint: Color?
    let icon: String?
    let iconTint: Color
    let singleLineSubtitle: Bool
    @ViewBuilder let accessory: () -> Accessory

    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, subtitle: String? = nil, subtitleTint: Color? = nil, icon: String? = nil,
         iconTint: Color = .gray, singleLineSubtitle: Bool = false,
         @ViewBuilder accessory: @escaping () -> Accessory) {
        self.title = title
        self.subtitle = subtitle
        self.subtitleTint = subtitleTint
        self.icon = icon
        self.iconTint = iconTint
        self.singleLineSubtitle = singleLineSubtitle
        self.accessory = accessory
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            if let icon {
                SettingsSymbolTile(systemName: icon, tint: iconTint, size: 26)
                    .saturation(isEnabled ? 1 : 0.2)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(isEnabled ? .primary : .secondary)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(subtitleTint ?? .secondary)
                        .lineLimit(singleLineSubtitle ? 1 : nil)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: !singleLineSubtitle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            accessory()
                .fixedSize()
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, subtitle == nil ? 8 : 9)
        .frame(minHeight: 40)
        .accessibilityElement(children: .contain)
    }
}

extension SettingsRow where Accessory == EmptyView {
    init(_ title: String, subtitle: String? = nil, icon: String? = nil, iconTint: Color = .gray) {
        self.init(title, subtitle: subtitle, icon: icon, iconTint: iconTint) { EmptyView() }
    }
}

/// Row with a trailing switch.
struct SettingsToggleRow: View {
    let title: String
    var subtitle: String? = nil
    var icon: String? = nil
    var iconTint: Color = .gray
    @Binding var isOn: Bool

    var body: some View {
        SettingsRow(title, subtitle: subtitle, icon: icon, iconTint: iconTint) {
            Toggle(title, isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
    }
}

/// Row with a trailing pop-up menu.
struct SettingsPickerRow<Value: Hashable, Options: View>: View {
    let title: String
    var subtitle: String? = nil
    @Binding var selection: Value
    @ViewBuilder let options: () -> Options

    init(_ title: String, subtitle: String? = nil, selection: Binding<Value>,
         @ViewBuilder options: @escaping () -> Options) {
        self.title = title
        self.subtitle = subtitle
        self._selection = selection
        self.options = options
    }

    var body: some View {
        SettingsRow(title, subtitle: subtitle) {
            Picker(title, selection: $selection, content: options)
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
        }
    }
}

// MARK: - Footer text

/// Group footer in plain, friendly language (secondary, wraps, never truncates).
struct SettingsFooter: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineSpacing(1)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
