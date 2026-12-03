import AppKit
import Foundation

/// Process-wide constants and launch flags.
///
/// Launch flags (for QA and screenshots):
///   --demo                 isolated vault, keychain item and defaults, re-seeded with sample data on
///                          every launch; the real clipboard is never monitored or read (prompt
///                          previews use the demo history instead)
///   --open=<target>        panel | prompts | library | settings | onboarding
///   --self-test            run module self tests, print a report, exit (0 = all passed)
enum AppEnvironment {
    static let bundleIdentifier = "app.pasteengine.mac"
    static let appName = "Paste Engine"

    static let arguments = CommandLine.arguments
    /// `--snapshot=<dir>`: render every screen to PNGs and exit (implies demo, throwaway vault).
    static let snapshotDirectory: URL? = arguments
        .first { $0.hasPrefix("--snapshot=") }
        .map { URL(fileURLWithPath: String($0.dropFirst("--snapshot=".count)), isDirectory: true) }
    static let isDemo = arguments.contains("--demo") || snapshotDirectory != nil
    static let isSelfTest = arguments.contains("--self-test")
    static let openTarget: String? = arguments
        .first { $0.hasPrefix("--open=") }
        .map { String($0.dropFirst("--open=".count)) }

    /// Snapshot runs get a per-process demo vault, Keychain item and defaults suite (deleted afterwards),
    /// so several can run in parallel without interfering.
    static let demoInstanceSuffix: String = snapshotDirectory != nil
        ? ".snapshot-\(ProcessInfo.processInfo.processIdentifier)" : ""

    /// ~/Library/Application Support/PasteEngine (or PasteEngine-Demo).
    static var supportDirectory: URL {
        if let snapshotDirectory {
            return snapshotDirectory.appendingPathComponent(".demo-data", isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(isDemo ? "PasteEngine-Demo" : "PasteEngine", isDirectory: true)
    }

    /// Held with `flock` by the running instance (see `InstanceLock`), so a second copy of the app
    /// never touches the vault — not even the stale-temp-file cleanup that runs when a store opens.
    /// Lives outside `Vault/`, so erasing the vault never removes it.
    static var instanceLockFile: URL { supportDirectory.appendingPathComponent(".instance.lock", isDirectory: false) }

    /// Root of the encrypted record store.
    static var vaultDirectory: URL { supportDirectory.appendingPathComponent("Vault", isDirectory: true) }

    /// Keychain service that holds the wrapped vault key.
    static var keychainService: String {
        isDemo ? "app.pasteengine.vault.demo" + demoInstanceSuffix : "app.pasteengine.vault"
    }

    static let demoDefaultsSuite = "app.pasteengine.demo" + demoInstanceSuffix

    static let defaults: UserDefaults = {
        if isDemo, let suite = UserDefaults(suiteName: demoDefaultsSuite) { return suite }
        return .standard
    }()

    /// Added to every pasteboard write we make, so the monitor never re-captures our own writes.
    static let markerPasteboardType = NSPasteboard.PasteboardType("app.pasteengine.marker")

    /// nspasteboard.org convention: content that must not be recorded by clipboard managers.
    static let concealedPasteboardType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
}
