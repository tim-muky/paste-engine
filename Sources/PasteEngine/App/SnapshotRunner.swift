import AppKit
import SwiftUI

/// Visual QA: `PasteEngine --demo --snapshot=/path/to/dir` renders every screen with demo data
/// into PNGs (light + dark) and exits. Windows are nearly transparent and never take focus, so this
/// can run while someone is using the Mac.
///
/// The screens themselves are declared next to their views, by each UI folder's catalog
/// (`QuickPanelSnapshots`, `LibrarySnapshots`, `SettingsSnapshots`; `scripts/ui-stubs` has empty ones).
/// `SNAPSHOT_ONLY=panel-,settings-privacy` renders only shots whose names start with one of the prefixes.
///
/// Capture limits (offscreen `cacheDisplay`, no window server): Liquid Glass and backdrop blur don't
/// render, `.glass` / `.glassProminent` buttons draw only their label, and `NavigationSplitView` sidebars
/// come out blank — so views paint stand-ins where needed (`SnapshotRunner.isEnabled`) and the Library is
/// shot as its real columns laid out side by side. Each shot is clipped to its window shape and
/// composited with a soft shadow onto a neutral "desktop" gradient.
@MainActor
enum SnapshotRunner {
    static let directory: URL? = AppEnvironment.snapshotDirectory

    static var isEnabled: Bool { directory != nil && AppEnvironment.isDemo }

    static func run(_ model: AppModel) async {
        guard let directory, AppEnvironment.isDemo else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        removeStaleSnapshotDefaults()
        // Give OCR / thumbnails of the demo data a moment.
        try? await Task.sleep(for: .seconds(2))

        let prefixes = ProcessInfo.processInfo.environment["SNAPSHOT_ONLY"]?
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } ?? []
        var written = 0
        for (suffix, appearanceName) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearanceName)
            let shots = QuickPanelSnapshots.shots(model) + LibrarySnapshots.shots(model) + SettingsSnapshots.shots(model)
            for shot in shots where prefixes.isEmpty || prefixes.contains(where: { shot.name.hasPrefix($0) }) {
                shot.prepare()
                await shoot(shot, name: "\(shot.name)-\(suffix)", in: directory)
                written += 1
            }
        }
        print("\(written) snapshots written to \(directory.path)")
        // Throw the per-process demo vault away (Keychain item, files, defaults suite).
        await model.flush()
        try? await model.records.destroyVault()
        try? FileManager.default.removeItem(at: AppEnvironment.supportDirectory)
        // Empties the suite. cfprefsd still writes an (empty) plist for it when this process goes away,
        // so deleting the file here can't stick; the next snapshot run removes it (see below).
        UserDefaults.standard.removePersistentDomain(forName: AppEnvironment.demoDefaultsSuite)
        exit(0)
    }

    /// Defaults files of earlier snapshot runs: `app.pasteengine.demo.snapshot-<pid>.plist` whose process
    /// no longer exists (finished, or killed by a timeout before it could clean up). Removed once that
    /// process is gone, cfprefsd doesn't recreate them, so at most the latest run's file is ever left.
    private static func removeStaleSnapshotDefaults() {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences", isDirectory: true)
        let prefix = "app.pasteengine.demo.snapshot-"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(".plist") {
            let pidText = name.dropFirst(prefix.count).dropLast(".plist".count)
            guard let pid = pid_t(pidText), pid != ProcessInfo.processInfo.processIdentifier,
                  kill(pid, 0) == -1, errno == ESRCH else { continue }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    // MARK: Capture

    private static func shoot(_ shot: SnapshotShot, name: String, in directory: URL) async {
        let controller = NSHostingController(rootView: shot.content())
        let window: NSWindow
        switch shot.host {
        case .window:
            controller.sceneBridgingOptions = [.all]
            window = NSWindow(contentViewController: controller)
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.toolbarStyle = .unified
            window.title = AppEnvironment.appName
        case .panel:
            controller.sceneBridgingOptions = []
            window = NSPanel(contentViewController: controller)
            window.styleMask = [.borderless, .nonactivatingPanel]
            window.backgroundColor = .clear
            window.isOpaque = false
        }
        window.setContentSize(shot.size)
        window.alphaValue = 0.02
        window.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(1_100))
        if let height = shot.fittedHeight?(), height > 0, abs(height - shot.size.height) > 0.5 {
            window.setContentSize(NSSize(width: shot.size.width, height: height.rounded()))
            try? await Task.sleep(for: .milliseconds(500))
        }

        if let view = window.contentView?.superview ?? window.contentView {
            view.layoutSubtreeIfNeeded()
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                write(rep, size: view.bounds.size, cornerRadius: shot.cornerRadius,
                      dark: NSApp.appearance?.name == .darkAqua,
                      to: directory.appendingPathComponent("\(name).png"))
            }
        }
        window.orderOut(nil)
        window.close()
    }

    /// Clips the capture to its window shape (offscreen captures fill transparent corners with black or
    /// white), adds a drop shadow and a hairline edge, and centers it on the desktop gradient.
    private static func write(_ rep: NSBitmapImageRep, size: NSSize, cornerRadius: CGFloat, dark: Bool, to url: URL) {
        let margin: CGFloat = 40
        let canvas = NSSize(width: size.width + margin * 2, height: size.height + margin * 2)
        let frame = NSRect(x: margin, y: margin, width: size.width, height: size.height)
        let shape = NSBezierPath(roundedRect: frame, xRadius: cornerRadius, yRadius: cornerRadius)

        let image = NSImage(size: canvas)
        image.lockFocus()
        let gradient = dark
            ? NSGradient(starting: NSColor(calibratedRed: 0.10, green: 0.11, blue: 0.20, alpha: 1),
                         ending: NSColor(calibratedRed: 0.22, green: 0.12, blue: 0.30, alpha: 1))
            : NSGradient(starting: NSColor(calibratedRed: 0.78, green: 0.84, blue: 0.97, alpha: 1),
                         ending: NSColor(calibratedRed: 0.93, green: 0.83, blue: 0.96, alpha: 1))
        gradient?.draw(in: NSRect(origin: .zero, size: canvas), angle: -45)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.45 : 0.18)
        shadow.shadowBlurRadius = 22
        shadow.shadowOffset = NSSize(width: 0, height: -8)
        shadow.set()
        (dark ? NSColor(white: 0.12, alpha: 1) : NSColor.white).setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        rep.draw(in: frame)
        NSGraphicsContext.restoreGraphicsState()

        let edge = NSBezierPath(roundedRect: frame.insetBy(dx: 0.25, dy: 0.25),
                                xRadius: cornerRadius, yRadius: cornerRadius)
        edge.lineWidth = 0.5
        (dark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.12)).setStroke()
        edge.stroke()
        image.unlockFocus()

        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: url)
    }
}

/// One screen rendered by `--snapshot`. Declared by the UI folders' snapshot catalogs.
struct SnapshotShot {
    enum Host {
        /// A titled NSWindow (traffic lights, toolbar, full-size content) — Settings, Onboarding.
        case window
        /// A borderless, transparent panel — the Quick Panel, the menu bar window, standalone views.
        case panel
    }

    /// File name without the `-light` / `-dark` suffix.
    let name: String
    let size: NSSize
    var host: Host = .window
    /// Corner radius of the window shape the capture is clipped to.
    var cornerRadius: CGFloat = 16
    /// Runs right before the shot (e.g. sets a navigation route the view reads on appear).
    var prepare: @MainActor () -> Void = {}
    let content: @MainActor () -> AnyView
    /// Content-sized shots (the menu bar dashboard): read after the first layout; the window is then
    /// resized to this height (width unchanged) before the capture. nil keeps `size`.
    var fittedHeight: (@MainActor () -> CGFloat?)?

    init(name: String, size: NSSize, host: Host = .window, cornerRadius: CGFloat = 16,
         prepare: @escaping @MainActor () -> Void = {}, content: @escaping @MainActor () -> AnyView) {
        self.name = name
        self.size = size
        self.host = host
        self.cornerRadius = cornerRadius
        self.prepare = prepare
        self.content = content
    }
}
