import AppKit

/// Finds the display the user is working on.
@MainActor
enum ScreenLocator {
    /// The screen under the mouse pointer, else the main screen (else the first screen, if any).
    static func screenWithMouse() -> NSScreen? {
        screen(containing: NSEvent.mouseLocation) ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// The screen whose frame contains `point` (global, bottom-left origin). Uses `NSMouseInRect`
    /// so the pointer resting on a screen's top edge still counts.
    static func screen(containing point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
    }
}
