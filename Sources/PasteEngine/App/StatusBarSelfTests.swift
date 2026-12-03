import AppKit
import Foundation

/// Self tests for the menu bar icon and its dashboard: the template icon images (incl. @1x pixel
/// snapping), the dashboard's stats (DST-safe day buckets, linear bars), "needs attention", favorites,
/// keyboard selection, the panel's placement and height on short screens, the icon's re-seeded
/// position, and the decisions about whether macOS really shows the icon (notch, menu bar away,
/// locked screen, clicks during Touch ID). Pure — no menu bar, no vault, nothing persisted.
@MainActor
enum StatusBarSelfTests {
    static let module = "StatusBar"

    static func run() async -> [SelfTestResult] {
        let recorder = Recorder()
        iconTests(Check(record: recorder.check))
        statsTests(Check(record: recorder.check))
        attentionTests(Check(record: recorder.check))
        favoritesTests(Check(record: recorder.check))
        selectionTests(Check(record: recorder.check))
        visibilityTests(Check(record: recorder.check))
        windowServerTests(Check(record: recorder.check))
        placementTests(Check(record: recorder.check))
        panelFrameTests(Check(record: recorder.check))
        return recorder.results
    }

    @MainActor
    final class Recorder {
        private(set) var results: [SelfTestResult] = []
        func check(_ name: String, _ passed: Bool, _ detail: String = "") {
            results.append(SelfTestResult(module: StatusBarSelfTests.module, name: name, passed: passed, detail: detail))
        }
    }

    /// `check(name, passed)` or `check(name, passed, detail)`.
    struct Check {
        let record: (String, Bool, String) -> Void
        func callAsFunction(_ name: String, _ passed: Bool, _ detail: String = "") { record(name, passed, detail) }
    }

    // MARK: Icon

    /// Renders `image` into an RGBA bitmap at `scale` and returns (opaque pixel count, alpha bytes).
    private static func rasterize(_ image: NSImage, scale: Int) -> (count: Int, alpha: [UInt8])? {
        let width = Int(image.size.width) * scale, height = Int(image.size.height) * scale
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = image.size  // points → the context draws at `scale` pixels per point
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(origin: .zero, size: image.size))
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.bitmapData else { return nil }
        var alpha: [UInt8] = []
        alpha.reserveCapacity(width * height)
        var count = 0
        for y in 0..<height {
            for x in 0..<width {
                let a = data[y * rep.bytesPerRow + x * 4 + 3]
                alpha.append(a)
                if a > 40 { count += 1 }
            }
        }
        return (count, alpha)
    }

    private static func iconTests(_ check: Check) {
        var renders: [String: [UInt8]] = [:]
        var allOK = true
        var detail: [String] = []
        for variant in StatusItemIcon.Variant.allCases {
            let image = StatusItemIcon.image(variant)
            if !image.isTemplate { allOK = false; detail.append("\(variant) not template") }
            if image.size != StatusItemIcon.size { allOK = false; detail.append("\(variant) size \(image.size)") }
            for scale in [1, 2] {
                guard let raster = rasterize(image, scale: scale) else {
                    allOK = false; detail.append("\(variant) @\(scale)x render failed"); continue
                }
                let total = raster.alpha.count
                // Non-empty, but not a solid block either (the symbol is cut out of the card).
                if raster.count < total / 8 || raster.count > total * 3 / 4 {
                    allOK = false; detail.append("\(variant) @\(scale)x coverage \(raster.count)/\(total)")
                }
                if scale == 2 { renders[variant.rawValue] = raster.alpha }
            }
        }
        check("icon: every variant is an 18 pt template image that renders at @1x and @2x", allOK, detail.joined(separator: "; "))
        let distinct = Set(renders.values.map { $0.hashValue }).count == renders.count
        check("icon: variants are visually distinct", distinct && renders.count == StatusItemIcon.Variant.allCases.count)

        // The pulse lights an accent sparkle in the empty top-trailing corner (x 13…18, y 0…5 pt).
        func cornerInk(_ raster: (count: Int, alpha: [UInt8])?) -> Int {
            guard let raster else { return -1 }
            var ink = 0
            for y in 0..<10 { for x in 26..<36 where raster.alpha[y * 36 + x] > 40 { ink += 1 } }
            return ink
        }
        let rest = rasterize(StatusItemIcon.image(.normal, pulse: 0), scale: 2)
        let pulse = rasterize(StatusItemIcon.image(.normal, pulse: 1), scale: 2)
        check("icon: the capture pulse lights the accent sparkle; the resting icon leaves that corner empty",
              rest != nil && pulse != nil && rest!.alpha != pulse!.alpha && cornerInk(rest) == 0 && cornerInk(pulse) > 4,
              "corner ink rest \(cornerInk(rest)) pulse \(cornerInk(pulse))")
        check("icon: images are cached per variant and pulse step",
              StatusItemIcon.image(.locked) === StatusItemIcon.image(.locked)
              && StatusItemIcon.image(.normal, pulse: 0.5) === StatusItemIcon.image(.normal, pulse: 0.51))
        check("icon: accessibility description names the app and the state",
              StatusItemIcon.image(.paused).accessibilityDescription == "\(AppEnvironment.appName), recording paused")

        // @1x (non-Retina): the cards sit on whole pixels — solid edges, no half-covered columns — and
        // the symbols use their hand-tuned pixel shapes (the sparkle's core is fully cut out).
        if let one = rasterize(StatusItemIcon.image(.normal), scale: 1) {
            func a(_ x: Int, _ y: Int) -> Int { Int(one.alpha[y * 18 + x]) }
            let frontEdgeSolid = (8...13).allSatisfy { a(16, $0) == 255 && a($0, 16) == 255 }
            let outsideEmpty = (8...13).allSatisfy { a(17, $0) == 0 && a($0, 17) == 0 }
            let backBand = (5...9).allSatisfy { abs(a(2, $0) - 128) <= 3 }   // translucent back card, flat
            let gap = (8...13).allSatisfy { a(4, $0) == 0 }                   // 1 px gap left of the front card (straight part)
            let sparkleCore = a(10, 10) == 0 && a(11, 11) == 0 && a(10, 11) == 0 && a(11, 10) == 0
            check("icon: @1x geometry is pixel-snapped (solid card edges, flat translucent back card, clean gap)",
                  frontEdgeSolid && outsideEmpty && backBand && gap && sparkleCore,
                  "edge \(frontEdgeSolid) outside \(outsideEmpty) back \(backBand) gap \(gap) core \(sparkleCore)")
            let lock = rasterize(StatusItemIcon.image(.locked), scale: 1)
            let shackle = lock.map { r in
                r.alpha[9 * 18 + 9] == 0 && r.alpha[9 * 18 + 12] == 0 && r.alpha[9 * 18 + 10] == 255 && r.alpha[12 * 18 + 10] == 0
            } ?? false
            check("icon: @1x padlock keeps an open shackle above a cut-out body", shackle)
        } else {
            check("icon: @1x geometry is pixel-snapped (solid card edges, flat translucent back card, clean gap)", false, "render failed")
        }
    }

    // MARK: Stats

    private static func berlin() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        calendar.firstWeekday = 2
        return calendar
    }

    private static func date(_ calendar: Calendar, _ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private static func clip(_ created: Date, secret: Bool = false) -> ClipItem {
        ClipItem(contentType: .text, category: .plain, text: "x", createdAt: created, lastUsedAt: created,
                 sensitiveKind: secret ? .apiKey : nil, contentHash: UUID().uuidString)
    }

    private static func statsTests(_ check: Check) {
        let calendar = berlin()
        let locale = Locale(identifier: "en_DE")

        // DST end: Sunday 25 Oct 2026 has 25 hours in Berlin (03:00 CEST → 02:00 CET).
        let now = date(calendar, 2026, 10, 26, 10)
        let clips = [
            clip(date(calendar, 2026, 10, 26, 0, 5)),                  // today, just after midnight
            clip(date(calendar, 2026, 10, 26, 9, 59), secret: true),   // today (secret)
            clip(date(calendar, 2026, 10, 25, 0, 30)),                 // Sun (the 25-hour day), early
            clip(date(calendar, 2026, 10, 25, 23, 30)),                // Sun, late
            clip(date(calendar, 2026, 10, 24, 23, 59)),                // Sat
            clip(date(calendar, 2026, 10, 20, 0, 0)),                  // Tue: first day of the window
            clip(date(calendar, 2026, 10, 19, 23, 59)),                // Mon before: outside the window
            clip(date(calendar, 2026, 10, 27, 0, 1)),                  // tomorrow (clock skew): ignored
        ]
        let stats = DashboardStats.compute(clips: clips, storageBytes: 4_096, now: now,
                                           calendar: calendar, locale: locale)
        check("stats: seven days, oldest first, the last is today",
              stats.week.count == 7 && stats.week.last?.isToday == true && stats.week.dropLast().allSatisfy { !$0.isToday })
        check("stats: day starts are local midnights", stats.week.allSatisfy {
            calendar.component(.hour, from: $0.start) == 0 && calendar.component(.minute, from: $0.start) == 0
        })
        let lengths = zip(stats.week, stats.week.dropFirst()).map { $1.start.timeIntervalSince($0.start) / 3_600 }
        check("stats: the DST-end day is 25 hours long (no 86 400-second steps)", lengths.contains(25) && lengths.filter { $0 != 24 }.count == 1,
              "\(lengths)")
        check("stats: today counts clips captured since local midnight", stats.today == 2, "today \(stats.today)")
        let counts = stats.week.map(\.count)
        check("stats: clips land in the right local day across the DST change", counts == [1, 0, 0, 0, 1, 2, 2], "\(counts)")
        check("stats: week total excludes clips before the window and in the future", stats.weekTotal == 6)
        check("stats: hidden secrets are counted", stats.hiddenSecrets == 1)
        check("stats: weekday labels follow the calendar", stats.week.map(\.label).joined() == "TWTFSSM",
              stats.week.map(\.label).joined())

        // DST start: Sunday 29 Mar 2026 has 23 hours (02:00 CET → 03:00 CEST).
        let spring = date(calendar, 2026, 3, 30, 8)
        let springClips = [clip(date(calendar, 2026, 3, 29, 0, 30)), clip(date(calendar, 2026, 3, 29, 23, 45)),
                           clip(date(calendar, 2026, 3, 30, 0, 15))]
        let springStats = DashboardStats.compute(clips: springClips, now: spring, calendar: calendar, locale: locale)
        let springLengths = zip(springStats.week, springStats.week.dropFirst()).map { $1.start.timeIntervalSince($0.start) / 3_600 }
        check("stats: the DST-start day is 23 hours long and keeps its clips",
              springLengths.contains(23) && springStats.week.map(\.count).suffix(2) == [2, 1],
              "\(springLengths) \(springStats.week.map(\.count))")

        let passThrough = DashboardStats.compute(clips: [], autoDeletedSecrets: 3, now: now, calendar: calendar, locale: locale)
        check("stats: auto-deleted secrets and vault size pass through",
              passThrough.autoDeletedSecrets == 3 && stats.storageBytes == 4_096)
        // "Last 7 Days" is a rolling window: on a Monday it starts on the Tuesday before.
        check("stats: the window is the last seven days, not the calendar week",
              calendar.component(.weekday, from: stats.week.first!.start) == 3 && calendar.component(.weekday, from: now) == 2)
        // Bars: linear, a visible minimum for one copy, a flatter stub for none.
        let peak = 11
        let heights = [0, 1, 5, 11].map { DashboardStats.barHeight($0, peak: peak, maxHeight: 24) }
        check("stats: bars are linear with a 4 pt minimum and a 2 pt empty stub",
              heights == [2, 4, 11, 24], "\(heights)")
        let empty = DashboardStats.compute(clips: [], now: now, calendar: calendar, locale: locale)
        check("stats: an empty history gives zeros, still seven days", empty.today == 0 && empty.weekTotal == 0 && empty.week.count == 7)
    }

    // MARK: Attention

    private static func attentionTests(_ check: Check) {
        let none = DashboardAttention.items(phase: .unlocked, isCapturePaused: false, pasteboardAccessDenied: false,
                                            accessibilityTrusted: true, autoPaste: true, conflictingShortcuts: [],
                                            secureEnclavePending: false)
        check("attention: nothing to report → empty (no section; the status pill says it)", none.isEmpty)
        let all = DashboardAttention.items(phase: .locked, isCapturePaused: true, pasteboardAccessDenied: true,
                                           accessibilityTrusted: false, autoPaste: true, conflictingShortcuts: ["⇧⌘V"],
                                           secureEnclavePending: true)
        check("attention: ordered by impact; Secure Enclave note only while unlocked",
              all == [.clipboardBlocked, .recordingPaused, .vaultLocked, .accessibility, .shortcutConflict(["⇧⌘V"])],
              "\(all)")
        let noAutoPaste = DashboardAttention.items(phase: .unlocked, isCapturePaused: false, pasteboardAccessDenied: false,
                                                   accessibilityTrusted: false, autoPaste: false, conflictingShortcuts: [],
                                                   secureEnclavePending: true)
        check("attention: Accessibility only matters with direct pasting on",
              noAutoPaste == [.secureEnclavePending], "\(noAutoPaste)")
    }

    // MARK: Favorites

    private static func favoritesTests(_ check: Check) {
        let now = Date()
        let prompts = [
            Prompt(title: "Rare", body: "1", useCount: 1),
            Prompt(title: "Busy", body: "2", lastUsedAt: now, useCount: 30),
            Prompt(title: "Fav B", body: "3", isFavorite: true, useCount: 2),
            Prompt(title: "Fav A", body: "4", isFavorite: true, useCount: 9),
        ]
        let favorites = DashboardState.favoritePrompts(prompts, limit: 4, now: now).map(\.title)
        check("favorites: favorites only, most used first", favorites == ["Fav A", "Fav B"], "\(favorites)")
        let top = DashboardState.favoritePrompts(prompts.filter { !$0.isFavorite }, limit: 1, now: now).map(\.title)
        check("favorites: without favorites, the top prompt by frecency", top == ["Busy"], "\(top)")
    }

    // MARK: Selection

    private static func selectionTests(_ check: Check) {
        check("selection: ↓ from nothing starts at the first item, ↑ at the last",
              DashboardState.movedSelection(nil, by: 1, count: 4) == 0 && DashboardState.movedSelection(nil, by: -1, count: 4) == 3)
        check("selection: moves are clamped (no wrap-around)",
              DashboardState.movedSelection(3, by: 1, count: 4) == 3 && DashboardState.movedSelection(0, by: -1, count: 4) == 0
              && DashboardState.movedSelection(9, by: -1, count: 4) == 2)
        check("selection: nothing to select → no selection", DashboardState.movedSelection(1, by: 1, count: 0) == nil)
        check("recent: five rows, three while attention items or suggestions compete for the room",
              DashboardState.recentRowCount(attentionCount: 0, suggestionCount: 0) == 5
              && DashboardState.recentRowCount(attentionCount: 2, suggestionCount: 0) == 3
              && DashboardState.recentRowCount(attentionCount: 0, suggestionCount: 1) == 3)
    }

    // MARK: Visibility geometry

    private static func visibilityTests(_ check: Check) {
        // A 14″-class MacBook display (as reported on this Mac): notch between x 646 and 825.
        let notched = StatusItemVisibility.Screen(frame: NSRect(x: 0, y: 0, width: 1470, height: 956),
                                                  auxiliaryTopLeftArea: NSRect(x: 0, y: 924, width: 646, height: 32),
                                                  auxiliaryTopRightArea: NSRect(x: 825, y: 924, width: 645, height: 32))
        let external = StatusItemVisibility.Screen(frame: NSRect(x: 1470, y: 0, width: 1920, height: 1080))
        let screens = [notched, external]
        func verdict(_ frame: NSRect?) -> StatusItemVisibility.Verdict {
            StatusItemVisibility.verdict(itemFrame: frame, screens: screens)
        }
        check("visibility: the notch rect sits between the auxiliary areas",
              notched.notchRect == NSRect(x: 646, y: 924, width: 179, height: 32) && external.notchRect == nil)
        check("visibility: right of the notch → visible", verdict(NSRect(x: 1115, y: 923, width: 34, height: 33)) == .visible)
        check("visibility: behind the notch → hidden", verdict(NSRect(x: 702, y: 923, width: 34, height: 33)) == .underNotch)
        check("visibility: half under the notch's edge → hidden",
              verdict(NSRect(x: 630, y: 923, width: 34, height: 33)) == .underNotch)
        check("visibility: just touching the notch edge → visible",
              verdict(NSRect(x: 610, y: 923, width: 40, height: 33)) == .visible)
        check("visibility: no window → hidden", verdict(nil) == .noWindow && verdict(.zero) == .noWindow)
        check("visibility: off every screen → hidden", verdict(NSRect(x: -400, y: 923, width: 34, height: 33)) == .offScreen)
        check("visibility: mostly past a screen edge → hidden",
              verdict(NSRect(x: 1450, y: 923, width: 34, height: 33)) == .visible
              && StatusItemVisibility.verdict(itemFrame: NSRect(x: 1460, y: 923, width: 34, height: 33),
                                              screens: [notched]) == .offScreen)
        check("visibility: an external display without a notch → visible anywhere in its menu bar",
              verdict(NSRect(x: 1470 + 720, y: 1047, width: 34, height: 33)) == .visible)
        check("visibility: notch x-range on another display doesn't count",
              verdict(NSRect(x: 1470 + 702, y: 1047, width: 34, height: 33)) == .visible)

        // What a reading means: nothing counts while the menu bar is away (full-screen Space, auto-hide).
        typealias V = StatusItemVisibility
        check("assess: menu bar known to be away → inconclusive, whatever the geometry says",
              [V.Verdict.visible, .underNotch, .noWindow, .offScreen].allSatisfy { V.assess($0, menuBarOnScreen: false) == .inconclusive })
        check("assess: behind the notch / no window count as hidden unless the bar is known to be away",
              V.assess(.underNotch, menuBarOnScreen: true) == .hidden && V.assess(.underNotch, menuBarOnScreen: nil) == .hidden
              && V.assess(.noWindow, menuBarOnScreen: nil) == .hidden)
        check("assess: off screen only counts while the menu bar is confirmed on screen",
              V.assess(.offScreen, menuBarOnScreen: true) == .hidden && V.assess(.offScreen, menuBarOnScreen: nil) == .inconclusive)
        check("assess: visible with the bar on screen (or unknown) → visible",
              V.assess(.visible, menuBarOnScreen: true) == .visible && V.assess(.visible, menuBarOnScreen: nil) == .visible)
    }

    // MARK: Window server facts

    private static func windowServerTests(_ check: Check) {
        typealias V = StatusItemVisibility
        let screen = NSRect(x: 0, y: 0, width: 1470, height: 956)
        let external = NSRect(x: 1470, y: 0, width: 1920, height: 1080)
        let primaryHeight: CGFloat = 956
        let menuBar = V.WindowInfo(layer: 24, bounds: CGRect(x: 0, y: 0, width: 1470, height: 33), ownerPID: 404)
        let externalBar = V.WindowInfo(layer: 24, bounds: CGRect(x: 1470, y: -124, width: 1920, height: 33), ownerPID: 404)
        let appWindow = V.WindowInfo(layer: 0, bounds: CGRect(x: 100, y: 100, width: 800, height: 600), ownerPID: 777)
        let item = V.WindowInfo(layer: 25, bounds: CGRect(x: 1115, y: 0, width: 34, height: 33), ownerPID: 500)
        check("menu bar: found at the top of its display",
              V.menuBarOnScreen(windows: [item, menuBar, appWindow], screenFrame: screen, primaryHeight: primaryHeight, menuBarLayer: 24) == true
              && V.menuBarOnScreen(windows: [externalBar], screenFrame: external, primaryHeight: primaryHeight, menuBarLayer: 24) == true)
        let slidUp = V.WindowInfo(layer: 24, bounds: CGRect(x: 0, y: -33, width: 1470, height: 33), ownerPID: 404)
        check("menu bar: hidden (full-screen Space, auto-hide: none listed, or slid above the screen) → away",
              V.menuBarOnScreen(windows: [item, appWindow], screenFrame: screen, primaryHeight: primaryHeight, menuBarLayer: 24) == false
              && V.menuBarOnScreen(windows: [slidUp, appWindow], screenFrame: screen, primaryHeight: primaryHeight, menuBarLayer: 24) == false
              && V.menuBarOnScreen(windows: [externalBar], screenFrame: screen, primaryHeight: primaryHeight, menuBarLayer: 24) == false)
        check("menu bar: no window list at all → unknown",
              V.menuBarOnScreen(windows: [], screenFrame: screen, primaryHeight: primaryHeight, menuBarLayer: 24) == nil)
        // Owner under the mouse (AppKit coordinates: y up from the primary display's bottom).
        let dialog = V.WindowInfo(layer: 8, bounds: CGRect(x: 500, y: 300, width: 300, height: 200), ownerPID: 900)
        let windows = [dialog, appWindow]
        check("clicks: the front-most window under the point decides; empty desktop → nil",
              V.ownerPID(at: NSPoint(x: 600, y: primaryHeight - 350), windows: windows, primaryHeight: primaryHeight) == 900
              && V.ownerPID(at: NSPoint(x: 150, y: primaryHeight - 150), windows: windows, primaryHeight: primaryHeight) == 777
              && V.ownerPID(at: NSPoint(x: 1300, y: 20), windows: windows, primaryHeight: primaryHeight) == nil)
    }

    // MARK: Placement (the icon's saved position)

    private static func placementTests(_ check: Check) {
        typealias C = StatusBarController
        check("placement: a position AppKit still has is kept",
              C.positionToSeed(existing: 412, lastVisible: 300) == nil)
        check("placement: after a hide (AppKit deleted it) the last visible spot comes back — a ⌘-dragged one included",
              C.positionToSeed(existing: nil, lastVisible: 300) == 300)
        check("placement: never seen visible → next to the system items",
              C.positionToSeed(existing: nil, lastVisible: nil) == C.preferredPosition
              && C.positionToSeed(existing: 0, lastVisible: nil) == C.preferredPosition)
    }

    // MARK: Panel frame

    private static func panelFrameTests(_ check: Check) {
        let visible = NSRect(x: 0, y: 49, width: 1470, height: 874)  // below a 33 pt menu bar
        let anchor = NSRect(x: 1115, y: 923, width: 34, height: 33)
        let frame = DashboardPanel.frame(anchor: anchor, visibleFrame: visible, contentHeight: 600)
        check("panel: hangs under the icon, right-aligned to it, 380 wide",
              frame == NSRect(x: 1149 - 380, y: 923 - 6 - 600, width: 380, height: 600), "\(frame)")
        let tall = DashboardPanel.frame(anchor: anchor, visibleFrame: visible, contentHeight: 5_000)
        check("panel: never taller than the room below the menu bar",
              tall.minY >= visible.minY + DashboardPanel.margin - 0.5 && tall.maxY == 917, "\(tall)")
        let fractional = DashboardPanel.frame(anchor: anchor, visibleFrame: visible, contentHeight: 509.5)
        check("panel: a fractional content height rounds up and keeps the top edge on its whole point",
              fractional.maxY == 917 && fractional.height == 510 && fractional.minY == 407, "\(fractional)")
        let left = DashboardPanel.frame(anchor: NSRect(x: 40, y: 923, width: 34, height: 33), visibleFrame: visible, contentHeight: 400)
        check("panel: kept inside the visible frame near the left edge", left.minX == DashboardPanel.margin, "\(left)")
        let fallback = DashboardPanel.frame(anchor: nil, visibleFrame: visible, contentHeight: 400)
        check("panel: without a visible icon it opens in the top-trailing corner",
              fallback.maxX == visible.maxX - DashboardPanel.margin && fallback.maxY == visible.maxY - DashboardPanel.topGap,
              "\(fallback)")

        // A short screen (1024 × 665 "Larger Text", Dock at the bottom): the content gets the room that
        // is there — the scroll area shrinks, header and footer stay inside the panel.
        let short = NSRect(x: 0, y: 70, width: 1024, height: 562)
        let shortAnchor = NSRect(x: 700, y: 632, width: 34, height: 33)
        let room = DashboardPanel.availableHeight(anchor: shortAnchor, visibleFrame: short)
        let header: CGFloat = 92, footer: CGFloat = 96, body: CGFloat = 640
        let scroll = DashboardState.scrollHeight(body: body, header: header, footer: footer, limit: min(DashboardState.maxHeight, room))
        let shortFrame = DashboardPanel.frame(anchor: shortAnchor, visibleFrame: short, contentHeight: header + scroll + footer)
        check("panel: on a short screen header + scroll area + footer fit the room below the menu bar",
              room == 548 && header + scroll + footer <= room && shortFrame.minY >= short.minY + DashboardPanel.margin - 0.5
              && shortFrame.height == header + scroll + footer,
              "room \(room) scroll \(scroll) frame \(shortFrame)")
        check("panel: content that fits is shown whole (no scroll area cut)",
              DashboardState.scrollHeight(body: 300, header: header, footer: footer, limit: 860) == 300
              && DashboardState.scrollHeight(body: 300, header: header, footer: footer, limit: 100) == 0)
    }
}
