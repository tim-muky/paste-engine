import SwiftUI

/// Friendly empty / zero state: soft gradient circle with a hierarchical symbol, title, message and an
/// optional glass button.
///
///     EmptyStateView(systemImage: "doc.on.clipboard", title: "Nothing copied yet",
///                    message: "Copy anything — text, links, images — and it shows up here, encrypted.")
struct EmptyStateView: View {
    let systemImage: String
    let title: String
    let message: String
    let actionTitle: String?
    let action: (() -> Void)?
    var tint: Color = Theme.brand

    init(systemImage: String, title: String, message: String, actionTitle: String? = nil,
         action: (() -> Void)? = nil) {
        self.systemImage = systemImage
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    init(systemImage: String, title: String, message: String, tint: Color, actionTitle: String? = nil,
         action: (() -> Void)? = nil) {
        self.init(systemImage: systemImage, title: title, message: message, actionTitle: actionTitle, action: action)
        self.tint = tint
    }

    var body: some View {
        VStack(spacing: Theme.Spacing.m) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [tint.opacity(0.20), tint.opacity(0.06)],
                                         startPoint: .top, endPoint: .bottom))
                Circle()
                    .strokeBorder(LinearGradient(colors: [tint.opacity(0.30), tint.opacity(0.05)],
                                                 startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
                Image(systemName: systemImage)
                    .font(.system(size: 28, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(tint)
            }
            .frame(width: 68, height: 68)
            .padding(.bottom, Theme.Spacing.xs)
            .accessibilityHidden(true)

            Text(title)
                .font(Theme.Typography.emptyTitle)
                .multilineTextAlignment(.center)

            Text(message)
                .font(Theme.Typography.emptyMessage)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
                .fixedSize(horizontal: false, vertical: true)

            if let actionTitle, let action {
                // `.subtle`, not glass: empty states sit inside panels and windows (no glass on glass).
                Button(actionTitle, action: action)
                    .buttonStyle(.subtle)
                    .controlSize(.large)
                    .padding(.top, Theme.Spacing.xs)
            }
        }
        .padding(Theme.Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }
}

/// Small list section title with an optional count: "Pinned 3".
struct SectionHeader: View {
    let title: String
    let count: Int?

    init(_ title: String, count: Int? = nil) {
        self.title = title
        self.count = count
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
                .font(Theme.Typography.sectionHeader)
                .foregroundStyle(.secondary)
                .textCase(nil)
            if let count {
                Text(Formatters.count(count))
                    .font(Theme.Typography.numeric)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .padding(.horizontal, Theme.Size.rowHorizontalPadding)
        .frame(height: 24, alignment: .bottom)
        .padding(.bottom, Theme.Spacing.xxs)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
