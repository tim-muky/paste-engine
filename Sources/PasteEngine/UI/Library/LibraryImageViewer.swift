import AppKit
import SwiftUI

// MARK: - Full-size image viewer

/// Full-size, zoomable look at an image clip (a sheet over the Library): pinch, ⌘+ / ⌘−, ⌘9 fit,
/// ⌘0 actual size. Shows the decrypted image the clip store already keeps in memory — nothing is
/// written to disk, so there is no temp file for other apps (or Quick Look's cache) to pick up.
struct LibraryImageViewer: View {
    let model: AppModel
    let clip: ClipItem
    let onClose: () -> Void

    @State private var image: NSImage?
    @State private var didFail = false
    @State private var zoom = LibraryZoomController()

    var body: some View {
        VStack(spacing: 0) {
            header
            HairlineDivider()
            ZStack {
                Theme.subtleFill
                if let image {
                    LibraryZoomableImage(image: image, controller: zoom)
                } else if didFail {
                    EmptyStateView(systemImage: "photo", title: "Couldn't open the image",
                                   message: "The encrypted image could not be read.")
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }
        }
        .frame(minWidth: 640, idealWidth: 980, maxWidth: .infinity, minHeight: 440, idealHeight: 700, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: clip.id) {
            image = await model.clips.fullImage(for: clip)
            didFail = image == nil
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: Theme.Spacing.m) {
            ClipThumbnail(item: clip, size: 30, showsAppBadge: false)
            VStack(alignment: .leading, spacing: 1) {
                Text(ClipText.title(for: clip))
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(sizeDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .layoutPriority(-1)
            Spacer(minLength: Theme.Spacing.m)
            zoomControls
            Button {
                Task { await model.copy(clip) }
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            .buttonStyle(.subtle)
            .help("Copy the image")
            Button("Done", action: onClose)
                .buttonStyle(.filledBrand)
                .keyboardShortcut(.cancelAction)
                .help("Close (Esc)")
        }
        .controlSize(.large)
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.m)
    }

    private var zoomControls: some View {
        HStack(spacing: 2) {
            Button(action: zoom.zoomOut) {
                Image(systemName: "minus.magnifyingglass")
            }
            .buttonStyle(.hoverIcon(size: 28))
            .keyboardShortcut("-", modifiers: .command)
            .help("Zoom Out (⌘−)")
            .accessibilityLabel(Text("Zoom out"))

            Menu {
                Button("Zoom to Fit  ⌘9", action: zoom.fit)
                Button("Actual Size  ⌘0", action: zoom.actualSize)
            } label: {
                Text(zoom.isFitting ? "Fit" : "\(Int((zoom.magnification * 100).rounded())) %")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .frame(minWidth: 46)
            }
            .menuStyle(.button)
            .buttonStyle(.subtle)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(image == nil)
            .help("Zoom level")

            Button(action: zoom.zoomIn) {
                Image(systemName: "plus.magnifyingglass")
            }
            .buttonStyle(.hoverIcon(size: 28))
            .keyboardShortcut("+", modifiers: .command)
            .help("Zoom In (⌘+)")
            .accessibilityLabel(Text("Zoom in"))
        }
        .disabled(image == nil)
        .background {
            // Shortcuts without a visible button (a pop-up menu's items only answer while it is open).
            Group {
                Button("Zoom In", action: zoom.zoomIn)  // ⌘= is the unshifted ⌘+ on most layouts
                    .keyboardShortcut("=", modifiers: .command)
                Button("Zoom to Fit", action: zoom.fit)
                    .keyboardShortcut("9", modifiers: .command)
                Button("Actual Size", action: zoom.actualSize)
                    .keyboardShortcut("0", modifiers: .command)
            }
            .hidden()
            .accessibilityHidden(true)
        }
    }

    private var sizeDescription: String {
        var parts: [String] = []
        if let uti = clip.imageUTType, let name = uti.split(separator: ".").last {
            parts.append(name.uppercased())
        }
        if let w = clip.imageWidth, let h = clip.imageHeight {
            parts.append("\(Formatters.count(w)) × \(Formatters.count(h)) px")
        }
        if let app = clip.sourceAppName, !app.isEmpty { parts.append(app) }
        return parts.isEmpty ? "Image" : parts.joined(separator: " · ")
    }
}

// MARK: - Zoom controller

/// Bridges the SwiftUI controls and the AppKit scroll view (which owns the magnification).
@MainActor @Observable
final class LibraryZoomController {
    private(set) var magnification: CGFloat = 1
    /// True while the image is kept fitted to the window (until the user zooms).
    private(set) var isFitting = true
    @ObservationIgnored fileprivate weak var scrollView: LibraryZoomScrollView?

    func zoomIn() { scrollView?.zoom(by: 1.25) }
    func zoomOut() { scrollView?.zoom(by: 1 / 1.25) }
    func fit() { scrollView?.zoomToFit() }
    func actualSize() { scrollView?.zoom(to: 1) }

    fileprivate func update(magnification: CGFloat, isFitting: Bool) {
        if abs(self.magnification - magnification) > 0.001 { self.magnification = magnification }
        if self.isFitting != isFitting { self.isFitting = isFitting }
    }
}

// MARK: - AppKit image view

private struct LibraryZoomableImage: NSViewRepresentable {
    let image: NSImage
    let controller: LibraryZoomController

    func makeNSView(context: Context) -> LibraryZoomScrollView {
        let scrollView = LibraryZoomScrollView()
        scrollView.contentView = LibraryCenteringClipView()
        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.02
        scrollView.maxMagnification = 16
        scrollView.documentView = Self.imageView(for: image)
        scrollView.onZoomChange = { [weak controller] magnification, isFitting in
            controller?.update(magnification: magnification, isFitting: isFitting)
        }
        controller.scrollView = scrollView
        return scrollView
    }

    func updateNSView(_ scrollView: LibraryZoomScrollView, context: Context) {
        controller.scrollView = scrollView
        guard let imageView = scrollView.documentView as? NSImageView, imageView.image !== image else { return }
        scrollView.documentView = Self.imageView(for: image)
        scrollView.zoomToFit()
    }

    private static func imageView(for image: NSImage) -> NSImageView {
        let size = NSSize(width: max(image.size.width, 1), height: max(image.size.height, 1))
        let view = NSImageView(frame: NSRect(origin: .zero, size: size))
        view.image = image
        view.imageScaling = .scaleAxesIndependently
        view.imageFrameStyle = .none
        view.animates = true
        view.setAccessibilityLabel("Image, \(Int(size.width)) by \(Int(size.height)) points")
        return view
    }
}

/// Magnifying scroll view that keeps the image fitted to its bounds until the user zooms.
final class LibraryZoomScrollView: NSScrollView {
    private(set) var isFitting = true
    var onZoomChange: (@MainActor (CGFloat, Bool) -> Void)?
    private var boundsObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override var contentView: NSClipView {
        didSet { observeBounds() }
    }

    override func layout() {
        super.layout()
        if isFitting { applyFit() }
    }

    override func magnify(with event: NSEvent) {
        isFitting = false
        super.magnify(with: event)
    }

    override func smartMagnify(with event: NSEvent) {
        isFitting = false
        super.smartMagnify(with: event)
    }

    func zoom(by factor: CGFloat) {
        zoom(to: magnification * factor)
    }

    func zoom(to value: CGFloat) {
        isFitting = false
        let clamped = min(max(value, minMagnification), maxMagnification)
        let visible = contentView.documentVisibleRect
        setMagnification(clamped, centeredAt: NSPoint(x: visible.midX, y: visible.midY))
        report()
    }

    func zoomToFit() {
        isFitting = true
        applyFit()
    }

    /// Breathing room around a fitted image.
    private static let fitMargin: CGFloat = 20

    /// Largest magnification (≤ 100 %) that shows the whole image with a small margin.
    private func applyFit() {
        guard let document = documentView, document.frame.width > 0, document.frame.height > 0,
              contentSize.width > 0, contentSize.height > 0 else { return }
        let width = max(contentSize.width - 2 * Self.fitMargin, 1)
        let height = max(contentSize.height - 2 * Self.fitMargin, 1)
        let scale = min(width / document.frame.width, height / document.frame.height, 1)
        let target = min(max(scale, minMagnification), maxMagnification)
        if abs(magnification - target) > 0.0001 {
            setMagnification(target, centeredAt: NSPoint(x: document.frame.midX, y: document.frame.midY))
        }
        report()
    }

    private func observeBounds() {
        if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
        contentView.postsBoundsChangedNotifications = true
        // Pinch, smart zoom and programmatic zoom all change the clip view's bounds.
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: contentView, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.report() }
        }
    }

    private func report() {
        onZoomChange?(magnification, isFitting)
    }

    deinit {
        if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
    }
}

/// Keeps a document smaller than the visible area centered instead of pinned to the bottom-left corner.
private final class LibraryCenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView else { return rect }
        if rect.width > document.frame.width { rect.origin.x = (document.frame.width - rect.width) / 2 }
        if rect.height > document.frame.height { rect.origin.y = (document.frame.height - rect.height) / 2 }
        return rect
    }
}
