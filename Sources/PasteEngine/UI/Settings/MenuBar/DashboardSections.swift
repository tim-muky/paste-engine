import AppKit
import SwiftUI

// MARK: - At a glance

/// One row, two equal-height tiles: Today, and the last seven days with a labelled bar per day.
struct DashboardGlance: View {
    let state: DashboardState

    var body: some View {
        let stats = state.stats
        // Fixed vertically: the row is as tall as its taller tile, and both tiles fill that height.
        HStack(spacing: 8) {
            DashboardStatTile(symbol: "doc.on.clipboard.fill", tint: Theme.brand, title: "Today",
                              value: stats.today, unit: stats.today == 1 ? "clip" : "clips",
                              detail: todayDetail)
                .frame(width: Self.todayWidth)
            DashboardStatTile(symbol: "chart.bar.fill", tint: Theme.brandSecondary, title: "Last 7 Days",
                              value: stats.weekTotal, unit: stats.weekTotal == 1 ? "clip" : "clips",
                              detail: weekDetail(stats)) {
                DashboardWeekChart(days: stats.week)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("At a glance"))
    }

    /// Two fifths of the 352 pt content column (less the spacing); the week tile takes the rest.
    static let todayWidth: CGFloat = 136

    private var todayDetail: String {
        guard let latest = state.recent.first else { return "Nothing copied yet" }
        return "Last copy \(RelativeTime.ago(latest.lastUsedAt))"
    }

    private func weekDetail(_ stats: DashboardStats) -> String {
        if stats.weekTotal == 0 { return "No copies yet" }
        let average = Double(stats.weekTotal) / 7
        return average >= 1 ? "≈ \(Int(average.rounded())) a day" : "Under 1 a day"
    }
}

/// Title, value (+ unit) and a detail line on fixed line heights, so neighbouring tiles share their
/// baselines; the tile fills the row's height. An optional accessory sits to the right of value + detail.
private struct DashboardStatTile<Accessory: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let value: Int
    let unit: String?
    let detail: String
    @ViewBuilder var accessory: () -> Accessory

    init(symbol: String, tint: Color, title: String, value: Int, unit: String?, detail: String,
         @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() }) {
        self.symbol = symbol
        self.tint = tint
        self.title = title
        self.value = value
        self.unit = unit
        self.detail = detail
        self.accessory = accessory
    }

    static var valueHeight: CGFloat { 26 }
    static var detailHeight: CGFloat { 14 }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(height: 15)
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(Formatters.count(value))
                            .font(.system(size: 21, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText(value: Double(value)))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        if let unit {
                            Text(unit)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(height: Self.valueHeight, alignment: .bottomLeading)
                    Text(detail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(height: Self.detailHeight, alignment: .leading)
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                accessory()
            }
        }
        .padding(.horizontal, 11)
        .padding(.top, 7)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
            shape.fill(Theme.cardFill)
                .overlay(shape.fill(LinearGradient(colors: [tint.opacity(0.07), .clear],
                                                   startPoint: .topLeading, endPoint: .bottomTrailing)))
                .overlay(shape.strokeBorder(Theme.hairline, lineWidth: Theme.Size.hairlineWidth))
        }
        .accessibilityElement(children: .combine)
    }
}

/// Seven bars (oldest → today) on a linear scale, each with its weekday initial underneath; today in
/// brand colour, the other days neutral. Empty days are a flat stub, any copy gets at least a short bar.
struct DashboardWeekChart: View {
    let days: [DashboardStats.Day]

    static let barAreaHeight: CGFloat = 24
    static let columnWidth: CGFloat = 15

    var body: some View {
        let peak = days.map(\.count).max() ?? 0
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(days) { day in
                VStack(spacing: 2) {
                    bar(day, peak: peak)
                        .frame(height: Self.barAreaHeight, alignment: .bottom)
                    Text(day.label)
                        .font(.system(size: 10, weight: day.isToday ? .bold : .medium, design: .rounded))
                        .foregroundStyle(day.isToday ? AnyShapeStyle(Theme.brand) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                        .frame(height: 12)
                }
                .frame(width: Self.columnWidth)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Copies per day"))
        .accessibilityValue(Text(accessibilitySummary))
    }

    @ViewBuilder
    private func bar(_ day: DashboardStats.Day, peak: Int) -> some View {
        let height = DashboardStats.barHeight(day.count, peak: peak, maxHeight: Self.barAreaHeight)
        let shape = RoundedRectangle(cornerRadius: day.count == 0 ? 1 : 2, style: .continuous)
        Group {
            if day.isToday, day.count > 0 {
                shape.fill(Theme.brandGradient)
            } else if day.count > 0 {
                shape.fill(Color.secondary)
            } else {
                shape.fill(Color.secondary.opacity(0.35))
            }
        }
        .frame(width: 7, height: height)
    }

    private var accessibilitySummary: String {
        days.map { day in
            let name = day.isToday ? "today" : day.start.formatted(.dateTime.weekday(.wide))
            return "\(name) \(day.count)"
        }.joined(separator: ", ")
    }
}

// MARK: - Needs attention

struct DashboardAttentionSection: View {
    let model: AppModel
    let items: [DashboardAttention]
    let controller: StatusBarController?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            DashboardSectionHeader(title: "Needs Attention", count: items.count)
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { HairlineDivider(inset: 10) }
                    row(item)
                }
            }
            .background {
                let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
                shape.fill(Theme.warning.opacity(0.06))
                    .overlay(shape.strokeBorder(Theme.warning.opacity(0.20), lineWidth: Theme.Size.hairlineWidth))
            }
        }
    }

    /// The severity colour stays on the icon; every fix button is the same calm brand button (a red
    /// button reads as "destructive", which a fix never is).
    @ViewBuilder
    private func row(_ item: DashboardAttention) -> some View {
        let info = describe(item)
        HStack(spacing: 10) {
            IconTile(systemName: info.symbol, tint: info.tint, size: 26)
            Text(info.title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .help(info.help)
            Spacer(minLength: Theme.Spacing.s)
            Button(info.action) { info.perform() }
                .buttonStyle(.subtle(tint: Theme.brand))
                .controlSize(.small)
                .help(info.help)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .accessibilityElement(children: .contain)
    }

    private struct Info {
        let symbol: String
        let tint: Color
        let title: String
        let help: String
        let action: String
        let perform: () -> Void
    }

    /// Every title states what is the case; the button says what fixes it.
    private func describe(_ item: DashboardAttention) -> Info {
        switch item {
        case .clipboardBlocked:
            return Info(symbol: "hand.raised.fill", tint: Theme.danger, title: "Clipboard access is blocked",
                        help: "macOS denies Paste Engine access to what you copy, so nothing is recorded.",
                        action: "Open Settings") { model.openPastePrivacySettings() }
        case .recordingPaused:
            return Info(symbol: "pause.circle.fill", tint: Theme.warning, title: "Recording is paused",
                        help: "Copies aren't recorded until you resume.", action: "Resume") {
                model.setCapturePaused(false)
            }
        case .vaultLocked:
            return Info(symbol: "lock.fill", tint: Theme.warning, title: "Vault is locked",
                        help: "Your history stays sealed until you unlock.", action: "Unlock") {
                controller?.unlockFromDashboard()
            }
        case .accessibility:
            return Info(symbol: "accessibility", tint: .blue, title: "Accessibility access is off",
                        help: "Without it, picked items are copied and you press ⌘V yourself.", action: "Allow…") {
                model.requestAccessibility()
            }
        case let .shortcutConflict(keys):
            let list = keys.joined(separator: " and ")
            return Info(symbol: "command", tint: Theme.warning,
                        title: "\(list) \(keys.count == 1 ? "is" : "are") taken by another app",
                        help: "Choose a different shortcut in Settings › Shortcuts.", action: "Change") {
                controller?.perform { model.windows.showSettings(.shortcuts) }
            }
        case .secureEnclavePending:
            return Info(symbol: "cpu", tint: .teal, title: "Secure Enclave isn't active yet",
                        help: "The vault key is bound to this Mac's Secure Enclave as soon as your Mac is unlocked.",
                        action: "Details") {
                controller?.perform { model.windows.showSettings(.privacy) }
            }
        }
    }
}

// MARK: - Recent clips

struct DashboardRecentSection: View {
    let model: AppModel
    let state: DashboardState
    let controller: StatusBarController?

    var body: some View {
        let clips = state.visibleRecent(model)
        VStack(alignment: .leading, spacing: 4) {
            DashboardSectionHeader(title: "Recent") {
                if !clips.isEmpty {
                    Button("Show All") { controller?.perform { model.windows.showLibrary(.clipboard(.all)) } }
                        .buttonStyle(.brandLink)
                        .font(.system(size: 11, weight: .medium))
                }
            }
            if clips.isEmpty {
                VStack(spacing: 5) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 18, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(Theme.brand)
                    Text("Nothing copied yet")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("Copy anything — it shows up here, encrypted.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Theme.Spacing.m)
                .cardBackground(cornerRadius: 13)
            } else {
                DashboardRecentList(model: model, state: state, controller: controller, clips: clips,
                                    viewportRows: state.recentViewportRows(model))
                    .padding(.horizontal, -4)
            }
            if state.suggestionCount > 0 {
                DashboardSuggestionBanner(count: state.suggestionCount) {
                    controller?.perform { model.windows.showLibrary(.suggestions) }
                }
                .padding(.top, 4)
            }
        }
        .animation(Theme.Motion.selection, value: state.selection)
    }
}

/// The recent clips in a fixed-height viewport (five rows, or three when space is tight) that scrolls
/// with the trackpad or mouse wheel, follows ↑ ↓ and fades at an edge while more clips lie beyond it.
struct DashboardRecentList: View {
    let model: AppModel
    let state: DashboardState
    let controller: StatusBarController?
    let clips: [ClipItem]
    let viewportRows: Int

    static let rowHeight: CGFloat = 36
    static let rowSpacing: CGFloat = 1

    @State private var edges = Edges(top: true, bottom: false)

    private struct Edges: Equatable {
        var top: Bool
        var bottom: Bool
    }

    private var scrolls: Bool { clips.count > viewportRows }

    private var viewportHeight: CGFloat {
        let rows = CGFloat(min(clips.count, viewportRows))
        return rows * Self.rowHeight + max(0, rows - 1) * Self.rowSpacing
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: Self.rowSpacing) {
                    ForEach(Array(clips.enumerated()), id: \.element.id) { index, clip in
                        DashboardClipRow(clip: clip, isSelected: !state.isSearching && state.selection == index,
                                         pickTitle: DashboardPick.title(for: clip, state: state),
                                         onPick: { controller?.pick(.init(kind: .clip(clip))) },
                                         onCopy: { controller?.copyItem(.init(kind: .clip(clip))) },
                                         onPin: { model.togglePin(clip) })
                            .id(clip.id)
                    }
                }
            }
            .frame(height: viewportHeight)
            .scrollIndicators(scrolls ? .automatic : .never)
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: Edges.self) { geometry in
                Edges(top: geometry.contentOffset.y <= 2,
                      bottom: geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 2)
            } action: { _, newEdges in
                edges = newEdges
            }
            .mask { fadeMask }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Recent clips"))
            .onChange(of: state.selection) { _, selection in
                // ↑ ↓ walk the whole list: keep the selected row in view (minimal scroll).
                guard !state.isSearching, let selection, clips.indices.contains(selection) else { return }
                withAnimation(Theme.Motion.selection) { proxy.scrollTo(clips[selection].id) }
            }
            .onChange(of: state.openCount) { _, _ in
                if let first = clips.first { proxy.scrollTo(first.id, anchor: .top) }
            }
        }
    }

    /// Rows fade out at an edge only while more clips lie beyond it.
    private var fadeMask: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(scrolls && !edges.top ? 0 : 1), .black],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 12)
            Color.black
            LinearGradient(colors: [.black, .black.opacity(scrolls && !edges.bottom ? 0 : 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 18)
        }
    }
}

/// What ↩ / a click does with a pick — the same words as the Quick Panel's footer.
enum DashboardPick {
    @MainActor
    static func title(for clip: ClipItem, state: DashboardState) -> String {
        state.hasPasteTarget ? "Paste" : "Copy"
    }

    @MainActor
    static func title(for prompt: Prompt, state: DashboardState) -> String {
        if needsFill(prompt) { return "Fill In" }
        return state.hasPasteTarget ? "Paste" : "Copy"
    }

    static func needsFill(_ prompt: Prompt) -> Bool {
        PromptTemplate.variables(in: prompt.body).contains { !$0.isBuiltin }
    }
}

/// One clip: thumbnail (with app badge), title (secrets: their kind + Hidden), source app, and a fixed
/// trailing slot — the time (and a pin) at rest, Copy and Pin while hovered — so the title never
/// re-truncates. Clicking the row does what ↩ does (paste into the app you were in, or copy).
struct DashboardClipRow: View {
    let clip: ClipItem
    var isSelected: Bool
    /// "Paste" or "Copy" (no app to paste into).
    var pickTitle: String
    let onPick: () -> Void
    var onCopy: (() -> Void)?
    var onPin: (() -> Void)?

    @State private var isHovered = false
    private static let trailingWidth: CGFloat = 48

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onPick) {
                HStack(spacing: 10) {
                    ClipThumbnail(item: clip, size: 26)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 5) {
                            Text(ClipText.title(for: clip))
                                .font(.system(size: 12.5))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            if let kind = clip.sensitiveKind {
                                InlineBadge(ClipText.hiddenBadge, tint: kind.tint, systemImage: "eye.slash")
                            }
                        }
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(pickTitle == "Paste" ? "Paste into the app you were using" : "Copy to the clipboard")
            .accessibilityLabel(Text(accessibilityTitle))
            .accessibilityHint(Text(pickTitle == "Paste" ? "Pastes into the app you were using" : "Copies to the clipboard"))
            .accessibilityAction(named: Text("Copy")) { (onCopy ?? onPick)() }
            .modifier(PinAccessibilityAction(isPinned: clip.isPinned, onPin: onPin))

            trailing
                .frame(width: Self.trailingWidth, alignment: .trailing)
        }
        .padding(.leading, 6)
        .padding(.trailing, 6)
        .frame(height: 36)
        .hoverHighlight(cornerRadius: Theme.Radius.row, isSelected: isSelected)
        .onHover { hovering in withAnimation(Theme.Motion.hover) { isHovered = hovering } }
    }

    @ViewBuilder
    private var trailing: some View {
        if isHovered, onCopy != nil || onPin != nil {
            HStack(spacing: 0) {
                if let onCopy {
                    Button(action: onCopy) { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.hoverIcon(size: 24))
                        .help("Copy")
                        .accessibilityHidden(true)  // the row's own "Copy" action covers it
                }
                if let onPin {
                    Button(action: onPin) { Image(systemName: clip.isPinned ? "pin.slash" : "pin") }
                        .buttonStyle(.hoverIcon(size: 24))
                        .help(clip.isPinned ? "Unpin" : "Pin")
                        .accessibilityHidden(true)
                }
            }
            .transition(.opacity)
        } else {
            HStack(spacing: 4) {
                if clip.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityLabel(Text("Pinned"))
                }
                Text(RelativeTime.short(clip.lastUsedAt))
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityHidden(true)
            }
            .transition(.opacity)
        }
    }

    private var subtitle: String {
        let app = ClipActions.sourceAppName(of: clip)
        if let detail = ClipText.rowDetail(for: clip), clip.isSensitive { return "\(app) · \(detail)" }
        return app
    }

    private var accessibilityTitle: String {
        if let kind = clip.sensitiveKind { return "\(kind.label), hidden, from \(ClipActions.sourceAppName(of: clip))" }
        return "\(ClipText.title(for: clip)), from \(ClipActions.sourceAppName(of: clip)), \(RelativeTime.ago(clip.lastUsedAt))"
    }
}

/// "Pin" / "Unpin" as a VoiceOver action (the hover button is mouse-only).
private struct PinAccessibilityAction: ViewModifier {
    let isPinned: Bool
    let onPin: (() -> Void)?

    func body(content: Content) -> some View {
        if let onPin {
            content.accessibilityAction(named: Text(isPinned ? "Unpin" : "Pin")) { onPin() }
        } else {
            content
        }
    }
}

private struct DashboardSuggestionBanner: View {
    let count: Int
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: action) {
            HStack(spacing: 10) {
                IconTile(systemName: "sparkles", tint: Theme.promptAccent, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(count == 1 ? "1 copied prompt can be saved" : "\(count) copied prompts can be saved")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Text(count == 1 ? "Review it and add it to your library" : "Review them and add them to your library")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(shape.fill(Theme.promptAccent.opacity(isHovered ? 0.15 : 0.09)))
            .overlay(shape.strokeBorder(Theme.promptAccent.opacity(0.22), lineWidth: Theme.Size.hairlineWidth))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Theme.Motion.hover) { isHovered = hovering } }
        .accessibilityHint(Text("Opens suggestions in the Library"))
    }
}

// MARK: - Favorite prompts

struct DashboardFavoritesSection: View {
    let model: AppModel
    let state: DashboardState
    let controller: StatusBarController?

    var body: some View {
        if !state.favorites.isEmpty {
            let hasFavorites = state.favorites.contains(where: \.isFavorite)
            // Keyboard indices continue after the visible recent clips.
            let offset = state.visibleRecent(model).count
            VStack(alignment: .leading, spacing: 6) {
                DashboardSectionHeader(title: hasFavorites ? "Favorite Prompts" : "Top Prompts") {
                    Button("All Prompts") { controller?.perform { model.windows.showPanel(.prompts) } }
                        .buttonStyle(.brandLink)
                        .font(.system(size: 11, weight: .medium))
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    ForEach(Array(state.favorites.enumerated()), id: \.element.id) { index, prompt in
                        DashboardPromptChip(prompt: prompt, collection: prompt.collectionID.flatMap { state.collections[$0] },
                                            pickTitle: DashboardPick.title(for: prompt, state: state),
                                            isSelected: !state.isSearching && state.selection == offset + index) {
                            controller?.pick(.init(kind: .prompt(prompt)))
                        }
                    }
                }
            }
            .animation(Theme.Motion.selection, value: state.selection)
        }
    }
}

private struct DashboardPromptChip: View {
    let prompt: Prompt
    let collection: PromptCollection?
    let pickTitle: String
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let tint = collection?.color.color ?? Theme.promptAccent
        Button(action: action) {
            HStack(spacing: 8) {
                IconTile(systemName: collection?.systemImage ?? "sparkles", tint: tint, size: 22)
                Text(prompt.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: 32)
            .background(shape.fill(isSelected ? Theme.selectionFill : isHovered ? Theme.hoverFill : Theme.cardFill))
            .overlay(shape.strokeBorder(isSelected ? Theme.selectionStroke : isHovered ? tint.opacity(0.35) : Theme.hairline,
                                        lineWidth: isSelected ? 1 : Theme.Size.hairlineWidth))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Theme.Motion.hover) { isHovered = hovering } }
        .help("\(prompt.title) — \(pickTitle == "Fill In" ? "fill in and paste" : pickTitle.lowercased())")
        .accessibilityLabel(Text("Prompt \(prompt.title)"))
        .accessibilityHint(Text(pickTitle == "Fill In" ? "Opens its fields, then pastes"
                                : pickTitle == "Paste" ? "Pastes into the app you were using" : "Copies to the clipboard"))
    }
}

// MARK: - Search results

struct DashboardSearchResults: View {
    let model: AppModel
    let state: DashboardState
    let controller: StatusBarController?

    var body: some View {
        let results = state.results
        VStack(alignment: .leading, spacing: 10) {
            if results.isEmpty {
                VStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("No matches for “\(state.trimmedQuery)”")
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("Try fewer words, an app name or a type like “link”.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Theme.Spacing.l)
            } else {
                if !state.clipResults.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        DashboardSectionHeader(title: "Clips", count: state.clipResults.count)
                        VStack(spacing: 1) {
                            ForEach(Array(state.clipResults.enumerated()), id: \.element.id) { index, clip in
                                DashboardClipRow(clip: clip, isSelected: state.selection == index,
                                                 pickTitle: DashboardPick.title(for: clip, state: state),
                                                 onPick: { controller?.pick(.init(kind: .clip(clip))) },
                                                 onCopy: { controller?.copyItem(.init(kind: .clip(clip))) })
                            }
                        }
                        .padding(.horizontal, -4)
                    }
                }
                if !state.promptResults.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        DashboardSectionHeader(title: "Prompts", count: state.promptResults.count)
                        VStack(spacing: 1) {
                            ForEach(Array(state.promptResults.enumerated()), id: \.element.id) { offset, prompt in
                                let index = state.clipResults.count + offset
                                DashboardPromptRow(prompt: prompt,
                                                   collection: prompt.collectionID.flatMap { state.collections[$0] },
                                                   pickTitle: DashboardPick.title(for: prompt, state: state),
                                                   isSelected: state.selection == index) {
                                    controller?.pick(.init(kind: .prompt(prompt)))
                                }
                            }
                        }
                        .padding(.horizontal, -4)
                    }
                }
                hints
                    .padding(.top, 2)
                    .padding(.horizontal, 2)
            }
        }
        .animation(Theme.Motion.selection, value: state.selection)
    }

    /// The keys for the selected result, in the Quick Panel's words.
    private var hints: some View {
        let selected = state.selectedItem(model)
        let pick: String
        var copyLabel: String? = "Copy"
        switch selected?.kind {
        case let .clip(clip)?:
            pick = DashboardPick.title(for: clip, state: state)
        case let .prompt(prompt)?:
            pick = DashboardPick.title(for: prompt, state: state)
            if DashboardPick.needsFill(prompt) { copyLabel = "Copy…" }
        case nil:
            pick = state.hasPasteTarget ? "Paste" : "Copy"
        }
        if pick == "Copy" { copyLabel = nil }
        return HStack(spacing: 12) {
            ShortcutHint(keys: ["↑", "↓"], label: "Select")
            ShortcutHint(keys: ["↩"], label: pick)
            if let copyLabel { ShortcutHint(keys: ["⌘", "↩"], label: copyLabel) }
            ShortcutHint(keys: ["Esc"], label: "Clear")
        }
    }
}

private struct DashboardPromptRow: View {
    let prompt: Prompt
    let collection: PromptCollection?
    let pickTitle: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                IconTile(systemName: collection?.systemImage ?? "sparkles",
                         tint: collection?.color.color ?? Theme.promptAccent, size: 26)
                VStack(alignment: .leading, spacing: 0) {
                    Text(prompt.title)
                        .font(.system(size: 12.5))
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if prompt.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.yellow)
                        .accessibilityLabel(Text("Favorite"))
                }
            }
            .padding(.leading, 6)
            .padding(.trailing, 10)
            .frame(height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight(cornerRadius: Theme.Radius.row, isSelected: isSelected, tint: Theme.promptAccent)
        .help("\(prompt.title) — \(pickTitle == "Fill In" ? "fill in and paste" : pickTitle.lowercased())")
        .accessibilityLabel(Text("Prompt \(prompt.title)"))
    }

    private var subtitle: String {
        let fields = PromptTemplate.variables(in: prompt.body).filter { !$0.isBuiltin }.count
        let parts = [collection?.name ?? "Prompt", fields > 0 ? Formatters.count(fields, unit: "field") : nil]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - Cards (locked / failed)

struct DashboardUnlockCard: View {
    let isUnlocking: Bool
    var usesTouchID = true
    let onUnlock: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [Theme.brand.opacity(0.28), .clear], center: .center,
                                         startRadius: 4, endRadius: 46))
                    .frame(width: 92, height: 92)
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(Theme.brandTileGradient)
                    .frame(width: 52, height: 52)
                    .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [.white.opacity(0.5), .white.opacity(0.05)],
                                                     startPoint: .top, endPoint: .bottom), lineWidth: 0.75))
                    .shadow(color: Theme.hex(0x2A1F7A).opacity(0.28), radius: 6, y: 3)
                Image(systemName: "lock.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(height: 76)
            .accessibilityHidden(true)
            Text("Vault locked")
                .font(.system(size: 15, weight: .semibold))
            Text("Your clipboard history and prompts stay encrypted until you unlock. New copies are still saved — sealed.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
            Group {
                if isUnlocking {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Unlocking…")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .frame(height: 36)
                } else {
                    Button(action: onUnlock) {
                        Label(usesTouchID ? "Unlock with Touch ID" : "Unlock", systemImage: usesTouchID ? "touchid" : "lock.open")
                    }
                    .buttonStyle(.brandFilled)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .help("Unlock  ↩")
                }
            }
            .padding(.top, 4)
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity)
        .cardBackground(cornerRadius: 16)
    }
}

struct DashboardMessageCard: View {
    let symbol: String
    let tint: Color
    let title: String
    let message: String
    let primaryTitle: String
    let primaryAction: () -> Void
    var secondaryTitle: String?
    var secondaryAction: (() -> Void)?

    var body: some View {
        VStack(spacing: 8) {
            IconTile(systemName: symbol, tint: tint, size: 44)
                .padding(.bottom, 4)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
            HStack(spacing: Theme.Spacing.s) {
                if let secondaryTitle, let secondaryAction {
                    Button(secondaryTitle, action: secondaryAction)
                        .buttonStyle(.subtle)
                        .controlSize(.large)
                }
                Button(primaryTitle, action: primaryAction)
                    .buttonStyle(.brandFilled)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 6)
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity)
        .cardBackground(cornerRadius: 16)
    }
}
