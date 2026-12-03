import CryptoKit
import Darwin
import Foundation

// MARK: - Recovery key

/// The only secret that can open encrypted prompt backups.
///
/// 32 random bytes, shown to the user **once** as 55 Crockford Base32 characters in eleven groups
/// of five (`7K3QF-0M9ZD-…`). The last 16 bits are a checksum, so a typo is reported as a typo,
/// not as "wrong key". Parsing is forgiving: case, spaces / dashes and the look-alikes `O`→`0`,
/// `I`/`L`→`1` don't matter.
///
/// The app never stores the recovery key. It keeps only `publicKey` (and `fingerprint`), so it —
/// and anyone who gets hold of this Mac — can *write* backups but never *read* them. The secret
/// lives in a CryptoKit `SymmetricKey`, which zeroises its storage when freed; the UI should drop
/// every reference (and the display string) as soon as the user confirmed they saved it.
struct BackupRecoveryKey: Sendable {
    static let byteCount = 32
    static let checksumByteCount = 2
    static let groupLength = 5
    /// Crockford Base32 (no I, L, O, U).
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    /// Symbols in the display string: (32 + 2) bytes × 8 bits / 5 bits, rounded up.
    static let symbolCount = ((byteCount + checksumByteCount) * 8 + 4) / 5

    /// HKDF parameters of the backup key pair (SPEC: `HKDF<SHA256>(recoveryKey, salt, info, 32)`).
    static let derivationSalt = Data("paste-engine.backup".utf8)
    static let derivationInfo = Data("v1".utf8)

    private let secret: SymmetricKey

    /// A fresh random recovery key (system CSPRNG).
    static func generate() -> BackupRecoveryKey {
        BackupRecoveryKey(secret: SymmetricKey(size: .bits256))
    }

    private init(secret: SymmetricKey) {
        self.secret = secret
    }

    /// Parses what the user typed or pasted.
    /// - Throws: `BackupError.invalidRecoveryKey` for anything that isn't a well-formed key with a
    ///   matching checksum.
    init(displayString: String) throws {
        var values: [UInt8] = []
        for character in displayString.uppercased() {
            if character == "-" || character.isWhitespace { continue }
            let normalized: Character
            switch character {
            case "O": normalized = "0"
            case "I", "L": normalized = "1"
            default: normalized = character
            }
            guard let value = Self.alphabet.firstIndex(of: normalized) else { throw BackupError.invalidRecoveryKey }
            values.append(UInt8(value))
        }
        guard values.count == Self.symbolCount else { throw BackupError.invalidRecoveryKey }
        var bytes: [UInt8] = []
        var accumulator = 0
        var bits = 0
        for value in values {
            accumulator = (accumulator << 5) | Int(value)
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8((accumulator >> bits) & 0xFF))
                accumulator &= (1 << bits) - 1
            }
        }
        // The leftover pad bits must be zero (canonical encoding).
        defer { for index in bytes.indices { bytes[index] = 0 } }
        guard accumulator == 0, bytes.count == Self.byteCount + Self.checksumByteCount else {
            throw BackupError.invalidRecoveryKey
        }
        let parsed = bytes.withUnsafeBytes { raw -> SymmetricKey? in
            let secretBytes = UnsafeRawBufferPointer(rebasing: raw.prefix(Self.byteCount))
            guard Array(Self.checksum(secretBytes)) == Array(raw.suffix(Self.checksumByteCount)) else { return nil }
            return SymmetricKey(data: secretBytes)
        }
        guard let parsed else { throw BackupError.invalidRecoveryKey }
        secret = parsed
    }

    /// "7K3QF-0M9ZD-…" (55 symbols in groups of five). Show once; don't keep it around.
    var displayString: String {
        var bytes: [UInt8] = secret.withUnsafeBytes { raw in Array(raw) + Array(Self.checksum(raw)) }
        defer { for index in bytes.indices { bytes[index] = 0 } }
        var symbols: [Character] = []
        symbols.reserveCapacity(Self.symbolCount)
        var accumulator = 0
        var bits = 0
        for byte in bytes {
            accumulator = (accumulator << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                symbols.append(Self.alphabet[(accumulator >> bits) & 0x1F])
            }
            accumulator &= (1 << bits) - 1
        }
        if bits > 0 { symbols.append(Self.alphabet[(accumulator << (5 - bits)) & 0x1F]) }
        return stride(from: 0, to: symbols.count, by: Self.groupLength)
            .map { String(symbols[$0..<min($0 + Self.groupLength, symbols.count)]) }
            .joined(separator: "-")
    }

    /// X25519 public key backups are sealed to (raw, 32 bytes). Safe to store.
    var publicKey: Data { privateKey.publicKey.rawRepresentation }

    /// "3F9A·1C2B·77E0·9D41" — identifies which recovery key a backup needs. Safe to show.
    var fingerprint: String { VaultKeyWrap.fingerprint(ofPublicKey: publicKey) }

    /// `X25519(HKDF-SHA256(secret, salt: "paste-engine.backup", info: "v1", 32 bytes))`.
    fileprivate var privateKey: Curve25519.KeyAgreement.PrivateKey {
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: secret, salt: Self.derivationSalt, info: Self.derivationInfo, outputByteCount: 32
        )
        // Any 32 bytes are a valid X25519 scalar (clamped), so this cannot fail.
        return derived.withUnsafeBytes { raw in
            // swiftlint:disable:next force_try
            try! Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw)
        }
    }

    private static func checksum(_ secret: UnsafeRawBufferPointer) -> Data {
        Data(SHA256.hash(data: secret).prefix(checksumByteCount))
    }
}

// MARK: - Errors

enum BackupError: LocalizedError, Equatable {
    /// Not a Paste Engine backup (wrong magic, too short).
    case notABackup
    /// Written by a newer Paste Engine.
    case unsupportedVersion
    /// The recovery key isn't well-formed (typo, wrong length).
    case invalidRecoveryKey
    /// A valid recovery key, but not the one this backup was made for.
    case wrongRecoveryKey
    /// Authentication failed: the file was changed or truncated.
    case damaged
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .notABackup: "This file isn't a Paste Engine backup."
        case .unsupportedVersion: "This backup was made by a newer version of Paste Engine."
        case .invalidRecoveryKey: "That isn't a valid recovery key."
        case .wrongRecoveryKey: "This backup was made with a different recovery key."
        case .damaged: "This backup is damaged or was changed after it was made."
        case .tooLarge: "This file is too large to be a prompt backup."
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .notABackup, .tooLarge: "Choose a .pebackup file from the Backups folder."
        case .unsupportedVersion: "Update Paste Engine to the latest version, then try again."
        case .invalidRecoveryKey: "Check for typos. The key has 55 characters in groups of five."
        case .wrongRecoveryKey: "Use the recovery key that was shown when automatic backups were turned on."
        case .damaged: "Try an older backup from the same folder."
        }
    }
}

// MARK: - Sealed backup format

/// Binary layout of an encrypted backup (`*.pebackup`):
///
///     offset  size  field
///     0       4     magic "PEPB"
///     4       1     format version (1)
///     5       1     content (1 = prompt library export)
///     6       8     createdAt, Int64 BE, seconds since 1970
///     14      8     recipient fingerprint: SHA-256(recovery public key)[0..<8]
///     22      32    HPKE encapsulated key (X25519)
///     54      …     HPKE ciphertext (ChaCha20-Poly1305, 16-byte tag)
///
/// HPKE base mode, `Curve25519_SHA256_ChachaPoly` (the record suite), `info =
/// "paste-engine.prompt-backup.v1"`, AAD = the 22 header bytes, so the date, content type and
/// fingerprint can't be changed without failing authentication. Sealing needs only the recovery
/// *public* key. The plaintext is framed and padded like vault records (`RecordFormat.pad`), so
/// the file size only reveals a size bucket.
enum BackupSeal {
    static let magic: [UInt8] = Array("PEPB".utf8)
    static let version: UInt8 = 1
    static let promptLibraryContent: UInt8 = 1
    static let headerLength = 22
    static let hpkeInfo = Data("paste-engine.prompt-backup.v1".utf8)
    static let fingerprintLength = 8

    /// Largest plaintext accepted (prompt exports are capped at 20 MiB by `PromptExchange`).
    static let maximumPlaintextBytes = 32 * 1024 * 1024
    static var maximumFileBytes: Int {
        headerLength + RecordFormat.encapsulatedKeyLength
            + RecordFormat.bucketSize(forPayloadCount: maximumPlaintextBytes) + RecordFormat.tagLength
    }

    /// What a backup's header says, readable without the recovery key.
    struct Info: Equatable, Sendable {
        var createdAt: Date
        /// "3F9A·1C2B·77E0·9D41" of the recovery key the backup needs.
        var recoveryKeyFingerprint: String
    }

    /// Seals `plaintext` to a recovery public key (`BackupRecoveryKey.publicKey`).
    static func seal(_ plaintext: Data, to recoveryPublicKey: Data, createdAt: Date = Date()) throws -> Data {
        guard plaintext.count <= maximumPlaintextBytes else { throw BackupError.tooLarge }
        guard let publicKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: recoveryPublicKey) else {
            throw BackupError.invalidRecoveryKey
        }
        let header = header(createdAt: createdAt, recoveryPublicKey: recoveryPublicKey)
        var padded = try RecordFormat.pad(plaintext)
        defer { padded.resetBytes(in: 0..<padded.count) }
        var sender = try HPKE.Sender(recipientKey: publicKey, ciphersuite: .Curve25519_SHA256_ChachaPoly, info: hpkeInfo)
        let ciphertext = try sender.seal(padded, authenticating: header)
        guard sender.encapsulatedKey.count == RecordFormat.encapsulatedKeyLength else { throw BackupError.damaged }
        var out = header
        out.reserveCapacity(header.count + sender.encapsulatedKey.count + ciphertext.count)
        out.append(sender.encapsulatedKey)
        out.append(ciphertext)
        return out
    }

    /// Reads the header (no key needed).
    static func info(_ sealed: Data) throws -> Info {
        let bytes = try parseHeader(sealed)
        return Info(createdAt: bytes.createdAt, recoveryKeyFingerprint: fingerprintString(bytes.fingerprint))
    }

    /// Opens a backup.
    /// - Throws: `.notABackup`, `.unsupportedVersion`, `.wrongRecoveryKey` (fingerprint differs),
    ///   `.damaged` (any changed or missing byte), `.tooLarge`.
    static func open(_ sealed: Data, recoveryKey: BackupRecoveryKey) throws -> (plaintext: Data, createdAt: Date) {
        let parsed = try parseHeader(sealed)
        let privateKey = recoveryKey.privateKey
        guard parsed.fingerprint == fingerprint(of: privateKey.publicKey.rawRepresentation) else {
            throw BackupError.wrongRecoveryKey
        }
        let base = sealed.startIndex
        let encStart = base + headerLength
        let encEnd = encStart + RecordFormat.encapsulatedKeyLength
        guard sealed.count >= headerLength + RecordFormat.encapsulatedKeyLength + RecordFormat.minimumBucket + RecordFormat.tagLength
        else { throw BackupError.damaged }
        let header = Data(sealed[base..<encStart])
        do {
            var recipient = try HPKE.Recipient(
                privateKey: privateKey, ciphersuite: .Curve25519_SHA256_ChachaPoly, info: hpkeInfo,
                encapsulatedKey: Data(sealed[encStart..<encEnd])
            )
            var padded = try recipient.open(Data(sealed[encEnd..<sealed.endIndex]), authenticating: header)
            defer { padded.resetBytes(in: 0..<padded.count) }
            return (try RecordFormat.unpad(padded), parsed.createdAt)
        } catch {
            throw BackupError.damaged
        }
    }

    /// First 8 bytes of SHA-256 over the raw recovery public key.
    static func fingerprint(of recoveryPublicKey: Data) -> Data {
        Data(SHA256.hash(data: recoveryPublicKey).prefix(fingerprintLength))
    }

    // MARK: Private

    private static func header(createdAt: Date, recoveryPublicKey: Data) -> Data {
        var data = Data(magic)
        data.append(version)
        data.append(promptLibraryContent)
        let seconds = UInt64(bitPattern: Int64(createdAt.timeIntervalSince1970.rounded(.down)))
        for shift in stride(from: 56, through: 0, by: -8) { data.append(UInt8((seconds >> UInt64(shift)) & 0xFF)) }
        data.append(fingerprint(of: recoveryPublicKey))
        return data
    }

    private static func parseHeader(_ sealed: Data) throws -> (createdAt: Date, fingerprint: Data) {
        guard sealed.count <= maximumFileBytes else { throw BackupError.tooLarge }
        let bytes = [UInt8](sealed.prefix(headerLength))
        guard bytes.count == headerLength, Array(bytes[0..<4]) == magic else { throw BackupError.notABackup }
        guard bytes[4] != 0 else { throw BackupError.notABackup }
        guard bytes[4] == version else { throw BackupError.unsupportedVersion }
        guard bytes[5] == promptLibraryContent else { throw BackupError.notABackup }
        var seconds: UInt64 = 0
        for byte in bytes[6..<14] { seconds = seconds << 8 | UInt64(byte) }
        let createdAt = Date(timeIntervalSince1970: TimeInterval(Int64(bitPattern: seconds)))
        return (createdAt, Data(bytes[14..<22]))
    }

    private static func fingerprintString(_ fingerprint: Data) -> String {
        let bytes = Array(fingerprint)
        return stride(from: 0, to: bytes.count, by: 2)
            .map { String(format: "%02X%02X", bytes[$0], bytes[$0 + 1]) }
            .joined(separator: "·")
    }
}

// MARK: - Backup folder

/// Encrypted backups on disk: `<folder>/Paste Engine Prompts yyyy-MM-dd.pebackup`, written
/// atomically with mode `0600`, newest `defaultKeepCount` kept.
///
/// Unlike the vault, the default folder (`<Application Support>/PasteEngine/Backups`, next to the
/// excluded `Vault` folder) is deliberately **included** in Time Machine and Migration Assistant:
/// the vault key is bound to this Mac's Secure Enclave, so these sealed copies are what survives a
/// dead or replaced Mac — readable only with the recovery key.
enum BackupArchive {
    static let fileExtension = "pebackup"
    static let fileNamePrefix = "Paste Engine Prompts "
    static let defaultKeepCount = 4

    /// "Paste Engine Prompts 2026-10-20.pebackup" (one file per day; a later backup that day
    /// replaces it).
    static func fileName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return "\(fileNamePrefix)\(formatter.string(from: date)).\(fileExtension)"
    }

    /// Seals `plaintext` to the recovery public key, writes it atomically (`0600`) into `folder`
    /// (created `0700` if missing) and prunes older backups down to `keep`.
    @discardableResult
    static func write(
        _ plaintext: Data, sealedTo recoveryPublicKey: Data, in folder: URL, date: Date = Date(),
        keep: Int = defaultKeepCount
    ) throws -> URL {
        let sealed = try BackupSeal.seal(plaintext, to: recoveryPublicKey, createdAt: date)
        try prepareFolder(folder)
        let url = folder.appendingPathComponent(fileName(for: date), isDirectory: false)
        try RecordStoreFiles.atomicWrite(sealed, to: url)
        prune(folder, keep: keep)
        return url
    }

    /// Paste Engine backups in `folder`, newest first. Other files are ignored.
    static func backups(in folder: URL) -> [URL] {
        RecordStoreFiles.fileNames(in: folder)
            .filter(isBackupFileName)
            .sorted(by: >)
            .map { folder.appendingPathComponent($0, isDirectory: false) }
    }

    /// Deletes all but the newest `keep` backups. Never touches files it didn't name.
    static func prune(_ folder: URL, keep: Int = defaultKeepCount) {
        for url in backups(in: folder).dropFirst(max(1, keep)) { RecordStoreFiles.removeFile(url) }
    }

    /// The header of a backup file (date, recovery key fingerprint) — no key needed.
    static func info(at url: URL) throws -> BackupSeal.Info {
        try BackupSeal.info(read(url))
    }

    /// Decrypts a backup file.
    static func open(_ url: URL, recoveryKey: BackupRecoveryKey) throws -> (plaintext: Data, createdAt: Date) {
        try BackupSeal.open(read(url), recoveryKey: recoveryKey)
    }

    // MARK: Private

    private static func isBackupFileName(_ name: String) -> Bool {
        guard name.hasPrefix(fileNamePrefix), name.hasSuffix("." + fileExtension) else { return false }
        let date = name.dropFirst(fileNamePrefix.count).dropLast(fileExtension.count + 1)
        return date.count == 10 && date.enumerated().allSatisfy { index, character in
            index == 4 || index == 7 ? character == "-" : character.isASCII && character.isNumber
        }
    }

    /// Creates a missing folder with `0700`. An existing folder (perhaps one the user chose) keeps
    /// its permissions; the backups inside are `0600` and encrypted either way.
    private static func prepareFolder(_ folder: URL) throws {
        var info = stat()
        if stat(folder.path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFDIR else { throw CocoaError(.fileWriteFileExists) }
            return
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        _ = chmod(folder.path, 0o700)
    }

    /// Reads a user-chosen file: symlinks resolved, regular files only, size-capped (never blocks
    /// on a FIFO, never loads a multi-GB file).
    private static func read(_ url: URL) throws -> Data {
        let resolved = url.resolvingSymlinksInPath()
        do {
            return try RecordStoreFiles.readRecordFile(resolved, maximumBytes: BackupSeal.maximumFileBytes)
        } catch VaultError.corruptRecord {
            var info = stat()
            let oversized = stat(resolved.path, &info) == 0 && info.st_size > Int64(BackupSeal.maximumFileBytes)
            throw oversized ? BackupError.tooLarge : BackupError.notABackup
        }
    }
}
