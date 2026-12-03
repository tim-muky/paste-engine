import SwiftUI

// Button styles that complement the system Liquid Glass styles.
//
//   .buttonStyle(.glass)                         secondary actions on floating surfaces
//   .buttonStyle(.glassProminent).tint(Theme.brand)  primary action on glass
//   .buttonStyle(.brandFilled)                   hero CTA (onboarding): brand gradient capsule
//   .buttonStyle(.subtle)                        quiet capsule inside panels/cards
//   .buttonStyle(.hoverIcon)                     toolbar-style icon button (pin, trash, gear…)

// MARK: - Hover icon

/// Borderless icon button: secondary glyph that gets a soft rounded fill on hover and press.
struct HoverIconButtonStyle: ButtonStyle {
    var size: CGFloat = 24
    var tint: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        HoverIconButtonBody(configuration: configuration, size: size, tint: tint)
    }
}

private struct HoverIconButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let size: CGFloat
    let tint: Color?
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
        configuration.label
            .font(.system(size: size * 0.5, weight: .medium))
            .symbolRenderingMode(.hierarchical)
            .labelStyle(.iconOnly)
            .foregroundStyle(foreground)
            .frame(width: size, height: size)
            .background(shape.fill(configuration.isPressed ? Theme.pressedFill : (isHovered ? Theme.hoverFill : .clear)))
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovering in withAnimation(Theme.Motion.hover) { isHovered = hovering && isEnabled } }
            .animation(Theme.Motion.hover, value: configuration.isPressed)
    }

    private var foreground: Color {
        if let tint { return tint }
        return isHovered ? .primary : .secondary
    }
}

extension ButtonStyle where Self == HoverIconButtonStyle {
    static var hoverIcon: HoverIconButtonStyle { HoverIconButtonStyle() }
    static func hoverIcon(size: CGFloat, tint: Color? = nil) -> HoverIconButtonStyle {
        HoverIconButtonStyle(size: size, tint: tint)
    }
}

// MARK: - Subtle capsule

/// Quiet capsule button for use inside glass panels (where nested glass would look muddy).
struct SubtleButtonStyle: ButtonStyle {
    var tint: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        SubtleButtonBody(configuration: configuration, tint: tint)
    }
}

private struct SubtleButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let tint: Color?
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    var body: some View {
        let shape = Capsule(style: .continuous)
        configuration.label
            .font(.system(size: fontSize, weight: .medium))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(tint ?? Color.primary)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(Theme.hairline, lineWidth: Theme.Size.hairlineWidth))
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { hovering in withAnimation(Theme.Motion.hover) { isHovered = hovering && isEnabled } }
            .animation(Theme.Motion.hover, value: configuration.isPressed)
    }

    private var fill: Color {
        let base = tint ?? Color.primary
        if configuration.isPressed { return base.opacity(tint == nil ? 0.12 : 0.24) }
        if isHovered { return base.opacity(tint == nil ? 0.08 : 0.18) }
        return base.opacity(tint == nil ? 0.05 : 0.13)
    }

    private var height: CGFloat {
        switch controlSize {
        case .mini: 18
        case .small: 22
        case .large: 32
        case .extraLarge: 38
        default: 26
        }
    }

    private var fontSize: CGFloat { controlSize == .large || controlSize == .extraLarge ? 13 : 12 }
    private var horizontalPadding: CGFloat { controlSize == .large || controlSize == .extraLarge ? 16 : 11 }
}

extension ButtonStyle where Self == SubtleButtonStyle {
    static var subtle: SubtleButtonStyle { SubtleButtonStyle() }
    static func subtle(tint: Color) -> SubtleButtonStyle { SubtleButtonStyle(tint: tint) }
}

// MARK: - Brand filled (hero CTA)

/// Brand-gradient capsule with white label — one per screen at most (onboarding "Get Started").
struct BrandFilledButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        BrandFilledButtonBody(configuration: configuration)
    }
}

private struct BrandFilledButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    var body: some View {
        let shape = Capsule(style: .continuous)
        let large = controlSize == .large || controlSize == .extraLarge
        configuration.label
            .font(.system(size: large ? 14 : 13, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(.white)
            .padding(.horizontal, large ? 22 : 16)
            .frame(height: large ? 36 : 28)
            .background {
                shape.fill(Theme.brandTileGradient)
                    .overlay(shape.fill(Color.white.opacity(isHovered ? 0.08 : 0)))
                    .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.05)],
                                                               startPoint: .top, endPoint: .bottom),
                                                lineWidth: 0.75))
            }
            .shadow(color: Theme.brand.opacity(isEnabled ? 0.30 : 0), radius: isHovered ? 8 : 5, y: 2)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .brightness(configuration.isPressed ? -0.05 : 0)
            .saturation(isEnabled ? 1 : 0)
            .opacity(isEnabled ? 1 : 0.5)
            .contentShape(shape)
            .onHover { hovering in withAnimation(Theme.Motion.hover) { isHovered = hovering && isEnabled } }
            .animation(Theme.Motion.hover, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == BrandFilledButtonStyle {
    static var brandFilled: BrandFilledButtonStyle { BrandFilledButtonStyle() }
}

// MARK: - Brand link

/// Inline text link in the brand color (the system `.link` style is always the system blue, which
/// clashes with the app's indigo accent). Underlines on hover, pointing-hand cursor, dims when pressed.
struct BrandLinkButtonStyle: ButtonStyle {
    var tint: Color = Theme.brand

    func makeBody(configuration: Configuration) -> some View {
        BrandLinkButtonBody(configuration: configuration, tint: tint)
    }
}

private struct BrandLinkButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let tint: Color
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .foregroundStyle(isEnabled ? AnyShapeStyle(tint) : AnyShapeStyle(.tertiary))
            .underline(isHovered && isEnabled)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .pointerStyle(.link)
    }
}

extension ButtonStyle where Self == BrandLinkButtonStyle {
    static var brandLink: BrandLinkButtonStyle { BrandLinkButtonStyle() }
    static func brandLink(tint: Color) -> BrandLinkButtonStyle { BrandLinkButtonStyle(tint: tint) }
}
