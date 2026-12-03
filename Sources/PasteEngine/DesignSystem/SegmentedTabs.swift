import SwiftUI

/// Capsule segmented control with a sliding selection indicator.
///
///     SegmentedTabs(selection: $tab, items: [
///         (.clipboard, "Clipboard", "doc.on.clipboard"),
///         (.prompts, "Prompts", "sparkles"),
///     ])
///
/// It is driven entirely by the binding, so keyboard shortcuts (⇥ / ⇧⇥) that change the selection
/// animate the indicator too. Default style floats on Liquid Glass; `.inset` is a flat track for
/// surfaces that are already glass-free (settings forms, cards).
struct SegmentedTabs<T: Hashable>: View {
    enum Style { case glass, inset }

    @Binding var selection: T
    let items: [(T, String, String)]
    var style: Style = .glass
    /// Tint for the selected segment's symbol.
    var tint: Color = Theme.brand

    @Namespace private var namespace
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(selection: Binding<T>, items: [(T, String, String)]) {
        self._selection = selection
        self.items = items
    }

    init(selection: Binding<T>, items: [(T, String, String)], style: Style, tint: Color = Theme.brand) {
        self._selection = selection
        self.items = items
        self.style = style
        self.tint = tint
    }

    var body: some View {
        HStack(spacing: 2) {
            // Items are captured by value (no index lookups → safe if `items` changes mid-update).
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                segment(item)
            }
        }
        .padding(3)
        .background { track }
        .animation(Theme.Motion.respecting(reduceMotion: reduceMotion), value: selection)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func segment(_ item: (T, String, String)) -> some View {
        let isSelected = item.0 == selection
        Button {
            guard selection != item.0 else { return }
            withAnimation(Theme.Motion.respecting(reduceMotion: reduceMotion)) { selection = item.0 }
        } label: {
            SegmentedTabsLabel(title: item.1, systemImage: item.2, isSelected: isSelected, tint: tint)
                .background {
                    if isSelected {
                        thumb.matchedGeometryEffect(id: "segmented-thumb", in: namespace)
                    }
                }
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityLabel(Text(item.1))
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }

    private var thumb: some View {
        Capsule(style: .continuous)
            .fill(colorScheme == .dark ? Color.white.opacity(0.16) : Color.white)
            .overlay(Capsule(style: .continuous).strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06),
                                                             lineWidth: 0.5))
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.25 : 0.10), radius: 2, y: 1)
    }

    @ViewBuilder
    private var track: some View {
        switch style {
        case .glass:
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(0.035))
                .glassEffect(.regular, in: Capsule(style: .continuous))
        case .inset:
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .overlay(Capsule(style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        }
    }
}

private struct SegmentedTabsLabel: View {
    let title: String
    let systemImage: String
    let isSelected: Bool
    let tint: Color
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isSelected ? tint : Color.secondary)
            Text(title)
                .font(.system(size: 12, weight: .medium)) // constant weight: no width jump on selection
                .foregroundStyle(isSelected || isHovered ? Color.primary : Color.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(height: 24)
        .onHover { hovering in withAnimation(Theme.Motion.hover) { isHovered = hovering } }
    }
}
