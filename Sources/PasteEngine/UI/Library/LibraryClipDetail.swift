import AppKit
import SwiftUI

// MARK: - Clip detail

/// Detail column for a single clip: editable title, actions, roomy type-specific preview and metadata.
struct LibraryClipDetail: View {
    let model: AppModel
    let clip: ClipItem
    let onDelete: () -> Void
    let onSaveAsPrompt: () -> Void
    /// Full-size look (Quick Look for files — optionally a specific one —, the image viewer for images).
    var onPreview: ((URL?) -> Void)?

    @State private var isEditingTitle = false
    @State private var titleDraft = ""
    @State private var isHoveringHeader = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                header
                actionBar
                if showsSuggestionBanner {
                    suggestionBanner
                }
                LibraryClipPreview(model: model, clip: clip, onPreview: preview == nil ? nil : onPreview)
                LibraryClipMetadata(clip: clip)
            }
            .padding(.horizontal, Theme.Spacing.xl)
            .padding(.top, Theme.Spacing.l)
            .padding(.bottom, Theme.Spacing.xxl)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: titleFocused) {
            if !titleFocused, isEditingTitle { commitTitle() }
        }
        .onDisappear {
            if isEditingTitle { commitTitle() }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.m) {
            ClipThumbnail(item: clip, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                titleView
                Text(headerSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .onHover { hovering in withAnimation(Theme.Motion.hover) { isHoveringHeader = hovering } }
    }

    @ViewBuilder
    private var titleView: some View {
        if isEditingTitle {
            TextField("Title", text: $titleDraft, prompt: Text(Self.automaticTitle(for: clip)))
                .textFieldStyle(.plain)
                .font(.title3.weight(.semibold))
                .focused($titleFocused)
                .onSubmit { commitTitle() }
                .onExitCommand { isEditingTitle = false }
                .accessibilityLabel(Text("Clip title"))
        } else {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.xs) {
                Text(ClipText.title(for: clip))
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .onTapGesture(count: 2, perform: beginEditingTitle)
                    .help("Double-click to rename")
                Button(action: beginEditingTitle) {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.hoverIcon(size: 22))
                .opacity(isHoveringHeader ? 1 : 0)
                .help("Rename")
                .accessibilityLabel(Text("Rename clip"))
            }
        }
    }

    private var headerSubtitle: String {
        var parts: [String] = []
        if clip.isSensitive {
            parts.append("Hidden")
        } else {
            parts.append(clip.category.displayName)
        }
        if let app = clip.sourceAppName, !app.isEmpty { parts.append(app) }
        parts.append("Copied \(LibraryText.ago(clip.lastUsedAt))")
        return parts.joined(separator: " · ")
    }

    // MARK: Actions

    private var canSaveAsPrompt: Bool {
        clip.contentType == .text && !clip.isSensitive && [.plain, .richText, .code, .json].contains(clip.category)
    }

    /// While the "Looks like an AI prompt" banner is up it owns the save action; after Dismiss the
    /// suggestion is gone and "Save as Prompt" returns to the action bar.
    private var showsSuggestionBanner: Bool {
        clip.promptSuggestion == .suggested && !clip.isSensitive
    }

    /// Quick Look (files) / full size (images); nil when there is nothing to show bigger.
    private var preview: LibraryClipActions.Preview? {
        onPreview == nil ? nil : LibraryClipActions.preview(for: clip)
    }

    /// Full labels when there is room; secondary actions collapse to icons in a narrow column.
    private var actionBar: some View {
        ViewThatFits(in: .horizontal) {
            actionRow(compact: false)
            actionRow(compact: true)
        }
        .controlSize(.large)
    }

    private func actionRow(compact: Bool) -> some View {
        let preview = self.preview
        return HStack(spacing: Theme.Spacing.s) {
            Button {
                Task { await model.copy(clip) }
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            .buttonStyle(.filledBrand)
            .keyboardShortcut(.return, modifiers: .command)
            .help("Copy to the clipboard (⌘↩)")

            Button {
                model.togglePin(clip)
            } label: {
                Label(clip.isPinned ? "Unpin" : "Pin", systemImage: clip.isPinned ? "pin.slash" : "pin")
                    .labelStyle(LibraryAdaptiveLabelStyle(compact: compact))
            }
            .buttonStyle(.subtle)
            .help(clip.isPinned ? "Unpin — the clip expires normally" : "Pin — pinned clips never expire")
            .accessibilityLabel(Text(clip.isPinned ? "Unpin" : "Pin"))

            if canSaveAsPrompt && !showsSuggestionBanner {
                Button(action: onSaveAsPrompt) {
                    Label("Save as Prompt", systemImage: "sparkles")
                        .labelStyle(LibraryAdaptiveLabelStyle(compact: compact))
                }
                .buttonStyle(.subtle)
                .help("Save to your prompt library")
                .accessibilityLabel(Text("Save as Prompt"))
            }

            if let preview, let onPreview {
                let isImage = preview.isImage
                Button {
                    onPreview(nil)
                } label: {
                    Label(isImage ? "Full Size" : "Quick Look",
                          systemImage: isImage ? "arrow.up.left.and.arrow.down.right" : "eye")
                        .labelStyle(LibraryAdaptiveLabelStyle(compact: compact))
                }
                .buttonStyle(.subtle)
                .keyboardShortcut("y", modifiers: .command)
                .help(isImage ? "View the image at full size (⌘Y)" : "Quick Look (⌘Y)")
                .accessibilityLabel(Text(isImage ? "View Full Size" : "Quick Look"))
            }

            if clip.contentType == .file, !clip.fileURLs.isEmpty {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting(clip.fileURLs)
                } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                        .labelStyle(LibraryAdaptiveLabelStyle(compact: compact))
                }
                .buttonStyle(.subtle)
                .help("Show in Finder")
                .accessibilityLabel(Text("Reveal in Finder"))
            }

            Spacer(minLength: Theme.Spacing.s)

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.subtle(tint: Theme.danger))
            .help("Delete this clip")
            .accessibilityLabel(Text("Delete clip"))
        }
    }

    private var suggestionBanner: some View {
        HStack(spacing: Theme.Spacing.m) {
            IconTile(systemName: "sparkles", tint: Theme.promptAccent, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text("Looks like an AI prompt")
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                // Names the prompt the way the suggestion list does, so list and detail agree.
                Text("Saves as “\(Text(LibraryText.promptTitle(for: clip)).foregroundStyle(.primary))” — placeholders become variables.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Theme.Spacing.s)
            Button("Dismiss") { model.dismissSuggestion(clip) }
                .buttonStyle(.subtle)
                .help("Not a prompt — hide this suggestion")
            Button(action: onSaveAsPrompt) {
                Label("Save", systemImage: "plus")
            }
            .buttonStyle(.filledPrompt)
            .help("Save to your prompt library")
        }
        .padding(Theme.Spacing.m)
        .background {
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .fill(Theme.promptAccent.opacity(0.08))
        }
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(Theme.promptAccent.opacity(0.22), lineWidth: Theme.Size.hairlineWidth)
        }
    }

    // MARK: Title

    static func automaticTitle(for clip: ClipItem) -> String { ClipText.automaticTitle(for: clip) }

    private func beginEditingTitle() {
        titleDraft = ClipText.renameText(for: clip)
        isEditingTitle = true
        Task { @MainActor in
            await Task.yield()
            titleFocused = true
        }
    }

    private func commitTitle() {
        isEditingTitle = false
        let trimmed = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        let newTitle: String? = (trimmed.isEmpty || trimmed == Self.automaticTitle(for: clip)) ? nil : trimmed
        guard newTitle != clip.customTitle, model.clips.item(clip.id) != nil else { return }
        model.rename(clip, to: newTitle)
    }
}

/// Title + icon normally, icon only when `compact`.
struct LibraryAdaptiveLabelStyle: LabelStyle {
    let compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        if compact {
            configuration.icon
        } else {
            HStack(spacing: 5) {
                configuration.icon
                configuration.title
            }
        }
    }
}

// MARK: - Preview

/// Type-specific, roomy preview of a clip's content.
private struct LibraryClipPreview: View {
    let model: AppModel
    let clip: ClipItem
    let onPreview: ((URL?) -> Void)?

    var body: some View {
        if let kind = clip.sensitiveKind {
            LibrarySensitivePreview(model: model, clip: clip, kind: kind)
        } else {
            switch clip.contentType {
            case .image:
                LibraryImagePreview(model: model, clip: clip, onOpenFullSize: onPreview.map { open in { open(nil) } })
            case .file:
                LibraryFilesPreview(clip: clip, onQuickLook: onPreview)
            case .text:
                switch clip.category {
                case .color where clip.color != nil:
                    LibraryColorPreview(model: model, color: clip.color ?? RGBAColor(red: 0, green: 0, blue: 0))
                case .link, .email:
                    LibraryLinkPreview(clip: clip)
                default:
                    LibraryTextPreview(clip: clip)
                }
            }
        }
    }
}

/// Text / code body in a card, with a note when the preview is shortened.
private struct LibraryTextPreview: View {
    let clip: ClipItem

    private var isCode: Bool { clip.category == .code || clip.category == .json }

    var body: some View {
        let preview = clip.previewText
        let total = ClipText.stats(for: clip).characters
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Group {
                if isCode {
                    // Code keeps its lines: scroll sideways instead of wrapping.
                    ScrollView(.horizontal) {
                        Text(preview)
                            .font(Theme.Typography.previewMono)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(Theme.Spacing.l)
                    }
                    .scrollIndicators(.automatic)
                } else {
                    Text(preview)
                        .font(.system(size: 13.5))
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .padding(Theme.Spacing.l)
                }
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .cardBackground()
            if total > preview.count {
                Text("Showing the first \(Formatters.count(preview.count)) of \(Formatters.count(total, unit: "character")). Copy the clip to get all of it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if clip.hasFormatting {
                Label("Formatting is kept when pasting. Use Copy as Plain Text to drop it.", systemImage: "textformat")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Link / email card with an open action, followed by the full text.
private struct LibraryLinkPreview: View {
    let clip: ClipItem

    private var text: String { (clip.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isEmail: Bool { clip.category == .email }

    private var url: URL? {
        if isEmail {
            let address = text.hasPrefix("mailto:") ? String(text.dropFirst(7)) : text
            return URL(string: "mailto:\(address)")
        }
        guard let url = URL(string: text), url.scheme != nil else { return URL(string: "https://\(text)") }
        return url
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            IconTile(systemName: isEmail ? "envelope" : "globe", tint: clip.category.tint, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(isEmail ? "Email address" : (ClipText.host(of: text) ?? "Link"))
                    .font(.headline)
                    .lineLimit(1)
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer(minLength: Theme.Spacing.m)
            if let url {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Label(isEmail ? "New Email" : "Open", systemImage: isEmail ? "square.and.pencil" : "arrow.up.right")
                }
                .buttonStyle(.subtle(tint: clip.category.tint))
                .help(isEmail ? "Write an email to this address" : "Open in your browser")
            }
        }
        .padding(Theme.Spacing.l)
        .cardBackground()
    }
}

/// Large swatch with HEX / RGB / HSL values, each copyable.
private struct LibraryColorPreview: View {
    let model: AppModel
    let color: RGBAColor

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.xl) {
            ColorSwatch(color: color, size: 112)
                .shadow(color: Color(rgbaColor: color).opacity(0.35), radius: 12, y: 4)
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                valueRow("HEX", ColorSwatch.hexString(for: color))
                HairlineDivider()
                valueRow("RGB", ColorSwatch.rgbString(for: color))
                HairlineDivider()
                valueRow("HSL", LibraryColorPreview.hslString(for: color))
            }
        }
        .padding(Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
    }

    private func valueRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            Text(label)
                .font(Theme.Typography.sectionHeader)
                .foregroundStyle(.secondary)
                .frame(width: 30, alignment: .leading)
            Text(value)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(1)
            Spacer(minLength: Theme.Spacing.s)
            Button {
                model.copyText(value, message: "Copied \(label)")
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.hoverIcon)
            .help("Copy \(label) value")
            .accessibilityLabel(Text("Copy \(label) value"))
        }
        .frame(minHeight: 26)
    }

    static func hslString(for c: RGBAColor) -> String {
        func clamp(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }
        let r = clamp(c.red), g = clamp(c.green), b = clamp(c.blue)
        let maxV = max(r, g, b), minV = min(r, g, b)
        let l = (maxV + minV) / 2
        let d = maxV - minV
        var h = 0.0, s = 0.0
        if d > 0 {
            s = l > 0.5 ? d / (2 - maxV - minV) : d / (maxV + minV)
            if maxV == r {
                h = (g - b) / d + (g < b ? 6 : 0)
            } else if maxV == g {
                h = (b - r) / d + 2
            } else {
                h = (r - g) / d + 4
            }
            h /= 6
        }
        return "hsl(\(Int((h * 360).rounded())), \(Int((s * 100).rounded()))%, \(Int((l * 100).rounded()))%)"
    }
}

/// Full image (decrypted on demand) plus recognized text. Double-click (or the corner button) opens
/// the zoomable full-size viewer.
private struct LibraryImagePreview: View {
    let model: AppModel
    let clip: ClipItem
    let onOpenFullSize: (() -> Void)?

    @State private var fullImage: NSImage?
    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            imageView
            if let text = clip.ocrText, !text.isEmpty {
                Card(title: "Recognized Text", padding: Theme.Spacing.l) {
                    Text(String(text.prefix(4_000)))
                        .font(.system(size: 13))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack {
                        Spacer()
                        Button {
                            model.copyRecognizedText(clip)
                        } label: {
                            Label("Copy Text", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.subtle)
                    }
                    .padding(.top, Theme.Spacing.xs)
                }
            }
        }
        .task(id: clip.id) {
            fullImage = await model.clips.fullImage(for: clip)
        }
    }

    private var imageView: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        let image = fullImage ?? ClipThumbnail.thumbnailImage(for: clip)
        let aspect: CGFloat = {
            if let w = clip.imageWidth, let h = clip.imageHeight, w > 0, h > 0 { return CGFloat(w) / CGFloat(h) }
            if let image, image.size.height > 0 { return image.size.width / image.size.height }
            return 4 / 3
        }()
        return ZStack {
            shape.fill(Theme.subtleFill)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .aspectRatio(aspect, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: 380)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.hairlineStrong, lineWidth: Theme.Size.hairlineWidth))
        .overlay(alignment: .topTrailing) {
            if let onOpenFullSize, isHovering {
                Button(action: onOpenFullSize) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .glassEffect(.regular, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .padding(Theme.Spacing.s)
                .help("View full size (⌘Y)")
                .accessibilityLabel(Text("View full size"))
                .transition(.opacity)
            }
        }
        .onHover { hovering in withAnimation(Theme.Motion.hover) { isHovering = hovering } }
        .onTapGesture(count: 2) { onOpenFullSize?() }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Image, \(clip.imageWidth ?? 0) by \(clip.imageHeight ?? 0) pixels"))
    }
}

/// Copied file references with Finder icons, Quick Look and reveal actions.
private struct LibraryFilesPreview: View {
    let clip: ClipItem
    let onQuickLook: ((URL?) -> Void)?

    var body: some View {
        let paths = clip.filePaths ?? []
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            VStack(spacing: 0) {
                ForEach(Array(paths.enumerated()), id: \.offset) { index, path in
                    if index > 0 { HairlineDivider(inset: Theme.Spacing.m) }
                    LibraryFileRow(path: path, onQuickLook: onQuickLook)
                }
            }
            .padding(.vertical, Theme.Spacing.xs)
            .cardBackground()
        }
    }
}

private struct LibraryFileRow: View {
    let path: String
    let onQuickLook: ((URL?) -> Void)?
    @State private var exists = true

    var body: some View {
        let url = URL(fileURLWithPath: path)
        HStack(spacing: Theme.Spacing.m) {
            Image(nsImage: LibraryFileIcons.icon(for: path))
                .resizable()
                .interpolation(.high)
                .frame(width: 32, height: 32)
                .opacity(exists ? 1 : 0.5)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.Spacing.xs) {
                    Text(url.lastPathComponent)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !exists {
                        InlineBadge("Missing", tint: Theme.warning)
                    }
                }
                Text((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer(minLength: Theme.Spacing.s)
            if let onQuickLook {
                Button {
                    onQuickLook(url)
                } label: {
                    Image(systemName: "eye")
                }
                .buttonStyle(.hoverIcon)
                .disabled(!exists)
                .help("Quick Look")
                .accessibilityLabel(Text("Quick Look \(url.lastPathComponent)"))
            }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: {
                Image(systemName: "arrow.right.circle")
            }
            .buttonStyle(.hoverIcon)
            .disabled(!exists)
            .help("Reveal in Finder")
            .accessibilityLabel(Text("Reveal \(url.lastPathComponent) in Finder"))
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
        .task(id: path) {
            exists = FileManager.default.fileExists(atPath: path)
        }
    }
}

/// Masked secret with explicit reveal and expiry.
///
/// The revealed text is deliberately not selectable (like the Quick Panel's): ⌘C from a text selection
/// would put the secret on the clipboard without the concealed type and without the scheduled wipe.
/// Copying goes through `AppModel.copy` (the Copy button, ⌘↩, or this card's context menu) instead.
private struct LibrarySensitivePreview: View {
    let model: AppModel
    let clip: ClipItem
    let kind: SensitiveKind
    @State private var isRevealed = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text(clip.previewText)
                .font(Theme.Typography.previewMono)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
                .padding(Theme.Spacing.l)
                .sensitiveMasked(true, label: "\(kind.label) hidden", isRevealed: isRevealed)
                .cardBackground()
                .contextMenu {
                    Button("Copy", systemImage: "doc.on.doc") { Task { await model.copy(clip) } }
                    Button(isRevealed ? "Hide" : "Reveal", systemImage: isRevealed ? "eye.slash" : "eye") {
                        withAnimation(Theme.Motion.smooth) { isRevealed.toggle() }
                    }
                }
            HStack(spacing: Theme.Spacing.s) {
                StatusPill(text: kind.label, systemImage: kind.systemImage, tint: kind.tint)
                TimelineView(.periodic(from: .now, by: 30)) { timeline in
                    if let expires = clip.expiresAt {
                        Label(ClipText.expiry(until: expires, now: timeline.date), systemImage: "timer")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Label("Never sent anywhere, masked everywhere", systemImage: "eye.slash")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: Theme.Spacing.s)
                Button {
                    withAnimation(Theme.Motion.smooth) { isRevealed.toggle() }
                } label: {
                    Label(isRevealed ? "Hide" : "Reveal", systemImage: isRevealed ? "eye.slash" : "eye")
                }
                .buttonStyle(.subtle)
                .help(isRevealed ? "Hide the secret" : "Show the secret")
            }
        }
    }
}

// MARK: - Metadata

private struct LibraryClipMetadata: View {
    let clip: ClipItem

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: Theme.Spacing.m) {
                contentCard.frame(minWidth: 250)
                activityCard.frame(minWidth: 250)
            }
            VStack(spacing: Theme.Spacing.m) {
                contentCard
                activityCard
            }
        }
    }

    private var stats: ClipText.Stats { ClipText.stats(for: clip) }

    private var contentCard: some View {
        Card(title: "Content", padding: Theme.Spacing.l) {
            VStack(spacing: Theme.Spacing.s) {
                MetadataRow("Source", value: clip.sourceAppName ?? "Unknown app", bundleID: clip.sourceBundleID)
                MetadataRow("Type", value: typeDescription)
                switch clip.contentType {
                case .text where !clip.isSensitive && [.link, .email].contains(clip.category):
                    if let host = ClipText.host(of: clip.text ?? "") {
                        MetadataRow("Domain", value: host)
                    }
                    MetadataRow("Characters", value: Formatters.count(stats.characters))
                case .text where !clip.isSensitive && clip.category != .color:
                    MetadataRow("Characters", value: Formatters.count(stats.characters))
                    if clip.category != .code, clip.category != .json {
                        MetadataRow("Words", value: Formatters.count(stats.words))
                    }
                    MetadataRow("Lines", value: Formatters.count(stats.lines))
                case .image:
                    if let w = clip.imageWidth, let h = clip.imageHeight {
                        MetadataRow("Size", value: "\(Formatters.count(w)) × \(Formatters.count(h)) px")
                    }
                    MetadataRow("Text recognized", value: clip.ocrText?.isEmpty == false ? "Yes" : "No")
                case .file:
                    MetadataRow("Items", value: Formatters.count(clip.filePaths?.count ?? 0))
                default:
                    EmptyView()
                }
            }
        }
    }

    private var activityCard: some View {
        Card(title: "Activity", padding: Theme.Spacing.l) {
            VStack(spacing: Theme.Spacing.s) {
                MetadataRow("First copied", value: RelativeTime.full(clip.createdAt))
                MetadataRow("Last used", value: RelativeTime.full(clip.lastUsedAt))
                MetadataRow("Copied", value: "\(Formatters.count(clip.copyCount))×")
                MetadataRow("Pasted", value: "\(Formatters.count(clip.pasteCount))×")
                if let expires = clip.expiresAt {
                    MetadataRow("Auto-deletes", value: RelativeTime.full(expires), systemImage: "timer")
                } else if clip.isPinned {
                    MetadataRow("Expires", value: "Never (pinned)", systemImage: "pin.fill")
                }
            }
        }
    }

    private var typeDescription: String {
        if let kind = clip.sensitiveKind { return kind.label }
        if clip.contentType == .image, let uti = clip.imageUTType {
            let name = uti.split(separator: ".").last.map { $0.uppercased() } ?? "Image"
            return "Image · \(name)"
        }
        return clip.category.displayName
    }
}

// MARK: - Multi-selection

/// Detail column when several clips are selected.
struct LibraryMultiClipSummary: View {
    let model: AppModel
    let clips: [ClipItem]
    let onDelete: () -> Void

    var body: some View {
        VStack(spacing: Theme.Spacing.l) {
            ZStack {
                ForEach(Array(clips.prefix(3).enumerated().reversed()), id: \.element.id) { index, clip in
                    ClipThumbnail(item: clip, size: 56, showsAppBadge: false)
                        .padding(6)
                        .background {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(Color(nsColor: .windowBackgroundColor))
                                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                        }
                        .rotationEffect(.degrees(Double(index) * -7))
                        .offset(x: CGFloat(index) * -14, y: CGFloat(index) * 4)
                }
            }
            .offset(x: CGFloat(min(clips.count, 3) - 1) * 7)
            .frame(height: 96)
            .accessibilityHidden(true)

            VStack(spacing: Theme.Spacing.xs) {
                Text("\(Formatters.count(clips.count)) clips selected")
                    .font(.title3.weight(.semibold))
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: Theme.Spacing.s) {
                let anyUnpinned = clips.contains { !$0.isPinned }
                Button {
                    for clip in clips where clip.isPinned != anyUnpinned { model.togglePin(clip) }
                } label: {
                    Label(anyUnpinned ? "Pin All" : "Unpin All", systemImage: anyUnpinned ? "pin" : "pin.slash")
                }
                .buttonStyle(.subtle)
                Button(role: .destructive, action: onDelete) {
                    Label("Delete \(Formatters.count(clips.count))", systemImage: "trash")
                }
                .buttonStyle(.subtle(tint: Theme.danger))
            }
            .controlSize(.large)
        }
        .padding(Theme.Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var summary: String {
        let pinned = clips.filter(\.isPinned).count
        let apps = Set(clips.compactMap(\.sourceAppName)).count
        var parts: [String] = []
        if apps > 0 { parts.append("from \(Formatters.count(apps, unit: "app"))") }
        if pinned > 0 { parts.append("\(Formatters.count(pinned)) pinned") }
        return parts.isEmpty ? "Press ⌫ to delete them." : parts.joined(separator: " · ").capitalizedFirst
    }
}

private extension String {
    var capitalizedFirst: String {
        guard let first else { return self }
        return String(first).uppercased() + dropFirst()
    }
}
