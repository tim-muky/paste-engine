import AppKit
import CoreGraphics

/// Does macOS actually show the menu bar icon? On a crowded menu bar — especially on a MacBook with a
/// camera notch — macOS silently drops status items that don't fit (they sit behind the notch or off
/// screen), and macOS 26 also lets users hide items in System Settings. Pure geometry plus a few
/// window-server facts, so the decisions can be tested without a menu bar.
///
/// What is *not* used: the item window's `occlusionState`. On macOS 26 status items are drawn by
/// Control Center; the app's own status bar window is a stand-in whose occlusion state never contains
/// `.visible`, visible or not (measured on Darwin 25.4), so it can't tell anything apart.
enum StatusItemVisibility {
    /// A display, as far as the check is concerned (global coordinates, bottom-left origin).
    struct Screen: Equatable, Sendable {
        var frame: NSRect
        /// `NSScreen.auxiliaryTopLeftArea` / `auxiliaryTopRightArea`: the menu bar strips left and
        /// right of the camera housing. nil on displays without a notch.
        var auxiliaryTopLeftArea: NSRect?
        var auxiliaryTopRightArea: NSRect?

        /// The notch: the gap between the two auxiliary areas, as tall as they are.
        var notchRect: NSRect? {
            guard let left = auxiliaryTopLeftArea, let right = auxiliaryTopRightArea,
                  right.minX > left.maxX else { return nil }
            let height = max(left.height, right.height)
            return NSRect(x: left.maxX, y: frame.maxY - height, width: right.minX - left.maxX, height: height)
        }
    }

    enum Verdict: Equatable, Sendable {
        case visible
        /// No window: macOS didn't place the item (hidden in System Settings, or no room at all).
        case noWindow
        /// The item's window isn't on any display.
        case offScreen
        /// It sits behind the camera notch.
        case underNotch

        var isObscured: Bool { self != .visible }
    }

    /// - Parameter itemFrame: the status item button's window frame (global), nil when there is no window.
    static func verdict(itemFrame: NSRect?, screens: [Screen]) -> Verdict {
        guard let item = itemFrame, item.width > 0, item.height > 0 else { return .noWindow }
        let center = NSPoint(x: item.midX, y: item.midY)
        // NSMouseInRect-style containment so an item touching a screen's top edge still counts.
        guard let screen = screens.first(where: { contains($0.frame, center) }) else { return .offScreen }
        // Mostly outside its screen (pushed past an edge).
        let onScreen = item.intersection(screen.frame)
        if onScreen.width < item.width * 0.5 { return .offScreen }
        if let notch = screen.notchRect {
            let hidden = item.intersection(notch)
            if !hidden.isNull, hidden.width >= item.width * 0.33 { return .underNotch }
        }
        return .visible
    }

    // MARK: Assessment

    /// What a reading means for the "icon hidden" report.
    enum Assessment: Equatable, Sendable {
        case visible
        case hidden
        /// Can't tell right now (the menu bar itself is away) — report nothing, change nothing.
        case inconclusive
    }

    /// - Parameter menuBarOnScreen: whether the window server shows a menu bar on the item's display
    ///   (`menuBarOnScreen(windows:…)`); nil when that couldn't be determined.
    ///
    /// A full-screen Space or an auto-hiding menu bar moves the bar (and every item) away for a while;
    /// none of that may count as "hidden". So: with the bar known to be away, nothing counts. Behind the
    /// notch and no window are geometric facts that count unless the bar is known to be away; off
    /// screen only counts while the bar is known to be there.
    static func assess(_ verdict: Verdict, menuBarOnScreen: Bool?) -> Assessment {
        if menuBarOnScreen == false { return .inconclusive }
        switch verdict {
        case .visible: return .visible
        case .underNotch, .noWindow: return .hidden
        case .offScreen: return menuBarOnScreen == true ? .hidden : .inconclusive
        }
    }

    // MARK: Window server facts

    /// A window as `CGWindowListCopyWindowInfo` reports it (bounds in its top-left-origin space).
    struct WindowInfo: Equatable, Sendable {
        var layer: Int
        var bounds: CGRect
        var ownerPID: pid_t
        var alpha: Double = 1
    }

    /// Whether a menu-bar-level window spans the top of `screenFrame`. `windows` must be the on-screen
    /// list; an empty list means "unknown" (nil). `primaryHeight` converts AppKit's bottom-left global
    /// coordinates into the window server's top-left ones. Pure.
    static func menuBarOnScreen(windows: [WindowInfo], screenFrame: NSRect, primaryHeight: CGFloat,
                                menuBarLayer: Int = Int(CGWindowLevelForKey(.mainMenuWindow))) -> Bool? {
        guard !windows.isEmpty else { return nil }
        let top = primaryHeight - screenFrame.maxY      // the screen's top edge, top-left origin
        return windows.contains { window in
            window.layer == menuBarLayer && window.alpha > 0.01
                && window.bounds.height >= 12 && window.bounds.height <= 80
                && abs(window.bounds.minY - top) <= 2
                && window.bounds.maxX > screenFrame.minX + 1 && window.bounds.minX < screenFrame.maxX - 1
        }
    }

    /// The live on-screen window list (no Screen Recording permission needed: only layer, bounds,
    /// owner and alpha are read — never titles or content).
    static func onScreenWindows() -> [WindowInfo] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { entry in
            guard let layer = entry[kCGWindowLayer as String] as? Int,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t else { return nil }
            return WindowInfo(layer: layer, bounds: bounds, ownerPID: pid,
                              alpha: entry[kCGWindowAlpha as String] as? Double ?? 1)
        }
    }

    /// Whether the menu bar is on screen on the display holding `itemFrame` (or the main display).
    @MainActor
    static func menuBarOnScreen(near itemFrame: NSRect?) -> Bool? {
        guard let primary = NSScreen.screens.first else { return nil }
        let center = itemFrame.map { NSPoint(x: $0.midX, y: $0.midY) }
        let screen = center.flatMap { c in NSScreen.screens.first { contains($0.frame, c) } } ?? NSScreen.main ?? primary
        return menuBarOnScreen(windows: onScreenWindows(), screenFrame: screen.frame, primaryHeight: primary.frame.height)
    }

    /// The owner of the front-most visible window under `point` (AppKit global coordinates), nil when
    /// the point is over the desktop. `windows` is front-to-back, as the window server lists it. Pure.
    static func ownerPID(at point: NSPoint, windows: [WindowInfo], primaryHeight: CGFloat) -> pid_t? {
        let flipped = CGPoint(x: point.x, y: primaryHeight - point.y)
        return windows.first { $0.alpha > 0.01 && $0.bounds.contains(flipped) }?.ownerPID
    }

    /// The login session's screen is locked (or the session isn't on the console, e.g. fast user switching).
    static func isSessionLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if (session["CGSSessionScreenIsLocked"] as? Bool) == true { return true }
        if let onConsole = session[kCGSessionOnConsoleKey as String] as? Bool, !onConsole { return true }
        return false
    }

    private static func contains(_ rect: NSRect, _ point: NSPoint) -> Bool {
        point.x >= rect.minX && point.x <= rect.maxX && point.y >= rect.minY && point.y <= rect.maxY
    }

    @MainActor
    static func screens() -> [Screen] {
        NSScreen.screens.map { screen in
            Screen(frame: screen.frame,
                   auxiliaryTopLeftArea: screen.auxiliaryTopLeftArea,
                   auxiliaryTopRightArea: screen.auxiliaryTopRightArea)
        }
    }
}
