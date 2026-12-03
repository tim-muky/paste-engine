import SwiftUI

/// The Paste Engine mark: gradient squircle with two stacked white cards and a sparkle cut into the
/// front card — the same glyph as the app icon (scripts/make-icon.swift), drawn as vectors so it is
/// crisp from 16 pt (menu bar / title bars) up to onboarding hero sizes.
struct BrandMark: View {
    let size: CGFloat

    init(size: CGFloat = 22) {
        self.size = max(10, size)
    }

    var body: some View {
        let tile = RoundedRectangle(cornerRadius: size * 0.2245, style: .continuous)
        ZStack {
            tile.fill(Theme.brandTileGradient)
            // Soft top highlight (glass-like sheen).
            tile.fill(LinearGradient(colors: [.white.opacity(0.18), .white.opacity(0)],
                                     startPoint: .top, endPoint: .center))
            BrandGlyph(size: size)
            // Inner rim: light at the top, fading out — reads as a lit edge in both appearances.
            tile.strokeBorder(LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.05)],
                                             startPoint: .top, endPoint: .bottom),
                              lineWidth: max(0.5, size / 44))
        }
        .frame(width: size, height: size)
        .compositingGroup()
        .shadow(color: Theme.hex(0x2A1F7A).opacity(size >= 40 ? 0.22 : 0.16), radius: size * 0.045, y: size * 0.022)
        .accessibilityElement()
        .accessibilityLabel(Text(AppEnvironment.appName))
    }
}

/// Stacked cards + sparkle, geometry in units of the tile size (shared with the app icon script).
private struct BrandGlyph: View {
    let size: CGFloat

    var body: some View {
        let side = size * 0.50
        let radius = side * 0.24
        let card = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            // Back card: frosted white (≈ 55 %), brighter at the top, faint rim (large sizes only).
            card.fill(LinearGradient(colors: [.white.opacity(0.62), .white.opacity(0.48)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay {
                    if size >= 40 { card.strokeBorder(Color.white.opacity(0.35), lineWidth: max(0.5, size / 340)) }
                }
                .frame(width: side, height: side)
                .position(x: size * 0.44, y: size * 0.44)
            // Front card with a soft contact shadow onto the back card.
            card.fill(LinearGradient(colors: [.white, Theme.hex(0xF4F1FF)], startPoint: .top, endPoint: .bottom))
                .frame(width: side, height: side)
                .shadow(color: Theme.hex(0x1B0F5C).opacity(0.28), radius: size * 0.028, y: size * 0.01)
                .position(x: size * 0.56, y: size * 0.56)
            // Sparkle in brand color on the front card.
            BrandSparkle()
                .fill(Theme.brandTileGradient)
                .frame(width: side * 0.58, height: side * 0.58)
                .position(x: size * 0.56, y: size * 0.56)
            // Accent sparkle in the free top-trailing corner — only where it stays crisp.
            if size >= 40 {
                BrandSparkle(waist: 0.18)
                    .fill(Color.white.opacity(0.96))
                    .frame(width: size * 0.112, height: size * 0.112)
                    .shadow(color: Theme.hex(0x1B0F5C).opacity(0.22), radius: size * 0.014, y: size * 0.004)
                    .position(x: size * 0.816, y: size * 0.192)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Four-point star with concave sides (the "AI" sparkle). Reusable as a `Shape`.
struct BrandSparkle: Shape {
    /// 0…0.5 — how full the star's waist is (0.2 ≈ crisp sparkle).
    var waist: CGFloat = 0.2

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let rx = rect.width / 2
        let ry = rect.height / 2
        let k = min(max(waist, 0), 0.5)
        var p = Path()
        p.move(to: CGPoint(x: c.x, y: c.y - ry))
        p.addQuadCurve(to: CGPoint(x: c.x + rx, y: c.y), control: CGPoint(x: c.x + rx * k, y: c.y - ry * k))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + ry), control: CGPoint(x: c.x + rx * k, y: c.y + ry * k))
        p.addQuadCurve(to: CGPoint(x: c.x - rx, y: c.y), control: CGPoint(x: c.x - rx * k, y: c.y + ry * k))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - ry), control: CGPoint(x: c.x - rx * k, y: c.y - ry * k))
        p.closeSubpath()
        return p
    }
}
