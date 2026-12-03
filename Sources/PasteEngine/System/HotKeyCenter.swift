import AppKit
import Carbon.HIToolbox

/// The app's global shortcuts. Raw values are the Carbon `EventHotKeyID.id`s.
enum HotKeyID: UInt32, CaseIterable, Sendable {
    case clipboardPanel = 1
    case promptsPanel = 2
}

/// Global hot keys via Carbon `RegisterEventHotKey` — works without Accessibility permission and
/// in every app, including full-screen ones.
///
/// One Carbon event handler (kEventClassKeyboard / kEventHotKeyPressed) is installed on the event
/// dispatcher target the first time something is registered; it maps the hot key's id back to the
/// registered closure and runs it on the main actor.
@MainActor
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    /// `EventHotKeyID.signature` of every hot key we register: 'PEng'.
    nonisolated static let signature: OSType = 0x5045_6E67

    private struct Registration {
        var combo: KeyCombo
        var handler: @MainActor () -> Void
        /// nil while suspended (or when re-registering after a resume failed).
        var ref: EventHotKeyRef?
    }

    private var registrations: [UInt32: Registration] = [:]
    private var eventHandlerRef: EventHandlerRef?
    private var suspendDepth = 0

    private init() {}

    // MARK: Public API

    /// Registers (or replaces) the global shortcut for `id`. Returns false — and keeps the previous
    /// registration for `id` active — when the combo is not a valid global shortcut, is already used
    /// by another of our ids, or `RegisterEventHotKey` fails. While suspended, the combo is validated
    /// with a trial registration and activated on `resumeAll()`.
    @discardableResult
    func register(_ combo: KeyCombo, for id: HotKeyID, handler: @escaping @MainActor () -> Void) -> Bool {
        register(combo, rawID: id.rawValue, handler: handler)
    }

    /// Removes the shortcut for `id` (no-op when none is registered).
    func unregister(_ id: HotKeyID) {
        unregister(rawID: id.rawValue)
    }

    /// Removes every shortcut.
    func unregisterAll() {
        for rawID in Array(registrations.keys) { unregister(rawID: rawID) }
    }

    /// Temporarily releases every shortcut (e.g. while the shortcut recorder listens, so pressing an
    /// existing shortcut is recorded instead of triggering it). Calls nest; balance with `resumeAll()`.
    func suspendAll() {
        suspendDepth += 1
        guard suspendDepth == 1 else { return }
        for (rawID, registration) in registrations {
            guard let ref = registration.ref else { continue }
            let status = UnregisterEventHotKey(ref)
            if status != noErr {
                Log.app.error("Suspending hot key \(rawID, privacy: .public) failed: \(status, privacy: .public)")
            }
            registrations[rawID]?.ref = nil
        }
        Log.app.debug("Hot keys suspended (\(self.registrations.count, privacy: .public))")
    }

    /// Re-registers the shortcuts released by `suspendAll()` once every suspension has been balanced.
    func resumeAll() {
        guard suspendDepth > 0 else { return }
        suspendDepth -= 1
        guard suspendDepth == 0 else { return }
        for (rawID, registration) in registrations where registration.ref == nil {
            switch carbonRegister(registration.combo, rawID: rawID) {
            case .success(let ref):
                registrations[rawID]?.ref = ref
            case .failure(let status):
                Log.app.error("Re-registering hot key \(rawID, privacy: .public) failed: \(status, privacy: .public)")
            }
        }
        Log.app.debug("Hot keys resumed (\(self.registrations.count, privacy: .public))")
    }

    var isSuspended: Bool { suspendDepth > 0 }

    /// The combo currently assigned to `id`, if any.
    func combo(for id: HotKeyID) -> KeyCombo? { registrations[id.rawValue]?.combo }

    /// True when `id` has a working registration (or one waiting for `resumeAll()`).
    func isRegistered(_ id: HotKeyID) -> Bool { isRegistered(rawID: id.rawValue) }

    /// Which of our shortcuts uses `combo` (for "already in use" checks in Settings).
    func id(for combo: KeyCombo) -> HotKeyID? {
        let normalized = Self.normalized(combo)
        return registrations.first { $0.value.combo == normalized }.flatMap { HotKeyID(rawValue: $0.key) }
    }

    // MARK: Raw-id API (internal; also used by the self tests so they never touch real shortcuts)

    @discardableResult
    func register(_ combo: KeyCombo, rawID: UInt32, handler: @escaping @MainActor () -> Void) -> Bool {
        let combo = Self.normalized(combo)
        if let issue = combo.globalShortcutIssue {
            Log.app.error("Hot key \(rawID, privacy: .public) rejected: \(String(describing: issue), privacy: .public)")
            return false
        }
        if let other = registrations.first(where: { $0.key != rawID && $0.value.combo == combo }) {
            Log.app.error("Hot key \(rawID, privacy: .public) conflicts with hot key \(other.key, privacy: .public)")
            return false
        }
        guard installEventHandlerIfNeeded() else { return false }

        // Same combo already active (or parked while suspended): just swap the handler.
        if var existing = registrations[rawID], existing.combo == combo, existing.ref != nil || isSuspended {
            existing.handler = handler
            registrations[rawID] = existing
            return true
        }

        let previous = registrations.removeValue(forKey: rawID)
        if let ref = previous?.ref { UnregisterEventHotKey(ref) }

        switch carbonRegister(combo, rawID: rawID) {
        case .success(let ref):
            if isSuspended {
                // Only validating — the shortcut goes live on resumeAll().
                UnregisterEventHotKey(ref)
                registrations[rawID] = Registration(combo: combo, handler: handler, ref: nil)
            } else {
                registrations[rawID] = Registration(combo: combo, handler: handler, ref: ref)
            }
            return true
        case .failure(let status):
            Log.app.error("RegisterEventHotKey failed for hot key \(rawID, privacy: .public): \(status, privacy: .public)")
            restore(previous, rawID: rawID)
            return false
        }
    }

    func unregister(rawID: UInt32) {
        guard let registration = registrations.removeValue(forKey: rawID) else { return }
        if let ref = registration.ref {
            let status = UnregisterEventHotKey(ref)
            if status != noErr {
                Log.app.error("UnregisterEventHotKey failed for hot key \(rawID, privacy: .public): \(status, privacy: .public)")
            }
        }
    }

    func isRegistered(rawID: UInt32) -> Bool {
        guard let registration = registrations[rawID] else { return false }
        return registration.ref != nil || isSuspended
    }

    /// True when the Carbon hot key is live right now (false while suspended).
    func isActive(rawID: UInt32) -> Bool { registrations[rawID]?.ref != nil }

    /// Runs the handler for a pressed hot key. Returns false when nothing live matches.
    @discardableResult
    func dispatch(rawID: UInt32) -> Bool {
        guard !isSuspended, let registration = registrations[rawID], registration.ref != nil else { return false }
        registration.handler()
        return true
    }

    // MARK: Carbon plumbing

    private static func normalized(_ combo: KeyCombo) -> KeyCombo {
        KeyCombo(keyCode: combo.keyCode, carbonModifiers: combo.carbonModifiers & KeyCombo.carbonModifierBits)
    }

    private enum CarbonResult {
        case success(EventHotKeyRef)
        case failure(OSStatus)
    }

    private func carbonRegister(_ combo: KeyCombo, rawID: UInt32) -> CarbonResult {
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: rawID)
        let status = RegisterEventHotKey(
            combo.keyCode, combo.carbonModifiers, hotKeyID, GetEventDispatcherTarget(),
            OptionBits(kEventHotKeyNoOptions), &ref)
        guard status == noErr else { return .failure(status) }
        guard let ref else { return .failure(OSStatus(eventInternalErr)) }
        return .success(ref)
    }

    private func restore(_ previous: Registration?, rawID: UInt32) {
        guard var previous else { return }
        if isSuspended {
            previous.ref = nil
            registrations[rawID] = previous
            return
        }
        switch carbonRegister(previous.combo, rawID: rawID) {
        case .success(let ref):
            previous.ref = ref
            registrations[rawID] = previous
        case .failure(let status):
            Log.app.error("Restoring hot key \(rawID, privacy: .public) failed: \(status, privacy: .public)")
        }
    }

    private func installEventHandlerIfNeeded() -> Bool {
        if eventHandlerRef != nil { return true }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        var handlerRef: EventHandlerRef?
        let status = InstallEventHandler(GetEventDispatcherTarget(), hotKeyCenterEventHandler, 1, &eventType, nil, &handlerRef)
        guard status == noErr, let handlerRef else {
            Log.app.error("InstallEventHandler for hot keys failed: \(status, privacy: .public)")
            return false
        }
        eventHandlerRef = handlerRef
        return true
    }
}

/// C callback for kEventHotKeyPressed. Carbon delivers hot key events on the main thread; the
/// handler runs synchronously there (or is hopped onto the main actor if that ever changes).
private func hotKeyCenterEventHandler(
    _ callRef: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
        nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
    guard status == noErr, hotKeyID.signature == HotKeyCenter.signature else {
        return OSStatus(eventNotHandledErr)
    }
    let rawID = hotKeyID.id
    if Thread.isMainThread {
        let handled = MainActor.assumeIsolated { HotKeyCenter.shared.dispatch(rawID: rawID) }
        return handled ? noErr : OSStatus(eventNotHandledErr)
    }
    Task { @MainActor in HotKeyCenter.shared.dispatch(rawID: rawID) }
    return noErr
}
