import SwiftUI

/// "Recent" · count … trailing accessory (e.g. "Show All").
struct DashboardSectionHeader<Trailing: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder var trailing: () -> Trailing

    init(title: String, count: Int? = nil, @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }) {
        self.title = title
        self.count = count
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(title)
                .font(Theme.Typography.sectionHeader)
                .foregroundStyle(.secondary)
            if let count {
                Text(Formatters.count(count))
                    .font(Theme.Typography.numeric)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            trailing()
        }
        .padding(.horizontal, 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Quick action in the footer bar: tinted symbol over a short label. Its shortcut (if any) is in the
/// tooltip and the VoiceOver hint — a third line of tiny grey text was hard to read and left the
/// tiles without one ragged.
struct DashboardActionTile: View {
    let symbol: String
    let title: String
    let shortcut: String?
    let tint: Color
    var isActive = false
    var help: String?
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(tint)
                    .frame(height: 18)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(isActive ? tint.opacity(0.35) : Theme.hairline, lineWidth: Theme.Size.hairlineWidth))
            .contentShape(shape)
        }
        .buttonStyle(DashboardPressStyle())
        .onHover { hovering in withAnimation(Theme.Motion.hover) { isHovered = hovering } }
        .help(help ?? shortcut.map { "\(title)  \($0)" } ?? title)
        .accessibilityLabel(Text(title))
        .accessibilityHint(Text(shortcut.map { "Shortcut \(KeyCap.spokenName(for: $0))" } ?? (help ?? "")))
    }

    private var fill: Color {
        if isActive { return tint.opacity(isHovered ? 0.20 : 0.14) }
        return isHovered ? Theme.hoverFill : Theme.cardFill
    }
}

/// Quiet footer button: label + keycaps, a soft fill on hover ("Quit ⌘Q").
struct DashboardFooterButton: View {
    let title: String
    let keys: String
    var help: String?
    var accessibilityTitle: String?
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12))
                    .foregroundStyle(isHovered ? .primary : .secondary)
                KeyCap(keys)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(shape.fill(isHovered ? Theme.hoverFill : .clear))
            .contentShape(shape)
        }
        .buttonStyle(DashboardPressStyle())
        .onHover { hovering in withAnimation(Theme.Motion.hover) { isHovered = hovering } }
        .help(help ?? title)
        .accessibilityLabel(Text(accessibilityTitle ?? title))
    }
}

/// Subtle press feedback (scale + darken) for dashboard tiles and footer buttons.
struct DashboardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .brightness(configuration.isPressed ? -0.04 : 0)
            .animation(Theme.Motion.hover, value: configuration.isPressed)
    }
}
