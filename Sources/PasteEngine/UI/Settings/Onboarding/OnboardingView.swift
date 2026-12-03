import AppKit
import SwiftUI

/// The four onboarding steps, in order.
enum OnboardingPage: Int, CaseIterable, Identifiable {
    case welcome, privacy, permissions, shortcuts
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .welcome: "Welcome"
        case .privacy: "Privacy"
        case .permissions: "Permissions"
        case .shortcuts: "Shortcuts"
        }
    }

    var next: OnboardingPage? { OnboardingPage(rawValue: rawValue + 1) }
    var previous: OnboardingPage? { OnboardingPage(rawValue: rawValue - 1) }
}

/// First-launch onboarding (NSWindow 560 × 620, transparent titlebar, movable by background).
/// Four pages with direction-aware transitions, page dots, Back / Continue, and ⎋ that always gets
/// the user somewhere (back a page, or out on the first one).
struct OnboardingView: View {
    let model: AppModel

    @State private var page: OnboardingPage
    @State private var movingForward = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: AppModel) {
        self.init(model: model, startPage: .welcome)
    }

    /// Starts on a given page (previews / visual QA).
    init(model: AppModel, startPage: OnboardingPage) {
        self.model = model
        _page = State(initialValue: startPage)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                pageContent(page)
                    .id(page)
                    .transition(pageTransition)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 44)
            .padding(.top, 40)

            bottomBar
        }
        // 560 × 620 content; with the transparent titlebar the view also fills the titlebar band.
        .frame(width: 560)
        .frame(minHeight: 620, maxHeight: .infinity)
        .background { OnboardingBackdrop(page: page) }
        .background(SettingsWindowConfigurator(movableByBackground: true))
        .clipped()
        .ignoresSafeArea()
        .tint(Theme.brand)
        .background {
            // ⎋ never traps the user: back a page, or out of onboarding on the first one.
            Button("Back", action: escape)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    // MARK: Pages

    @ViewBuilder
    private func pageContent(_ page: OnboardingPage) -> some View {
        switch page {
        case .welcome: OnboardingWelcomePage(model: model)
        case .privacy: OnboardingPrivacyPage(model: model)
        case .permissions: OnboardingPermissionsPage(model: model, onSkip: { go(to: .shortcuts) })
        case .shortcuts: OnboardingShortcutsPage(model: model)
        }
    }

    private var pageTransition: AnyTransition {
        if reduceMotion { return .opacity }
        let distance: CGFloat = 56
        return .asymmetric(
            insertion: .offset(x: movingForward ? distance : -distance).combined(with: .opacity),
            removal: .offset(x: movingForward ? -distance : distance).combined(with: .opacity)
        )
    }

    // MARK: Bottom bar

    private var bottomBar: some View {
        ZStack {
            OnboardingPageDots(current: page) { go(to: $0) }

            HStack(spacing: Theme.Spacing.m) {
                if let previous = page.previous {
                    Button("Back") { go(to: previous) }
                        .buttonStyle(.subtle)
                        .controlSize(.large)
                        .transition(.opacity)
                }
                Spacer(minLength: 0)
                if let next = page.next {
                    Button(page == .welcome ? "Get Started" : "Continue") { go(to: next) }
                        .buttonStyle(.brandFilled)
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Start Using Paste Engine") { model.finishOnboarding() }
                        .buttonStyle(.brandFilled)
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, Theme.Spacing.m)
        .padding(.bottom, Theme.Spacing.xl)
        .animation(Theme.Motion.snappy, value: page)
    }

    // MARK: Navigation

    private func go(to target: OnboardingPage) {
        guard target != page else { return }
        movingForward = target.rawValue > page.rawValue
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.42)) {
            page = target
        }
    }

    private func escape() {
        if let previous = page.previous {
            go(to: previous)
        } else {
            model.finishOnboarding()
        }
    }
}

// MARK: - Page dots

private struct OnboardingPageDots: View {
    let current: OnboardingPage
    let onSelect: (OnboardingPage) -> Void

    var body: some View {
        HStack(spacing: 7) {
            ForEach(OnboardingPage.allCases) { page in
                let isCurrent = page == current
                Button {
                    onSelect(page)
                } label: {
                    Capsule(style: .continuous)
                        .fill(isCurrent ? AnyShapeStyle(Theme.brandGradient) : AnyShapeStyle(Color.primary.opacity(0.18)))
                        .frame(width: isCurrent ? 20 : 7, height: 7)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .accessibilityLabel(Text("\(page.title), step \(page.rawValue + 1) of \(OnboardingPage.allCases.count)"))
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
        }
        .animation(Theme.Motion.snappy, value: current)
    }
}

// MARK: - Backdrop

/// Window background with soft brand-colored light that drifts a little between pages.
/// Radial gradients (not blurs) so it is cheap and renders identically everywhere.
private struct OnboardingBackdrop: View {
    let page: OnboardingPage
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let strength: Double = colorScheme == .dark ? 0.50 : 0.34
        let shift = CGFloat(page.rawValue) * 40
        // Lights live in an overlay so their fixed sizes never influence the window's layout.
        Color(nsColor: .windowBackgroundColor)
            .overlay {
                ZStack {
                    light(Theme.brand, strength, diameter: 640)
                        .offset(x: -190 + shift, y: -240)
                    light(Theme.promptAccent, strength * 0.8, diameter: 560)
                        .offset(x: 230 - shift * 0.6, y: -150 + shift * 0.35)
                    light(Theme.brandSecondary, strength * 0.45, diameter: 620)
                        .offset(x: 30 - shift * 0.5, y: 360)
                }
            }
            .clipped()
            .animation(.smooth(duration: 0.9), value: page)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func light(_ color: Color, _ opacity: Double, diameter: CGFloat) -> some View {
        Circle()
            .fill(RadialGradient(colors: [color.opacity(opacity), color.opacity(opacity * 0.35), color.opacity(0)],
                                 center: .center, startRadius: 0, endRadius: diameter / 2))
            .frame(width: diameter, height: diameter)
    }
}

// MARK: - Glass card

extension View {
    /// Onboarding card: Liquid Glass behind the content (so tinted symbols keep their color),
    /// a whisper of frosted fill, and a hairline edge.
    func onboardingGlassCard(cornerRadius: CGFloat = 18) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .background { shape.fill(OnboardingColors.cardFill) }
            .background { Color.clear.glassEffect(.regular, in: shape) }
            .overlay(shape.strokeBorder(Theme.hairlineStrong, lineWidth: Theme.Size.hairlineWidth).allowsHitTesting(false))
    }
}

enum OnboardingColors {
    static let cardFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.06)
            : NSColor.white.withAlphaComponent(0.45)
    })
}

// MARK: - Shared page pieces

/// Large title + friendly subtitle, centered.
struct OnboardingHeadline: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: Theme.Spacing.s) {
            Text(title)
                .font(.system(size: 28, weight: .bold))
                .multilineTextAlignment(.center)
            Text(subtitle)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 400)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Soft brand glow behind hero art.
struct OnboardingGlow: View {
    var size: CGFloat = 160
    var tint: Color = Theme.brand

    var body: some View {
        Circle()
            .fill(RadialGradient(colors: [tint.opacity(0.45), tint.opacity(0)], center: .center,
                                 startRadius: 0, endRadius: size / 2))
            .frame(width: size, height: size)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
