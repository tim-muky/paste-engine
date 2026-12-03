import Foundation
import Observation

/// User settings, persisted to UserDefaults on every change. Defaults are chosen so the app
/// works fully autonomously right after install.
@MainActor @Observable
final class Preferences {
    @ObservationIgnored private let defaults: UserDefaults

    // MARK: General
    /// The user's choice. Once the login item has been set up, it mirrors macOS's real login item
    /// status (which the user can also change in System Settings › Login Items).
    var launchAtLogin: Bool { didSet { defaults.set(launchAtLogin, forKey: Key.launchAtLogin) } }
    /// The login item was registered once (first launch from an Applications folder). Afterwards
    /// macOS's status is the source of truth and is never overridden.
    var launchAtLoginInitialized: Bool { didSet { defaults.set(launchAtLoginInitialized, forKey: Key.launchAtLoginInitialized) } }
    var showMenuBarIcon: Bool { didSet { defaults.set(showMenuBarIcon, forKey: Key.showMenuBarIcon) } }
    var playSounds: Bool { didSet { defaults.set(playSounds, forKey: Key.playSounds) } }
    var hasCompletedOnboarding: Bool { didSet { defaults.set(hasCompletedOnboarding, forKey: Key.onboarding) } }

    // MARK: Shortcuts & pasting
    var clipboardHotKey: KeyCombo { didSet { store(clipboardHotKey, Key.clipboardHotKey) } }
    var promptsHotKey: KeyCombo { didSet { store(promptsHotKey, Key.promptsHotKey) } }
    /// Paste straight into the frontmost app after picking an item (needs Accessibility).
    var autoPaste: Bool { didSet { defaults.set(autoPaste, forKey: Key.autoPaste) } }
    var pastePlainTextByDefault: Bool { didSet { defaults.set(pastePlainTextByDefault, forKey: Key.plainText) } }
    /// Clear search and return to the Clipboard tab every time the panel opens.
    var panelResetsOnOpen: Bool { didSet { defaults.set(panelResetsOnOpen, forKey: Key.panelReset) } }

    // MARK: Clipboard capture
    var historyLimit: Int { didSet { defaults.set(historyLimit, forKey: Key.historyLimit) } }
    var retention: RetentionPeriod { didSet { defaults.set(retention.rawValue, forKey: Key.retention) } }
    var captureImages: Bool { didSet { defaults.set(captureImages, forKey: Key.captureImages) } }
    var captureFiles: Bool { didSet { defaults.set(captureFiles, forKey: Key.captureFiles) } }
    var captureRichText: Bool { didSet { defaults.set(captureRichText, forKey: Key.captureRichText) } }
    var recognizeTextInImages: Bool { didSet { defaults.set(recognizeTextInImages, forKey: Key.ocr) } }

    // MARK: Privacy & security
    /// Never record copies marked concealed/transient by password managers (nspasteboard.org).
    var ignoreConcealed: Bool { didSet { defaults.set(ignoreConcealed, forKey: Key.ignoreConcealed) } }
    var excludedBundleIDs: [String] { didSet { defaults.set(excludedBundleIDs, forKey: Key.excluded) } }
    var sensitivePolicy: SensitivePolicy { didSet { defaults.set(sensitivePolicy.rawValue, forKey: Key.sensitivePolicy) } }
    var sensitiveExpiryMinutes: Int { didSet { defaults.set(sensitiveExpiryMinutes, forKey: Key.sensitiveExpiry) } }
    /// Seconds after pasting a sensitive item before the system clipboard is wiped (0 = never).
    var clearSensitivePasteboardAfter: Int { didSet { defaults.set(clearSensitivePasteboardAfter, forKey: Key.clearSensitive) } }
    /// Mirrors the vault configuration (Touch ID / password needed to decrypt).
    var requireUnlock: Bool { didSet { defaults.set(requireUnlock, forKey: Key.requireUnlock) } }
    /// Lock after this many idle minutes (0 = never). Only meaningful with `requireUnlock`.
    var autoLockMinutes: Int { didSet { defaults.set(autoLockMinutes, forKey: Key.autoLock) } }
    var lockOnSleep: Bool { didSet { defaults.set(lockOnSleep, forKey: Key.lockOnSleep) } }

    // MARK: Prompts
    /// Detect AI prompts among copied text and offer them as suggestions.
    var suggestPrompts: Bool { didSet { defaults.set(suggestPrompts, forKey: Key.suggestPrompts) } }
    var defaultAITarget: AITarget { didSet { defaults.set(defaultAITarget.rawValue, forKey: Key.aiTarget) } }
    var didSeedPrompts: Bool { didSet { defaults.set(didSeedPrompts, forKey: Key.didSeed) } }

    static let defaultExcludedBundleIDs = [
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.apple.Passwords.MenuBarExtra",
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "org.keepassxc.keepassxc",
        "com.lastpass.LastPass",
        "com.dashlane.dashlanephonefinal",
        "com.dashlane.Dashlane",
        "in.sinew.Enpass-Desktop",
        "com.nordsec.nordpass",
        "me.proton.pass.electron",
    ]

    init(defaults: UserDefaults = AppEnvironment.defaults) {
        self.defaults = defaults
        func bool(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
        func int(_ key: String, _ fallback: Int) -> Int { defaults.object(forKey: key) as? Int ?? fallback }
        func combo(_ key: String, _ fallback: KeyCombo) -> KeyCombo {
            guard let data = defaults.data(forKey: key),
                  let value = try? JSONDecoder().decode(KeyCombo.self, from: data) else { return fallback }
            return value
        }
        func raw<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            defaults.string(forKey: key).flatMap(T.init(rawValue:)) ?? fallback
        }

        launchAtLogin = bool(Key.launchAtLogin, true)
        launchAtLoginInitialized = bool(Key.launchAtLoginInitialized, false)
        showMenuBarIcon = bool(Key.showMenuBarIcon, true)
        playSounds = bool(Key.playSounds, false)
        hasCompletedOnboarding = bool(Key.onboarding, false)
        clipboardHotKey = combo(Key.clipboardHotKey, .defaultClipboard)
        promptsHotKey = combo(Key.promptsHotKey, .defaultPrompts)
        autoPaste = bool(Key.autoPaste, true)
        pastePlainTextByDefault = bool(Key.plainText, false)
        panelResetsOnOpen = bool(Key.panelReset, true)
        historyLimit = int(Key.historyLimit, 500)
        retention = raw(Key.retention, RetentionPeriod.month)
        captureImages = bool(Key.captureImages, true)
        captureFiles = bool(Key.captureFiles, true)
        captureRichText = bool(Key.captureRichText, true)
        recognizeTextInImages = bool(Key.ocr, true)
        ignoreConcealed = bool(Key.ignoreConcealed, true)
        excludedBundleIDs = defaults.stringArray(forKey: Key.excluded) ?? Self.defaultExcludedBundleIDs
        sensitivePolicy = raw(Key.sensitivePolicy, SensitivePolicy.expire)
        sensitiveExpiryMinutes = int(Key.sensitiveExpiry, 10)
        clearSensitivePasteboardAfter = int(Key.clearSensitive, 60)
        requireUnlock = bool(Key.requireUnlock, false)
        autoLockMinutes = int(Key.autoLock, 15)
        lockOnSleep = bool(Key.lockOnSleep, true)
        suggestPrompts = bool(Key.suggestPrompts, true)
        defaultAITarget = raw(Key.aiTarget, AITarget.claude)
        didSeedPrompts = bool(Key.didSeed, false)
    }

    /// Exact ID or any ID nested under it ("com.apple.Passwords" covers "com.apple.Passwords.MenuBarExtra"),
    /// case-insensitive — the same rule as `ClipboardMonitor.isExcluded(_:by:)`.
    func isExcluded(bundleID: String?) -> Bool {
        guard let id = bundleID?.lowercased(), !id.isEmpty else { return false }
        return excludedBundleIDs.contains { entry in
            let excluded = entry.lowercased()
            return !excluded.isEmpty && (id == excluded || id.hasPrefix(excluded + "."))
        }
    }

    private func store(_ combo: KeyCombo, _ key: String) {
        defaults.set(try? JSONEncoder().encode(combo), forKey: key)
    }

    private enum Key {
        static let launchAtLogin = "pe.launchAtLogin"
        static let launchAtLoginInitialized = "pe.launchAtLoginInitialized"
        static let showMenuBarIcon = "pe.showMenuBarIcon"
        static let playSounds = "pe.playSounds"
        static let onboarding = "pe.hasCompletedOnboarding"
        static let clipboardHotKey = "pe.hotkey.clipboard"
        static let promptsHotKey = "pe.hotkey.prompts"
        static let autoPaste = "pe.autoPaste"
        static let plainText = "pe.pastePlainTextByDefault"
        static let panelReset = "pe.panelResetsOnOpen"
        static let historyLimit = "pe.historyLimit"
        static let retention = "pe.retention"
        static let captureImages = "pe.captureImages"
        static let captureFiles = "pe.captureFiles"
        static let captureRichText = "pe.captureRichText"
        static let ocr = "pe.recognizeTextInImages"
        static let ignoreConcealed = "pe.ignoreConcealed"
        static let excluded = "pe.excludedBundleIDs"
        static let sensitivePolicy = "pe.sensitivePolicy"
        static let sensitiveExpiry = "pe.sensitiveExpiryMinutes"
        static let clearSensitive = "pe.clearSensitivePasteboardAfter"
        static let requireUnlock = "pe.requireUnlock"
        static let autoLock = "pe.autoLockMinutes"
        static let lockOnSleep = "pe.lockOnSleep"
        static let suggestPrompts = "pe.suggestPrompts"
        static let aiTarget = "pe.defaultAITarget"
        static let didSeed = "pe.didSeedPrompts"
    }
}
