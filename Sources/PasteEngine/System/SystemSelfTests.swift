import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Self tests for module D. Safe on a real Mac: never touches the general pasteboard, never posts
/// keystrokes (hot key presses are simulated by sending a Carbon event to our own dispatcher),
/// never orders a window on screen, and never changes the login item.
enum SystemSelfTests {
    private static let module = "System"
    /// Raw ids outside `HotKeyID`'s range so real shortcuts are never replaced.
    private static let testHotKeyID: UInt32 = 0x7E57_0001
    private static let secondTestHotKeyID: UInt32 = 0x7E57_0002
    private static let hyper = KeyCombo.control | KeyCombo.option | KeyCombo.shift | KeyCombo.cmd

    @MainActor
    static func run() async -> [SelfTestResult] {
        _ = NSApplication.shared   // AppKit must be initialised for windows / hosting views
        var results: [SelfTestResult] = []
        results += keyComboDisplayTests()
        results += keyComboEventTests()
        results += validityTests()
        results += hotKeyCenterTests()
        results += floatingPanelTests()
        results += hudTests()
        results += recorderTests()
        results += environmentTests()
        return results
    }

    // MARK: Helpers

    private static func result(_ name: String, _ passed: Bool, _ detail: String = "") -> SelfTestResult {
        SelfTestResult(module: module, name: name, passed: passed, detail: detail)
    }

    private static func code(_ value: Int) -> UInt32 { UInt32(value) }

    private static func keyEvent(_ type: NSEvent.EventType = .keyDown, keyCode: Int, flags: NSEvent.ModifierFlags, characters: String = "") -> NSEvent? {
        NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters.lowercased(),
            isARepeat: false, keyCode: UInt16(keyCode))
    }

    /// Delivers a kEventHotKeyPressed for `rawID` straight to the event dispatcher target —
    /// exercises the real Carbon handler without any keystroke reaching other apps.
    private static func simulateHotKeyPress(rawID: UInt32) -> OSStatus {
        var eventRef: EventRef?
        var status = CreateEvent(
            nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), GetCurrentEventTime(),
            EventAttributes(kEventAttributeNone), &eventRef)
        guard status == noErr, let event = eventRef else { return status }
        defer { ReleaseEvent(event) }
        var hotKeyID = EventHotKeyID(signature: HotKeyCenter.signature, id: rawID)
        status = SetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
            MemoryLayout<EventHotKeyID>.size, &hotKeyID)
        guard status == noErr else { return status }
        return SendEventToEventTarget(event, GetEventDispatcherTarget())
    }

    // MARK: KeyCombo display

    @MainActor
    private static func keyComboDisplayTests() -> [SelfTestResult] {
        var results: [SelfTestResult] = []

        // Reference (US ANSI) names: exact contract strings.
        let clipRef = KeyCombo.defaultClipboard.referenceKeyCaps.joined()
        let promptRef = KeyCombo.defaultPrompts.referenceKeyCaps.joined()
        results.append(result("Default combos (reference names)", clipRef == "⇧⌘V" && promptRef == "⌃⌘P",
                              "\(clipRef) \(promptRef)"))

        // Live layout: "⇧⌘V" / "⌃⌘P" on QWERTY/QWERTZ/AZERTY; other layouts show their own letter.
        let clip = KeyCombo.defaultClipboard.displayString
        let vName = KeyCombo.defaultClipboard.keyDisplayName
        results.append(result("Default clipboard combo displays ⇧⌘V",
                              clip == "⇧⌘V" || (vName != "V" && clip == "⇧⌘" + vName),
                              clip == "⇧⌘V" ? clip : "\(clip) (layout maps this key to \(vName))"))
        let prompts = KeyCombo.defaultPrompts.displayString
        let pName = KeyCombo.defaultPrompts.keyDisplayName
        results.append(result("Default prompts combo displays ⌃⌘P",
                              prompts == "⌃⌘P" || (pName != "P" && prompts == "⌃⌘" + pName),
                              prompts == "⌃⌘P" ? prompts : "\(prompts) (layout maps this key to \(pName))"))

        let all = KeyCombo(keyCode: code(kVK_ANSI_K), carbonModifiers: hyper)
        let caps = all.keyCaps
        results.append(result("keyCaps order ⌃ ⌥ ⇧ ⌘ then key",
                              caps.count == 5 && Array(caps.prefix(4)) == ["⌃", "⌥", "⇧", "⌘"] && !caps[4].isEmpty
                                  && all.displayString == caps.joined(),
                              caps.joined(separator: " ")))

        let expected: [(Int, String)] = [
            (kVK_Return, "↩"), (kVK_Tab, "⇥"), (kVK_Space, "Space"), (kVK_Delete, "⌫"),
            (kVK_ForwardDelete, "⌦"), (kVK_Escape, "⎋"), (kVK_LeftArrow, "←"), (kVK_RightArrow, "→"),
            (kVK_UpArrow, "↑"), (kVK_DownArrow, "↓"), (kVK_Home, "↖"), (kVK_End, "↘"),
            (kVK_PageUp, "⇞"), (kVK_PageDown, "⇟"), (kVK_F1, "F1"), (kVK_F12, "F12"), (kVK_F19, "F19"),
            (kVK_F20, "F20"), (kVK_ANSI_Keypad5, "Num 5"), (kVK_ANSI_KeypadEnter, "⌤"),
            (kVK_ANSI_KeypadPlus, "Num +"),
        ]
        let mismatches = expected.compactMap { keyCode, glyph -> String? in
            let name = KeyCombo(keyCode: code(keyCode), carbonModifiers: KeyCombo.cmd).keyDisplayName
            return name == glyph ? nil : "\(keyCode)=\(name)≠\(glyph)"
        }
        results.append(result("Special key names", mismatches.isEmpty,
                              mismatches.isEmpty ? "\(expected.count) keys" : mismatches.joined(separator: ", ")))

        let letters = [kVK_ANSI_A, kVK_ANSI_E, kVK_ANSI_M, kVK_ANSI_Q, kVK_ANSI_V, kVK_ANSI_Y, kVK_ANSI_Z]
        let names = letters.map { KeyComboKeyTable.displayName(for: code($0)) }
        let allUpper = names.allSatisfy { !$0.isEmpty && $0 == $0.uppercased() }
        results.append(result("Layout-aware letter names (uppercase)", allUpper, names.joined(separator: " ")))

        let spoken = KeyCombo.defaultClipboard.spokenDescription
        results.append(result("Spoken description", spoken.hasPrefix("Shift Command "), spoken))
        return results
    }

    // MARK: KeyCombo from NSEvent

    @MainActor
    private static func keyComboEventTests() -> [SelfTestResult] {
        var results: [SelfTestResult] = []

        if let event = keyEvent(keyCode: kVK_ANSI_V, flags: [.command, .shift], characters: "V") {
            let combo = KeyCombo(event: event)
            results.append(result("init(event:) ⇧⌘V", combo == .defaultClipboard,
                                  combo.map { "\($0.keyCode)/\(String($0.carbonModifiers, radix: 16))" } ?? "nil"))
        } else {
            results.append(result("init(event:) ⇧⌘V", false, "could not synthesize NSEvent"))
        }

        if let event = keyEvent(keyCode: kVK_ANSI_P, flags: [.control, .command, .capsLock], characters: "p") {
            results.append(result("init(event:) ignores Caps Lock", KeyCombo(event: event) == .defaultPrompts))
        } else {
            results.append(result("init(event:) ignores Caps Lock", false, "could not synthesize NSEvent"))
        }

        if let event = keyEvent(keyCode: kVK_LeftArrow, flags: [.option, .function, .numericPad]) {
            let combo = KeyCombo(event: event)
            results.append(result("init(event:) ignores fn / keypad flags",
                                  combo == KeyCombo(keyCode: code(kVK_LeftArrow), carbonModifiers: KeyCombo.option)
                                      && combo?.displayString == "⌥←",
                                  combo?.displayString ?? "nil"))
        } else {
            results.append(result("init(event:) ignores fn / keypad flags", false, "could not synthesize NSEvent"))
        }

        let modifierOnly = [kVK_Shift, kVK_Command, kVK_Option, kVK_Control, kVK_RightCommand, kVK_Function]
            .compactMap { keyEvent(keyCode: $0, flags: [.shift, .command]) }
        results.append(result("init(event:) modifier-only → nil",
                              modifierOnly.count == 6 && modifierOnly.allSatisfy { KeyCombo(event: $0) == nil },
                              "\(modifierOnly.count) events"))

        let mouse = NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        results.append(result("init(event:) non-key event → nil", mouse.map { KeyCombo(event: $0) == nil } ?? false))

        let roundTrip = KeyCombo(keyCode: code(kVK_ANSI_K), carbonModifiers: hyper)
        results.append(result("Carbon ↔ AppKit modifier round trip",
                              KeyCombo.carbonModifierMask(for: roundTrip.eventModifierFlags) == hyper))
        return results
    }

    // MARK: Validity

    @MainActor
    private static func validityTests() -> [SelfTestResult] {
        var results: [SelfTestResult] = []
        let f18 = KeyCombo(keyCode: code(kVK_F18), carbonModifiers: 0)
        let shiftF18 = KeyCombo(keyCode: code(kVK_F18), carbonModifiers: KeyCombo.shift)
        let hyperF19 = KeyCombo(keyCode: code(kVK_F19), carbonModifiers: hyper)
        let cases: [(String, KeyCombo, Bool)] = [
            ("⇧⌘V", .defaultClipboard, true),
            ("⌃⌘P", .defaultPrompts, true),
            ("⌃⌥⇧⌘F19", hyperF19, true),
            ("⌥K", KeyCombo(keyCode: code(kVK_ANSI_K), carbonModifiers: KeyCombo.option), true),
            ("V alone", KeyCombo(keyCode: code(kVK_ANSI_V), carbonModifiers: 0), false),
            ("⇧V", KeyCombo(keyCode: code(kVK_ANSI_V), carbonModifiers: KeyCombo.shift), false),
            ("⇧↩", KeyCombo(keyCode: code(kVK_Return), carbonModifiers: KeyCombo.shift), false),
            ("⌘⇥ (system)", KeyCombo(keyCode: code(kVK_Tab), carbonModifiers: KeyCombo.cmd), false),
            ("⌘⌥⎋ (system)", KeyCombo(keyCode: code(kVK_Escape), carbonModifiers: KeyCombo.cmd | KeyCombo.option), false),
            ("⌘ as key", KeyCombo(keyCode: code(kVK_Command), carbonModifiers: KeyCombo.cmd), false),
        ]
        let failures = cases.filter { $0.1.isValidGlobalShortcut != $0.2 }.map { "\($0.0)" }
        results.append(result("isValidGlobalShortcut cases", failures.isEmpty,
                              failures.isEmpty ? "\(cases.count) cases" : "wrong: " + failures.joined(separator: ", ")))

        // F-keys may stand alone (only a system shortcut on that key could still block them).
        let fKeyIssues = [f18, shiftF18].map(\.globalShortcutIssue)
        results.append(result("F-keys allowed without ⌘/⌃/⌥",
                              fKeyIssues.allSatisfy { $0 != .missingModifier && $0 != .modifierOnly },
                              fKeyIssues.map { $0.map { "\($0)" } ?? "ok" }.joined(separator: ", ")))

        results.append(result("Issue reasons",
                              KeyCombo(keyCode: code(kVK_ANSI_V), carbonModifiers: KeyCombo.shift).globalShortcutIssue == .missingModifier
                                  && KeyCombo(keyCode: code(kVK_Tab), carbonModifiers: KeyCombo.cmd).globalShortcutIssue == .reservedBySystem
                                  && KeyCombo(keyCode: code(kVK_Shift), carbonModifiers: KeyCombo.cmd).globalShortcutIssue == .modifierOnly))

        let spotlight = KeyCombo(keyCode: code(kVK_Space), carbonModifiers: KeyCombo.cmd)
        let screenshot = KeyCombo(keyCode: code(kVK_ANSI_4), carbonModifiers: KeyCombo.cmd | KeyCombo.shift)
        results.append(result("System shortcuts detected (info)", true,
                              "⌘Space reserved: \(spotlight.isReservedBySystem), ⇧⌘4 reserved: \(screenshot.isReservedBySystem)"))
        return results
    }

    // MARK: HotKeyCenter

    @MainActor
    private static func hotKeyCenterTests() -> [SelfTestResult] {
        var results: [SelfTestResult] = []
        let center = HotKeyCenter.shared
        let hyperF19 = KeyCombo(keyCode: code(kVK_F19), carbonModifiers: hyper)
        let hyperF18 = KeyCombo(keyCode: code(kVK_F18), carbonModifiers: hyper)
        let hyperF17 = KeyCombo(keyCode: code(kVK_F17), carbonModifiers: hyper)
        var fired = 0
        defer {
            center.unregister(rawID: testHotKeyID)
            center.unregister(rawID: secondTestHotKeyID)
        }

        let registered = center.register(hyperF19, rawID: testHotKeyID) { fired += 1 }
        results.append(result("Register ⌃⌥⇧⌘F19", registered && center.isActive(rawID: testHotKeyID)))

        let pressStatus = simulateHotKeyPress(rawID: testHotKeyID)
        results.append(result("Carbon handler dispatches to closure", pressStatus == noErr && fired == 1,
                              "status \(pressStatus), fired \(fired)"))

        let conflict = center.register(hyperF19, rawID: secondTestHotKeyID) {}
        results.append(result("Same combo for another id is rejected", !conflict && !center.isRegistered(rawID: secondTestHotKeyID)))

        let invalid = center.register(KeyCombo(keyCode: code(kVK_ANSI_V), carbonModifiers: 0), rawID: secondTestHotKeyID) {}
        results.append(result("Plain key without modifier is refused", !invalid))

        center.suspendAll()
        let suspendedOK = !center.isActive(rawID: testHotKeyID) && center.isRegistered(rawID: testHotKeyID) && center.isSuspended
        let pressWhileSuspended = simulateHotKeyPress(rawID: testHotKeyID)
        center.resumeAll()
        results.append(result("suspendAll / resumeAll",
                              suspendedOK && pressWhileSuspended != noErr && fired == 1
                                  && center.isActive(rawID: testHotKeyID) && !center.isSuspended,
                              "press while suspended → \(pressWhileSuspended)"))

        let replaced = center.register(hyperF18, rawID: testHotKeyID) { fired += 10 }
        _ = simulateHotKeyPress(rawID: testHotKeyID)
        results.append(result("Register replaces the combo for the same id",
                              replaced && center.isActive(rawID: testHotKeyID) && fired == 11,
                              "fired \(fired)"))

        // Occupy ⌃⌥⇧⌘F17 directly through Carbon: RegisterEventHotKey then fails with
        // eventHotKeyExistsErr and the previous registration for the id must survive.
        var blockerRef: EventHotKeyRef?
        let blockerStatus = RegisterEventHotKey(
            hyperF17.keyCode, hyperF17.carbonModifiers, EventHotKeyID(signature: 0x5054_7374, id: 1),
            GetEventDispatcherTarget(), 0, &blockerRef)
        if blockerStatus == noErr, let blockerRef {
            let blocked = center.register(hyperF17, rawID: testHotKeyID) {}
            UnregisterEventHotKey(blockerRef)
            results.append(result("RegisterEventHotKey failure → false, previous kept",
                                  !blocked && center.isActive(rawID: testHotKeyID)))
        } else {
            results.append(result("RegisterEventHotKey failure → false, previous kept", false,
                                  "could not occupy test combo: \(blockerStatus)"))
        }

        center.unregister(rawID: testHotKeyID)
        let pressAfter = simulateHotKeyPress(rawID: testHotKeyID)
        results.append(result("Unregister", !center.isRegistered(rawID: testHotKeyID) && pressAfter != noErr && fired == 11,
                              "press after unregister → \(pressAfter)"))

        let again = center.register(hyperF19, rawID: testHotKeyID) {}
        center.unregister(rawID: testHotKeyID)
        results.append(result("Re-register after unregister", again && !center.isRegistered(rawID: testHotKeyID)))
        return results
    }

    // MARK: FloatingPanel

    @MainActor
    private static func floatingPanelTests() -> [SelfTestResult] {
        var results: [SelfTestResult] = []
        let panel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 780, height: 500))
        defer {
            panel.onResignKey = nil
            panel.contentView = nil
            panel.close()
        }

        let behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        results.append(result("FloatingPanel configuration",
                              panel.canBecomeKey && !panel.canBecomeMain
                                  && panel.styleMask.contains(.nonactivatingPanel) && !panel.styleMask.contains(.titled)
                                  && panel.isFloatingPanel && panel.level == .floating
                                  && panel.collectionBehavior.isSuperset(of: behavior)
                                  && !panel.hidesOnDeactivate && !panel.becomesKeyOnlyIfNeeded
                                  && !panel.isOpaque && panel.hasShadow && panel.isMovableByWindowBackground
                                  && panel.animationBehavior == .none && !panel.isVisible,
                              "canBecomeKey \(panel.canBecomeKey)"))

        let hosting = panel.setContent(Text(verbatim: "Self test").padding())
        results.append(result("setContent installs a non-sizing NSHostingView",
                              panel.contentView === hosting && hosting.sizingOptions.isEmpty
                                  && hosting.frame.size == NSSize(width: 780, height: 500)
                                  && hosting.autoresizingMask.contains([.width, .height])))

        var resigned = false
        panel.onResignKey = { resigned = true }
        panel.resignKey()
        results.append(result("resignKey calls onResignKey", resigned))

        panel.dismiss(animated: true)   // hidden panel: must be a harmless no-op
        results.append(result("dismiss on hidden panel is a no-op", !panel.isVisible && !panel.isPresented))

        let visible = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let origin = FloatingPanel.presentationOrigin(size: NSSize(width: 780, height: 500), visibleFrame: visible)
        let topFromTop = (visible.maxY - (origin.y + 500)) / visible.height
        results.append(result("Presentation position (centered, top at 22 %)",
                              origin.x == 330 && abs(topFromTop - 0.22) < 0.002,
                              "origin \(origin), top at \(String(format: "%.3f", topFromTop))"))

        let secondary = NSRect(x: 1440, y: -200, width: 1920, height: 1050)
        let origin2 = FloatingPanel.presentationOrigin(size: NSSize(width: 780, height: 500), visibleFrame: secondary)
        let small = NSRect(x: 0, y: 0, width: 700, height: 400)
        let origin3 = FloatingPanel.presentationOrigin(size: NSSize(width: 780, height: 500), visibleFrame: small)
        results.append(result("Presentation position on other / small screens",
                              origin2.x == 1440 + 570 && origin2.y >= secondary.minY && origin2.y + 500 <= secondary.maxY
                                  && origin3.x == -40 && origin3.y == -100,
                              "\(origin2) \(origin3)"))
        return results
    }

    // MARK: HUD

    @MainActor
    private static func hudTests() -> [SelfTestResult] {
        var results: [SelfTestResult] = []
        let visible = NSRect(x: 0, y: 25, width: 1440, height: 850)
        let frame = HUD.panelFrame(visibleFrame: visible)
        let expectedCenterY = visible.minY + visible.height * HUD.bottomOffsetFraction
        results.append(result("HUD position (bottom-center, ~14 %)",
                              abs(frame.midX - visible.midX) <= 1 && abs(frame.midY - expectedCenterY) <= 1
                                  && frame.minY >= visible.minY,
                              "\(frame)"))

        let hosting = NSHostingView(rootView: HUD.capsule(message: "Pasted into Safari", systemImage: "checkmark.circle.fill"))
        let size = hosting.fittingSize
        results.append(result("HUD capsule lays out", size.width > 100 && size.width < HUD.panelSize.width && size.height >= 30 && size.height <= 60,
                              "\(Int(size.width))×\(Int(size.height))"))
        return results
    }

    // MARK: HotKeyRecorder

    @MainActor
    private static func recorderTests() -> [SelfTestResult] {
        let hosting = NSHostingView(rootView: HotKeyRecorder(combo: .constant(.defaultClipboard), defaultCombo: .defaultPrompts))
        let size = hosting.fittingSize
        return [result("HotKeyRecorder lays out", size.width >= 108 && size.height >= 26 && size.height < 60,
                       "\(Int(size.width))×\(Int(size.height))")]
    }

    // MARK: Environment

    @MainActor
    private static func environmentTests() -> [SelfTestResult] {
        var results: [SelfTestResult] = []
        let enabled = LaunchAtLogin.isEnabled
        results.append(result("LaunchAtLogin.isEnabled readable", true,
                              "isEnabled = \(enabled) (\(LaunchAtLogin.statusDescription))"))

        let screens = NSScreen.screens
        let located = ScreenLocator.screenWithMouse()
        var containsOK = true
        if let first = screens.first {
            containsOK = ScreenLocator.screen(containing: NSPoint(x: first.frame.midX, y: first.frame.midY)) == first
                && ScreenLocator.screen(containing: NSPoint(x: first.frame.midX, y: first.frame.maxY)) == first
        }
        results.append(result("ScreenLocator.screenWithMouse",
                              (screens.isEmpty || located != nil) && containsOK,
                              "\(screens.count) screen(s)"))
        return results
    }
}
