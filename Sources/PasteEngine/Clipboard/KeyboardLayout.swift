import AppKit
import Carbon
import CoreGraphics

/// Finds the virtual key code that types a given character in the user's current keyboard layout,
/// so the synthesized paste shortcut is ⌘ + the key labelled "V" on AZERTY, Dvorak, QWERTZ, …
///
/// Text Input Source (TIS) APIs must be used on the main thread, hence `@MainActor`.
/// Results are cached and the cache is invalidated when the selected input source changes.
@MainActor
enum ClipboardKeyboardLayout {
    /// kVK_ANSI_V — used when no layout yields "v".
    static let fallbackPasteKeyCode: CGKeyCode = 9

    private static var cache: [String: CGKeyCode] = [:]
    private static var observer: NSObjectProtocol?

    /// Key code for ⌘V in the current layout (cached).
    static var pasteKeyCode: CGKeyCode {
        keyCode(for: "v") ?? fallbackPasteKeyCode
    }

    /// Localized name of the current keyboard layout (diagnostics / self tests).
    static var currentLayoutName: String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        return stringProperty(source, kTISPropertyLocalizedName)
    }

    /// The virtual key code (0…127) whose unmodified (or ⌘-modified) output is `character`, searching
    /// the current keyboard layout first and then the current ASCII-capable layout. Case-insensitive.
    static func keyCode(for character: Character) -> CGKeyCode? {
        startObservingIfNeeded()
        let wanted = String(character).lowercased()
        if let cached = cache[wanted] { return cached }

        var candidates: [TISInputSource] = []
        if let current = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() {
            candidates.append(current)
        }
        if let ascii = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() {
            candidates.append(ascii)
        }

        for source in candidates {
            guard let layoutData = layoutData(of: source) else { continue }
            // ⌘ first: layouts such as "Dvorak – QWERTY ⌘" switch to QWERTY while ⌘ is held.
            let cmdState = UInt32((cmdKey >> 8) & 0xFF)
            if let code = searchKeyCode(producing: wanted, in: layoutData, modifierState: cmdState)
                ?? searchKeyCode(producing: wanted, in: layoutData, modifierState: 0) {
                cache[wanted] = code
                return code
            }
        }
        return nil
    }

    /// Drops cached key codes (called automatically when the input source changes).
    static func invalidateCache() {
        cache.removeAll()
    }

    // MARK: Private

    private static func startObservingIfNeeded() {
        guard observer == nil else { return }
        let name = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
        observer = DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                ClipboardKeyboardLayout.invalidateCache()
            }
        }
    }

    private static func layoutData(of source: TISInputSource) -> Data? {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let cfData = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        let data = cfData as Data
        return data.isEmpty ? nil : data
    }

    private static func stringProperty(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let raw = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    private static func searchKeyCode(producing wanted: String, in layoutData: Data, modifierState: UInt32) -> CGKeyCode? {
        let keyboardType = UInt32(LMGetKbdType())
        return layoutData.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> CGKeyCode? in
            guard let base = buffer.baseAddress,
                  buffer.count >= MemoryLayout<UCKeyboardLayout>.size else { return nil }
            let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            var chars = [UniChar](repeating: 0, count: 8)
            for code in UInt16(0)..<128 {
                var deadKeyState: UInt32 = 0
                var length = 0
                let status = UCKeyTranslate(
                    layout, code, UInt16(kUCKeyActionDown), modifierState, keyboardType,
                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState, chars.count, &length, &chars
                )
                guard status == noErr, length > 0 else { continue }
                let output = String(utf16CodeUnits: chars, count: min(length, chars.count)).lowercased()
                if output == wanted { return CGKeyCode(code) }
            }
            return nil
        }
    }
}
