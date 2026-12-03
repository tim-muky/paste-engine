import SwiftUI

// MARK: - Card

/// Content card for use inside glass panels and windows: padded, quiet fill, hairline edge.
/// Optional header with title + trailing accessory.
///
///     Card(title: "Details") { MetadataRow("Source", value: "Safari") … }
struct Card<Content: View>: View {
    let title: String?
    let padding: CGFloat
    let cornerRadius: CGFloat
    @ViewBuilder let content: () -> Content

    init(title: String? = nil, padding: CGFloat = Theme.Spacing.m, cornerRadius: CGFloat = Theme.Radius.card,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            if let title {
                Text(title)
                    .font(Theme.Typography.sectionHeader)
                    .foregroundStyle(.secondary)
            }
            content()
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground(cornerRadius: cornerRadius)
    }
}

// MARK: - MetadataRow

/// "Label ……… value" line for preview / inspector metadata. Optional leading symbol or app icon.
///
///     MetadataRow("Characters", value: Formatters.count(1204))
///     MetadataRow("Source", value: "Safari", bundleID: "com.apple.Safari")
struct MetadataRow: View {
    let label: String
    let value: String
    let systemImage: String?
    let bundleID: String?
    var monospacedValue = false

    init(_ label: String, value: String, systemImage: String? = nil) {
        self.label = label
        self.value = value
        self.systemImage = systemImage
        self.bundleID = nil
    }

    init(_ label: String, value: String, bundleID: String?) {
        self.label = label
        self.value = value
        self.systemImage = nil
        self.bundleID = bundleID
    }

    init(_ label: String, value: String, systemImage: String? = nil, monospacedValue: Bool) {
        self.init(label, value: value, systemImage: systemImage)
        self.monospacedValue = monospacedValue
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
            Text(label)
                .font(Theme.Typography.metadataLabel)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: Theme.Spacing.m)
            HStack(spacing: 5) {
                if let bundleID, AppIconView.icon(forBundleID: bundleID) != nil {
                    AppIconView(bundleID: bundleID, size: 14)
                        .alignmentGuide(.firstTextBaseline) { d in d[.bottom] - 3 }
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Text(value)
                    .font(monospacedValue ? Theme.Typography.metadataValue.monospaced() : Theme.Typography.metadataValue)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
        .frame(minHeight: 18)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Lines & highlights

/// 0.5 pt separator at hairline opacity (horizontal by default).
struct HairlineDivider: View {
    var axis: Axis = .horizontal
    var inset: CGFloat = 0

    var body: some View {
        switch axis {
        case .horizontal:
            Rectangle().fill(Theme.hairline).frame(height: Theme.Size.hairlineWidth).padding(.horizontal, inset)
        case .vertical:
            Rectangle().fill(Theme.hairline).frame(width: Theme.Size.hairlineWidth).padding(.vertical, inset)
        }
    }
}

/// Brand-tinted rounded selection background for list rows. Pair with `matchedGeometryEffect` so the
/// highlight glides between rows:
///
///     .background { if isSelected { SelectionHighlight().matchedGeometryEffect(id: "sel", in: ns) } }
struct SelectionHighlight: View {
    var cornerRadius: CGFloat = Theme.Radius.row
    var tint: Color = Theme.brand

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(tint.opacity(0.16))
            .overlay(shape.strokeBorder(tint.opacity(0.22), lineWidth: Theme.Size.hairlineWidth))
    }
}
