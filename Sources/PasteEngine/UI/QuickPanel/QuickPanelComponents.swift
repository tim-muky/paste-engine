import AppKit
import SwiftUI

// Small building blocks used across the Quick Panel. Everything is prefixed `QuickPanel` to stay clear
// of the Library / Settings UI types.

// MARK: - Layout constants

enum QuickPanelMetrics {
    /// Left edge of containers (row highlights, chips) from the panel edge.
    static let containerInset: CGFloat = 10
    /// Left edge of content (glyphs, thumbnails, text) from the panel edge.
    static let contentInset: CGFloat = 20
    static let listWidth: CGFloat = 310
    static let previewPadding: CGFloat = 20
    static let rowHeight: CGFloat = Theme.Size.rowHeight
    static let selectionID = "quickpanel.selection"
}

// MARK: - Row chrome (hover + gliding selection)

/// Row background: brand selection that glides between rows (matched geometry) and a soft hover fill.
struct QuickPanelRowChrome: ViewModifier {
    let isSelected: Bool
    let namespace: Namespace.ID
    var tint: Color = Theme.brand
    @State private var isHovered = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        content
            .background {
                if isSelected {
                    SelectionHighlight(cornerRadius: Theme.Radius.row, tint: tint)
                        .matchedGeometryEffect(id: QuickPanelMetrics.selectionID, in: namespace)
                } else if isHovered {
                    shape.fill(Theme.hoverFill)
                }
            }
            .contentShape(shape)
            .onHover { hovering in
                withAnimation(Theme.Motion.hover) { isHovered = hovering }
            }
    }
}

extension View {
    func quickPanelRowChrome(isSelected: Bool, namespace: Namespace.ID, tint: Color = Theme.brand) -> some View {
        modifier(QuickPanelRowChrome(isSelected: isSelected, namespace: namespace, tint: tint))
    }

    /// Select on the first click, run `doubleAction` on a double click (no single-click delay).
    func quickPanelClickActions(select: @escaping () -> Void, doubleAction: @escaping () -> Void) -> some View {
        self
            .gesture(TapGesture(count: 2).onEnded { doubleAction() })
            .simultaneousGesture(TapGesture(count: 1).onEnded { select() })
    }
}

// MARK: - Horizontal overflow fade

/// Fades the trailing edge of a horizontal scroll view only while more content lies to the right, so a
/// row or a code line that continues reads as "scroll for more" — and content that fits gets no fade.
struct QuickPanelTrailingOverflowFade: ViewModifier {
    var width: CGFloat = 28
    @State private var hasMore = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.x + geometry.containerSize.width < geometry.contentSize.width - 1
            } action: { _, more in
                hasMore = more
            }
            .mask {
                HStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .leading, endPoint: .trailing)
                        .frame(width: hasMore ? width : 0)
                }
            }
    }
}

extension View {
    func quickPanelTrailingOverflowFade(width: CGFloat = 28) -> some View {
        modifier(QuickPanelTrailingOverflowFade(width: width))
    }
}

// MARK: - Section header

/// List section title ("Pinned 2") aligned with the row content.
struct QuickPanelSectionHeader: View {
    let title: String
    var count: Int?
    var systemImage: String?
    var tint: Color = .secondary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(tint)
            }
            Text(title)
                .font(Theme.Typography.sectionHeader)
                .foregroundStyle(.secondary)
            if let count {
                Text(Formatters.count(count))
                    .font(Theme.Typography.numeric)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .padding(.horizontal, QuickPanelMetrics.contentInset - QuickPanelMetrics.containerInset)
        .frame(height: 26, alignment: .bottom)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Dot separated metadata

/// "Safari · 2m · 1,204 chars" — parts joined with quiet middle dots.
struct QuickPanelDotLine: View {
    let parts: [String]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                if index > 0 {
                    Text("·").foregroundStyle(.tertiary)
                }
                Text(part)
            }
        }
        .lineLimit(1)
    }
}

// MARK: - Checkerboard

/// Transparency checkerboard (light / dark aware) for image and color previews.
struct QuickPanelCheckerboard: View {
    var cell: CGFloat = 8
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let light = colorScheme == .dark ? Color(white: 0.26) : Color.white
        let dark = colorScheme == .dark ? Color(white: 0.19) : Color(white: 0.90)
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(light))
            let cols = Int((size.width / cell).rounded(.up)), rows = Int((size.height / cell).rounded(.up))
            var path = Path()
            for row in 0..<max(rows, 0) {
                for col in 0..<max(cols, 0) where (row + col) % 2 == 1 {
                    path.addRect(CGRect(x: CGFloat(col) * cell, y: CGFloat(row) * cell, width: cell, height: cell))
                }
            }
            context.fill(path, with: .color(dark))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Flow layout

/// Wrapping horizontal layout for chips (variables, options, tags).
struct QuickPanelFlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = arrange(width: width, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let usedWidth = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? usedWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(width: bounds.width, subviews: subviews)
        for row in rows {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                let clamped = CGSize(width: min(size.width, bounds.width), height: size.height)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y + (row.height - size.height) / 2),
                                      proposal: ProposedViewSize(clamped))
                x += clamped.width + spacing
            }
        }
    }

    private struct Row { var indices: [Int] = []; var y: CGFloat = 0; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        var y: CGFloat = 0
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let itemWidth = min(size.width, width)
            let needed = current.indices.isEmpty ? itemWidth : current.width + spacing + itemWidth
            if needed > width, !current.indices.isEmpty {
                rows.append(current)
                y += current.height + lineSpacing
                current = Row(y: y)
            }
            current.width = current.indices.isEmpty ? itemWidth : current.width + spacing + itemWidth
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

// MARK: - Small capsule button (amber hints, inline actions)

/// Clickable tinted capsule (StatusPill look + hover), e.g. "Enable auto-paste".
struct QuickPanelPillButton: View {
    let title: String
    let systemImage: String
    var tint: Color = .orange
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 9.5, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                Text(title).lineLimit(1)
            }
            .font(Theme.Typography.pill)
            .foregroundStyle(tint)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(Capsule(style: .continuous).fill(tint.opacity(isHovered ? 0.20 : 0.13)))
            .overlay(Capsule(style: .continuous).strokeBorder(tint.opacity(0.28), lineWidth: 0.5))
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .fixedSize()
        .onHover { hovering in withAnimation(Theme.Motion.hover) { isHovered = hovering } }
    }
}

// MARK: - Search highlighting

@MainActor
enum QuickPanelHighlighter {
    /// `text` with every occurrence of each query token tinted (foreground) or marked (background).
    static func highlight(_ text: String, query: String, tint: Color = Theme.brand, background: Bool = false) -> AttributedString {
        var attributed = AttributedString(text)
        let tokens = query.split(whereSeparator: \.isWhitespace).map(String.init).filter { !$0.isEmpty }
        guard !tokens.isEmpty, !text.isEmpty else { return attributed }
        for token in tokens {
            var searchRange = text.startIndex..<text.endIndex
            var found = 0
            while found < 60,
                  let range = text.range(of: token, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange) {
                if let lower = AttributedString.Index(range.lowerBound, within: attributed),
                   let upper = AttributedString.Index(range.upperBound, within: attributed), lower < upper {
                    if background {
                        attributed[lower..<upper].backgroundColor = tint.opacity(0.22)
                    } else {
                        attributed[lower..<upper].foregroundColor = tint
                    }
                }
                searchRange = range.upperBound..<text.endIndex
                found += 1
            }
        }
        return attributed
    }
}

// MARK: - Open in AI split button

/// [✦ Open in Claude | ⌄] — the left half sends to the default AI, the chevron lists every target.
/// `asksFirst` adds "…" when the prompt's blanks are filled in before it is sent.
struct QuickPanelAIButton: View {
    let target: AITarget
    var asksFirst = false
    let open: (AITarget?) -> Void
    @State private var hoveredPart: Int?

    var body: some View {
        let shape = Capsule(style: .continuous)
        let more = asksFirst ? "…" : ""
        HStack(spacing: 0) {
            Button { open(nil) } label: {
                Label("Open in \(target.title)\(more)", systemImage: target.systemImage)
                    .padding(.leading, 11)
                    .padding(.trailing, 8)
                    .frame(maxHeight: .infinity)
                    .background(Color.primary.opacity(hoveredPart == 0 ? 0.05 : 0))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoveredPart = $0 ? 0 : (hoveredPart == 0 ? nil : hoveredPart) }

            Rectangle()
                .fill(Theme.hairlineStrong)
                .frame(width: 0.5, height: 14)

            Menu {
                ForEach(QuickPanelAITargets.ordered(default: target)) { item in
                    Button { open(item) } label: {
                        Label((item == target ? "\(item.title) (Default)" : item.title) + more,
                              systemImage: item.systemImage)
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 24)
                    .frame(maxHeight: .infinity)
                    .background(Color.primary.opacity(hoveredPart == 1 ? 0.05 : 0))
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize(horizontal: true, vertical: false)
            .onHover { hoveredPart = $0 ? 1 : (hoveredPart == 1 ? nil : hoveredPart) }
            .accessibilityLabel(Text("Choose AI"))
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.primary)
        .frame(height: 26)
        .background(shape.fill(Color.primary.opacity(0.05)))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: Theme.Size.hairlineWidth))
        .fixedSize()
        .animation(Theme.Motion.hover, value: hoveredPart)
    }
}

// MARK: - Caches

/// Finder icons for file clips (NSWorkspace lookups are cached).
@MainActor
enum QuickPanelFileIcons {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 200
        return cache
    }()

    static func icon(for path: String) -> NSImage {
        if let cached = cache.object(forKey: path as NSString) { return cached }
        let image = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(image, forKey: path as NSString)
        return image
    }

    /// Keyed by file paths from the history (vault content): dropped when the vault locks.
    static func purge() { cache.removeAllObjects() }
}

// MARK: - Clip formatting helpers

@MainActor
enum QuickPanelClipFormat {
    /// Row / preview title (shared wording, see `ClipText`); secrets show only their kind.
    static func title(for item: ClipItem) -> String { ClipText.title(for: item) }

    /// Text that carries formatting (RTF, or HTML from Chromium / Electron apps) besides its plain text.
    static func isFormatted(_ item: ClipItem) -> Bool {
        item.contentType == .text && item.hasFormatting
    }

    /// Categories whose size in characters / words / lines is worth showing.
    static func showsTextStats(_ item: ClipItem) -> Bool {
        item.contentType == .text && !item.isSensitive && [.plain, .richText, .code, .json].contains(item.category)
    }

    /// Paths, files and URLs keep their meaningful ends visible.
    static func titleTruncation(for item: ClipItem) -> Text.TruncationMode {
        if item.customTitle != nil { return .tail }
        switch item.category {
        case .link, .path, .file, .email: return .middle
        default: return item.contentType == .file ? .middle : .tail
        }
    }

    /// Short type-specific detail for the row subtitle (shared wording, see `ClipText`).
    static func detail(for item: ClipItem) -> String? {
        item.isSensitive ? nil : ClipText.rowDetail(for: item)
    }

    static func appName(for item: ClipItem) -> String? {
        if let name = item.sourceAppName, !name.isEmpty { return name }
        return AppIconView.appName(forBundleID: item.sourceBundleID)
    }

    static func expiryText(until date: Date, now: Date) -> String {
        ClipText.expiry(until: date, now: now)
    }
}
