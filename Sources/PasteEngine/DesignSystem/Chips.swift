import SwiftUI

// MARK: - FilterChip

/// Capsule filter toggle for the chip bar ("All", "Pinned", "Links", …).
/// Selected → tinted fill + tint foreground; unselected → quiet fill that brightens on hover.
/// Chips live inside the glass panel, so they use fills rather than nested glass.
struct FilterChip: View {
    let title: String
    let systemImage: String?
    let isSelected: Bool
    let tint: Color
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    init(title: String, systemImage: String? = nil, isSelected: Bool, tint: Color = Theme.brand,
         action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.tint = tint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11, weight: .semibold))
                        .symbolRenderingMode(.hierarchical)
                        .imageScale(.small)
                }
                Text(title)
                    .lineLimit(1)
            }
            .font(Theme.Typography.chip)
            .foregroundStyle(foreground)
            .padding(.horizontal, 10)
            .frame(height: Theme.Size.chipHeight)
            .background { Capsule(style: .continuous).fill(fill) }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(isSelected ? tint.opacity(0.32) : Color.primary.opacity(isHovered ? 0.08 : 0.05),
                                  lineWidth: 0.5)
            }
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(ChipPressStyle())
        .focusEffectDisabled()
        .onHover { hovering in
            withAnimation(Theme.Motion.hover) { isHovered = hovering && isEnabled }
        }
        .animation(Theme.Motion.snappy, value: isSelected)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var foreground: Color {
        if isSelected { return tint }
        return isHovered ? Color.primary : Color.secondary
    }

    private var fill: Color {
        if isSelected { return tint.opacity(0.16) }
        return isHovered ? Theme.hoverFill : Theme.subtleFill
    }
}

/// Subtle press feedback shared by chips.
private struct ChipPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .brightness(configuration.isPressed ? -0.03 : 0)
            .animation(Theme.Motion.hover, value: configuration.isPressed)
    }
}

// MARK: - TagChip

/// Small capsule for prompt tags, with an optional remove button.
struct TagChip: View {
    let text: String
    let tint: Color
    let onRemove: (() -> Void)?

    @State private var isRemoveHovered = false

    init(_ text: String, tint: Color = .secondary, onRemove: (() -> Void)? = nil) {
        self.text = text
        self.tint = tint
        self.onRemove = onRemove
    }

    var body: some View {
        HStack(spacing: 3) {
            Text(text)
                .lineLimit(1)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 7.5, weight: .bold))
                        .frame(width: 13, height: 13)
                        .background(Circle().fill(tint.opacity(isRemoveHovered ? 0.22 : 0)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .onHover { hovering in withAnimation(Theme.Motion.hover) { isRemoveHovered = hovering } }
                .accessibilityLabel(Text("Remove \(text)"))
            }
        }
        .font(Theme.Typography.pill)
        .foregroundStyle(tint)
        .padding(.leading, 8)
        .padding(.trailing, onRemove == nil ? 8 : 3)
        .frame(height: Theme.Size.pillHeight)
        .background(Capsule(style: .continuous).fill(tint.opacity(0.12)))
        .overlay(Capsule(style: .continuous).strokeBorder(tint.opacity(0.16), lineWidth: 0.5))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Tag \(text)"))
    }
}

// MARK: - StatusPill

/// Tiny tinted status capsule: `StatusPill(text: "Encrypted", systemImage: "lock.shield.fill", tint: Theme.secure)`.
/// Glyph convention: `lock.shield.fill` = vault unlocked / encrypted at rest, `lock.fill` = vault locked.
/// Sensitive clips never use a padlock; they show their `SensitiveKind.systemImage`.
struct StatusPill: View {
    let text: String
    let systemImage: String
    let tint: Color

    init(text: String, systemImage: String, tint: Color) {
        self.text = text
        self.systemImage = systemImage
        self.tint = tint
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.system(size: 9, weight: .semibold))
                .symbolRenderingMode(.monochrome)  // solid at 9 pt (a hierarchical shield reads as a pale blob)
            Text(text)
                .lineLimit(1)
        }
        .font(Theme.Typography.pill)
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .frame(height: Theme.Size.pillHeight)
        .background(Capsule(style: .continuous).fill(tint.opacity(0.12)))
        .overlay(Capsule(style: .continuous).strokeBorder(tint.opacity(0.22), lineWidth: 0.5))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - InlineBadge

/// Very small rounded label for inline metadata: "RTF", "OCR", "3", "NEW", "Suggested".
struct InlineBadge: View {
    let text: String
    let tint: Color
    let systemImage: String?

    init(_ text: String, tint: Color = .secondary, systemImage: String? = nil) {
        self.text = text
        self.tint = tint
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: 2) {
            if let systemImage {
                Image(systemName: systemImage).font(.system(size: 8, weight: .bold))
            }
            Text(text).lineLimit(1)
        }
        .font(Theme.Typography.badge)
        .foregroundStyle(tint)
        .padding(.horizontal, 5)
        .frame(height: 16)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.badge, style: .continuous).fill(tint.opacity(0.13)))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}
