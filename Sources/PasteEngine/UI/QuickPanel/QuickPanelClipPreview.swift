import AppKit
import SwiftUI

// MARK: - Clip preview

/// Right pane of the clipboard tab: title (double-click to rename), type pill, actions, type-specific
/// content and a metadata line.
struct QuickPanelClipPreview: View {
    let controller: QuickPanelController
    let clip: ClipItem
    var focus: FocusState<QuickPanelFocus?>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            QuickPanelClipPreviewHeader(controller: controller, clip: clip, focus: focus)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            QuickPanelClipMeta(controller: controller, clip: clip)
        }
        .padding(.horizontal, QuickPanelMetrics.previewPadding)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var content: some View {
        if clip.isSensitive {
            QuickPanelSensitiveContent(controller: controller, clip: clip)
        } else {
            switch clip.contentType {
            case .image:
                QuickPanelImageContent(controller: controller, clip: clip)
            case .file:
                QuickPanelFilesContent(clip: clip)
            case .text:
                switch clip.category {
                case .color where clip.color != nil:
                    QuickPanelColorContent(controller: controller, clip: clip, color: clip.color!)
                case .link:
                    QuickPanelLinkContent(controller: controller, clip: clip)
                default:
                    QuickPanelTextContent(controller: controller, clip: clip)
                }
            }
        }
    }
}

// MARK: - Header

private struct QuickPanelClipPreviewHeader: View {
    let controller: QuickPanelController
    let clip: ClipItem
    var focus: FocusState<QuickPanelFocus?>.Binding

    var body: some View {
        @Bindable var controller = controller
        HStack(alignment: .center, spacing: Theme.Spacing.s) {
            VStack(alignment: .leading, spacing: 6) {
                if controller.renamingClipID == clip.id {
                    TextField("Title", text: $controller.renameText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15, weight: .semibold))
                        .focused(focus, equals: .rename)
                        .focusEffectDisabled()
                        .padding(.horizontal, 6)
                        .frame(height: 22)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.subtleFill))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Theme.brand.opacity(0.55), lineWidth: 1))
                        .padding(.horizontal, -6)
                        .onSubmit { controller.commitRename() }
                } else {
                    Text(QuickPanelClipFormat.title(for: clip))
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(QuickPanelClipFormat.titleTruncation(for: clip))
                        .frame(height: 22)
                        .help("Double-click to rename")
                        .onTapGesture(count: 2) { controller.beginRename(clip) }
                }
                badges
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            actions
        }
    }

    private var badges: some View {
        HStack(spacing: 5) {
            if let kind = clip.sensitiveKind {
                StatusPill(text: ClipText.hiddenBadge, systemImage: "eye.slash", tint: kind.tint)
            } else {
                StatusPill(text: clip.category.displayName, systemImage: clip.category.systemImage,
                           tint: clip.category == .plain ? .secondary : clip.category.tint)
            }
            if clip.isPinned {
                StatusPill(text: "Pinned", systemImage: "pin.fill", tint: .secondary)
            }
            if QuickPanelClipFormat.isFormatted(clip) {
                StatusPill(text: "Formatted", systemImage: "textformat", tint: .purple)
            }
            if clip.ocrText?.isEmpty == false {
                StatusPill(text: ClipText.textRecognized, systemImage: "text.viewfinder", tint: .blue)
            }
            if clip.promptSuggestion == .suggested {
                StatusPill(text: "Looks like a prompt", systemImage: "sparkles", tint: Theme.promptAccent)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 2) {
            Button { controller.togglePin(clip) } label: {
                Label(clip.isPinned ? "Unpin" : "Pin", systemImage: clip.isPinned ? "pin.slash" : "pin")
            }
            .help(clip.isPinned ? "Unpin  ⌘P" : "Pin  ⌘P")

            if controller.canSaveAsPrompt(clip) {
                Button { controller.saveAsPrompt(clip) } label: { Label("Save as Prompt", systemImage: "sparkles") }
                    .help("Save as Prompt  ⌘S")
            }

            Button { controller.copy(clip) } label: { Label("Copy", systemImage: "doc.on.doc") }
                .help("Copy  ⌘↩")

            Button { controller.delete(clip) } label: { Label("Delete", systemImage: "trash") }
                .help("Delete  ⌘⌫")
        }
        .buttonStyle(.hoverIcon(size: 26))
        .labelStyle(.iconOnly)
    }
}

// MARK: - Text

private struct QuickPanelTextContent: View {
    let controller: QuickPanelController
    let clip: ClipItem

    private var isCode: Bool { clip.category == .code || clip.category == .json }

    var body: some View {
        // Short text: the card hugs it. Long text: the card fills the pane and scrolls.
        ViewThatFits(in: .vertical) {
            card(scrolls: false)
            card(scrolls: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func card(scrolls: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if isCode {
                // Code keeps its lines and indentation (what gets pasted): it scrolls sideways instead of
                // wrapping, like the Library. Long code scrolls both ways in one scroll view.
                ScrollView(scrolls ? [.vertical, .horizontal] : .horizontal) { codeText }
                    .scrollIndicators(.automatic)
                    .quickPanelTrailingOverflowFade()
                    .frame(maxWidth: .infinity, maxHeight: scrolls ? .infinity : nil, alignment: .topLeading)
                if truncationText != nil {
                    // Outside the scroll view, so it never scrolls sideways with the code.
                    truncationNote
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                }
            } else if scrolls {
                ScrollView(.vertical) { textBody }
                    .scrollIndicators(.automatic)
                    .frame(maxHeight: .infinity)
            } else {
                textBody.fixedSize(horizontal: false, vertical: true)
            }
            if let action = mailOrPhoneAction {
                HairlineDivider()
                HStack {
                    Spacer()
                    Button { NSWorkspace.shared.open(action.url) } label: {
                        Label(action.title, systemImage: action.symbol)
                    }
                    .buttonStyle(.subtle(tint: clip.category.tint))
                    .controlSize(.small)
                }
                .padding(.horizontal, 10)
                .frame(height: 36)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .cardBackground()
    }

    private var textBody: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(QuickPanelHighlighter.highlight(clip.previewText, query: controller.trimmedQuery, background: true))
                .font(Theme.Typography.preview)
                .lineSpacing(3)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            truncationNote
        }
        .padding(14)
    }

    /// Code at its natural width (never wrapped); the padding sits inside the scroll view so scrolled
    /// lines run to the card's edge.
    private var codeText: some View {
        Text(QuickPanelHighlighter.highlight(clip.previewText, query: controller.trimmedQuery, background: true))
            .font(Theme.Typography.previewMono)
            .lineSpacing(2.5)
            .foregroundStyle(.primary)
            .textSelection(.enabled)
            .fixedSize(horizontal: true, vertical: false)
            .padding(14)
    }

    /// "Showing the first N of M characters" when the preview is shortened.
    private var truncationText: String? {
        let shown = clip.previewText.count
        let total = ClipText.stats(for: clip).characters
        guard total > shown else { return nil }
        return "Showing the first \(Formatters.count(shown)) of \(Formatters.count(total)) characters"
    }

    @ViewBuilder
    private var truncationNote: some View {
        if let truncationText {
            Text(truncationText)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var mailOrPhoneAction: (title: String, symbol: String, url: URL)? {
        let value = (clip.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch clip.category {
        case .email:
            guard let url = URL(string: "mailto:\(value)") else { return nil }
            return ("New Email", "envelope", url)
        case .phone:
            let digits = value.filter { $0.isNumber || $0 == "+" }
            guard !digits.isEmpty, let url = URL(string: "tel:\(digits)") else { return nil }
            return ("Call", "phone", url)
        default:
            return nil
        }
    }
}

// MARK: - Link

private struct QuickPanelLinkContent: View {
    let controller: QuickPanelController
    let clip: ClipItem

    var body: some View {
        let raw = (clip.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let url = URL(string: raw)
        let host = url?.host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? raw
        let path = url.map { u -> String in
            var p = u.path()
            if let q = u.query() { p += "?" + q }
            return p == "/" ? "" : p
        } ?? ""

        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack(spacing: Theme.Spacing.m) {
                IconTile(systemName: "globe", tint: .blue, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(host)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    if !path.isEmpty {
                        Text(path)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
            }

            Text(raw)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .lineLimit(5)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous).fill(Theme.subtleFill))

            HStack(spacing: Theme.Spacing.s) {
                if let url, url.scheme != nil {
                    Button { NSWorkspace.shared.open(url) } label: {
                        Label("Open", systemImage: "arrow.up.right")
                    }
                    .buttonStyle(.filledBrand)
                }
                Button { controller.copy(clip) } label: { Label("Copy Link", systemImage: "doc.on.doc") }
                    .buttonStyle(.subtle)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardBackground()
    }
}

// MARK: - Color

private struct QuickPanelColorContent: View {
    let controller: QuickPanelController
    let clip: ClipItem
    let color: RGBAColor

    var body: some View {
        VStack(spacing: Theme.Spacing.m) {
            HStack(alignment: .center, spacing: Theme.Spacing.l) {
                ColorSwatch(color: color, size: 112)
                    .shadow(color: Color(rgbaColor: color).opacity(0.35), radius: 10, y: 4)
                VStack(spacing: 0) {
                    row("HEX", ColorSwatch.hexString(for: color))
                    HairlineDivider()
                    row("RGB", ColorSwatch.rgbString(for: color))
                    HairlineDivider()
                    row("HSL", Self.hslString(for: color))
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardBackground()

            HStack(spacing: Theme.Spacing.m) {
                contrastSample(text: .white, label: "White text")
                contrastSample(text: .black, label: "Black text")
            }
        }
    }

    /// The color as a background with white / black "Aa" and its WCAG contrast ratio.
    private func contrastSample(text: Color, label: String) -> some View {
        let ratio = Self.contrastRatio(color, againstWhite: text == .white)
        let grade = ratio >= 7 ? "AAA" : ratio >= 4.5 ? "AA" : ratio >= 3 ? "AA Large" : "Low"
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.row + 2, style: .continuous)
        return HStack(spacing: Theme.Spacing.s) {
            Text("Aa")
                .font(.system(size: 20, weight: .semibold))
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                Text(String(format: "%.1f : 1", ratio))
                    .font(.system(size: 11, design: .rounded).monospacedDigit())
                    .opacity(0.8)
            }
            Spacer(minLength: 0)
            Text(grade)
                .font(Theme.Typography.badge)
                .padding(.horizontal, 5)
                .frame(height: 16)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.badge, style: .continuous)
                    .fill(text.opacity(0.18)))
        }
        .foregroundStyle(text)
        .padding(.horizontal, 12)
        .frame(height: 52)
        .frame(maxWidth: .infinity)
        .background(shape.fill(Color(rgbaColor: RGBAColor(red: color.red, green: color.green, blue: color.blue))))
        .overlay(shape.strokeBorder(Theme.hairlineStrong, lineWidth: 0.5))
        .accessibilityElement(children: .combine)
    }

    static func contrastRatio(_ c: RGBAColor, againstWhite: Bool) -> Double {
        func channel(_ v: Double) -> Double {
            let x = v.isFinite ? min(max(v, 0), 1) : 0
            return x <= 0.039_28 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * channel(c.red) + 0.7152 * channel(c.green) + 0.0722 * channel(c.blue)
        return againstWhite ? 1.05 / (luminance + 0.05) : (luminance + 0.05) / 0.05
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(label)
                .font(Theme.Typography.metadataLabel.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 32, alignment: .leading)
            Text(value)
                .font(.system(size: 13, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            Button { controller.model.copyText(value, message: "Copied \(label)") } label: {
                Label("Copy \(label)", systemImage: "doc.on.doc")
            }
            .buttonStyle(.hoverIcon(size: 24))
            .labelStyle(.iconOnly)
            .help("Copy \(label)")
        }
        .frame(height: 36)
    }

    static func hslString(for c: RGBAColor) -> String {
        func clamp(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }
        let r = clamp(c.red), g = clamp(c.green), b = clamp(c.blue)
        let maxV = max(r, g, b), minV = min(r, g, b)
        let l = (maxV + minV) / 2
        var h = 0.0, s = 0.0
        let d = maxV - minV
        if d > 0.000_1 {
            s = l > 0.5 ? d / (2 - maxV - minV) : d / (maxV + minV)
            switch maxV {
            case r: h = (g - b) / d + (g < b ? 6 : 0)
            case g: h = (b - r) / d + 2
            default: h = (r - g) / d + 4
            }
            h /= 6
        }
        return "hsl(\(Int((h * 360).rounded())), \(Int((s * 100).rounded()))%, \(Int((l * 100).rounded()))%)"
    }
}

// MARK: - Image

private struct QuickPanelImageContent: View {
    let controller: QuickPanelController
    let clip: ClipItem
    @State private var fullImage: NSImage?
    @State private var ocrTextHeight: CGFloat = 32

    var body: some View {
        VStack(spacing: Theme.Spacing.m) {
            imageView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let ocr = clip.ocrText, !ocr.isEmpty {
                ocrSection(ocr)
            }
        }
        .task(id: clip.id) {
            fullImage = await controller.model.clips.fullImage(for: clip)
        }
    }

    @ViewBuilder
    private var imageView: some View {
        if let image = fullImage ?? ClipThumbnail.thumbnailImage(for: clip) {
            let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .background(QuickPanelCheckerboard(cell: 8))
                .clipShape(shape)
                .overlay(shape.strokeBorder(Theme.hairlineStrong, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(Text(ClipText.title(for: clip)))
        } else {
            VStack(spacing: Theme.Spacing.s) {
                Image(systemName: "photo")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(.tertiary)
                ProgressView().controlSize(.small)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .cardBackground()
        }
    }

    private func ocrSection(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "text.viewfinder")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.blue)
                Text("Recognized Text")
                    .font(Theme.Typography.sectionHeader)
                    .foregroundStyle(.secondary)
                Spacer()
                Button { controller.copyRecognizedText(clip) } label: { Label("Copy Text", systemImage: "doc.on.doc") }
                    .buttonStyle(.subtle)
                    .controlSize(.small)
            }
            // Hugs short text, scrolls beyond ~3 lines.
            ScrollView(.vertical) {
                Text(text)
                    .font(.system(size: 12))
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { ocrTextHeight = $0 }
            }
            .frame(height: min(max(ocrTextHeight, 16), 54))
            .mask(QuickPanelBottomFade(height: ocrTextHeight > 54 ? 10 : 0))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .cardBackground(cornerRadius: Theme.Radius.row + 2)
    }
}

// MARK: - Files

private struct QuickPanelFilesContent: View {
    let clip: ClipItem
    @State private var existing: Set<String> = []
    @State private var didCheck = false

    var body: some View {
        // Few files: the card hugs them. Many: it fills the pane and scrolls.
        ViewThatFits(in: .vertical) {
            card(scrolls: false)
            card(scrolls: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: clip.id) {
            let paths = clip.filePaths ?? []
            let found = await Task.detached(priority: .userInitiated) {
                Set(paths.filter { FileManager.default.fileExists(atPath: $0) })
            }.value
            existing = found
            didCheck = true
        }
    }

    private func card(scrolls: Bool) -> some View {
        let paths = clip.filePaths ?? []
        let list = VStack(spacing: 0) {
            ForEach(Array(paths.enumerated()), id: \.offset) { index, path in
                if index > 0 { HairlineDivider().padding(.leading, 54) }
                fileRow(path, exists: !didCheck || existing.contains(path))
            }
        }
        .padding(.vertical, 4)
        return VStack(spacing: 0) {
            if scrolls {
                ScrollView(.vertical) { list }
                    .frame(maxHeight: .infinity)
            } else {
                list.fixedSize(horizontal: false, vertical: true)
            }
            HairlineDivider()
            HStack(spacing: Theme.Spacing.s) {
                Text(Formatters.count(paths.count, unit: "file"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if didCheck, existing.count < paths.count {
                    Text("· \(paths.count - existing.count) missing")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Spacer()
                Button {
                    let urls = paths.filter { existing.contains($0) }.map { URL(fileURLWithPath: $0) }
                    NSWorkspace.shared.activateFileViewerSelecting(urls)
                } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                }
                .buttonStyle(.subtle)
                .controlSize(.small)
                .disabled(didCheck && existing.isEmpty)
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .cardBackground()
    }

    private func fileRow(_ path: String, exists: Bool) -> some View {
        let url = URL(fileURLWithPath: path)
        let folder = url.deletingLastPathComponent().path
            .replacingOccurrences(of: NSHomeDirectory(), with: "~")
        return HStack(spacing: Theme.Spacing.m) {
            Image(nsImage: QuickPanelFileIcons.icon(for: path))
                .resizable()
                .interpolation(.high)
                .frame(width: 30, height: 30)
                .saturation(exists ? 1 : 0)
            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(exists ? folder : "Missing · \(folder)")
                    .font(.caption)
                    .foregroundStyle(exists ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.orange))
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 0)
        }
        .opacity(exists ? 1 : 0.55)
        .padding(.horizontal, 12)
        .frame(height: 48)
        .help(path)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Sensitive

private struct QuickPanelSensitiveContent: View {
    let controller: QuickPanelController
    let clip: ClipItem

    var body: some View {
        let kind = clip.sensitiveKind ?? .password
        let revealed = controller.revealedSensitiveID == clip.id
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            QuickPanelSecretText(text: clip.previewText, label: "\(kind.label) hidden", forceReveal: revealed)
                .frame(maxWidth: .infinity, maxHeight: 150)
                .cardBackground()

            HStack(spacing: Theme.Spacing.m) {
                IconTile(systemName: kind.systemImage, tint: kind.tint, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Looks like \(phrase(for: kind))")
                        .font(.system(size: 13, weight: .semibold))
                    Text(controller.model.preferences.clearSensitivePasteboardAfter > 0
                         ? "Kept hidden · cleared from clipboard after pasting" : "Kept hidden")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let expires = clip.expiresAt {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        StatusPill(text: QuickPanelClipFormat.expiryText(until: expires, now: context.date),
                                   systemImage: "timer", tint: kind.tint)
                    }
                }
            }

            Button {
                controller.animate(Theme.Motion.smooth) {
                    controller.revealedSensitiveID = revealed ? nil : clip.id
                }
            } label: {
                Label(revealed ? "Hide" : "Reveal", systemImage: revealed ? "eye.slash" : "eye")
            }
            .buttonStyle(.subtle)
            .controlSize(.small)
            Spacer(minLength: 0)
        }
    }

    private func phrase(for kind: SensitiveKind) -> String {
        switch kind {
        case .privateKey: "a private key"
        case .apiKey: "an API key"
        case .accessToken: "an access token"
        case .jwt: "a JSON Web Token"
        case .creditCard: "a card number"
        case .iban: "an IBAN"
        case .password: "a password"
        case .oneTimeCode: "a one-time code"
        }
    }
}

/// A secret that is never drawn at rest: a fixed-length placeholder sits under the blur mask and the
/// real characters are rendered only while the pointer is over it or Reveal is on. (Blur alone still
/// paints the glyphs, and offscreen captures skip blur filters entirely.)
private struct QuickPanelSecretText: View {
    let text: String
    let label: String
    let forceReveal: Bool
    @State private var isHovered = false

    var body: some View {
        let revealed = isHovered || forceReveal
        Text(revealed ? text : String(repeating: "•", count: 28))
            .font(Theme.Typography.previewMono)
            .lineSpacing(2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(14)
            .sensitiveMasked(true, label: label, isRevealed: revealed)
            .onHover { hovering in isHovered = hovering }
    }
}

// MARK: - Meta line

private struct QuickPanelClipMeta: View {
    let controller: QuickPanelController
    let clip: ClipItem

    var body: some View {
        let _ = controller.state.openCount
        HStack(spacing: 6) {
            if let bundleID = clip.sourceBundleID, AppIconView.icon(forBundleID: bundleID) != nil {
                AppIconView(bundleID: bundleID, size: 15)
            }
            ViewThatFits(in: .horizontal) {
                QuickPanelDotLine(parts: parts(full: true))
                QuickPanelDotLine(parts: parts(full: false))
            }
            .help(RelativeTime.full(clip.createdAt))
            Spacer(minLength: Theme.Spacing.s)
            if clip.copyCount > 1 || clip.pasteCount > 0 {
                Text(usage)
                    .lineLimit(1)
            }
        }
        .font(Theme.Typography.metadataLabel.monospacedDigit())
        .foregroundStyle(.secondary)
        .frame(height: 18)
    }

    private var usage: String {
        var parts: [String] = []
        if clip.copyCount > 1 { parts.append("Copied \(clip.copyCount)×") }
        if clip.pasteCount > 0 { parts.append("Pasted \(clip.pasteCount)×") }
        return parts.joined(separator: " · ")
    }

    private func parts(full: Bool) -> [String] {
        var parts: [String] = []
        if let app = QuickPanelClipFormat.appName(for: clip) { parts.append(app) }
        parts.append(RelativeTime.short(clip.lastUsedAt))
        switch clip.contentType {
        case .text where QuickPanelClipFormat.showsTextStats(clip):
            let stats = ClipText.stats(for: clip)
            parts.append(Formatters.count(stats.characters, unit: "char"))
            if full {
                parts.append(Formatters.count(stats.words, unit: "word"))
                if stats.lines > 1 { parts.append(Formatters.count(stats.lines, unit: "line")) }
            }
        case .image:
            if let w = clip.imageWidth, let h = clip.imageHeight { parts.append("\(w)×\(h)") }
            if full, let uti = clip.imageUTType, let ext = uti.split(separator: ".").last { parts.append(ext.uppercased()) }
        case .file:
            parts.append(Formatters.count(clip.filePaths?.count ?? 0, unit: "file"))
        default:
            break
        }
        return parts
    }
}
