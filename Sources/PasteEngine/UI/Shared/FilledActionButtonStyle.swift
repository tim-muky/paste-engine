import SwiftUI

// Shared by the Quick Panel, Library, Settings, Onboarding and menu bar so every surface uses the same
// two primary-button tiers:
//
//   .brandFilled (design system)   hero call to action of a whole screen: Get Started, Unlock, Try Again
//   .filledBrand / .filledPrompt   the one primary action of a pane or card: Copy, Paste, Use, Fill In
//   .filledDestructive             the confirming button of a destructive sheet: Erase Vault
//
// Everything else is `.subtle` (capsules inside content) or a native control (Settings rows).

/// Solid gradient capsule with a white label — the primary action of a pane or card.
/// Same heights and fonts as the design system's `.subtle` style so the two sit side by side, and it
/// renders the same in key and non-key windows (unlike `.borderedProminent`) and on Liquid Glass.
struct FilledActionButtonStyle: ButtonStyle {
    var colors: [Color]

    func makeBody(configuration: Configuration) -> some View {
        FilledActionButtonBody(configuration: configuration, colors: colors)
    }
}

extension ButtonStyle where Self == FilledActionButtonStyle {
    /// Indigo — clipboard actions (Copy, Paste, Allow).
    static var filledBrand: FilledActionButtonStyle {
        FilledActionButtonStyle(colors: [Theme.hex(0x4F4FF0), Theme.hex(0x6D4AFF)])
    }

    /// Violet — prompt actions (Use, Fill In, Save to Prompts).
    static var filledPrompt: FilledActionButtonStyle {
        FilledActionButtonStyle(colors: [Theme.hex(0x7C4DFF), Theme.hex(0x9B3FE8)])
    }

    /// Red — the confirming button of a destructive sheet (Erase Vault).
    static var filledDestructive: FilledActionButtonStyle {
        FilledActionButtonStyle(colors: [Theme.hex(0xEF4444), Theme.hex(0xDC2626)])
    }
}

private struct FilledActionButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let colors: [Color]
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    var body: some View {
        let shape = Capsule(style: .continuous)
        let large = controlSize == .large || controlSize == .extraLarge
        configuration.label
            .font(.system(size: large ? 13 : 12, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(.white)
            .padding(.horizontal, large ? 16 : 11)
            .frame(height: height)
            .background {
                shape.fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(shape.fill(Color.white.opacity(isHovered ? 0.10 : 0)))
                    .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.04)],
                                                               startPoint: .top, endPoint: .bottom),
                                                lineWidth: 0.75))
            }
            .shadow(color: (colors.first ?? .clear).opacity(isEnabled ? 0.28 : 0), radius: isHovered ? 6 : 3, y: 1.5)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .brightness(configuration.isPressed ? -0.06 : 0)
            .saturation(isEnabled ? 1 : 0)
            .opacity(isEnabled ? 1 : 0.5)
            .contentShape(shape)
            .onHover { hovering in withAnimation(Theme.Motion.hover) { isHovered = hovering && isEnabled } }
            .animation(Theme.Motion.hover, value: configuration.isPressed)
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
}
