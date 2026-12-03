import AppKit
import SwiftUI

/// Interaction QA (demo only): `PasteEngine --demo --probe=library-clicks` opens the real Library view
/// with demo data in a nearly transparent, non-activating key panel, clicks list rows from inside the
/// process (no Accessibility permission, no focus stolen from the frontmost app), and prints whether the
/// list selection followed each click and how long the main thread was blocked. Then it exits.
@MainActor
enum UIProbe {
    static let probe: String? = AppEnvironment.arguments
        .first { $0.hasPrefix("--probe=") }
        .map { String($0.dropFirst("--probe=".count)) }

    static var isEnabled: Bool { probe != nil && AppEnvironment.isDemo }

    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    static func run(_ model: AppModel) async {
        guard isEnabled else { return }
        await seedRichTextClips(model)
        if probe == "dashboard-scroll" {
            await dashboardScroll(model)
            exit(0)
        }

        let controller = NSHostingController(rootView: LibraryView(model: model))
        controller.sceneBridgingOptions = [.all]
        let panel = KeyPanel(
            contentRect: NSRect(x: 120, y: 120, width: 1080, height: 700),
            styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.contentViewController = controller
        panel.setContentSize(NSSize(width: 1080, height: 700))
        panel.alphaValue = 0.02
        panel.orderFrontRegardless()
        panel.makeKey()

        model.navigation.libraryRoute = .clipboard(.all)
        try? await Task.sleep(for: .milliseconds(1_500))
        await clickRows(in: panel, label: "clips", expectedRows: model.clips.filtered(.all, query: "").count)

        model.navigation.libraryRoute = .prompts(.all)
        try? await Task.sleep(for: .milliseconds(1_200))
        await clickRows(in: panel, label: "prompts", expectedRows: model.prompts.prompts.count)

        panel.orderOut(nil)
        print("probe done")
        exit(0)
    }

    /// Clicks rows 1, 3, 5, 2, 0 of the content-column table and reports the selection after each.
    private static func clickRows(in window: NSWindow, label: String, expectedRows: Int) async {
        guard let root = window.contentView else { return }
        let tables = allTables(in: root)
        for table in tables {
            let frame = table.convert(table.bounds, to: nil)
            print("[\(label)] table \(type(of: table)) rows=\(table.numberOfRows) frame=\(frame.integral)")
        }
        guard let table = tables.first(where: { $0.numberOfRows == expectedRows && $0.numberOfRows > 5 })
            ?? tables.max(by: { $0.numberOfRows < $1.numberOfRows }) else {
            print("[\(label)] no table found")
            return
        }
        var eventNumber = 1_000
        for row in [1, 3, 5, 2, 0] where row < table.numberOfRows {
            let rect = table.rect(ofRow: row)
            let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            let start = Date()
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                eventNumber += 1
                if let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber, clickCount: 1, pressure: 1
                ) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
            // How long until the main thread is free again after the click?
            let blocked: TimeInterval = await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume(returning: Date().timeIntervalSince(start)) }
            }
            try? await Task.sleep(for: .milliseconds(500))
            let selected = table.selectedRowIndexes.map { $0 }
            let ok = selected == [row] ? "OK" : "STUCK"
            print("[\(label)] click row \(row) → selected \(selected) \(ok) (main thread busy \(Int(blocked * 1000)) ms)")
        }
    }

    /// Opens the dashboard and scrolls the recent list with wheel events (what a two-finger trackpad
    /// swipe delivers), reporting whether its scroll view moves and the rest of the dashboard stays put.
    private static func dashboardScroll(_ model: AppModel) async {
        let state = DashboardState()
        state.prepareForOpen(model)
        let host = NSHostingView(rootView: DashboardView(model: model, state: state, controller: nil))
        let panel = KeyPanel(
            contentRect: NSRect(x: 160, y: 160, width: DashboardPanel.width, height: 640),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.contentView = host
        panel.alphaValue = 0.02
        panel.orderFrontRegardless()
        panel.makeKey()
        try? await Task.sleep(for: .milliseconds(1_200))

        let scrollViews = allScrollViews(in: host)
        for view in scrollViews {
            print("[dashboard] scroll view frame=\(view.convert(view.bounds, to: nil).integral) document=\(view.documentView?.frame.size ?? .zero)")
        }
        // The recent list is the smallest vertically scrollable view whose content is taller than it.
        guard let recent = scrollViews
            .filter({ ($0.documentView?.frame.height ?? 0) > $0.contentSize.height + 1 })
            .min(by: { $0.frame.height < $1.frame.height }) else {
            print("[dashboard] no scrollable recent list found (recent clips: \(state.recent.count))")
            return
        }
        print("[dashboard] recent clips held: \(state.recent.count), viewport rows: \(state.recentViewportRows(model))")
        let center = recent.convert(NSPoint(x: recent.bounds.midX, y: recent.bounds.midY), to: nil)
        let screenPoint = panel.convertPoint(toScreen: center)
        for step in 1...3 {
            let before = recent.contentView.bounds.origin.y
            if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -60, wheel2: 0, wheel3: 0) {
                cg.location = CGPoint(x: screenPoint.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screenPoint.y)
                if let event = NSEvent(cgEvent: cg) { recent.scrollWheel(with: event) }
            }
            try? await Task.sleep(for: .milliseconds(350))
            let after = recent.contentView.bounds.origin.y
            print("[dashboard] scroll step \(step): offset \(Int(before)) → \(Int(after)) \(after > before ? "MOVED" : "NOT MOVED")")
        }
        panel.orderOut(nil)
        print("probe done")
    }

    private static func allScrollViews(in view: NSView) -> [NSScrollView] {
        var found: [NSScrollView] = []
        if let scroll = view as? NSScrollView { found.append(scroll) }
        for sub in view.subviews { found += allScrollViews(in: sub) }
        return found
    }

    private static func allTables(in view: NSView) -> [NSTableView] {
        var found: [NSTableView] = []
        if let table = view as? NSTableView { found.append(table) }
        for sub in view.subviews { found += allTables(in: sub) }
        return found
    }

    /// Rich text copied from Claude (Electron: HTML + plain text), like the clips in the bug report.
    private static func seedRichTextClips(_ model: AppModel) async {
        guard !model.clips.items.contains(where: { $0.sourceBundleID == "com.anthropic.claudefordesktop" }) else { return }
        let samples = ["CYS-40", "DMARC", "thorough", "CYS-41", "whats that? CYS-40", "Residency is enough", "CYS-9", "attempts"]
        for (index, text) in samples.enumerated() {
            let html = Data("<meta charset='utf-8'><span style=\"font-family: system-ui\">\(text)</span>".utf8)
            let content = CapturedContent(
                payload: .text(text, rtf: nil, html: html),
                sourceBundleID: "com.anthropic.claudefordesktop", sourceAppName: "Claude",
                changeCount: 0, capturedAt: Date().addingTimeInterval(TimeInterval(-60 * (samples.count - index)))
            )
            await model.clips.ingest(content)
        }
    }
}
