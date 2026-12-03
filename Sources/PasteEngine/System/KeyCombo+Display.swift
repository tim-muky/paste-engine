import AppKit
import Carbon.HIToolbox

// MARK: - Validation

/// Why a `KeyCombo` cannot be used as a global shortcut. `message` is short UI copy
/// (fits inside the shortcut recorder capsule).
enum KeyComboIssue: Equatable, Sendable {
    /// The "key" is itself a modifier (⇧, ⌘, …) or not a real key.
    case modifierOnly
    /// Needs ⌘, ⌃ or ⌥ (F-keys may stand alone).
    case missingModifier
    /// Already taken by macOS (app switcher, Spotlight, screenshots, Mission Control, …).
    case reservedBySystem

    var message: String {
        switch self {
        case .modifierOnly: "Add a key"
        case .missingModifier: "Add ⌘, ⌥ or ⌃"
        case .reservedBySystem: "Used by macOS"
        }
    }
}

extension KeyCombo {
    /// Builds a combo from a keyDown (or keyUp) event. Returns nil for modifier-only presses,
    /// flagsChanged and any non-keyboard event. Caps Lock / fn / numeric-pad flags are ignored.
    init?(event: NSEvent) {
        // `keyCode` raises for non-key events, so check the type first.
        guard event.type == .keyDown || event.type == .keyUp else { return nil }
        let code = UInt32(event.keyCode)
        guard !KeyComboKeyTable.isModifierKey(code) else { return nil }
        self.init(keyCode: code, carbonModifiers: KeyCombo.carbonModifierMask(for: event.modifierFlags))
    }

    /// The four Carbon modifier bits (⌘ ⇧ ⌥ ⌃).
    static let carbonModifierBits: UInt32 = cmd | shift | option | control

    /// Carbon mask for AppKit modifier flags (only ⌘ ⇧ ⌥ ⌃ are considered).
    static func carbonModifierMask(for flags: NSEvent.ModifierFlags) -> UInt32 {
        let flags = flags.intersection(.deviceIndependentFlagsMask)
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= cmd }
        if flags.contains(.shift) { mask |= shift }
        if flags.contains(.option) { mask |= option }
        if flags.contains(.control) { mask |= control }
        return mask
    }

    /// AppKit flags for this combo (e.g. for menu key equivalents).
    var eventModifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbonModifiers & KeyCombo.control != 0 { flags.insert(.control) }
        if carbonModifiers & KeyCombo.option != 0 { flags.insert(.option) }
        if carbonModifiers & KeyCombo.shift != 0 { flags.insert(.shift) }
        if carbonModifiers & KeyCombo.cmd != 0 { flags.insert(.command) }
        return flags
    }

    /// Modifier glyphs in macOS order: ⌃ ⌥ ⇧ ⌘.
    static func modifierSymbols(for carbonMask: UInt32) -> [String] {
        var symbols: [String] = []
        if carbonMask & control != 0 { symbols.append("⌃") }
        if carbonMask & option != 0 { symbols.append("⌥") }
        if carbonMask & shift != 0 { symbols.append("⇧") }
        if carbonMask & cmd != 0 { symbols.append("⌘") }
        return symbols
    }

    /// Display name of the key alone, layout-aware ("V", "Ö", "↩", "F19", "Space").
    var keyDisplayName: String { KeyComboKeyTable.displayName(for: keyCode) }

    /// ["⌃","⌥","⇧","⌘","V"] — modifiers in macOS order, then the layout-aware key name.
    var keyCaps: [String] { KeyCombo.modifierSymbols(for: carbonModifiers) + [keyDisplayName] }

    /// "⇧⌘V"
    var displayString: String { keyCaps.joined() }

    /// Same as `keyCaps` but using the US ANSI key names instead of the current layout
    /// (stable reference for tests and logs).
    var referenceKeyCaps: [String] {
        KeyCombo.modifierSymbols(for: carbonModifiers) + [KeyComboKeyTable.referenceName(for: keyCode)]
    }

    /// VoiceOver-friendly description, e.g. "Shift Command V".
    var spokenDescription: String {
        var words: [String] = []
        if carbonModifiers & KeyCombo.control != 0 { words.append("Control") }
        if carbonModifiers & KeyCombo.option != 0 { words.append("Option") }
        if carbonModifiers & KeyCombo.shift != 0 { words.append("Shift") }
        if carbonModifiers & KeyCombo.cmd != 0 { words.append("Command") }
        words.append(KeyComboKeyTable.spokenName(for: keyCode))
        return words.joined(separator: " ")
    }

    /// F1–F20.
    var usesFunctionKey: Bool { KeyComboKeyTable.functionKeyNumber(for: keyCode) != nil }

    /// Needs ⌘, ⌃ or ⌥ (F-keys may stand alone), must not be a modifier key, and must not be
    /// one of the system-wide shortcuts macOS reserves (app switcher, Spotlight, screenshots, …).
    var isValidGlobalShortcut: Bool { globalShortcutIssue == nil }

    /// The reason `isValidGlobalShortcut` is false, or nil when the combo is usable.
    var globalShortcutIssue: KeyComboIssue? {
        guard keyCode <= 0x7F, !KeyComboKeyTable.isModifierKey(keyCode) else { return .modifierOnly }
        let mods = carbonModifiers & KeyCombo.carbonModifierBits
        if mods & (KeyCombo.cmd | KeyCombo.control | KeyCombo.option) == 0, !usesFunctionKey {
            return .missingModifier
        }
        if isReservedBySystem { return .reservedBySystem }
        return nil
    }

    /// True when macOS already uses this combo system-wide (enabled "symbolic hot keys" from
    /// System Settings › Keyboard › Shortcuts, plus ⌘⇥ / ⌘⇧⇥ / ⌘⌥⎋ which can't be changed).
    var isReservedBySystem: Bool {
        let normalized = KeyCombo(keyCode: keyCode, carbonModifiers: carbonModifiers & KeyCombo.carbonModifierBits)
        return KeyComboSystemShortcuts.shared.contains(normalized)
    }
}

// MARK: - Key names

/// Static key tables (Carbon virtual key codes are physical, layout-independent positions).
enum KeyComboKeyTable {
    private static func code(_ value: Int) -> UInt32 { UInt32(truncatingIfNeeded: value) }

    static let modifierKeyCodes: Set<UInt32> = Set([
        kVK_Command, kVK_Shift, kVK_CapsLock, kVK_Option, kVK_Control,
        kVK_RightCommand, kVK_RightShift, kVK_RightOption, kVK_RightControl, kVK_Function,
    ].map(code))

    static func isModifierKey(_ keyCode: UInt32) -> Bool { modifierKeyCodes.contains(keyCode) }

    private static let functionKeys: [UInt32: Int] = {
        let codes = [
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
        ]
        var table: [UInt32: Int] = [:]
        for (index, value) in codes.enumerated() { table[code(value)] = index + 1 }
        return table
    }()

    static func functionKeyNumber(for keyCode: UInt32) -> Int? { functionKeys[keyCode] }

    /// Keys whose name never depends on the keyboard layout: (glyph, spoken name).
    private static let specialKeys: [UInt32: (glyph: String, spoken: String)] = {
        var table: [UInt32: (glyph: String, spoken: String)] = [
            code(kVK_Return): ("↩", "Return"),
            code(kVK_Tab): ("⇥", "Tab"),
            code(kVK_Space): ("Space", "Space"),
            code(kVK_Delete): ("⌫", "Delete"),
            code(kVK_ForwardDelete): ("⌦", "Forward Delete"),
            code(kVK_Escape): ("⎋", "Escape"),
            code(kVK_LeftArrow): ("←", "Left Arrow"),
            code(kVK_RightArrow): ("→", "Right Arrow"),
            code(kVK_UpArrow): ("↑", "Up Arrow"),
            code(kVK_DownArrow): ("↓", "Down Arrow"),
            code(kVK_Home): ("↖", "Home"),
            code(kVK_End): ("↘", "End"),
            code(kVK_PageUp): ("⇞", "Page Up"),
            code(kVK_PageDown): ("⇟", "Page Down"),
            code(kVK_Help): ("Help", "Help"),
            code(kVK_ContextualMenu): ("Menu", "Menu"),
            code(kVK_VolumeUp): ("Vol+", "Volume Up"),
            code(kVK_VolumeDown): ("Vol−", "Volume Down"),
            code(kVK_Mute): ("Mute", "Mute"),
            code(kVK_JIS_Eisu): ("英数", "Eisu"),
            code(kVK_JIS_Kana): ("かな", "Kana"),
            // Keypad
            code(kVK_ANSI_KeypadEnter): ("⌤", "Keypad Enter"),
            code(kVK_ANSI_KeypadClear): ("⌧", "Keypad Clear"),
            code(kVK_ANSI_KeypadDecimal): ("Num .", "Keypad Decimal"),
            code(kVK_ANSI_KeypadMultiply): ("Num *", "Keypad Multiply"),
            code(kVK_ANSI_KeypadPlus): ("Num +", "Keypad Plus"),
            code(kVK_ANSI_KeypadDivide): ("Num /", "Keypad Divide"),
            code(kVK_ANSI_KeypadMinus): ("Num −", "Keypad Minus"),
            code(kVK_ANSI_KeypadEquals): ("Num =", "Keypad Equals"),
            code(kVK_JIS_KeypadComma): ("Num ,", "Keypad Comma"),
        ]
        let digits = [
            kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4,
            kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9,
        ]
        for (digit, value) in digits.enumerated() {
            table[code(value)] = ("Num \(digit)", "Keypad \(digit)")
        }
        return table
    }()

    /// True for keys whose display name comes from the static tables (not the layout).
    static func isLayoutIndependent(_ keyCode: UInt32) -> Bool {
        specialKeys[keyCode] != nil || functionKeys[keyCode] != nil || isModifierKey(keyCode)
    }

    /// US ANSI names, used as the fallback when the layout can't be queried (or off the main thread).
    private static let ansiNames: [UInt32: String] = {
        let pairs: [(Int, String)] = [
            (kVK_ANSI_A, "A"), (kVK_ANSI_B, "B"), (kVK_ANSI_C, "C"), (kVK_ANSI_D, "D"), (kVK_ANSI_E, "E"),
            (kVK_ANSI_F, "F"), (kVK_ANSI_G, "G"), (kVK_ANSI_H, "H"), (kVK_ANSI_I, "I"), (kVK_ANSI_J, "J"),
            (kVK_ANSI_K, "K"), (kVK_ANSI_L, "L"), (kVK_ANSI_M, "M"), (kVK_ANSI_N, "N"), (kVK_ANSI_O, "O"),
            (kVK_ANSI_P, "P"), (kVK_ANSI_Q, "Q"), (kVK_ANSI_R, "R"), (kVK_ANSI_S, "S"), (kVK_ANSI_T, "T"),
            (kVK_ANSI_U, "U"), (kVK_ANSI_V, "V"), (kVK_ANSI_W, "W"), (kVK_ANSI_X, "X"), (kVK_ANSI_Y, "Y"),
            (kVK_ANSI_Z, "Z"),
            (kVK_ANSI_0, "0"), (kVK_ANSI_1, "1"), (kVK_ANSI_2, "2"), (kVK_ANSI_3, "3"), (kVK_ANSI_4, "4"),
            (kVK_ANSI_5, "5"), (kVK_ANSI_6, "6"), (kVK_ANSI_7, "7"), (kVK_ANSI_8, "8"), (kVK_ANSI_9, "9"),
            (kVK_ANSI_Equal, "="), (kVK_ANSI_Minus, "-"), (kVK_ANSI_RightBracket, "]"),
            (kVK_ANSI_LeftBracket, "["), (kVK_ANSI_Quote, "'"), (kVK_ANSI_Semicolon, ";"),
            (kVK_ANSI_Backslash, "\\"), (kVK_ANSI_Comma, ","), (kVK_ANSI_Slash, "/"),
            (kVK_ANSI_Period, "."), (kVK_ANSI_Grave, "`"), (kVK_ISO_Section, "§"),
            (kVK_JIS_Yen, "¥"), (kVK_JIS_Underscore, "_"),
        ]
        var table: [UInt32: String] = [:]
        for (value, name) in pairs { table[code(value)] = name }
        return table
    }()

    /// Layout-aware display name.
    static func displayName(for keyCode: UInt32) -> String {
        if let special = specialKeys[keyCode] { return special.glyph }
        if let number = functionKeys[keyCode] { return "F\(number)" }
        if let layoutName = KeyComboLayoutNames.shared.name(for: keyCode) { return layoutName }
        return ansiNames[keyCode] ?? fallbackName(for: keyCode)
    }

    /// Layout-independent (US ANSI) display name.
    static func referenceName(for keyCode: UInt32) -> String {
        if let special = specialKeys[keyCode] { return special.glyph }
        if let number = functionKeys[keyCode] { return "F\(number)" }
        return ansiNames[keyCode] ?? fallbackName(for: keyCode)
    }

    static func spokenName(for keyCode: UInt32) -> String {
        if let special = specialKeys[keyCode] { return special.spoken }
        if let number = functionKeys[keyCode] { return "F\(number)" }
        return displayName(for: keyCode)
    }

    private static func fallbackName(for keyCode: UInt32) -> String { "Key \(keyCode)" }
}

// MARK: - Layout-aware names (UCKeyTranslate)

/// Caches the current keyboard layout's key names. Text Input Source APIs must run on the main
/// thread (they assert on recent macOS), so the table is only (re)built there; other threads read
/// the cache or fall back to the US names. Invalidated when the selected input source changes.
private final class KeyComboLayoutNames: @unchecked Sendable {
    static let shared = KeyComboLayoutNames()

    private let lock = NSLock()
    private var table: [UInt32: String]?
    private var observer: NSObjectProtocol?

    func name(for keyCode: UInt32) -> String? {
        lock.lock()
        if let table {
            let value = table[keyCode]
            lock.unlock()
            return value
        }
        lock.unlock()

        guard Thread.isMainThread else { return nil }
        let built = MainActor.assumeIsolated { () -> [UInt32: String] in
            startObservingIfNeeded()
            return Self.buildTable()
        }
        lock.lock()
        table = built
        lock.unlock()
        return built[keyCode]
    }

    func invalidate() {
        lock.lock()
        table = nil
        lock.unlock()
    }

    @MainActor
    private func startObservingIfNeeded() {
        lock.lock()
        let alreadyObserving = observer != nil
        lock.unlock()
        guard !alreadyObserving else { return }
        let name = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
        let token = DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { _ in
            KeyComboLayoutNames.shared.invalidate()
            KeyComboSystemShortcuts.shared.invalidate()
        }
        lock.lock()
        observer = token
        lock.unlock()
    }

    @MainActor
    private static func buildTable() -> [UInt32: String] {
        // Prefer the ASCII-capable layout: that's what macOS uses to display shortcuts, so a
        // Cyrillic/Greek user still sees the Latin letter (like in menus). Fall back to the
        // currently selected layout.
        let candidates: [Unmanaged<TISInputSource>?] = [
            TISCopyCurrentASCIICapableKeyboardLayoutInputSource(),
            TISCopyCurrentKeyboardLayoutInputSource(),
        ]
        var sources: [TISInputSource] = candidates.compactMap { $0?.takeRetainedValue() }
        defer { sources.removeAll() }

        for source in sources {
            guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { continue }
            let layoutData = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
            let table = withExtendedLifetime(source) { translateAll(layoutData) }
            if !table.isEmpty { return table }
        }
        Log.ui.notice("Keyboard layout data unavailable; using US key names")
        return [:]
    }

    private static func translateAll(_ layoutData: CFData) -> [UInt32: String] {
        guard CFDataGetLength(layoutData) > 0, let bytes = CFDataGetBytePtr(layoutData) else { return [:] }
        let keyboardType = UInt32(LMGetKbdType())
        var result: [UInt32: String] = [:]
        bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
            for keyCode in UInt16(0)...UInt16(0x7F) {
                guard !KeyComboKeyTable.isLayoutIndependent(UInt32(keyCode)) else { continue }
                var deadKeyState: UInt32 = 0
                var length = 0
                var chars = [UniChar](repeating: 0, count: 8)
                let status = UCKeyTranslate(
                    layout, keyCode, UInt16(kUCKeyActionDisplay), 0, keyboardType,
                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState,
                    chars.count, &length, &chars)
                guard status == noErr, length > 0, length <= chars.count else { continue }
                let string = String(utf16CodeUnits: chars, count: length)
                let trimmed = string.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.controlCharacters))
                guard !trimmed.isEmpty else { continue }
                result[UInt32(keyCode)] = uppercasedKeyName(trimmed)
            }
        }
        return result
    }

    /// "v" → "V", but keep characters whose uppercase changes length ("ß" stays "ß").
    private static func uppercasedKeyName(_ name: String) -> String {
        let upper = name.uppercased()
        return upper.count == name.count ? upper : name
    }
}

// MARK: - System-reserved shortcuts

/// Enabled system-wide shortcuts (CopySymbolicHotKeys). That API is not thread-safe, so the set is
/// refreshed on the main thread at most every few seconds; other threads use the last snapshot.
private final class KeyComboSystemShortcuts: @unchecked Sendable {
    static let shared = KeyComboSystemShortcuts()

    /// Always reserved, regardless of the user's keyboard settings.
    private static let fixed: Set<KeyCombo> = [
        KeyCombo(keyCode: UInt32(kVK_Tab), carbonModifiers: KeyCombo.cmd),                      // app switcher
        KeyCombo(keyCode: UInt32(kVK_Tab), carbonModifiers: KeyCombo.cmd | KeyCombo.shift),     // app switcher (reverse)
        KeyCombo(keyCode: UInt32(kVK_Escape), carbonModifiers: KeyCombo.cmd | KeyCombo.option), // Force Quit
    ]
    private static let refreshInterval: TimeInterval = 5

    private let lock = NSLock()
    private var symbolic: Set<KeyCombo> = []
    private var loadedAt: Date?

    func contains(_ combo: KeyCombo) -> Bool {
        if Self.fixed.contains(combo) { return true }
        refreshIfNeeded()
        lock.lock()
        defer { lock.unlock() }
        return symbolic.contains(combo)
    }

    func invalidate() {
        lock.lock()
        loadedAt = nil
        lock.unlock()
    }

    private func refreshIfNeeded() {
        guard Thread.isMainThread else { return }
        lock.lock()
        let isFresh = loadedAt.map { Date().timeIntervalSince($0) < Self.refreshInterval } ?? false
        lock.unlock()
        guard !isFresh else { return }
        let loaded = MainActor.assumeIsolated { Self.loadSymbolicHotKeys() }
        lock.lock()
        if let loaded { symbolic = loaded }
        loadedAt = Date()
        lock.unlock()
    }

    @MainActor
    private static func loadSymbolicHotKeys() -> Set<KeyCombo>? {
        var unmanaged: Unmanaged<CFArray>?
        let status = CopySymbolicHotKeys(&unmanaged)
        guard status == noErr, let array = unmanaged?.takeRetainedValue() else {
            Log.app.error("CopySymbolicHotKeys failed: \(status, privacy: .public)")
            return nil
        }
        guard let entries = array as? [[String: Any]] else { return [] }
        var result = Set<KeyCombo>()
        for entry in entries {
            guard (entry["kHISymbolicHotKeyEnabled"] as? NSNumber)?.boolValue == true,
                  let code = (entry["kHISymbolicHotKeyCode"] as? NSNumber)?.intValue,
                  (0...0x7F).contains(code),
                  let modifiers = (entry["kHISymbolicHotKeyModifiers"] as? NSNumber)?.uint32Value
            else { continue }
            // Entries carry extra bits (fn, keypad); compare on ⌘ ⇧ ⌥ ⌃ only.
            result.insert(KeyCombo(keyCode: UInt32(code), carbonModifiers: modifiers & KeyCombo.carbonModifierBits))
        }
        return result
    }
}
