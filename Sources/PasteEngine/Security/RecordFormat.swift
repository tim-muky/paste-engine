import Foundation

// MARK: - Record kinds

/// The kind of an encrypted vault record. The raw value is written into every record header and
/// bound into the AEAD associated data, so a record can never be opened as a different kind.
enum RecordKind: UInt8, CaseIterable, Sendable {
    case clip = 1
    case prompt = 2
    case blob = 3
    case collection = 4

    /// Sub-folder of the vault root that holds records of this kind.
    var folderName: String {
        switch self {
        case .clip: "clips"
        case .prompt: "prompts"
        case .blob: "blobs"
        case .collection: "collections"
        }
    }
}

// MARK: - Errors

enum VaultError: Error, LocalizedError, Equatable {
    case locked
    case notPrepared
    case authenticationCancelled
    case authenticationFailed
    case keychain(OSStatus)
    case corruptRecord
    case wrongKind
    case unsupportedVersion
    case secureEnclave(String)

    var errorDescription: String? {
        switch self {
        case .locked: "The vault is locked."
        case .notPrepared: "The vault has not been set up yet."
        case .authenticationCancelled: "Authentication was cancelled."
        case .authenticationFailed: "Authentication failed."
        case .keychain(let status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                "Keychain error \(status): \(message)"
            } else {
                "Keychain error \(status)."
            }
        case .corruptRecord: "The record is damaged or was not encrypted with this vault's key."
        case .wrongKind: "The record belongs to a different category."
        case .unsupportedVersion: "The record was written by a newer version of Paste Engine."
        case .secureEnclave(let reason): "Secure Enclave error: \(reason)"
        }
    }

    /// The Secure Enclave refused because this Mac is locked (its keybag is locked, so
    /// WhenUnlocked keys are unusable). Transient: retry once the user has unlocked the Mac —
    /// e.g. a Secure Enclave-bound vault whose unlock failed at a launch in a locked session.
    var isUnavailableWhileMacLocked: Bool {
        self == .secureEnclave(VaultErrorMapping.macLockedMessage)
    }
}

// MARK: - On-disk record format

/// Binary layout of a sealed record (`<UUID>.pev`):
///
///     offset  size  field
///     0       4     magic "PEV1"
///     4       1     format version (1)
///     5       1     RecordKind raw value
///     6       2     encapsulated key length N (UInt16, big endian)
///     8       N     HPKE encapsulated key (X25519 ephemeral public key, 32 bytes)
///     8+N     …     HPKE ciphertext (ChaCha20-Poly1305, includes the 16-byte tag)
///
/// AAD = the 6 header bytes + the record UUID string (uppercase, canonical form).
/// The plaintext inside is framed and padded (see `pad(_:)`), so the file size only reveals a
/// size bucket, never the exact length of a clip or prompt.
///
/// Parsing is strict: version 1 records must carry exactly a 32-byte encapsulated key and a
/// canonically padded frame; anything else is rejected before or after decryption.
enum RecordFormat {
    static let magic: [UInt8] = Array("PEV1".utf8)
    static let version: UInt8 = 1
    static let headerLength = 6
    static let fileExtension = "pev"

    /// HPKE `info` parameter for record sealing.
    static let hpkeInfo = Data("PasteEngine/v1/record".utf8)
    /// X25519 encapsulated key (HPKE `enc`) size for format version 1.
    static let encapsulatedKeyLength = 32
    /// ChaCha20-Poly1305 tag size.
    static let tagLength = 16

    /// Smallest padding bucket.
    static let minimumBucket = 256
    /// Above this size, buckets grow in multiples of this size instead of powers of two.
    static let largeBucketStep = 64 * 1024

    /// Largest plaintext a record may hold (far above the Clipboard module's 25 MB image limit).
    /// Bigger payloads are refused when sealing (`POSIXError(.EFBIG)`), and record files larger
    /// than `maximumRecordFileBytes` are refused when reading, so a planted multi-GB file can't
    /// exhaust memory.
    static let maximumPayloadBytes = 256 * 1024 * 1024
    /// Size of a sealed record holding `maximumPayloadBytes`.
    static var maximumRecordFileBytes: Int {
        headerLength + 2 + encapsulatedKeyLength + bucketSize(forPayloadCount: maximumPayloadBytes) + tagLength
    }

    static func header(kind: RecordKind) -> Data {
        var data = Data(magic)
        data.append(version)
        data.append(kind.rawValue)
        return data
    }

    static func associatedData(kind: RecordKind, id: UUID) -> Data {
        var aad = header(kind: kind)
        aad.append(Data(id.uuidString.utf8))
        return aad
    }

    /// Assembles a sealed record file.
    static func assemble(kind: RecordKind, encapsulatedKey: Data, ciphertext: Data) throws -> Data {
        guard encapsulatedKey.count == encapsulatedKeyLength else { throw VaultError.corruptRecord }
        var out = header(kind: kind)
        out.reserveCapacity(headerLength + 2 + encapsulatedKey.count + ciphertext.count)
        let length = UInt16(encapsulatedKey.count)
        out.append(UInt8(length >> 8))
        out.append(UInt8(length & 0xFF))
        out.append(encapsulatedKey)
        out.append(ciphertext)
        return out
    }

    struct Parsed {
        var kind: RecordKind
        var encapsulatedKey: Data
        var ciphertext: Data
    }

    /// Validates the header and splits a sealed record. Never traps on malformed input.
    ///
    /// - Throws: `.corruptRecord` (bad magic / version 0 / truncated / wrong encapsulated-key
    ///   length / oversized), `.unsupportedVersion` (newer format), `.wrongKind` when the header
    ///   kind differs from `expectedKind`.
    static func parse(_ sealed: Data, expectedKind: RecordKind) throws -> Parsed {
        let bytes = [UInt8](sealed.prefix(headerLength + 2))
        guard bytes.count == headerLength + 2 else { throw VaultError.corruptRecord }
        guard Array(bytes[0..<4]) == magic else { throw VaultError.corruptRecord }
        guard bytes[4] != 0 else { throw VaultError.corruptRecord }
        guard bytes[4] == version else { throw VaultError.unsupportedVersion }
        guard let kind = RecordKind(rawValue: bytes[5]) else { throw VaultError.corruptRecord }
        guard kind == expectedKind else { throw VaultError.wrongKind }
        let encLength = Int(bytes[6]) << 8 | Int(bytes[7])
        let base = sealed.startIndex
        let encStart = base + headerLength + 2
        // v1 = X25519 only: exactly 32 bytes of `enc`, then at least a minimum bucket + tag.
        guard encLength == encapsulatedKeyLength,
              sealed.count >= headerLength + 2 + encLength + minimumBucket + tagLength,
              sealed.count <= maximumRecordFileBytes
        else {
            throw VaultError.corruptRecord
        }
        let encEnd = encStart + encLength
        return Parsed(
            kind: kind,
            encapsulatedKey: Data(sealed[encStart..<encEnd]),
            ciphertext: Data(sealed[encEnd..<sealed.endIndex])
        )
    }

    // MARK: Length-hiding padding

    /// Size of the padded frame for a payload of `payloadCount` bytes:
    /// next power of two ≥ 256 B; above 64 KiB rounded up to a multiple of 64 KiB.
    static func bucketSize(forPayloadCount payloadCount: Int) -> Int {
        let framed = payloadCount + 4
        if framed <= minimumBucket { return minimumBucket }
        if framed <= largeBucketStep {
            var bucket = minimumBucket
            while bucket < framed { bucket <<= 1 }
            return bucket
        }
        let (quotient, remainder) = framed.quotientAndRemainder(dividingBy: largeBucketStep)
        return (quotient + (remainder == 0 ? 0 : 1)) * largeBucketStep
    }

    /// `UInt32 BE length` + payload + zero padding up to the bucket size.
    /// - Throws: `POSIXError(.EFBIG)` when the payload exceeds `maximumPayloadBytes`.
    static func pad(_ payload: Data) throws -> Data {
        guard payload.count <= maximumPayloadBytes else { throw POSIXError(.EFBIG) }
        let total = bucketSize(forPayloadCount: payload.count)
        var out = Data(capacity: total)
        let length = UInt32(payload.count)
        out.append(UInt8((length >> 24) & 0xFF))
        out.append(UInt8((length >> 16) & 0xFF))
        out.append(UInt8((length >> 8) & 0xFF))
        out.append(UInt8(length & 0xFF))
        out.append(payload)
        out.append(Data(count: total - out.count))
        return out
    }

    /// Inverse of `pad(_:)`. Rejects inconsistent lengths, non-canonical frame sizes (the frame
    /// must be exactly the bucket for the declared length) and non-zero padding.
    static func unpad(_ padded: Data) throws -> Data {
        guard padded.count >= 4 else { throw VaultError.corruptRecord }
        let base = padded.startIndex
        let length = Int(padded[base]) << 24 | Int(padded[base + 1]) << 16
            | Int(padded[base + 2]) << 8 | Int(padded[base + 3])
        guard length <= padded.count - 4, length <= maximumPayloadBytes,
              padded.count == bucketSize(forPayloadCount: length)
        else { throw VaultError.corruptRecord }
        let payloadEnd = base + 4 + length
        let padding = padded[payloadEnd..<padded.endIndex]
        guard padding.allSatisfy({ $0 == 0 }) else { throw VaultError.corruptRecord }
        return Data(padded[(base + 4)..<payloadEnd])
    }
}
