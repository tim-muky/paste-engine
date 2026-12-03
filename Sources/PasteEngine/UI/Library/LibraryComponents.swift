import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Small building blocks shared by the Library columns.

// MARK: - Empty states

/// Description of a list's empty state (rendered with the design system's `EmptyStateView`).
struct LibraryEmptyContent {
    var systemImage: String
    var title: String
    var message: String
    var actionTitle: String?
    var action: (() -> Void)?

    init(systemImage: String, title: String, message: String, actionTitle: String? = nil,
         action: (() -> Void)? = nil) {
        self.systemImage = systemImage
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    var view: some View {
        EmptyStateView(systemImage: systemImage, title: title, message: message,
                       actionTitle: actionTitle, action: action)
    }
}

/// Quiet "nothing selected" state for the detail column: no tinted circle, just a soft glyph.
struct LibraryDetailPlaceholder: View {
    let systemImage: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: Theme.Spacing.s) {
            Image(systemName: systemImage)
                .font(.system(size: 40, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tertiary)
                .padding(.bottom, Theme.Spacing.s)
                .accessibilityHidden(true)
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.subtle)
                    .controlSize(.large)
                    .padding(.top, Theme.Spacing.s)
            }
        }
        .padding(Theme.Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Error banner

/// Non-blocking error capsule shown at the bottom of the window (auto-dismisses).
struct LibraryErrorBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .symbolRenderingMode(.multicolor)
                .accessibilityHidden(true)
            Text(message)
                .font(.callout)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.hoverIcon(size: 22))
            .accessibilityLabel(Text("Dismiss"))
        }
        .padding(.leading, Theme.Spacing.l)
        .padding(.trailing, Theme.Spacing.s)
        .padding(.vertical, Theme.Spacing.s)
        .frame(minHeight: 40)
        .frame(maxWidth: 560)
        .glassEffect(.regular, in: Capsule(style: .continuous))
        .overlay(Capsule(style: .continuous).strokeBorder(Theme.hairline, lineWidth: Theme.Size.hairlineWidth))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
    }
}

// MARK: - Flow layout

/// Left-aligned wrapping layout for chips (tags, variables).
struct LibraryFlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            size.width = min(size.width, maxWidth)
            if x > 0, x + size.width > maxWidth {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width.map { min($0, widest) } ?? widest, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var lines: [[(Subviews.Element, CGSize)]] = [[]]
        var x: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            size.width = min(size.width, maxWidth)
            if x > 0, x + size.width > maxWidth {
                lines.append([])
                x = 0
            }
            lines[lines.count - 1].append((subview, size))
            x += size.width + spacing
        }
        var y = bounds.minY
        for line in lines {
            let lineHeight = line.map(\.1.height).max() ?? 0
            var cursor = bounds.minX
            for (subview, size) in line {
                subview.place(at: CGPoint(x: cursor, y: y + (lineHeight - size.height) / 2),
                              proposal: ProposedViewSize(width: size.width, height: size.height))
                cursor += size.width + spacing
            }
            y += lineHeight + lineSpacing
        }
    }
}

// MARK: - Text helpers

enum LibraryText {
    /// After a verb: "just now", "2m ago", "3h ago", "yesterday", "on Monday", "on 12 Oct".
    static func ago(_ date: Date, now: Date = .now) -> String { RelativeTime.ago(date, now: now) }

    /// "3 Oct" or "3 Oct 2025" (region-ordered).
    static func day(_ date: Date, now: Date = .now) -> String {
        let calendar = Calendar.autoupdatingCurrent
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let style: Date.FormatStyle = sameYear
            ? .dateTime.day().month(.abbreviated)
            : .dateTime.day().month(.abbreviated).year()
        // Some regions add punctuation ("20. Oct"); keep the compact form tidy (matches RelativeTime).
        return date.formatted(style.locale(Formatters.displayLocale)).replacingOccurrences(of: ".", with: "")
    }

    /// The title a text clip is offered under as a prompt: its custom title, else the one the prompt
    /// library suggests for its (normalized) text. Shared by the suggestion list and the detail's
    /// suggestion banner so both always name the prompt the same way.
    static func promptTitle(for clip: ClipItem) -> String {
        PromptStore.promptTitle(for: clip)  // exactly the title `saveAsPrompt` gives it
    }

    /// Display name of a source app: the name recorded with its newest clip, else the installed app's.
    @MainActor
    static func appName(forBundleID bundleID: String, in clips: [ClipItem]) -> String {
        if let name = clips.first(where: { $0.sourceBundleID == bundleID })?.sourceAppName, !name.isEmpty {
            return name
        }
        return AppIconView.appName(forBundleID: bundleID) ?? bundleID
    }

    /// Display name of the app a clip was copied from.
    @MainActor
    static func sourceAppName(of clip: ClipItem) -> String { ClipActions.sourceAppName(of: clip) }
}

// MARK: - Clip actions

/// Clip actions shared by the list's context menu, the detail column and the sidebar. Exclusion and
/// drag live in `ClipActions` (UI/Shared) so the Quick Panel offers the same ones.
@MainActor
enum LibraryClipActions {
    static func excludableSource(of clip: ClipItem, model: AppModel) -> (bundleID: String, name: String)? {
        ClipActions.excludableSource(of: clip, model: model)
    }

    static func stopRecording(from bundleID: String, name: String, model: AppModel) {
        ClipActions.stopRecording(from: bundleID, name: name, model: model)
    }

    /// What a full-size look at the clip shows: Quick Look of its (existing) files, or the image viewer.
    enum Preview {
        case files([URL])
        case image

        var isImage: Bool {
            if case .image = self { return true }
            return false
        }
    }

    /// Nil for text and for secrets (they are never handed to Quick Look or rendered outside their mask).
    static func preview(for clip: ClipItem) -> Preview? {
        guard !clip.isSensitive else { return nil }
        switch clip.contentType {
        case .image:
            return clip.imageBlobID == nil ? nil : .image
        case .file:
            let urls = clip.fileURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
            return urls.isEmpty ? nil : .files(urls)
        case .text:
            return nil
        }
    }

    static func dragItemProvider(for clip: ClipItem, model: AppModel) -> NSItemProvider? {
        ClipActions.dragItemProvider(for: clip, model: model)
    }
}

// MARK: - File icons

/// Finder icons for copied file paths (cached; `NSWorkspace.icon(forFile:)` hits the disk).
@MainActor
enum LibraryFileIcons {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 200
        return cache
    }()

    static func icon(for path: String) -> NSImage {
        let key = path as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let image: NSImage
        if FileManager.default.fileExists(atPath: path) {
            image = NSWorkspace.shared.icon(forFile: path)
        } else {
            let ext = (path as NSString).pathExtension
            image = NSWorkspace.shared.icon(for: UTTypeLookup.type(forExtension: ext))
        }
        cache.setObject(image, forKey: key)
        return image
    }

    /// Keyed by file paths from the history (vault content): dropped when the vault locks.
    static func purge() { cache.removeAllObjects() }
}

private enum UTTypeLookup {
    static func type(forExtension ext: String) -> UTType {
        if ext.isEmpty { return .data }
        return UTType(filenameExtension: ext) ?? .data
    }
}


// MARK: - Split button

/// Capsule with a primary action on the left and a chevron menu on the right (e.g. "Open in Claude ▾"),
/// styled like the design system's `.subtle` buttons at the current control size.
struct LibrarySplitButton<MenuContent: View>: View {
    let title: String
    let systemImage: String
    var compact = false
    let action: () -> Void
    @ViewBuilder let menu: () -> MenuContent

    @State private var hoveredPart: Part?
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled

    private enum Part { case main, menu }

    var body: some View {
        let large = controlSize == .large || controlSize == .extraLarge
        let height: CGFloat = large ? 32 : 26
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 5) {
                    Image(systemName: systemImage)
                    if !compact { Text(title) }
                }
                .font(.system(size: large ? 13 : 12, weight: .medium))
                .lineLimit(1)
                .fixedSize()
                .padding(.leading, compact ? (large ? 12 : 9) : (large ? 14 : 10))
                .padding(.trailing, large ? 9 : 7)
                .frame(height: height)
                .background(partFill(.main))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in withAnimation(Theme.Motion.hover) { hoveredPart = hovering ? .main : nil } }
            .help(title)
            .accessibilityLabel(Text(title))

            Rectangle()
                .fill(Theme.hairlineStrong)
                .frame(width: Theme.Size.hairlineWidth, height: height * 0.5)

            Menu(content: menu) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: large ? 26 : 22, height: height)
                    .background(partFill(.menu))
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .onHover { hovering in withAnimation(Theme.Motion.hover) { hoveredPart = hovering ? .menu : nil } }
            .accessibilityLabel(Text("More options"))
        }
        .foregroundStyle(.primary)
        .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.05)))
        .clipShape(Capsule(style: .continuous))
        .overlay(Capsule(style: .continuous).strokeBorder(Theme.hairline, lineWidth: Theme.Size.hairlineWidth))
        .opacity(isEnabled ? 1 : 0.4)
        .fixedSize()
    }

    private func partFill(_ part: Part) -> Color {
        hoveredPart == part ? Color.primary.opacity(0.06) : .clear
    }
}
