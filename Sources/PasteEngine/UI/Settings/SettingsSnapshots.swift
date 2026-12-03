import AppKit
import SwiftUI

/// Settings, Onboarding and menu bar screens for `--snapshot` (see `SnapshotRunner`).
@MainActor
enum SettingsSnapshots {
    static func shots(_ model: AppModel) -> [SnapshotShot] {
        var shots: [SnapshotShot] = SettingsTab.allCases.map { tab in
            SnapshotShot(name: "settings-\(tab.rawValue)", size: NSSize(width: 760, height: 560),
                         prepare: { model.navigation.settingsTab = tab }) {
                AnyView(SettingsView(model: model))
            }
        }
        shots.append(component("settings-privacy-explainer", NSSize(width: 544, height: 1100)) {
            SettingsPrivacyPane(model: model, explainerExpanded: true)
        })
        shots.append(component("settings-erase-vault", NSSize(width: 400, height: 470), cornerRadius: 12) {
            SettingsEraseVaultSheet(model: model, isPresented: .constant(true))
        })
        // The whole Prompts pane (the backups group sits below the fold of `settings-prompts`).
        shots.append(component("settings-prompts-full", NSSize(width: 544, height: 810)) {
            SettingsPromptsPane(model: model)
        })
        // A throwaway key, generated for the shot only (never enabled, never stored).
        let sample = BackupRecoveryKey.generate()
        shots.append(component("settings-recovery-key", NSSize(width: 440, height: 410), cornerRadius: 12) {
            SettingsRecoveryKeySheet(model: model,
                                     key: SettingsRecoveryKey(display: sample.displayString, fingerprint: sample.fingerprint)) { _ in }
        })

        for page in OnboardingPage.allCases {
            let name = page == .welcome ? "onboarding" : "onboarding-\(page.snapshotName)"
            shots.append(SnapshotShot(name: name, size: NSSize(width: 560, height: 620)) {
                AnyView(OnboardingView(model: model, startPage: page))
            })
        }

        // Menu bar dashboard: drops down from the icon; each shot is as tall as its content.
        shots.append(dashboard("dashboard", model) { $0.previewAttention = [] })
        shots.append(dashboard("dashboard-search", model) { state in
            state.previewAttention = []
            state.query = "notes"
            state.refreshResults(model)
            state.selection = 0
        })
        shots.append(dashboard("dashboard-attention", model) { state in
            state.previewAttention = [.clipboardBlocked, .accessibility,
                                      .shortcutConflict([model.preferences.clipboardHotKey.displayString])]
        })
        shots.append(dashboard("dashboard-locked", model) { state in
            state.previewPhase = .locked
            state.previewAttention = []
            state.previewRequireUnlock = true  // the vault can only be locked with the Touch ID lock on
            state.dropDerivedData()
        })
        // A short screen (e.g. 1280 × 720 with the Dock): only the middle scrolls, the footer stays.
        shots.append(dashboard("dashboard-short", model, availableHeight: 520) { state in
            state.previewAttention = [.clipboardBlocked, .accessibility]
        })
        // Settings › General when macOS hides the icon (full menu bar / behind the notch).
        shots.append(component("settings-menubar-hidden", NSSize(width: 544, height: 132), cornerRadius: 12) {
            SettingsGroup(footer: "When the icon is hidden, open Paste Engine from Spotlight or press \(model.preferences.clipboardHotKey.displayString).") {
                SettingsMenuBarIconRow(model: model, previewHidden: true)
            }
            .padding(Theme.Spacing.l)
        })
        // The menu bar icon itself: every state magnified 4×, and at real size in mock menu bars.
        shots.append(SnapshotShot(name: "menubar-icon", size: NSSize(width: 640, height: 484), host: .panel, cornerRadius: 16) {
            AnyView(StatusItemIconPreview())
        })
        return shots
    }

    /// A dashboard shot whose window is as tall as the dashboard's content (at most `availableHeight`,
    /// the room below the menu bar on the screen it pretends to be on).
    private static func dashboard(_ name: String, _ model: AppModel, availableHeight: CGFloat = 820,
                                  configure: @escaping @MainActor (DashboardState) -> Void) -> SnapshotShot {
        let state = DashboardState()
        var shot = SnapshotShot(name: name, size: NSSize(width: DashboardPanel.width, height: availableHeight),
                                host: .panel, cornerRadius: DashboardView.cornerRadius) {
            state.refresh(model)
            state.availableHeight = availableHeight
            configure(state)
            return AnyView(DashboardView(model: model, state: state, controller: nil))
        }
        shot.fittedHeight = { state.totalHeight > 1 ? state.totalHeight : nil }
        return shot
    }

    private static func component<V: View>(_ name: String, _ size: NSSize, cornerRadius: CGFloat = 16,
                                           @ViewBuilder _ content: @escaping @MainActor () -> V) -> SnapshotShot {
        SnapshotShot(name: name, size: size, host: .panel, cornerRadius: cornerRadius) {
            AnyView(content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Color(nsColor: .windowBackgroundColor)))
        }
    }
}

private extension OnboardingPage {
    var snapshotName: String {
        switch self {
        case .welcome: "welcome"
        case .privacy: "privacy"
        case .permissions: "permissions"
        case .shortcuts: "shortcuts"
        }
    }
}

// MARK: - Menu bar icon preview

/// Reviewer sheet for the status item icon: each variant drawn at 4× on light and dark menu bar
/// strips, then at its real 18 pt size between system-style neighbours (plain and highlighted, as
/// when the dashboard is open), and finally the @1x (non-Retina) pixels, magnified with hard edges.
/// The images are the app's real template images, tinted like macOS does.
private struct StatusItemIconPreview: View {
    private let frames: [(String, StatusItemIcon.Variant, CGFloat)] = [
        ("Normal", .normal, 0), ("Capture pulse", .normal, 1), ("Paused", .paused, 0),
        ("Locked", .locked, 0), ("Failed", .failed, 0),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                BrandMark(size: 22)
                Text("Menu bar icon")
                    .font(.system(size: 14, weight: .semibold))
                Text("template image · 18 pt · drawn in code")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            strip(dark: false)
            strip(dark: true)
            HStack(spacing: 10) {
                pixelStrip(dark: false)
                pixelStrip(dark: true)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func strip(dark: Bool) -> some View {
        let ink: Color = dark ? .white : .black
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(frames, id: \.0) { frame in
                    VStack(spacing: 6) {
                        Image(nsImage: StatusItemIcon.image(frame.1, pulse: frame.2))
                            .renderingMode(.template)
                            .resizable()
                            .frame(width: 72, height: 72)
                            .foregroundStyle(ink)
                        Text(frame.0)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(ink.opacity(0.6))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            // Real size in a menu bar, next to system items; then highlighted (dashboard open).
            HStack(spacing: 14) {
                Spacer(minLength: 0)
                ForEach(Array(frames.enumerated()), id: \.offset) { _, frame in
                    menuBarIcon(frame.1, pulse: frame.2, ink: ink, highlighted: false)
                }
                menuBarIcon(.normal, pulse: 0, ink: ink, highlighted: true)
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
                Image(systemName: "magnifyingglass")
                Image(systemName: "switch.2")
                Text("Tue 20 Oct  9:41")
                    .font(.system(size: 13, weight: .medium))
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(ink)
            .padding(.horizontal, 12)
            .frame(height: 24)
            .background(dark ? Color(white: 0.12).opacity(0.92) : Color(white: 0.97).opacity(0.92))
        }
        .padding(.top, 14)
        .padding(.bottom, 0)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(dark ? LinearGradient(colors: [Color(red: 0.16, green: 0.17, blue: 0.27), Color(red: 0.26, green: 0.17, blue: 0.33)],
                                            startPoint: .topLeading, endPoint: .bottomTrailing)
                           : LinearGradient(colors: [Color(red: 0.80, green: 0.85, blue: 0.97), Color(red: 0.93, green: 0.85, blue: 0.96)],
                                            startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// What a non-Retina display shows: the 18 × 18 pixel bitmap, magnified 3× without smoothing.
    private func pixelStrip(dark: Bool) -> some View {
        let ink: Color = dark ? .white : .black
        return VStack(alignment: .leading, spacing: 6) {
            Text("@1x pixels · 3×")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(ink.opacity(0.6))
            HStack(spacing: 6) {
                ForEach(frames, id: \.0) { frame in
                    if let pixels = Self.hardPixels(frame.1, pulse: frame.2, magnification: 3) {
                        Image(nsImage: pixels)
                            .renderingMode(.template)
                            .frame(width: 54, height: 54)
                            .foregroundStyle(ink)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(dark ? Color(white: 0.2) : Color(white: 0.95)))
    }

    /// The @1x bitmap blown up by `magnification` with nearest-neighbour pixels, at 2 px per point so a
    /// @2x render shows it 1 : 1 (SwiftUI would smooth a scaled template image).
    private static func hardPixels(_ variant: StatusItemIcon.Variant, pulse: CGFloat, magnification: Int) -> NSImage? {
        guard let source = StatusItemIcon.bitmap(variant, pulse: pulse, scale: 1),
              let sourceRep = source.representations.first as? NSBitmapImageRep,
              let sourceData = sourceRep.bitmapData else { return nil }
        let side = sourceRep.pixelsWide
        let block = magnification * 2   // device pixels per source pixel at @2x
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side * block, pixelsHigh: side * block,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let data = rep.bitmapData else { return nil }
        // Copy every source pixel into a block × block square (rows run top-down in both bitmaps).
        for y in 0..<(side * block) {
            for x in 0..<(side * block) {
                let from = (y / block) * sourceRep.bytesPerRow + (x / block) * 4
                let to = y * rep.bytesPerRow + x * 4
                for channel in 0..<4 { data[to + channel] = sourceData[from + channel] }
            }
        }
        rep.size = NSSize(width: side * magnification, height: side * magnification)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        image.isTemplate = true
        return image
    }

    private func menuBarIcon(_ variant: StatusItemIcon.Variant, pulse: CGFloat, ink: Color, highlighted: Bool) -> some View {
        Image(nsImage: StatusItemIcon.image(variant, pulse: pulse))
            .renderingMode(.template)
            .foregroundStyle(ink)
            .frame(width: 18, height: 18)
            .padding(.horizontal, highlighted ? 5 : 0)
            .padding(.vertical, highlighted ? 2 : 0)
            .background {
                if highlighted { Capsule().fill(ink.opacity(0.16)) }
            }
    }
}
