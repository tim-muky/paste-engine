import SwiftUI

// MARK: - Header (search + tabs)

/// 56 pt header: magnifier, large light search field with clear button, Clipboard | Prompts tabs.
struct QuickPanelHeader: View {
    let controller: QuickPanelController
    var focus: FocusState<QuickPanelFocus?>.Binding

    private var model: AppModel { controller.model }
    private var state: QuickPanelState { controller.state }

    var body: some View {
        @Bindable var state = state
        let isLocked = model.phase != .unlocked
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)

            TextField("", text: $state.query, prompt: Text(placeholder))
                .textFieldStyle(.plain)
                .font(Theme.Typography.searchField)
                .focused(focus, equals: .search)
                .focusEffectDisabled()
                .disabled(isLocked)
                .autocorrectionDisabled()
                .accessibilityLabel(Text(placeholder))

            if !state.query.isEmpty {
                Button {
                    state.query = ""
                    controller.requestFocus(.search)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help("Clear search  Esc")
                .accessibilityLabel(Text("Clear search"))
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }

            SegmentedTabs(
                selection: Binding(get: { state.tab }, set: { controller.switchTab(to: $0) }),
                items: [
                    (PanelTab.clipboard, PanelTab.clipboard.title, PanelTab.clipboard.systemImage),
                    (PanelTab.prompts, PanelTab.prompts.title, PanelTab.prompts.systemImage),
                ]
            )
            .fixedSize()
            .help("Switch with ⇥")
        }
        .padding(.leading, QuickPanelMetrics.contentInset)
        .padding(.trailing, 13)
        .frame(height: Theme.Size.panelHeader)
        .animation(Theme.Motion.hover, value: state.query.isEmpty)
    }

    private var placeholder: String {
        if model.phase != .unlocked { return "Vault locked" }
        return state.tab == .clipboard ? "Search clipboard…" : "Search prompts…"
    }
}

// MARK: - Chip bar (filters + vault status)

/// 34 pt row: filter chips for the current tab and the vault status. ← / → (empty search) step
/// through the filters. Clipboard chips scroll sideways if ever crowded; prompt chips adapt to the
/// width (collections that don't fit move into a "More" menu chip), so no chip is ever cut off.
struct QuickPanelChipBar: View {
    let controller: QuickPanelController

    private var model: AppModel { controller.model }
    private var state: QuickPanelState { controller.state }

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            if model.phase == .unlocked {
                Group {
                    switch state.tab {
                    case .clipboard: clipRow
                    case .prompts: promptRow
                    }
                }
                .help("Switch filters with ← →")
            } else {
                Spacer(minLength: 0)
            }
            statusPill
                .padding(.trailing, 14)
        }
        .frame(height: Theme.Size.chipBar)
        .padding(.bottom, 4)
    }

    // MARK: Clipboard

    private var clipRow: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 6) { clipChips }
                    .padding(.horizontal, QuickPanelMetrics.containerInset)
                    .frame(height: Theme.Size.chipBar)
            }
            .scrollIndicators(.never)
            .quickPanelTrailingOverflowFade()
            .padding(.trailing, 6)  // a scrolled-off chip never touches the status pill
            .onChange(of: state.clipFilter) { _, filter in
                controller.animate(Theme.Motion.smooth) { proxy.scrollTo(Self.chipID(filter), anchor: .center) }
            }
        }
    }

    @ViewBuilder
    private var clipChips: some View {
        ForEach(controller.clipFilters) { filter in
            FilterChip(
                title: filter.title,
                systemImage: filter == .all ? nil : filter.systemImage,
                isSelected: state.clipFilter == filter,
                tint: filter == .sensitive ? .red : Theme.brand
            ) {
                controller.animate(Theme.Motion.snappy) { state.clipFilter = filter }
            }
            .id(Self.chipID(filter))
        }
    }

    private static func chipID(_ filter: ClipFilter) -> String { "clip-\(filter.rawValue)" }

    // MARK: Prompts

    private var promptRow: some View {
        QuickPanelPromptFilterRow(collections: model.prompts.collections, selection: state.promptFilter) { filter in
            controller.animate(Theme.Motion.snappy) { state.promptFilter = filter }
        }
    }

    // MARK: Status

    @ViewBuilder
    /// Also a way into the matching settings (Privacy & Security, or Clipboard while paused), like
    /// the menu bar's status pill.
    private var statusPill: some View {
        Button {
            model.windows.showSettings(model.phase == .unlocked && model.isCapturePaused ? .clipboard : .privacy)
        } label: {
            statusPillLabel
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .pointerStyle(.link)
        .help(statusHelp)
        .accessibilityHint(Text("Opens Settings"))
    }

    private var statusPillLabel: some View {
        Group {
            switch model.phase {
            case .locked, .unlocking:
                StatusPill(text: "Locked", systemImage: "lock.fill", tint: Theme.warning)
            case .failed:
                StatusPill(text: "Unavailable", systemImage: "exclamationmark.triangle.fill", tint: Theme.danger)
            case .starting:
                StatusPill(text: "Starting", systemImage: "hourglass", tint: .secondary)
            case .unlocked:
                if model.isCapturePaused {
                    StatusPill(text: "Paused", systemImage: "pause.fill", tint: .secondary)
                } else {
                    StatusPill(text: "Encrypted", systemImage: "lock.shield.fill", tint: Theme.secure)
                }
            }
        }
    }

    private var statusHelp: String {
        let status = model.vaultStatus
        var lines = [VaultStatus.algorithmDescription, status.keyProtectionDescription]
        if !status.keyFingerprint.isEmpty { lines.append("Key \(status.keyFingerprint)") }
        if model.isCapturePaused { lines.insert("Recording is paused", at: 0) }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Prompt filter row

/// All · Favorites · Recent · (#tag) | collections — sized to the space it gets: as many collections
/// inline as fit, the rest behind a trailing "More" menu chip (never a chip cut off under the status
/// pill). When the active collection is one of the hidden ones, the menu chip shows it, selected.
struct QuickPanelPromptFilterRow: View {
    let collections: [PromptCollection]
    let selection: PromptFilter
    let select: (PromptFilter) -> Void

    /// More than this many inline collections never fit the panel; capping keeps the layout pass cheap.
    static let maxInlineCollections = 8

    var body: some View {
        let maxInline = min(collections.count, Self.maxInlineCollections)
        // Outside any ScrollView on purpose: a horizontal scroll view proposes unlimited width, and
        // ViewThatFits would then always pick the widest candidate.
        ViewThatFits(in: .horizontal) {
            ForEach(Array(stride(from: maxInline, through: 0, by: -1)), id: \.self) { inline in
                row(inline: inline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(inline: Int) -> some View {
        HStack(spacing: 6) {
            FilterChip(title: "All", isSelected: selection == .all, tint: Theme.promptAccent) { select(.all) }
            FilterChip(title: "Favorites", systemImage: "star.fill", isSelected: selection == .favorites,
                       tint: .orange) { select(.favorites) }
            FilterChip(title: "Recent", systemImage: "clock", isSelected: selection == .recent,
                       tint: Theme.promptAccent) { select(.recent) }
            if case let .tag(tag) = selection {
                FilterChip(title: "#\(tag)", systemImage: "xmark", isSelected: true, tint: Theme.promptAccent) {
                    select(.all)
                }
                .help("Clear #\(tag)")
            }
            if !collections.isEmpty {
                Rectangle()
                    .fill(Theme.hairlineStrong)
                    .frame(width: 0.5, height: 14)
                    .padding(.horizontal, 2)
            }
            ForEach(collections.prefix(inline)) { collection in
                FilterChip(title: collection.name, systemImage: collection.systemImage,
                           isSelected: selection == .collection(collection.id), tint: collection.color.color) {
                    select(.collection(collection.id))
                }
            }
            if inline < collections.count {
                QuickPanelOverflowChip(title: inline == 0 ? "Collections" : "More",
                                       collections: Array(collections.dropFirst(inline)),
                                       selection: selection) { select(.collection($0)) }
            }
        }
        .padding(.horizontal, QuickPanelMetrics.containerInset)
        .fixedSize(horizontal: true, vertical: false)
        .frame(height: Theme.Size.chipBar)
    }
}

/// Filter chip with a menu of collections ("More ▾"). Looks like `FilterChip`; shows the active
/// collection (name, symbol, color) when it is in its menu.
struct QuickPanelOverflowChip: View {
    let title: String
    let collections: [PromptCollection]
    let selection: PromptFilter
    let select: (UUID) -> Void
    @State private var isHovered = false

    var body: some View {
        let active = collections.first { selection == .collection($0.id) }
        let tint = active?.color.color ?? Theme.promptAccent
        let shape = Capsule(style: .continuous)
        Menu {
            ForEach(collections) { collection in
                Toggle(isOn: Binding(get: { selection == .collection(collection.id) },
                                     set: { _ in select(collection.id) })) {
                    Label(collection.name, systemImage: collection.systemImage)
                }
            }
        } label: {
            HStack(spacing: 5) {
                if let active {
                    Image(systemName: active.systemImage)
                        .font(.system(size: 11, weight: .semibold))
                        .symbolRenderingMode(.hierarchical)
                        .imageScale(.small)
                }
                Text(active?.name ?? title)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .opacity(0.8)
            }
            .font(Theme.Typography.chip)
            .foregroundStyle(active != nil ? tint : (isHovered ? Color.primary : Color.secondary))
            .padding(.horizontal, 10)
            .frame(height: Theme.Size.chipHeight)
            .background {
                shape.fill(active != nil ? tint.opacity(0.16) : (isHovered ? Theme.hoverFill : Theme.subtleFill))
            }
            .overlay {
                shape.strokeBorder(active != nil ? tint.opacity(0.32) : Color.primary.opacity(isHovered ? 0.08 : 0.05),
                                   lineWidth: 0.5)
            }
            .contentShape(shape)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .focusEffectDisabled()
        .onHover { hovering in withAnimation(Theme.Motion.hover) { isHovered = hovering } }
        .help(collections.map(\.name).joined(separator: ", "))
        .accessibilityLabel(Text(active.map { "Collection \($0.name)" } ?? "More collections"))
        .accessibilityAddTraits(active != nil ? .isSelected : [])
    }
}
