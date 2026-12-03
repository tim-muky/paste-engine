import AppKit

/// The menu bar icon, drawn in code as a **template image** — macOS tints it for light, dark, tinted
/// and "reduce transparency" menu bars, and for the highlighted (pressed / dashboard open) state.
///
/// The mark is the app icon's glyph: a translucent back card behind a solid front card, the brand
/// sparkle cut into the front one. Geometry sits on whole points (whole pixels at @1x *and* @2x), and
/// the symbols on the front card have a hand-tuned @1x version: the drawing handler asks its context
/// for the real device scale, so a non-Retina display gets pixel-exact shapes instead of a blur.
///
/// States never change the outline of the mark — only the symbol on the front card does, so the item
/// keeps its width and its neighbours never shift:
///   • normal  — sparkle
///   • paused  — pause bars, back card dimmed
///   • locked  — padlock
///   • failed  — exclamation mark
/// A capture "pulse" frame (`pulse` 0…1) grows the sparkle and lights a small accent glint in the
/// free top-trailing corner — the same accent as the app icon. It never shows anything about content.
enum StatusItemIcon {
    enum Variant: String, CaseIterable, Sendable {
        case normal, paused, locked, failed

        /// Accessibility suffix ("Paste Engine, locked").
        var accessibilityState: String {
            switch self {
            case .normal: "recording, encrypted"
            case .paused: "recording paused"
            case .locked: "locked"
            case .failed: "vault unavailable"
            }
        }
    }

    /// Point size of the image (square). 18 pt is the standard menu bar extra glyph box.
    static let size = NSSize(width: 18, height: 18)

    /// Template image for `variant`. `pulse` (0…1) is the capture-pulse amount; 0 = resting.
    /// Images are cached per variant and quantized pulse step (they are drawn lazily per scale).
    @MainActor
    static func image(_ variant: Variant, pulse: CGFloat = 0) -> NSImage {
        let step = Int((min(max(pulse, 0), 1) * CGFloat(pulseSteps)).rounded())
        let key = "\(variant.rawValue)-\(step)"
        if let cached = cache[key] { return cached }
        let amount = CGFloat(step) / CGFloat(pulseSteps)
        let image = NSImage(size: size, flipped: true) { rect in
            draw(variant, pulse: amount, in: rect)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "\(AppEnvironment.appName), \(variant.accessibilityState)"
        cache[key] = image
        return image
    }

    /// Pulse quantization (frames of the capture animation share these images).
    static let pulseSteps = 12

    /// The icon rendered into a bitmap at exactly `scale` pixels per point (alpha only, black) — what a
    /// display of that scale shows. For previews of the @1x (non-Retina) shapes; not cached.
    @MainActor
    static func bitmap(_ variant: Variant, pulse: CGFloat = 0, scale: Int) -> NSImage? {
        let pixels = Int(size.width) * scale
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image(variant, pulse: pulse).draw(in: NSRect(origin: .zero, size: size))
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        let result = NSImage(size: size)
        result.addRepresentation(rep)
        result.isTemplate = true
        return result
    }

    @MainActor private static var cache: [String: NSImage] = [:]

    // MARK: Geometry (points, flipped: y grows downward, 18 × 18 box — all on whole points)

    /// Back card (top-leading) and front card (bottom-trailing): 12 pt squares offset by 4 pt, like the
    /// app icon's stacked cards (whose offset is about a quarter of a card).
    static let backCard = NSRect(x: 1, y: 1, width: 12, height: 12)
    static let frontCard = NSRect(x: 5, y: 5, width: 12, height: 12)
    private static let cardRadius: CGFloat = 3
    /// Transparent gap that separates the front card from the back card.
    private static let gap: CGFloat = 1
    /// Back card fill (template alpha): translucent like the app icon's frosted back card.
    private static let backAlpha: CGFloat = 0.5
    private static let pausedBackAlpha: CGFloat = 0.28
    /// Centre of the symbol on the front card (a pixel corner at @1x and @2x).
    private static let symbolCenter = CGPoint(x: 11, y: 11)
    /// Centre of the pulse glint (a pixel centre at @1x).
    private static let glintCenter = CGPoint(x: 15.5, y: 2.5)

    /// Draws the glyph in black (template images only use alpha) into the current context.
    static func draw(_ variant: Variant, pulse: CGFloat, in rect: NSRect) {
        guard let context = NSGraphicsContext.current else { return }
        let scale = min(rect.width / size.width, rect.height / size.height)
        context.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.translateX(by: rect.minX, yBy: rect.minY)
        transform.scale(by: scale)
        transform.concat()
        // Device pixels per point after the transform: 1 on a non-Retina display, 2 on Retina, more in
        // a magnified preview. Below 1.5 the pixel-tuned @1x shapes are used.
        let deviceScale = abs(context.cgContext.userSpaceToDeviceSpaceTransform.a)
        let pixelTuned = deviceScale < 1.5

        // Back card: a translucent fill (dimmed further while paused).
        NSColor.black.withAlphaComponent(variant == .paused ? pausedBackAlpha : backAlpha).setFill()
        NSBezierPath(roundedRect: backCard, xRadius: cardRadius, yRadius: cardRadius).fill()

        // Knock the front card (plus a gap) out of the back card, then fill the front card.
        context.compositingOperation = .clear
        NSBezierPath(roundedRect: frontCard.insetBy(dx: -gap, dy: -gap),
                     xRadius: cardRadius + gap, yRadius: cardRadius + gap).fill()
        context.compositingOperation = .sourceOver
        NSColor.black.setFill()
        NSBezierPath(roundedRect: frontCard, xRadius: cardRadius, yRadius: cardRadius).fill()

        // The symbol on the front card is cut out (transparent), so the menu bar shows through.
        context.compositingOperation = .clear
        symbolPaths(variant, pulse: pulse, pixelTuned: pixelTuned).forEach { $0.fill() }
        context.compositingOperation = .sourceOver

        // Pulse: a small accent glint twinkles in the free top-trailing corner.
        if pulse > 0.01 { drawGlint(pulse: pulse, pixelTuned: pixelTuned) }
        context.restoreGraphicsState()
    }

    /// The front card's symbol, as paths to cut out.
    static func symbolPaths(_ variant: Variant, pulse: CGFloat, pixelTuned: Bool) -> [NSBezierPath] {
        let c = symbolCenter
        switch variant {
        case .normal:
            // 8 pt (8 px at @1x: arms two pixels wide at the centre), growing a little with the pulse.
            let side = 8 + (pixelTuned ? 2 : 1) * pulse
            return [sparklePath(center: c, side: side, waist: pixelTuned ? 0.26 : 0.2)]
        case .paused:
            // Two 2 × 6 bars with a 2 pt gap.
            let radius: CGFloat = pixelTuned ? 0 : 0.5
            return [NSRect(x: 8, y: 8, width: 2, height: 6), NSRect(x: 12, y: 8, width: 2, height: 6)].map {
                NSBezierPath(roundedRect: $0, xRadius: radius, yRadius: radius)
            }
        case .locked:
            return lockPaths(pixelTuned: pixelTuned)
        case .failed:
            if pixelTuned {
                return [NSBezierPath(rect: NSRect(x: 10, y: 7, width: 2, height: 5)),
                        NSBezierPath(rect: NSRect(x: 10, y: 13, width: 2, height: 2))]
            }
            return [NSBezierPath(roundedRect: NSRect(x: 10, y: 6.5, width: 2, height: 6), xRadius: 1, yRadius: 1),
                    NSBezierPath(ovalIn: NSRect(x: 9.9, y: 13.4, width: 2.2, height: 2.2))]
        }
    }

    /// Padlock: a 6 × 4 body with a shackle above it. @1x is drawn pixel by pixel (an arch two pixels
    /// wide inside, rounded by half-covered corner pixels); larger scales stroke a real arc.
    private static func lockPaths(pixelTuned: Bool) -> [NSBezierPath] {
        if pixelTuned {
            var paths = [NSBezierPath(rect: NSRect(x: 8, y: 11, width: 6, height: 4)),   // body
                         NSBezierPath(rect: NSRect(x: 9, y: 9, width: 1, height: 2)),    // left leg
                         NSBezierPath(rect: NSRect(x: 12, y: 9, width: 1, height: 2)),   // right leg
                         NSBezierPath(rect: NSRect(x: 10, y: 8, width: 2, height: 1))]   // top
            // Rounded shoulders: quarter-covered corner pixels.
            for x in [9.5, 12.0] {
                paths.append(NSBezierPath(rect: NSRect(x: x, y: 8.5, width: 0.5, height: 0.5)))
            }
            return paths
        }
        let body = NSBezierPath(roundedRect: NSRect(x: 8, y: 11, width: 6, height: 4), xRadius: 1, yRadius: 1)
        let stroke: CGFloat = 1.1
        let radius: CGFloat = 1.5                   // centreline radius: legs at x 9.5 and 12.5
        let arcCenter = CGPoint(x: 11, y: 9.4)
        let shackle = NSBezierPath()
        shackle.move(to: CGPoint(x: arcCenter.x - radius, y: 11.5))
        shackle.line(to: CGPoint(x: arcCenter.x - radius, y: arcCenter.y))
        // In this flipped space increasing angles run clockwise on screen: 180° → 360° passes over the top.
        shackle.appendArc(withCenter: arcCenter, radius: radius, startAngle: 180, endAngle: 360, clockwise: false)
        shackle.line(to: CGPoint(x: arcCenter.x + radius, y: 11.5))
        shackle.lineWidth = stroke
        shackle.lineCapStyle = .butt
        return [body, shackle.strokedOutline()]
    }

    /// The accent glint of the capture pulse (drawn, not cut out). @1x: a bright core pixel with four
    /// soft rays (a twinkle, not a "+" sign); larger scales: a small brand sparkle.
    private static func drawGlint(pulse: CGFloat, pixelTuned: Bool) {
        let alpha = min(1, pulse * 1.25)
        let c = glintCenter
        if pixelTuned {
            NSColor.black.withAlphaComponent(alpha).setFill()
            NSBezierPath(rect: NSRect(x: c.x - 0.5, y: c.y - 0.5, width: 1, height: 1)).fill()
            NSColor.black.withAlphaComponent(alpha * 0.55).setFill()
            for (dx, dy) in [(-1.0, 0.0), (1.0, 0.0), (0.0, -1.0), (0.0, 1.0)] {
                NSBezierPath(rect: NSRect(x: c.x - 0.5 + dx, y: c.y - 0.5 + dy, width: 1, height: 1)).fill()
            }
            return
        }
        NSColor.black.withAlphaComponent(alpha).setFill()
        sparklePath(center: c, side: 2.6 + 1.8 * pulse, waist: 0.22).fill()
    }

    // MARK: Paths

    /// Four-point star with concave sides — the brand sparkle (`BrandSparkle`), as an AppKit path.
    static func sparklePath(center c: CGPoint, side: CGFloat, waist: CGFloat) -> NSBezierPath {
        let r = side / 2
        let k = min(max(waist, 0), 0.5)
        let path = NSBezierPath()
        let top = CGPoint(x: c.x, y: c.y - r), right = CGPoint(x: c.x + r, y: c.y)
        let bottom = CGPoint(x: c.x, y: c.y + r), left = CGPoint(x: c.x - r, y: c.y)
        path.move(to: top)
        quad(path, to: right, control: CGPoint(x: c.x + r * k, y: c.y - r * k))
        quad(path, to: bottom, control: CGPoint(x: c.x + r * k, y: c.y + r * k))
        quad(path, to: left, control: CGPoint(x: c.x - r * k, y: c.y + r * k))
        quad(path, to: top, control: CGPoint(x: c.x - r * k, y: c.y - r * k))
        path.close()
        return path
    }

    private static func quad(_ path: NSBezierPath, to end: CGPoint, control q: CGPoint) {
        let start = path.currentPoint
        let c1 = CGPoint(x: start.x + 2 / 3 * (q.x - start.x), y: start.y + 2 / 3 * (q.y - start.y))
        let c2 = CGPoint(x: end.x + 2 / 3 * (q.x - end.x), y: end.y + 2 / 3 * (q.y - end.y))
        path.curve(to: end, controlPoint1: c1, controlPoint2: c2)
    }
}

private extension NSBezierPath {
    /// The filled outline of this path's stroke (so a stroked shape can be knocked out with a fill).
    func strokedOutline() -> NSBezierPath {
        let cgPath = self.cgPath.copy(strokingWithWidth: lineWidth, lineCap: lineCapStyle == .round ? .round : .butt,
                                      lineJoin: .round, miterLimit: 4)
        return NSBezierPath(cgPath: cgPath)
    }
}
