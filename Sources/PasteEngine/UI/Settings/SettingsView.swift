import AppKit
import SwiftUI

/// Settings window (760 × 560, min 680 × 480) in the System Settings layout: a full-height sidebar of
/// `SettingsTab`s with colored tiles (traffic lights in its corner, transparent titlebar) and a
/// scrolling detail column of grouped rows. Selection is bound to `model.navigation.settingsTab`.
///
/// Built from plain SwiftUI (not NavigationSplitView / Form): the offscreen `--snapshot` QA pipeline
/// renders split views, List/Form and toolbar-backed scroll views as black or empty, so this keeps the
/// window pixel-verifiable while using native controls (switches, pop-ups, buttons) throughout.
struct SettingsView: View {
    let model: AppModel
    /// Errors are shown by whichever window is in front (Settings or Library), never by both.
    @Environment(\.appearsActive) private var appearsActive

    init(model: AppModel) {
        self.model = model
    }

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(model: model)
                .frame(width: 220)

            SettingsDetail(model: model, tab: model.navigation.settingsTab)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .background(SettingsWindowConfigurator(movableByBackground: false))
        .ignoresSafeArea(.container, edges: .top)
        .toolbar(removing: .title)
        .navigationTitle("Settings")
        .tint(Theme.brand)
        .frame(minWidth: 680, minHeight: 480)
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { model.lastError != nil && appearsActive },
                // Hidden because another window came to the front ≠ dismissed: keep the error for later.
                set: { if !$0, appearsActive { model.lastError = nil } }
            )
        ) {
            Button("OK", role: .cancel) { model.lastError = nil }
        } message: {
            Text(model.lastError ?? "")
        }
    }
}

// MARK: - Sidebar

/// Full-height sidebar (traffic lights sit in its top corner): brand header row, then one row per
/// tab. ↑ / ↓ move the selection when the sidebar has focus.
private struct SettingsSidebar: View {
    let model: AppModel
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selectionNamespace

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            SettingsSidebarHeader(model: model)
                .padding(.horizontal, Theme.Spacing.s)
                .padding(.bottom, Theme.Spacing.m)

            ForEach(SettingsTab.allCases) { tab in
                SettingsSidebarRow(
                    tab: tab,
                    isSelected: model.navigation.settingsTab == tab,
                    namespace: selectionNamespace
                ) {
                    select(tab)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.top, 46)   // clears the traffic lights
        .padding(.bottom, Theme.Spacing.m)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(SettingsColors.sidebarFill)
        .overlay(alignment: .trailing) { HairlineDivider(axis: .vertical) }
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onAppear { isFocused = true }
        .onMoveCommand { direction in
            let tabs = SettingsTab.allCases
            guard let index = tabs.firstIndex(of: model.navigation.settingsTab) else { return }
            switch direction {
            case .up where index > 0: select(tabs[index - 1])
            case .down where index < tabs.count - 1: select(tabs[index + 1])
            default: break
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Settings sections"))
    }

    private func select(_ tab: SettingsTab) {
        guard model.navigation.settingsTab != tab else { return }
        withAnimation(Theme.Motion.respecting(reduceMotion: reduceMotion, Theme.Motion.selection)) {
            model.navigation.settingsTab = tab
        }
    }
}

private struct SettingsSidebarRow: View {
    let tab: SettingsTab
    let isSelected: Bool
    let namespace: Namespace.ID
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                SettingsSymbolTile(systemName: tab.settingsSymbol, tint: tab.settingsTint, size: 22)
                Text(tab.title)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(height: 32)
            .background {
                if isSelected {
                    SelectionHighlight(cornerRadius: 9)
                        .matchedGeometryEffect(id: "settings-sidebar-selection", in: namespace)
                } else if isHovered {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.hoverFill)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering in withAnimation(Theme.Motion.hover) { isHovered = hovering } }
        .accessibilityLabel(Text(tab.title))
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }
}

/// "Account row" at the top of the sidebar: brand mark, name and the live vault state.
private struct SettingsSidebarHeader: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            BrandMark(size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(AppEnvironment.appName)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Image(systemName: state.symbol)
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(state.tint)
                    Text(state.text)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var state: (text: String, symbol: String, tint: Color) {
        if model.isCapturePaused, model.phase == .unlocked { return ("Recording paused", "pause.fill", .secondary) }
        switch model.phase {
        case .starting: return ("Starting…", "hourglass", .secondary)
        case .unlocked: return ("Vault encrypted", "lock.shield.fill", Theme.secure)
        case .locked, .unlocking: return ("Vault locked", "lock.fill", Theme.warning)
        case .failed: return ("Vault unavailable", "exclamationmark.triangle.fill", Theme.danger)
        }
    }
}

// MARK: - Window chrome

/// Makes the host window's titlebar transparent (no separator, no visible title) so content runs to
/// the top edge like System Settings. The window keeps its title for the Window menu / Mission Control.
struct SettingsWindowConfigurator: NSViewRepresentable {
    var movableByBackground: Bool

    func makeNSView(context: Context) -> SettingsWindowConfiguratorView {
        let view = SettingsWindowConfiguratorView()
        view.movableByBackground = movableByBackground
        return view
    }

    func updateNSView(_ nsView: SettingsWindowConfiguratorView, context: Context) {}
}

final class SettingsWindowConfiguratorView: NSView {
    var movableByBackground = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, window.styleMask.contains(.titled) else { return }
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.titleVisibility = .hidden
        if movableByBackground { window.isMovableByWindowBackground = true }
    }
}

// MARK: - Detail

private struct SettingsDetail: View {
    let model: AppModel
    let tab: SettingsTab

    var body: some View {
        Group {
            switch tab {
            case .general: SettingsGeneralPane(model: model)
            case .shortcuts: SettingsShortcutsPane(model: model)
            case .clipboard: SettingsClipboardPane(model: model)
            case .privacy: SettingsPrivacyPane(model: model)
            case .prompts: SettingsPromptsPane(model: model)
            case .about: SettingsAboutPane(model: model)
            }
        }
        .id(tab)   // fresh scroll position per pane
        .transition(.opacity)
        // The scroll view must start below the 32 pt titlebar band (the pane adds its own inset).
        .padding(.top, 34)
    }
}
