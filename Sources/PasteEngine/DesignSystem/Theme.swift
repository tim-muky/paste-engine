import AppKit
import SwiftUI

// MARK: - Theme
//
// Paste Engine's visual tokens. Every screen pulls spacing, radii, colors, type and motion from
// here so the app reads as one system. Colors are semantic (adaptive light/dark) and fills are
// opacity based, so everything works on Liquid Glass, materials and plain window backgrounds.
//
// Glass guidance (macOS 26):
//   • The Quick Panel / HUD are the glass layer. Controls *inside* glass use fills (`Theme.subtleFill`,
//     `Card`, chips) — never stack glass on glass except for floating controls (`SegmentedTabs`,
//     `.buttonStyle(.glass)`), which Apple's own toolbars do too.
//   • Group neighbouring glass controls in a `GlassEffectContainer` so their shapes blend.

enum Theme {

    // MARK: Spacing (2 4 8 12 16 24 32)

    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    // MARK: Corner radii (always used with `.continuous` corners)

    enum Radius {
        static let chip: CGFloat = 8
        static let row: CGFloat = 10
        static let card: CGFloat = 14
        static let panel: CGFloat = 24
        /// 28 pt icon tile → 7 pt.
        static let tile: CGFloat = 7
        static let keycap: CGFloat = 5
        static let badge: CGFloat = 4

        /// Radius that is concentric with `outer` when inset by `padding`.
        static func concentric(_ outer: CGFloat, inset padding: CGFloat) -> CGFloat {
            max(0, outer - padding)
        }
    }

    // MARK: Fixed sizes

    enum Size {
        static let rowHeight: CGFloat = 44
        static let compactRowHeight: CGFloat = 32
        static let iconTile: CGFloat = 28
        static let rowHorizontalPadding: CGFloat = 10
        static let panelHeader: CGFloat = 56
        static let chipBar: CGFloat = 34
        static let footer: CGFloat = 34
        static let chipHeight: CGFloat = 26
        static let pillHeight: CGFloat = 20
        static let keycapHeight: CGFloat = 18
        static let quickPanel = CGSize(width: 780, height: 500)
        static let hairlineWidth: CGFloat = 0.5
    }

    // MARK: Typography (system fonts only: SF Pro, SF Mono, SF Rounded)

    enum Typography {
        /// Quick Panel search field.
        static let searchField = Font.system(size: 20, weight: .light)
        static let rowTitle = Font.body
        static let rowSubtitle = Font.caption
        /// Preview pane body text.
        static let preview = Font.system(size: 13)
        /// Preview pane for code / JSON.
        static let previewMono = Font.system(size: 13, design: .monospaced)
        static let keycap = Font.system(size: 11, weight: .medium, design: .rounded)
        static let chip = Font.system(size: 12, weight: .medium)
        static let pill = Font.system(size: 11, weight: .medium)
        static let badge = Font.system(size: 9.5, weight: .semibold, design: .rounded)
        static let sectionHeader = Font.system(size: 11, weight: .semibold)
        /// Counts, sizes, durations: rounded, tabular digits.
        static let numeric = Font.system(size: 11, weight: .medium, design: .rounded).monospacedDigit()
        static let metadataLabel = Font.system(size: 11)
        static let metadataValue = Font.system(size: 11, weight: .medium)
        static let emptyTitle = Font.title3.weight(.semibold)
        static let emptyMessage = Font.callout
    }

    // MARK: Motion — quick, never bouncy

    enum Motion {
        /// Default for state changes (selection, chips, tabs).
        static let snappy = Animation.snappy(duration: 0.22)
        /// Larger layout changes (panes, reveal/hide).
        static let smooth = Animation.smooth(duration: 0.28)
        /// Hover feedback.
        static let hover = Animation.easeOut(duration: 0.12)
        /// Moving list selection highlight.
        static let selection = Animation.snappy(duration: 0.18)
        /// Floating panel fade + scale in (`panelInitialScale` → 1).
        static let panelAppear = Animation.smooth(duration: 0.24)
        static let panelDisappear = Animation.easeIn(duration: 0.14)
        static let panelInitialScale: CGFloat = 0.97
        /// Seconds; for AppKit `NSAnimationContext` based animations.
        static let panelAppearDuration: TimeInterval = 0.24

        /// `animation`, or nil when the user enabled Reduce Motion
        /// (`@Environment(\.accessibilityReduceMotion)`); use for movement, keep fades.
        static func respecting(reduceMotion: Bool, _ animation: Animation = snappy) -> Animation? {
            reduceMotion ? nil : animation
        }
    }

    // MARK: Brand colors

    /// Indigo — primary brand / clipboard accent.  Light #5B5BF6 · Dark #7C7CFF
    static let brand: Color = adaptive(light: 0x5B5BF6, dark: 0x7C7CFF)
    /// Violet.  Light #8B5CF6 · Dark #A78BFA
    static let brandSecondary: Color = adaptive(light: 0x8B5CF6, dark: 0xA78BFA)
    /// Violet/magenta — prompts lean here.  Light #A855F7 · Dark #C084FC
    static let promptAccent: Color = adaptive(light: 0xA855F7, dark: 0xC084FC)
    /// Clipboard surfaces lean indigo/blue.
    static let clipboardAccent: Color = brand

    /// Indigo → violet, top-leading to bottom-trailing.
    static let brandGradient = LinearGradient(
        colors: [brand, brandSecondary], startPoint: .topLeading, endPoint: .bottomTrailing)
    /// Violet → magenta, for prompt surfaces.
    static let promptGradient = LinearGradient(
        colors: [brandSecondary, promptAccent], startPoint: .topLeading, endPoint: .bottomTrailing)
    /// Saturated, mode-independent gradient for brand tiles with white glyphs (BrandMark, onboarding hero).
    /// Same stops as the app icon (scripts/make-icon.swift): #3B3BDB → #6D4AFF → #B04BEA.
    static let brandTileGradient = LinearGradient(
        stops: [.init(color: hex(0x3B3BDB), location: 0), .init(color: hex(0x6D4AFF), location: 0.52),
                .init(color: hex(0xB04BEA), location: 1)],
        startPoint: .topLeading, endPoint: .bottomTrailing)

    // MARK: Semantic status colors

    static let success = Color.green
    static let warning = Color.orange
    static let danger = Color.red
    /// Security / encryption affordances ("Encrypted", "Vault unlocked").
    static let secure = Color.green

    // MARK: Surfaces & lines (opacity based → correct on glass in both modes)

    /// Hairline separators and strokes (≈ 8 %; stronger with Increase Contrast).
    static let hairline: Color = adaptiveOverlay(0.08, highContrast: 0.28)
    /// Slightly stronger hairline for strokes on tiles/swatches.
    static let hairlineStrong: Color = adaptiveOverlay(0.14, highContrast: 0.40)
    /// Resting fill for chips / cards inside glass.
    static let subtleFill = Color.primary.opacity(0.045)
    static let hoverFill = Color.primary.opacity(0.065)
    static let pressedFill = Color.primary.opacity(0.11)
    /// List selection (brand tinted).
    static let selectionFill = brand.opacity(0.16)
    static let selectionStroke = brand.opacity(0.22)
    /// Content card surface inside panels (preview pane, settings groups).
    static let cardFill = Color.primary.opacity(0.035)

    // MARK: Helpers

    /// sRGB color from a 0xRRGGBB literal.
    static func hex(_ rgb: UInt32, opacity: Double = 1) -> Color {
        Color(.sRGB,
              red: Double((rgb >> 16) & 0xFF) / 255,
              green: Double((rgb >> 8) & 0xFF) / 255,
              blue: Double(rgb & 0xFF) / 255,
              opacity: opacity)
    }

    /// Black (light) / white (dark) at `alpha`, or `highContrast` alpha under Increase Contrast.
    static func adaptiveOverlay(_ alpha: CGFloat, highContrast: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua,
                                                    .accessibilityHighContrastDarkAqua])
            let isDark = match == .darkAqua || match == .accessibilityHighContrastDarkAqua
            let isHighContrast = match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua
            return (isDark ? NSColor.white : NSColor.black).withAlphaComponent(isHighContrast ? highContrast : alpha)
        })
    }

    /// Dynamic color that follows the effective appearance (light / dark, incl. vibrant variants).
    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return themeNSColor(isDark ? dark : light)
        })
    }
}

private func themeNSColor(_ rgb: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1)
}

// MARK: - Model tints

extension ClipCategory {
    /// Category tint (SPEC §2): link blue, email cyan, phone green, code mint, json teal, number orange,
    /// path brown, image pink, file orange, rich text purple, plain gray. Colors show their swatch;
    /// the tint is used for chips/filters only.
    var tint: Color {
        switch self {
        case .plain: .gray
        case .richText: .purple
        case .link: .blue
        case .email: .cyan
        case .phone: .green
        case .color: .indigo
        case .code: .mint
        case .json: .teal
        case .number: .orange
        case .path: .brown
        case .image: .pink
        case .file: .orange
        }
    }
}

extension SensitiveKind {
    /// Keys and tokens are red; financial data, passwords' cousins and one-time codes amber.
    var tint: Color {
        switch self {
        case .privateKey, .apiKey, .accessToken, .password: .red
        case .jwt, .creditCard, .iban, .oneTimeCode: .orange
        }
    }
}

extension CollectionColor {
    var color: Color {
        switch self {
        case .blue: .blue
        case .indigo: .indigo
        case .purple: .purple
        case .pink: .pink
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .mint: .mint
        case .teal: .teal
        case .gray: .gray
        }
    }
}

extension Color {
    /// SwiftUI color from a captured clip color (components clamped to 0…1, NaN-safe).
    init(rgbaColor c: RGBAColor) {
        func clamp(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }
        self.init(.sRGB, red: clamp(c.red), green: clamp(c.green), blue: clamp(c.blue),
                  opacity: c.alpha.isFinite ? clamp(c.alpha) : 1)
    }
}
