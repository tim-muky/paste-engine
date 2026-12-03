import SwiftUI

/// Rounded swatch for color clips. Translucent colors sit on a checkerboard so alpha is visible;
/// a hairline keeps white swatches visible in light mode and black ones in dark mode.
struct ColorSwatch: View {
    let color: RGBAColor
    let size: CGFloat

    init(color: RGBAColor, size: CGFloat = 28) {
        self.color = color
        self.size = max(8, size)
    }

    private var cornerRadius: CGFloat { min(size * 0.25, 18) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            if color.alpha < 0.999 {
                SwatchCheckerboard(cell: min(10, max(3, (size / 6).rounded())))
            }
            Rectangle().fill(Color(rgbaColor: color))
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.hairlineStrong, lineWidth: 0.5))
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(Text("Color \(ColorSwatch.hexString(for: color))"))
    }

    /// "#5B5BF6" or "#5B5BF680" when translucent.
    static func hexString(for c: RGBAColor) -> String {
        func byte(_ v: Double) -> Int { v.isFinite ? Int((min(max(v, 0), 1) * 255).rounded()) : 0 }
        let rgb = String(format: "#%02X%02X%02X", byte(c.red), byte(c.green), byte(c.blue))
        return c.alpha < 0.999 ? rgb + String(format: "%02X", byte(c.alpha)) : rgb
    }

    /// "rgb(91, 91, 246)" / "rgba(91, 91, 246, 0.5)".
    static func rgbString(for c: RGBAColor) -> String {
        func byte(_ v: Double) -> Int { v.isFinite ? Int((min(max(v, 0), 1) * 255).rounded()) : 0 }
        if c.alpha < 0.999 {
            let a = (min(max(c.alpha.isFinite ? c.alpha : 1, 0), 1) * 100).rounded() / 100
            return "rgba(\(byte(c.red)), \(byte(c.green)), \(byte(c.blue)), \(a.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US_POSIX")))))"
        }
        return "rgb(\(byte(c.red)), \(byte(c.green)), \(byte(c.blue)))"
    }
}

/// Transparency checkerboard that adapts to light / dark.
private struct SwatchCheckerboard: View {
    let cell: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let light = colorScheme == .dark ? Color(white: 0.30) : Color.white
        let dark = colorScheme == .dark ? Color(white: 0.20) : Color(white: 0.84)
        Canvas { context, canvasSize in
            context.fill(Path(CGRect(origin: .zero, size: canvasSize)), with: .color(light))
            guard cell > 0 else { return }
            let cols = Int((canvasSize.width / cell).rounded(.up))
            let rows = Int((canvasSize.height / cell).rounded(.up))
            var path = Path()
            for row in 0..<max(rows, 0) {
                for col in 0..<max(cols, 0) where (row + col) % 2 == 1 {
                    path.addRect(CGRect(x: CGFloat(col) * cell, y: CGFloat(row) * cell, width: cell, height: cell))
                }
            }
            context.fill(path, with: .color(dark))
        }
    }
}
