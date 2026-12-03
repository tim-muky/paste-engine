import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

enum PasteOutcome: Equatable, Sendable {
    /// Written to the pasteboard and ⌘V was sent to the frontmost app.
    case pasted
    /// Written to the pasteboard only ("Copied — press ⌘V").
    case copied
}

/// Writes clips to the pasteboard and pastes them into the frontmost app.
@MainActor
final class PasteService {
    /// Delay between writing the pasteboard and sending ⌘V, so the target app sees the new contents.
    static let keystrokeDelay: Duration = .milliseconds(60)

    let monitor: ClipboardMonitor
    /// The pasteboard written to (the monitor's pasteboard unless overridden).
    let pasteboard: NSPasteboard

    /// Change count of the most recent `copy`/`paste` write (for "wipe the secret after N s" via
    /// `clearPasteboard(ifChangeCountIs:)`).
    private(set) var lastWriteChangeCount: Int?

    /// Keeps the lazy image converter alive until the pasteboard no longer needs it.
    private var imageProvider: PasteImageRepresentationProvider?

    /// - Parameter pasteboard: defaults to the monitor's pasteboard (`.general` in the app), so the
    ///   change counts reported to `monitor.noteOwnWrite` always belong to the pasteboard it watches.
    init(monitor: ClipboardMonitor, pasteboard: NSPasteboard? = nil) {
        self.monitor = monitor
        self.pasteboard = pasteboard ?? monitor.pasteboard
    }

    // MARK: Accessibility

    var isAccessibilityTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system "allow Accessibility" prompt (only shown once per app by macOS).
    func requestAccessibilityPermission() {
        // "AXTrustedCheckOptionPrompt" is the value of kAXTrustedCheckOptionPrompt.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Writing

    /// Clears the pasteboard and writes `payload`, always tagged with the app's marker type (and the
    /// nspasteboard.org concealed type when `concealed`). Reports the write to the monitor and returns
    /// the resulting change count.
    ///
    /// A `concealed` write is current-host-only: Universal Clipboard ignores the concealed marker, so
    /// without this a pasted secret would be offered to every nearby device on the same Apple Account,
    /// where this Mac's wipe can't reach it. The option lasts until the next `clearContents`/
    /// `prepareForNewContents`, so the next ordinary write resets it.
    @discardableResult
    func copy(_ payload: CapturedContent.Payload, concealed: Bool) -> Int {
        let pb = pasteboard
        if concealed {
            _ = pb.prepareForNewContents(with: .currentHostOnly)
        } else {
            pb.clearContents()
        }
        imageProvider = nil

        var items: [NSPasteboardItem] = []
        switch payload {
        case .text(let text, let rtf, let html):
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            // Both formats when both exist: target apps differ in which one they prefer.
            if let rtf, !rtf.isEmpty { item.setData(rtf, forType: .rtf) }
            if let html, !html.isEmpty { item.setData(html, forType: .html) }
            items.append(item)

        case .image(let data, let uti):
            let item = NSPasteboardItem()
            let originalType = UTType(uti) ?? ImageProcessing.detectedType(data) ?? .png
            item.setData(data, forType: NSPasteboard.PasteboardType(originalType.identifier))
            // Readers differ in what they accept: promise PNG and TIFF as well, converted lazily on demand.
            let derived = [UTType.png, UTType.tiff]
                .filter { !originalType.conforms(to: $0) }
                .map { NSPasteboard.PasteboardType($0.identifier) }
            if !derived.isEmpty {
                let provider = PasteImageRepresentationProvider(source: data)
                if item.setDataProvider(provider, forTypes: derived) { imageProvider = provider }
            }
            items.append(item)

        case .files(let urls):
            for url in urls where url.isFileURL {
                let item = NSPasteboardItem()
                item.setString(url.absoluteString, forType: .fileURL)
                item.setString(url.path, forType: .string)
                items.append(item)
            }
            if items.isEmpty { items.append(NSPasteboardItem()) }
        }

        if let first = items.first {
            first.setData(Data(), forType: AppEnvironment.markerPasteboardType)
            if concealed { first.setData(Data(), forType: AppEnvironment.concealedPasteboardType) }
        }
        if !pb.writeObjects(items) {
            Log.clipboard.error("Pasteboard write failed (\(payload.logDescription, privacy: .public))")
        }

        let changeCount = pb.changeCount
        monitor.noteOwnWrite(changeCount: changeCount)
        lastWriteChangeCount = changeCount
        return changeCount
    }

    /// Copies `payload`, then — when `autoPaste` is on and Accessibility is granted — sends ⌘V to the
    /// frontmost app. The caller should have hidden its panel first so the target app is frontmost.
    func paste(_ payload: CapturedContent.Payload, concealed: Bool, autoPaste: Bool) async -> PasteOutcome {
        copy(payload, concealed: concealed)
        guard autoPaste, isAccessibilityTrusted else { return .copied }
        try? await Task.sleep(for: Self.keystrokeDelay)
        sendPasteKeystroke()
        return .pasted
    }

    /// Posts ⌘ + the key that types "v" in the current layout. Flags are set explicitly to ⌘ only,
    /// so a still-held ⇧ (from ⇧↩) cannot turn this into ⇧⌘V.
    func sendPasteKeystroke() {
        guard let events = makePasteKeyEvents() else {
            Log.clipboard.error("Could not create paste key events")
            return
        }
        events.down.post(tap: .cghidEventTap)
        events.up.post(tap: .cghidEventTap)
    }

    /// Builds (but does not post) the ⌘V key-down/up pair. Exposed for tests.
    func makePasteKeyEvents() -> (down: CGEvent, up: CGEvent)? {
        let keyCode = ClipboardKeyboardLayout.pasteKeyCode
        let source = CGEventSource(stateID: .combinedSessionState)
        // Briefly ignore the user's own keyboard so a held modifier can't merge into our event.
        source?.setLocalEventsFilterDuringSuppressionState(
            [.permitLocalMouseEvents, .permitSystemDefinedEvents],
            state: .eventSuppressionStateSuppressionInterval
        )
        source?.localEventsSuppressionInterval = 0.05
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else { return nil }
        let flags = Self.pasteEventFlags
        down.flags = flags
        up.flags = flags
        return (down, up)
    }

    /// ⌘ plus the device-dependent left-⌘ bit (NX_DEVICELCMDKEYMASK) — nothing else.
    static let pasteEventFlags = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x0000_0008)

    /// Clears the pasteboard only if nobody has written to it since `changeCount`
    /// (used to wipe a pasted secret after N seconds).
    func clearPasteboard(ifChangeCountIs changeCount: Int) {
        let pb = pasteboard
        guard pb.changeCount == changeCount else { return }
        pb.clearContents()
        imageProvider = nil
        monitor.noteOwnWrite(changeCount: pb.changeCount)
        Log.clipboard.info("Cleared pasteboard after sensitive paste")
    }
}

/// Converts the source image to PNG/TIFF only when a reader actually asks for that type.
private final class PasteImageRepresentationProvider: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    // Immutable after init; conversion is pure, so any thread may call in.
    private let source: Data

    init(source: Data) {
        self.source = source
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard let utType = UTType(type.rawValue),
              let data = ImageProcessing.converted(source, to: utType) else { return }
        item.setData(data, forType: type)
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {}
}
