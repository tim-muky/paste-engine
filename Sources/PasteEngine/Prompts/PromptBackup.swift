import CryptoKit
import Foundation
import Observation

/// Opt-in, encrypted automatic backups of the prompt library (docs/SECURITY.md › "Encrypted prompt
/// backups"). The crypto and the file handling live in Security/BackupSeal.swift; this type only
/// keeps the settings and decides *when* to back up.
///
/// The app stores the recovery **public** key only, so it can write backups (no prompt, ever) but
/// can never read them. Clipboard history is never backed up.
@MainActor @Observable
final class PromptBackup {
    /// A new backup at most this often (and only when the library changed).
    static let interval: TimeInterval = 7 * 24 * 60 * 60
    /// How often an unchanged library is re-checked once a backup is due.
    static let recheckInterval: TimeInterval = 60 * 60

    private(set) var isEnabled: Bool
    /// "3F9A·1C2B·77E0·9D41" of the recovery key backups are sealed to (safe to show).
    private(set) var recoveryKeyFingerprint: String?
    private(set) var lastBackupAt: Date?
    private(set) var lastError: String?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var publicKey: Data?
    @ObservationIgnored private var lastDigest: String?
    @ObservationIgnored private var lastCheckAt: Date?
    @ObservationIgnored private var isWriting = false

    /// `<Application Support>/PasteEngine/Backups` — next to the excluded Vault folder, included in
    /// Time Machine / Migration Assistant; `PasteEngine-Demo/Backups` in demo mode.
    static var folder: URL { AppEnvironment.supportDirectory.appendingPathComponent("Backups", isDirectory: true) }

    private enum Key {
        static let enabled = "promptBackupEnabled"
        static let publicKey = "promptBackupPublicKey"
        static let lastBackupAt = "lastPromptBackupAt"
        static let lastDigest = "lastPromptBackupDigest"
    }

    init(defaults: UserDefaults = AppEnvironment.defaults) {
        self.defaults = defaults
        let storedKey = defaults.data(forKey: Key.publicKey).flatMap { $0.count == 32 ? $0 : nil }
        publicKey = storedKey
        isEnabled = defaults.bool(forKey: Key.enabled) && storedKey != nil
        recoveryKeyFingerprint = storedKey.map { VaultKeyWrap.fingerprint(ofPublicKey: $0) }
        lastBackupAt = defaults.object(forKey: Key.lastBackupAt) as? Date
        lastDigest = defaults.string(forKey: Key.lastDigest)
    }

    // MARK: Settings

    /// Turns backups on with a NEW recovery key and returns it. Show `displayString` exactly once
    /// (Copy / Print / "I saved it"), then drop every reference to the key.
    func enable() -> BackupRecoveryKey {
        let key = BackupRecoveryKey.generate()
        publicKey = key.publicKey
        recoveryKeyFingerprint = key.fingerprint
        isEnabled = true
        lastDigest = nil
        lastCheckAt = nil
        defaults.set(key.publicKey, forKey: Key.publicKey)
        defaults.set(true, forKey: Key.enabled)
        defaults.removeObject(forKey: Key.lastDigest)
        return key
    }

    /// Stops writing new backups. Existing backup files are kept.
    func disable() {
        isEnabled = false
        defaults.set(false, forKey: Key.enabled)
    }

    // MARK: Writing

    /// Writes a backup when one is due: enabled, at least `interval` since the last one (or
    /// `force`, e.g. right after an import), and the library changed since the last backup.
    /// Cheap to call from every maintenance tick.
    func backUpIfDue(prompts: [Prompt], collections: [PromptCollection], force: Bool = false) async {
        guard isEnabled, let publicKey, !isWriting, !(prompts.isEmpty && collections.isEmpty) else { return }
        let now = Date()
        if !force {
            if let last = lastBackupAt, now.timeIntervalSince(last) < Self.interval { return }
            if let check = lastCheckAt, now.timeIntervalSince(check) < Self.recheckInterval { return }
        }
        lastCheckAt = now
        let digest = Self.digest(prompts: prompts, collections: collections)
        guard digest != lastDigest else { return }
        isWriting = true
        defer { isWriting = false }
        do {
            let export = try PromptExchange.export(prompts: prompts, collections: collections)
            let folder = Self.folder
            try await Task.detached(priority: .utility) {
                _ = try BackupArchive.write(export, sealedTo: publicKey, in: folder)
            }.value
            lastBackupAt = now
            lastDigest = digest
            lastError = nil
            defaults.set(now, forKey: Key.lastBackupAt)
            defaults.set(digest, forKey: Key.lastDigest)
            Log.prompts.info("Encrypted prompt backup written (\(prompts.count, privacy: .public) prompts)")
        } catch {
            lastError = error.localizedDescription
            Log.prompts.error("Prompt backup failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// SHA-256 over a canonical encoding (sorted by ID, sorted keys); unlike the export it has no
    /// timestamp, so an unchanged library isn't backed up again.
    static func digest(prompts: [Prompt], collections: [PromptCollection]) -> String {
        struct Canonical: Encodable { var prompts: [Prompt]; var collections: [PromptCollection] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let canonical = Canonical(
            prompts: prompts.sorted { $0.id.uuidString < $1.id.uuidString },
            collections: collections.sorted { $0.id.uuidString < $1.id.uuidString }
        )
        guard let data = try? encoder.encode(canonical) else { return UUID().uuidString }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Restoring

    /// Header of a backup file (date + recovery key fingerprint), readable without the key.
    static func info(at url: URL) throws -> BackupSeal.Info {
        try BackupArchive.info(at: url)
    }

    /// Decrypts a backup with the recovery key the user typed and returns the export it contains,
    /// ready for `PromptStore.importData(_:)` (which merges instead of duplicating).
    /// - Throws: `BackupError` (invalid / wrong key, damaged, not a backup) or `PromptExchange.ExchangeError`.
    static func decryptedExport(from url: URL, recoveryKey: String) throws -> Data {
        let key = try BackupRecoveryKey(displayString: recoveryKey)
        return try BackupArchive.open(url, recoveryKey: key).plaintext
    }
}
