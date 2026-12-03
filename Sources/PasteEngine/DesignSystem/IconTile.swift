import SwiftUI

/// Rounded-rect tile with a tinted SF Symbol — the 28 pt row icon from SPEC §2.
///
///     IconTile(systemName: "link", tint: .blue)            // row
///     IconTile(systemName: "sparkles", tint: Theme.promptAccent, size: 40)
struct IconTile: View {
    let systemName: String
    let tint: Color
    let size: CGFloat

    init(systemName: String, tint: Color, size: CGFloat = 28) {
        self.systemName = systemName
        self.tint = tint
        self.size = max(8, size)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
        shape
            .fill(tint.opacity(0.16))
            .overlay(shape.strokeBorder(tint.opacity(0.25), lineWidth: 0.5))
            .overlay {
                Image(systemName: systemName)
                    .font(.system(size: size * 0.5, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(tint)
                    .frame(width: size * 0.78, height: size * 0.78)
                    .minimumScaleFactor(0.6)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
