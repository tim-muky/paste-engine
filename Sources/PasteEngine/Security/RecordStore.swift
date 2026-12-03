import Darwin
import Foundation
import os

/// Encrypted on-disk record store (SPEC §3.8).
///
/// Layout: `<root>/{clips,prompts,blobs,collections}/<UUID>.pev`, directories `0700`, files `0600`,
/// written atomically (temp file + fsync + rename), root excluded from Time Machine, creation and
/// modification dates normalized to 2001-01-01 so the folder doesn't leak a usage timeline.
///
/// Values are JSON-encoded with the default `JSONEncoder` / `JSONDecoder` strategies (dates as
/// `Double` seconds since 2001) and sealed by `KeyVault` (HPKE, AAD = header + UUID).
///
/// **Reading is defensive.** Only canonical `<UUID>.pev` names count as records; files are opened
/// with `O_NOFOLLOW`, must be regular files and at most `RecordFormat.maximumRecordFileBytes`, so a
/// planted symlink, FIFO or multi-GB file is skipped (counted as unreadable) instead of hanging or
/// exhausting memory. Kind folders that are symlinks are refused.
///
/// **Key rotation and crash safety.** `rotateKeys()` (1) stores the next key bundle under a second
/// Keychain account while keeping the current one, (2) re-seals every record into
/// `<UUID>.pev.rekey` temp files, (3) renames them over the originals and flushes the folders to
/// permanent storage (`F_FULLFSYNC`), (4) commits the new bundle as the vault key and deletes the
/// rotation item. Until step 4 both keys are in the Keychain and `KeyVault.open` tries both, so a
/// crash — or a power loss — at ANY point leaves every record readable. A failure while staging
/// (2) discards the temp files and the pending key; a failure after the first swap (3) keeps the
/// pending key, and the rotation is resumed automatically by the next `loadAll` / `rotateKeys`
/// while unlocked. Leftover temp files are deleted on init.
///
/// **Several instances.** Writes, deletes, rotation and erase take a process-wide lock per vault
/// root, so two `RecordStore` instances on the same folder can't interleave a save or delete with
/// a rotation (which would otherwise lose a record sealed to the old key, or resurrect a deleted
/// one).
actor RecordStore {
    nonisolated let vault: KeyVault
    nonisolated let rootDirectory: URL
    private nonisolated let rootLock: NSRecursiveLock

    /// Reference date every file timestamp is normalized to (2001-01-01 00:00:00 UTC).
    static let normalizedDate = Date(timeIntervalSinceReferenceDate: 0)

    init(vault: KeyVault, rootDirectory: URL) {
        self.vault = vault
        self.rootDirectory = rootDirectory
        rootLock = RecordStoreFiles.lock(forRoot: rootDirectory)
        rootLock.lock()
        defer { rootLock.unlock() }
        RecordStoreFiles.prepareLayout(root: rootDirectory)
        for kind in RecordKind.allCases {
            RecordStoreFiles.removeTemporaryFiles(in: rootDirectory.appendingPathComponent(kind.folderName, isDirectory: true))
        }
    }

    private func withRootLock<R>(_ body: () throws -> R) rethrows -> R {
        rootLock.lock()
        defer { rootLock.unlock() }
        return try body()
    }

    // MARK: Paths

    nonisolated func folderURL(for kind: RecordKind) -> URL {
        rootDirectory.appendingPathComponent(kind.folderName, isDirectory: true)
    }

    nonisolated func fileURL(kind: RecordKind, id: UUID) -> URL {
        folderURL(for: kind).appendingPathComponent("\(id.uuidString).\(RecordFormat.fileExtension)", isDirectory: false)
    }

    // MARK: Save

    func save<T: Encodable & Sendable>(_ value: T, kind: RecordKind, id: UUID) throws {
        var plaintext = try JSONEncoder().encode(value)
        defer { plaintext.resetBytes(in: 0..<plaintext.count) }
        try writeRecord(plaintext, kind: kind, id: id)
    }

    func saveBlob(_ data: Data, id: UUID) throws {
        try writeRecord(data, kind: .blob, id: id)
    }

    private func writeRecord(_ plaintext: Data, kind: RecordKind, id: UUID) throws {
        try withRootLock {
            // Sealed under the lock: a rotation can't commit between sealing and writing.
            let sealed = try vault.seal(plaintext, kind: kind, id: id)
            let folder = folderURL(for: kind)
            try RecordStoreFiles.ensureDirectory(folder)
            let url = fileURL(kind: kind, id: id)
            try RecordStoreFiles.atomicWrite(sealed, to: url)
            RecordStoreFiles.normalizeDates(url)
            RecordStoreFiles.normalizeDates(folder)
        }
    }

    // MARK: Load

    func load<T: Decodable & Sendable>(_ type: T.Type, kind: RecordKind, id: UUID) throws -> T {
        var plaintext = try openRecord(kind: kind, id: id)
        defer { plaintext.resetBytes(in: 0..<plaintext.count) }
        do {
            return try JSONDecoder().decode(T.self, from: plaintext)
        } catch {
            throw VaultError.corruptRecord
        }
    }

    func loadBlob(id: UUID) throws -> Data {
        try openRecord(kind: .blob, id: id)
    }

    /// Loads every record of `kind`. Undecryptable / corrupt / undecodable files are skipped and
    /// counted; only vault-level problems (`.locked`, `.notPrepared`) throw.
    func loadAll<T: Decodable & Sendable>(_ type: T.Type, kind: RecordKind) throws -> (items: [T], failures: Int) {
        guard vault.isPrepared else { throw VaultError.notPrepared }
        guard vault.isUnlocked else { throw VaultError.locked }
        resumeInterruptedRotationQuietly()

        var items: [T] = []
        var failures = 0
        let ids = recordIDs(kind: kind)
        items.reserveCapacity(ids.count)
        for id in ids {
            do {
                items.append(try load(T.self, kind: kind, id: id))
            } catch VaultError.locked {
                throw VaultError.locked
            } catch VaultError.notPrepared {
                throw VaultError.notPrepared
            } catch {
                failures += 1
            }
        }
        if failures > 0 {
            Log.vault.error("Skipped \(failures, privacy: .public) unreadable \(kind.folderName, privacy: .public) record(s)")
        }
        return (items, failures)
    }

    private func openRecord(kind: RecordKind, id: UUID) throws -> Data {
        let sealed = try RecordStoreFiles.readRecordFile(fileURL(kind: kind, id: id))
        return try vault.open(sealed, kind: kind, id: id)
    }

    // MARK: Delete

    /// Removes one record. A missing file is fine.
    func delete(kind: RecordKind, id: UUID) {
        withRootLock {
            RecordStoreFiles.removeFile(fileURL(kind: kind, id: id))
            RecordStoreFiles.normalizeDates(folderURL(for: kind))
        }
    }

    func deleteAll(kind: RecordKind) {
        withRootLock {
            let folder = folderURL(for: kind)
            for name in RecordStoreFiles.fileNames(in: folder) {
                RecordStoreFiles.removeFile(folder.appendingPathComponent(name, isDirectory: false))
            }
            RecordStoreFiles.normalizeDates(folder)
        }
    }

    // MARK: Inventory

    /// IDs of all records of `kind` on disk (sorted for determinism). Only canonical
    /// `<UPPERCASE-UUID>.pev` names count, so every ID maps back to exactly one file.
    func recordIDs(kind: RecordKind) -> [UUID] {
        let suffix = "." + RecordFormat.fileExtension
        return RecordStoreFiles.fileNames(in: folderURL(for: kind))
            .compactMap { name -> UUID? in
                guard name.hasSuffix(suffix),
                      let id = UUID(uuidString: String(name.dropLast(suffix.count))),
                      name == id.uuidString + suffix
                else { return nil }
                return id
            }
            .sorted { $0.uuidString < $1.uuidString }
    }

    /// Total size of all files in the vault folders, in bytes.
    func storageBytes() -> Int64 {
        var total: Int64 = 0
        for kind in RecordKind.allCases {
            let folder = folderURL(for: kind)
            for name in RecordStoreFiles.fileNames(in: folder) {
                var info = stat()
                if lstat(folder.appendingPathComponent(name).path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG {
                    total += Int64(info.st_size)
                }
            }
        }
        return total
    }

    // MARK: Key rotation

    /// Generates a new vault key pair and re-seals every record to it. Must be unlocked.
    /// Records that were already unreadable are left untouched (they stay unreadable).
    func rotateKeys() throws {
        guard vault.isPrepared else { throw VaultError.notPrepared }
        guard vault.isUnlocked else { throw VaultError.locked }
        try withRootLock {
            if vault.hasPendingRotation {
                // An earlier rotation was interrupted: finishing it IS a key rotation.
                try performRotationPass(discardPendingKeyOnStagingFailure: false)
                return
            }
            try vault.beginKeyRotation()
            try performRotationPass(discardPendingKeyOnStagingFailure: true)
        }
    }

    /// Completes a rotation that was interrupted (crash / disk error). Returns `true` if one was
    /// pending and is now committed. Called automatically by `loadAll` while unlocked.
    @discardableResult
    func resumeInterruptedRotation() throws -> Bool {
        try withRootLock {
            guard vault.hasPendingRotation else { return false }
            guard vault.isUnlocked else { throw VaultError.locked }
            try performRotationPass(discardPendingKeyOnStagingFailure: false)
            return true
        }
    }

    private func resumeInterruptedRotationQuietly() {
        withRootLock {
            guard vault.canResumeRotation else { return }
            do {
                try performRotationPass(discardPendingKeyOnStagingFailure: false)
                Log.vault.info("Completed an interrupted key rotation")
            } catch {
                Log.vault.error("Interrupted key rotation could not be completed yet (\((error as NSError).code, privacy: .public))")
            }
        }
    }

    /// Caller holds the root lock.
    private func performRotationPass(discardPendingKeyOnStagingFailure: Bool) throws {
        for kind in RecordKind.allCases { RecordStoreFiles.removeTemporaryFiles(in: folderURL(for: kind)) }

        // Phase 1 — stage: re-seal into temp files. Originals are untouched.
        var staged: [(temp: URL, final: URL)] = []
        var stagedKinds = Set<RecordKind>()
        var unreadable = 0
        var alreadyRotated = 0
        do {
            for kind in RecordKind.allCases {
                for id in recordIDs(kind: kind) {
                    let url = fileURL(kind: kind, id: id)
                    guard let sealed = try? RecordStoreFiles.readRecordFile(url) else { unreadable += 1; continue }
                    let resealed: Data?
                    do {
                        resealed = try vault.resealForRotation(sealed, kind: kind, id: id)
                    } catch VaultError.corruptRecord, VaultError.wrongKind, VaultError.unsupportedVersion {
                        unreadable += 1
                        continue
                    }
                    guard let resealed else { alreadyRotated += 1; continue }
                    let temp = url.appendingPathExtension(RecordStoreFiles.rekeyExtension)
                    try RecordStoreFiles.atomicWrite(resealed, to: temp)
                    staged.append((temp, url))
                    stagedKinds.insert(kind)
                }
            }
        } catch {
            for item in staged { RecordStoreFiles.removeFile(item.temp) }
            if discardPendingKeyOnStagingFailure { vault.abandonKeyRotation() }
            Log.vault.error("Key rotation staging failed (\((error as NSError).code, privacy: .public)); vault unchanged")
            throw error
        }

        // Phase 2 — swap: atomic renames. From the first rename on, records may be sealed to either
        // key; both stay in the Keychain until the commit below.
        for item in staged {
            guard rename(item.temp.path, item.final.path) == 0 else {
                let code = errno
                Log.vault.error("Key rotation swap failed (errno \(code, privacy: .public)); will resume later")
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            RecordStoreFiles.normalizeDates(item.final)
        }
        for kind in RecordKind.allCases { RecordStoreFiles.normalizeDates(folderURL(for: kind)) }

        // The renames must be on permanent storage BEFORE the old key disappears from the
        // Keychain; otherwise a power loss right after the commit could bring back files that are
        // still sealed to a key that no longer exists.
        for kind in stagedKinds.sorted(by: { $0.rawValue < $1.rawValue }) {
            do {
                try RecordStoreFiles.flushToPermanentStorage(folderURL(for: kind))
            } catch {
                Log.vault.error("Key rotation flush failed (\((error as NSError).code, privacy: .public)); will resume later")
                throw error
            }
        }

        // Phase 3 — commit the new key; the old one is gone afterwards.
        try vault.commitKeyRotation()
        Log.vault.info("Rotated keys: \(staged.count, privacy: .public) re-sealed, \(alreadyRotated, privacy: .public) already current, \(unreadable, privacy: .public) unreadable")
    }

    // MARK: Crypto-shred

    /// Deletes the vault key (making every record permanently unreadable), then removes all record
    /// files. Files are removed even if the Keychain deletion reports an error; that error is
    /// rethrown afterwards. The empty folder layout is recreated so the store stays usable after
    /// the next `vault.prepare()`.
    func destroyVault() throws {
        try withRootLock {
            var keyError: Error?
            do { try vault.destroy() } catch { keyError = error }
            for kind in RecordKind.allCases {
                let folder = folderURL(for: kind)
                try? FileManager.default.removeItem(at: folder)
            }
            RecordStoreFiles.prepareLayout(root: rootDirectory)
            Log.vault.info("Vault erased")
            if let keyError { throw keyError }
        }
    }
}

// MARK: - File helpers

/// POSIX-level helpers for the record store (kept private to this module by naming).
enum RecordStoreFiles {
    static let rekeyExtension = "rekey"
    static let tempExtension = "tmp"

    // MARK: Per-root lock

    private static let rootLocks = OSAllocatedUnfairLock<[String: NSRecursiveLock]>(uncheckedState: [:])

    /// One lock per vault root (by standardized path) shared by every `RecordStore` in the process.
    static func lock(forRoot root: URL) -> NSRecursiveLock {
        let key = root.standardizedFileURL.path
        return rootLocks.withLockUnchecked { locks in
            if let existing = locks[key] { return existing }
            let created = NSRecursiveLock()
            locks[key] = created
            return created
        }
    }

    // MARK: Layout

    /// Creates root + kind folders with 0700, excludes the root from backups, normalizes dates.
    static func prepareLayout(root: URL) {
        do {
            try ensureDirectory(root, allowSymlink: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var rootURL = root
            try rootURL.setResourceValues(values)
        } catch {
            Log.vault.error("Vault folder setup failed (\((error as NSError).code, privacy: .public))")
        }
        for kind in RecordKind.allCases {
            let folder = root.appendingPathComponent(kind.folderName, isDirectory: true)
            do { try ensureDirectory(folder) } catch {
                Log.vault.error("Vault folder setup failed (\((error as NSError).code, privacy: .public))")
            }
            normalizeDates(folder)
        }
        normalizeDates(root)
    }

    /// Creates the directory (and intermediates) with mode 0700, or tightens an existing one.
    /// A symlink in place of the directory is refused (unless `allowSymlink`, used for the root a
    /// user may have relocated), so records can't be redirected out of the protected folder.
    static func ensureDirectory(_ url: URL, allowSymlink: Bool = false) throws {
        var info = stat()
        if lstat(url.path, &info) == 0 {
            let type = info.st_mode & S_IFMT
            if type == S_IFLNK {
                guard allowSymlink, stat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
                    throw CocoaError(.fileWriteFileExists)
                }
            } else if type != S_IFDIR {
                throw CocoaError(.fileWriteFileExists)
            }
            _ = chmod(url.path, 0o700)
            return
        }
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        _ = chmod(url.path, 0o700)
    }

    // MARK: Read

    /// Reads a record file defensively: no symlinks (`O_NOFOLLOW`), regular files only, at most
    /// `maximumBytes`. Never blocks on FIFOs / devices and never reads more than the cap.
    /// - Throws: `CocoaError(.fileReadNoSuchFile)` for a missing file, `VaultError.corruptRecord`
    ///   for a non-regular or oversized file, `POSIXError` otherwise (e.g. `ELOOP` for a symlink).
    static func readRecordFile(_ url: URL, maximumBytes: Int = RecordFormat.maximumRecordFileBytes) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            let code = errno
            if code == ENOENT {
                throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: url.path, NSUnderlyingErrorKey: posixError(code)])
            }
            throw posixError(code)
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw posixError(errno) }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0, info.st_size <= Int64(maximumBytes) else {
            throw VaultError.corruptRecord
        }
        let size = Int(info.st_size)
        var data = Data(count: size)
        var total = 0
        var readError: Int32 = 0
        data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            guard let base = buffer.baseAddress else { return }
            while total < size {
                let count = read(fd, base.advanced(by: total), size - total)
                if count < 0 {
                    if errno == EINTR { continue }
                    readError = errno
                    return
                }
                if count == 0 { return }
                total += count
            }
        }
        if readError != 0 { throw posixError(readError) }
        guard total == size else { throw VaultError.corruptRecord } // shrank while reading
        return data
    }

    // MARK: Write

    /// Writes `data` to a uniquely named temp file created with mode 0600 (never wider), fsyncs it
    /// and atomically renames it over `url`.
    static func atomicWrite(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        let temp = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).\(tempExtension)")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw posixError(errno) }
        // Exactly 0600 regardless of umask, set on the descriptor (no path-based chmod that could
        // follow a symlink swapped in after the rename).
        var writeError: Int32 = fchmod(fd, S_IRUSR | S_IWUSR) == 0 ? 0 : errno
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard writeError == 0, var pointer = buffer.baseAddress else { return }
            var remaining = buffer.count
            while remaining > 0 {
                let written = write(fd, pointer, remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    writeError = errno
                    return
                }
                remaining -= written
                pointer = pointer.advanced(by: written)
            }
        }
        if writeError == 0, fsync(fd) != 0 { writeError = errno }
        if close(fd) != 0, writeError == 0 { writeError = errno }
        if writeError != 0 {
            unlink(temp.path)
            throw posixError(writeError)
        }
        guard rename(temp.path, url.path) == 0 else {
            let code = errno
            unlink(temp.path)
            throw posixError(code)
        }
    }

    /// Forces the folder's metadata (completed renames) and all buffered data to permanent storage
    /// (`F_FULLFSYNC`; `fsync` where the file system doesn't support it).
    static func flushToPermanentStorage(_ folder: URL) throws {
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw posixError(errno) }
        defer { close(fd) }
        if fcntl(fd, F_FULLFSYNC) != 0 {
            guard fsync(fd) == 0 else { throw posixError(errno) }
        }
    }

    /// Sets creation + modification date to 2001-01-01 (best effort).
    static func normalizeDates(_ url: URL) {
        try? FileManager.default.setAttributes(
            [.creationDate: RecordStore.normalizedDate, .modificationDate: RecordStore.normalizedDate],
            ofItemAtPath: url.path
        )
    }

    static func removeFile(_ url: URL) {
        guard unlink(url.path) != 0 else { return }
        let code = errno
        if code != ENOENT {
            Log.vault.error("Could not delete a vault file (errno \(code, privacy: .public))")
        }
    }

    /// Removes leftovers of interrupted writes / rotations (`.tmp`, `.rekey`).
    static func removeTemporaryFiles(in folder: URL) {
        for name in fileNames(in: folder)
        where name.hasSuffix("." + tempExtension) || name.hasSuffix("." + rekeyExtension) {
            removeFile(folder.appendingPathComponent(name, isDirectory: false))
        }
    }

    static func fileNames(in folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    static func posixError(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}
