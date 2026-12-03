import SwiftUI

extension View {

    // MARK: Sensitive content

    /// Hides sensitive content behind "eye.slash · <label> · Hover to reveal". Hovering reveals it with a
    /// short fade. Non-sensitive content is returned unchanged.
    ///
    ///     Text(item.previewText).sensitiveMasked(item.isSensitive, label: "API key hidden")
    func sensitiveMasked(_ isSensitive: Bool, label: String? = nil) -> some View {
        modifier(SensitiveMaskModifier(isSensitive: isSensitive, label: label, forceReveal: false))
    }

    /// Same as `sensitiveMasked(_:label:)`, plus an external reveal (e.g. while ⌥ is held or after a
    /// "Reveal" button) so the content is reachable without a pointer.
    func sensitiveMasked(_ isSensitive: Bool, label: String? = nil, isRevealed: Bool) -> some View {
        modifier(SensitiveMaskModifier(isSensitive: isSensitive, label: label, forceReveal: isRevealed))
    }

    /// Convenience: masks when `kind` is non-nil, labelled "<Kind> hidden" ("API key hidden").
    func sensitiveMasked(_ kind: SensitiveKind?) -> some View {
        sensitiveMasked(kind != nil, label: kind.map { "\($0.label) hidden" })
    }

    // MARK: Surfaces

    /// Liquid Glass card: `glassEffect` in a continuous rounded rect plus a hairline edge.
    /// Use for floating surfaces (HUD, popovers, onboarding cards) — not for cards inside a glass panel
    /// (use `Card` / `cardBackground()` there).
    func glassCard(cornerRadius: CGFloat = Theme.Radius.card) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .glassEffect(.regular, in: shape)
            .overlay(shape.strokeBorder(Theme.hairline, lineWidth: Theme.Size.hairlineWidth).allowsHitTesting(false))
    }

    /// Tinted, interactive Liquid Glass (e.g. a floating prompt action). Keep tints light.
    func tintedGlass(_ tint: Color, cornerRadius: CGFloat = Theme.Radius.card, interactive: Bool = true) -> some View {
        glassEffect(Glass.regular.tint(tint).interactive(interactive),
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    /// Material fallback for surfaces that must not refract (e.g. sheets on top of glass).
    func materialCard(cornerRadius: CGFloat = Theme.Radius.card, material: Material = .regularMaterial) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .background(material, in: shape)
            .overlay(shape.strokeBorder(Theme.hairline, lineWidth: Theme.Size.hairlineWidth).allowsHitTesting(false))
    }

    /// Quiet content surface for use *inside* glass panels: opacity fill + hairline.
    func cardBackground(cornerRadius: CGFloat = Theme.Radius.card) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .background(shape.fill(Theme.cardFill))
            .overlay(shape.strokeBorder(Theme.hairline, lineWidth: Theme.Size.hairlineWidth).allowsHitTesting(false))
    }

    // MARK: Hover & selection

    /// Rounded hover fill (and brand selection fill when `isSelected`) for rows and tappable cells.
    func hoverHighlight(cornerRadius: CGFloat = Theme.Radius.row, isSelected: Bool = false,
                        tint: Color = Theme.brand) -> some View {
        modifier(HoverHighlightModifier(cornerRadius: cornerRadius, isSelected: isSelected, tint: tint))
    }
}

// MARK: - Implementation

private struct SensitiveMaskModifier: ViewModifier {
    let isSensitive: Bool
    let label: String?
    let forceReveal: Bool
    @State private var isHovered = false

    func body(content: Content) -> some View {
        if isSensitive {
            let revealed = isHovered || forceReveal
            // Hidden, not blurred: the secret's glyphs are never drawn while masked, so a screenshot,
            // screen share or offscreen capture can't recover them. Layout is kept (no jump on reveal).
            content
                .opacity(revealed ? 1 : 0)
                .allowsHitTesting(revealed)  // no selecting / copying the invisible text
                .accessibilityHidden(!revealed)
                .overlay {
                    if !revealed {
                        SensitiveMaskOverlay(label: label ?? "Hidden")
                            .transition(.opacity)
                    }
                }
                .contentShape(Rectangle())
                .onHover { hovering in
                    withAnimation(Theme.Motion.smooth) { isHovered = hovering }
                }
                .privacySensitive()
                .animation(Theme.Motion.smooth, value: forceReveal)
        } else {
            content
        }
    }
}

private struct SensitiveMaskOverlay: View {
    let label: String

    var body: some View {
        ViewThatFits {
            VStack(spacing: 4) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 18, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .padding(.bottom, 2)
                Text(label)
                    .font(.callout.weight(.semibold))
                Text("Hover to reveal")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(Theme.Spacing.s)
            HStack(spacing: 5) {
                Image(systemName: "eye.slash").font(.system(size: 10, weight: .semibold))
                Text(label).font(.caption.weight(.semibold))
                Text("· Hover to reveal").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 4) {
                Image(systemName: "eye.slash").font(.system(size: 10, weight: .semibold))
                Text(label).font(.caption.weight(.semibold))
            }
            Image(systemName: "eye.slash").font(.system(size: 10, weight: .semibold))
        }
        .lineLimit(1)
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(label). Hover to reveal."))
    }
}

private struct HoverHighlightModifier: ViewModifier {
    let cornerRadius: CGFloat
    let isSelected: Bool
    let tint: Color
    @State private var isHovered = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                if isSelected {
                    SelectionHighlight(cornerRadius: cornerRadius, tint: tint)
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
