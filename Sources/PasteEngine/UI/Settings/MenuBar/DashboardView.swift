import AppKit
import SwiftUI

/// The dashboard that drops down from the menu bar icon (`StatusBarController` hosts it in a
/// `DashboardPanel`, 380 pt wide, as tall as its content — at most the room below the menu bar).
///
///     header      BrandMark · Paste Engine · key protection · status pill · lock / settings
///     search      clips and prompts, live (replaces everything below while typing)
///     body        today + last 7 days · needs attention · recent clips · suggestion banner ·
///                 favorite prompts — or the unlock / error card
///     footer      quick actions (Clipboard, Prompts, Library, Pause) · vault status · Quit
///
/// Renders only from `DashboardState` (cached, derived when it opens) plus cheap model flags, so a
/// hidden dashboard never re-renders on every copy. Glass sits *behind* the content, like the Quick
/// Panel, so labels keep their normal vibrancy. Header and footer always show; only the middle
/// scrolls (`DashboardState.scrollHeight`), so a short screen never cuts off the footer.
struct DashboardView: View {
    let model: AppModel
    let state: DashboardState
    /// nil in snapshots (actions are inert there).
    let controller: StatusBarController?

    @FocusState private var searchFocused: Bool
    @State private var appeared = true
    /// Scrolled to the end (the bottom fade that hints at more content goes away).
    @State private var scrolledToEnd = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: AppModel, state: DashboardState, controller: StatusBarController?) {
        self.model = model
        self.state = state
        self.controller = controller
    }

    static let cornerRadius: CGFloat = 20
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous) }
    private var overflows: Bool { state.bodyHeight > state.scrollHeight + 1 }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                DashboardHeader(model: model, state: state, controller: controller)
                DashboardSearchField(model: model, state: state, focused: $searchFocused)
            }
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { state.headerHeight = $0 }

            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    DashboardBody(model: model, state: state, controller: controller)
                        .id(Self.topID)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { state.bodyHeight = $0 }
                }
                .scrollIndicators(overflows ? .visible : .never)
                .scrollBounceBehavior(.basedOnSize)
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 4
                } action: { _, atEnd in
                    scrolledToEnd = atEnd
                }
                .mask {
                    // More below: the last rows fade out under the footer instead of being cut off.
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .black.opacity(overflows && !scrolledToEnd ? 0 : 1)],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: 28)
                    }
                }
                .onChange(of: state.openCount) { _, _ in proxy.scrollTo(Self.topID, anchor: .top) }
            }
            .frame(height: state.scrollHeight)

            DashboardFooter(model: model, state: state, controller: controller)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { state.footerHeight = $0 }
        }
        .frame(width: DashboardPanel.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background { surface }
        .clipShape(shape)
        .overlay { rim }
        .scaleEffect(appeared || reduceMotion ? 1 : 0.96, anchor: .top)
        .offset(y: appeared || reduceMotion ? 0 : -4)
        .environment(\.controlActiveState, .key)
        .tint(Theme.brand)
        // `initial`: the first open creates this view after `openCount` was raised, so a plain
        // onChange would never see it — the first drop-down must play too.
        .onChange(of: state.openCount, initial: true) { _, _ in playAppear() }
        .onChange(of: state.totalHeight) { _, _ in controller?.dashboardHeightDidChange() }
        .onChange(of: state.query) { _, _ in state.refreshResults(model) }
        .onChange(of: model.phase) { _, phase in
            if phase == .unlocked { focusSearchSoon() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("\(AppEnvironment.appName) Dashboard"))
    }

    private static let topID = "dashboard-top"

    /// Drop-down: scale 0.96 → 1 from the top edge with a short spring (the window fades in meanwhile).
    private func playAppear() {
        guard state.openCount > 0 else { return }
        searchFocused = false
        guard !reduceMotion else {
            focusSearchSoon()
            return
        }
        appeared = false
        Task { @MainActor in
            await Task.yield()
            withAnimation(.spring(duration: 0.32, bounce: 0.18)) {
                appeared = true
            } completion: {
                controller?.dashboardHeightDidChange()
            }
        }
        focusSearchSoon()
    }

    private func focusSearchSoon() {
        guard model.phase == .unlocked, state.previewPhase == nil, controller != nil else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(30))
            searchFocused = true
        }
    }

    // MARK: Surface

    private var surface: some View {
        ZStack {
            if SnapshotRunner.isEnabled {
                // Offscreen renders can't sample a backdrop for glass; approximate the frosted panel.
                shape.fill(colorScheme == .dark ? Color(white: 0.13).opacity(0.86) : Color(white: 0.985).opacity(0.86))
            } else {
                Color.clear.glassEffect(.regular, in: shape)
                shape.fill(colorScheme == .dark ? Color.black.opacity(0.30) : Color.white.opacity(0.50))
            }
            // Brand glow in the top-leading corner + a soft sheen: calm, but unmistakably ours.
            shape.fill(RadialGradient(colors: [Theme.brand.opacity(colorScheme == .dark ? 0.16 : 0.10), .clear],
                                      center: .topLeading, startRadius: 0, endRadius: 260))
            shape.fill(LinearGradient(colors: [Color.white.opacity(colorScheme == .dark ? 0.04 : 0.28), .clear],
                                      startPoint: .top, endPoint: .init(x: 0.5, y: 0.22)))
        }
    }

    private var rim: some View {
        shape
            .strokeBorder(
                LinearGradient(colors: colorScheme == .dark
                               ? [Color.white.opacity(0.24), Color.white.opacity(0.07)]
                               : [Color.black.opacity(0.08), Color.black.opacity(0.14)],
                               startPoint: .top, endPoint: .bottom),
                lineWidth: Theme.Size.hairlineWidth)
            .allowsHitTesting(false)
    }
}

// MARK: - Phase

extension DashboardState {
    /// The phase the dashboard renders (snapshots may override it).
    @MainActor
    func phase(_ model: AppModel) -> VaultPhase { previewPhase ?? model.phase }

    /// Whether the Touch ID lock is on (snapshots may override it).
    @MainActor
    func requiresUnlock(_ model: AppModel) -> Bool { previewRequireUnlock ?? model.preferences.requireUnlock }
}

// MARK: - Header

private struct DashboardHeader: View {
    let model: AppModel
    let state: DashboardState
    let controller: StatusBarController?

    var body: some View {
        let phase = state.phase(model)
        HStack(spacing: 10) {
            BrandMark(size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(AppEnvironment.appName)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Text(subtitle(phase))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: Theme.Spacing.s)
            Button {
                controller?.perform { model.windows.showSettings(pillTab(phase)) }
            } label: {
                let pill = pill(phase)
                StatusPill(text: pill.text, systemImage: pill.symbol, tint: pill.tint)
                    .contentTransition(.opacity)
                    .animation(Theme.Motion.snappy, value: pill.text)
            }
            .buttonStyle(.plain)
            .help(pillTab(phase) == .clipboard ? "Recording settings" : "Privacy & Security")
            .accessibilityHint(Text("Opens the settings behind this status"))

            HStack(spacing: 0) {
                // Only while there is something to lock: a locked vault is unlocked from the card below.
                if state.requiresUnlock(model), phase == .unlocked {
                    Button {
                        model.lock()
                    } label: {
                        Image(systemName: "lock")
                    }
                    .buttonStyle(.hoverIcon(size: 26))
                    .help("Lock Now")
                    .accessibilityLabel(Text("Lock now"))
                    .transition(.opacity)
                }
                Button {
                    controller?.perform { model.windows.showSettings() }
                } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.hoverIcon(size: 26))
                .help("Settings…  ⌘,")
                .accessibilityLabel(Text("Settings"))
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.top, 11)
        .padding(.bottom, 9)
    }

    /// Where the key lives — the one fact the pill doesn't already say (it says the state).
    private func subtitle(_ phase: VaultPhase) -> String {
        if phase == .starting { return "Opening your vault…" }
        let status = model.vaultStatus
        guard status.isPrepared else { return "Encrypted on this Mac" }
        return status.hardwareBound ? "Secure Enclave · this Mac only" : "Keychain · this Mac only"
    }

    /// "Paused" is a Clipboard setting; every vault state is explained in Privacy & Security.
    private func pillTab(_ phase: VaultPhase) -> SettingsTab {
        if case .failed = phase { return .privacy }
        return model.isCapturePaused ? .clipboard : .privacy
    }

    private func pill(_ phase: VaultPhase) -> (text: String, symbol: String, tint: Color) {
        if case .failed = phase { return ("Unavailable", "exclamationmark.triangle.fill", Theme.danger) }
        if model.isCapturePaused { return ("Paused", "pause.fill", Theme.warning) }
        switch phase {
        case .locked, .unlocking: return ("Locked", "lock.fill", Theme.warning)
        case .starting: return ("Starting", "hourglass", .gray)
        default: return ("Encrypted", "lock.shield.fill", Theme.secure)
        }
    }
}

// MARK: - Search

private struct DashboardSearchField: View {
    let model: AppModel
    let state: DashboardState
    var focused: FocusState<Bool>.Binding

    var body: some View {
        @Bindable var state = state
        let enabled = state.phase(model) == .unlocked
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("", text: $state.query, prompt: Text(enabled ? "Search clips and prompts" : "Unlock to search"))
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .focused(focused)
                .focusEffectDisabled()  // the field draws its own focus state (brand rim)
                .autocorrectionDisabled()
                .disabled(!enabled)
                .accessibilityLabel(Text("Search clips and prompts"))
            if !state.query.isEmpty {
                Button {
                    state.query = ""
                    focused.wrappedValue = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear search  Esc")
                .accessibilityLabel(Text("Clear search"))
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(shape.fill(Color.primary.opacity(focused.wrappedValue ? 0.07 : 0.055)))
        .overlay(shape.strokeBorder(focused.wrappedValue ? Theme.brand.opacity(0.45) : Theme.hairline,
                                    lineWidth: focused.wrappedValue ? 1 : Theme.Size.hairlineWidth))
        .opacity(enabled ? 1 : 0.6)
        .animation(Theme.Motion.hover, value: focused.wrappedValue)
        .animation(Theme.Motion.hover, value: state.query.isEmpty)
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }
}

// MARK: - Body (by phase / search)

private struct DashboardBody: View {
    let model: AppModel
    let state: DashboardState
    let controller: StatusBarController?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let phase = state.phase(model)
        VStack(alignment: .leading, spacing: 12) {
            switch phase {
            case .unlocked:
                if state.isSearching {
                    DashboardSearchResults(model: model, state: state, controller: controller)
                        .transition(.opacity)
                } else {
                    unlockedSections
                        .transition(.opacity)
                }
            case .locked, .unlocking:
                attention(excluding: .vaultLocked)
                DashboardUnlockCard(isUnlocking: phase == .unlocking,
                                    usesTouchID: model.vaultStatus.requiresUserPresence || state.previewPhase != nil) {
                    controller?.unlockFromDashboard()
                }
            case .failed:
                DashboardMessageCard(
                    symbol: "exclamationmark.triangle.fill", tint: Theme.danger, title: "Vault unavailable",
                    message: model.vaultStatus.isPrepared
                        ? "New copies are still saved — sealed. Paste Engine keeps retrying on its own."
                        : "Your history stays sealed. Paste Engine keeps retrying on its own.",
                    primaryTitle: "Try Again",
                    primaryAction: { Task { await model.reopenVault(interactive: true) } },
                    secondaryTitle: "Open Settings",
                    secondaryAction: { controller?.perform { model.windows.showSettings(.privacy) } })
            case .starting:
                HStack(spacing: Theme.Spacing.s) {
                    ProgressView().controlSize(.small)
                    Text("Opening your vault…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Theme.Spacing.xl)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 1)
        .padding(.bottom, 12)
        .animation(reduceMotion ? nil : Theme.Motion.snappy, value: state.isSearching)
        .animation(reduceMotion ? nil : Theme.Motion.smooth, value: phase)
    }

    @ViewBuilder
    private var unlockedSections: some View {
        VStack(alignment: .leading, spacing: 12) {
            DashboardGlance(state: state)
            attention(excluding: nil)
            DashboardRecentSection(model: model, state: state, controller: controller)
            DashboardFavoritesSection(model: model, state: state, controller: controller)
        }
    }

    /// Nothing is shown when all is well — the status pill already says so.
    @ViewBuilder
    private func attention(excluding hidden: DashboardAttention?) -> some View {
        let items = state.attention(model).filter { $0 != hidden }
        if !items.isEmpty {
            DashboardAttentionSection(model: model, items: items, controller: controller)
        }
    }
}

// MARK: - Footer

private struct DashboardFooter: View {
    let model: AppModel
    let state: DashboardState
    let controller: StatusBarController?

    var body: some View {
        let prefs = model.preferences
        let paused = model.isCapturePaused
        VStack(spacing: 0) {
            HairlineDivider()
            HStack(spacing: 6) {
                DashboardActionTile(symbol: "doc.on.clipboard", title: "Clipboard",
                                    shortcut: prefs.clipboardHotKey.displayString, tint: Theme.brand) {
                    controller?.perform { model.windows.showPanel(.clipboard) }
                }
                DashboardActionTile(symbol: "sparkles", title: "Prompts",
                                    shortcut: prefs.promptsHotKey.displayString, tint: Theme.promptAccent) {
                    controller?.perform { model.windows.showPanel(.prompts) }
                }
                DashboardActionTile(symbol: "books.vertical", title: "Library", shortcut: "⌘O", tint: .teal) {
                    controller?.perform { model.windows.showLibrary() }
                }
                DashboardActionTile(symbol: paused ? "record.circle" : "pause.circle",
                                    title: paused ? "Resume" : "Pause", shortcut: nil,
                                    tint: paused ? Theme.warning : .secondary, isActive: paused,
                                    help: paused ? "Resume recording copies" : "Pause recording copies") {
                    model.setCapturePaused(!paused)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)

            HStack(spacing: Theme.Spacing.s) {
                vaultLine
                Spacer(minLength: Theme.Spacing.s)
                DashboardFooterButton(title: "Quit", keys: "⌘Q", help: "Quit \(AppEnvironment.appName)",
                                      accessibilityTitle: "Quit \(AppEnvironment.appName)") {
                    NSApp.terminate(nil)
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.top, 4)
            .padding(.bottom, 6)
        }
    }

    /// What the vault protects right now (from the cached stats; nothing while locked).
    @ViewBuilder
    private var vaultLine: some View {
        if state.phase(model) == .unlocked, state.stats.week.count == 7 {
            let stats = state.stats
            let parts = [
                "\(Formatters.bytes(stats.storageBytes)) encrypted",
                stats.hiddenSecrets > 0 ? Formatters.count(stats.hiddenSecrets, unit: "secret") + " hidden" : nil,
                stats.autoDeletedSecrets > 0 ? "\(Formatters.count(stats.autoDeletedSecrets)) auto-deleted" : nil,
            ].compactMap { $0 }
            HStack(spacing: 5) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Theme.secure)
                    .accessibilityHidden(true)
                Text(parts.joined(separator: " · "))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .help("Secrets are hidden in lists and deleted after their time limit; everything is sealed with the vault key.")
            .accessibilityElement(children: .combine)
        }
    }
}
