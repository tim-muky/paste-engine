import CryptoKit
import Foundation
import LocalAuthentication
import os
import Security

// MARK: - Status

struct VaultStatus: Equatable, Sendable {
    var isPrepared: Bool
    var isUnlocked: Bool
    /// The vault private key is wrapped by a Secure Enclave key (only this Mac can unwrap it).
    var hardwareBound: Bool
    /// Touch ID / login password is needed to unlock.
    var requiresUserPresence: Bool
    var keyCreatedAt: Date?
    /// First 8 bytes of SHA-256(vault public key), e.g. "3F9A·1C2B·77E0·9D41".
    var keyFingerprint: String
    /// e.g. "Secure Enclave + Keychain · this Mac only".
    var keyProtectionDescription: String
    /// This Mac has a Secure Enclave the vault may use. Together with `!hardwareBound` it means the
    /// binding is only *pending* (the vault was created while the Mac was locked, for example) and
    /// happens automatically — see `isSecureEnclaveBindingPending`.
    var secureEnclaveAvailable: Bool = false

    /// A Keychain-only vault on a Mac with a Secure Enclave: it is bound to the Secure Enclave the
    /// next time `KeyVault.bindToSecureEnclaveIfPossible()` (screen unlock) or an unlock succeeds.
    var isSecureEnclaveBindingPending: Bool { isPrepared && !hardwareBound && secureEnclaveAvailable }

    static let algorithmDescription = "HPKE · X25519 · ChaCha20-Poly1305"

    static let unprepared = VaultStatus(
        isPrepared: false, isUnlocked: false, hardwareBound: false, requiresUserPresence: false,
        keyCreatedAt: nil, keyFingerprint: "—", keyProtectionDescription: "Not set up"
    )
}

// MARK: - Key bundle (persisted in the Keychain)

/// Everything needed to recover the vault private key on this Mac. Stored as ONE Keychain item.
/// Versioned so future formats can migrate.
struct VaultKeyBundle: Codable, Sendable, Equatable {
    static let currentFormatVersion = 1

    enum Protection: String, Codable, Sendable {
        /// Private key wrapped by a KEK that only this Mac's Secure Enclave can re-derive.
        case secureEnclave
        /// No Secure Enclave available: the raw private key lives in the Keychain item.
        case keychainOnly
    }

    var formatVersion: Int
    var protection: Protection
    /// X25519 public key (raw, 32 bytes). Records are sealed to this key.
    var vaultPublicKey: Data
    /// Opaque Secure Enclave key handle; only usable by this Mac's Secure Enclave.
    var sePrivateKeyBlob: Data?
    /// P-256 public key of the Secure Enclave key (X9.63).
    var sePublicKey: Data?
    /// P-256 public key of the one-time wrapping key (X9.63).
    var ephemeralPublicKey: Data?
    /// AES-256-GCM sealed box (nonce ‖ ciphertext ‖ tag) of the X25519 private key.
    var wrappedPrivateKey: Data?
    /// Only for `.keychainOnly`.
    var rawPrivateKey: Data?
    var requiresUserPresence: Bool
    var createdAt: Date

    var isHardwareBound: Bool { protection == .secureEnclave }

    /// The bundle without any directly usable key material. `KeyVault` only ever keeps this form
    /// in memory: for `.keychainOnly` bundles the raw private key is re-read from the Keychain at
    /// unlock, so a locked vault holds nothing that can decrypt. (Secure Enclave bundles contain
    /// no raw key; their wrapped key is useless without this Mac's Secure Enclave.)
    var withoutRawPrivateKey: VaultKeyBundle {
        var copy = self
        copy.rawPrivateKey = nil
        return copy
    }
}

// MARK: - Key wrapping

/// Secure Enclave key-wrapping primitives (SPEC §3.4).
///
/// KEK = HKDF-SHA256(ECDH(SE P-256 key, ephemeral P-256 key),
///                   salt = ephemeralPub.x963 ‖ sePub.x963, info = "PasteEngine/v1/kek", 32 bytes)
/// wrapped = AES-256-GCM(KEK, x25519PrivateKey.raw, aad = "PasteEngine/v1/wrap" ‖ x25519PublicKey.raw)
///
/// Wrapping only needs the SE *public* key (ephemeralPriv × sePub): no Secure Enclave operation and
/// no user authentication. Unwrapping (sePriv × ephemeralPub) runs inside the Secure Enclave and is
/// subject to the SE key's access control (e.g. Touch ID).
enum VaultKeyWrap {
    static let kekInfo = Data("PasteEngine/v1/kek".utf8)
    static let wrapAADPrefix = Data("PasteEngine/v1/wrap".utf8)

    /// Production accessibility: the SE key is usable only while this Mac is unlocked and never
    /// migrates to another device. (Self tests may pass another value to run while the screen is
    /// locked.)
    static let defaultAccessibility = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

    static func accessControl(
        requiresUserPresence: Bool, accessibility: CFString = defaultAccessibility
    ) throws -> SecAccessControl {
        var flags: SecAccessControlCreateFlags = [.privateKeyUsage]
        if requiresUserPresence { flags.insert(.userPresence) }
        var error: Unmanaged<CFError>?
        guard let control = SecAccessControlCreateWithFlags(nil, accessibility, flags, &error) else {
            let code = error.map { CFErrorGetCode($0.takeRetainedValue()) } ?? -1
            throw VaultError.secureEnclave("Access control could not be created (\(code)).")
        }
        return control
    }

    /// Creates a new Secure Enclave key-agreement key. Never prompts (creation needs no auth).
    static func makeSecureEnclaveKey(
        requiresUserPresence: Bool, accessibility: CFString = defaultAccessibility
    ) throws -> SecureEnclave.P256.KeyAgreement.PrivateKey {
        guard SecureEnclave.isAvailable else { throw VaultError.secureEnclave("The Secure Enclave is not available.") }
        let control = try accessControl(requiresUserPresence: requiresUserPresence, accessibility: accessibility)
        do {
            return try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: control)
        } catch {
            if VaultErrorMapping.code(of: error) == Int(errSecInteractionNotAllowed) {
                throw VaultError.secureEnclave(VaultErrorMapping.macLockedMessage)
            }
            throw VaultError.secureEnclave("Key creation failed (\(VaultErrorMapping.code(of: error))).")
        }
    }

    /// Bundle for `privateKey` wrapped to an existing Secure Enclave key.
    static func makeSecureEnclaveBundle(
        for privateKey: Curve25519.KeyAgreement.PrivateKey,
        secureEnclaveKey seKey: SecureEnclave.P256.KeyAgreement.PrivateKey,
        requiresUserPresence: Bool,
        createdAt: Date
    ) throws -> VaultKeyBundle {
        let vaultPublicKey = privateKey.publicKey.rawRepresentation
        let (ephemeralPublicKey, wrapped) = try wrap(privateKey, to: seKey.publicKey)
        return VaultKeyBundle(
            formatVersion: VaultKeyBundle.currentFormatVersion,
            protection: .secureEnclave,
            vaultPublicKey: vaultPublicKey,
            sePrivateKeyBlob: seKey.dataRepresentation,
            sePublicKey: seKey.publicKey.x963Representation,
            ephemeralPublicKey: ephemeralPublicKey,
            wrappedPrivateKey: wrapped,
            rawPrivateKey: nil,
            requiresUserPresence: requiresUserPresence,
            createdAt: createdAt
        )
    }

    static func deriveKEK(
        sharedSecret: SharedSecret,
        ephemeralPublicKey: P256.KeyAgreement.PublicKey,
        secureEnclavePublicKey: P256.KeyAgreement.PublicKey
    ) -> SymmetricKey {
        var salt = ephemeralPublicKey.x963Representation
        salt.append(secureEnclavePublicKey.x963Representation)
        return sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: salt, sharedInfo: kekInfo, outputByteCount: 32
        )
    }

    static func wrapAAD(vaultPublicKey: Data) -> Data {
        var aad = wrapAADPrefix
        aad.append(vaultPublicKey)
        return aad
    }

    /// Wraps `privateKey` to a Secure Enclave public key. Pure software; never prompts.
    static func wrap(
        _ privateKey: Curve25519.KeyAgreement.PrivateKey,
        to secureEnclavePublicKey: P256.KeyAgreement.PublicKey
    ) throws -> (ephemeralPublicKey: Data, wrapped: Data) {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: secureEnclavePublicKey)
        let kek = deriveKEK(
            sharedSecret: shared, ephemeralPublicKey: ephemeral.publicKey,
            secureEnclavePublicKey: secureEnclavePublicKey
        )
        // NOTE: never zero this buffer. CryptoKit's `rawRepresentation` can alias the key's own
        // storage, so `resetBytes` on it would wipe the live key (verified by the self tests).
        let raw = privateKey.rawRepresentation
        let box = try AES.GCM.seal(raw, using: kek, authenticating: wrapAAD(vaultPublicKey: privateKey.publicKey.rawRepresentation))
        guard let combined = box.combined else { throw VaultError.secureEnclave("Key wrapping failed.") }
        return (ephemeral.publicKey.x963Representation, combined)
    }

    /// Builds a key bundle for `privateKey`, creating a fresh Secure Enclave key when possible.
    /// - Parameter allowSoftwareFallback: when `false`, a Secure Enclave failure throws instead of
    ///   silently downgrading to Keychain-only protection.
    /// - Parameter secureEnclaveAllowed: `false` forces Keychain-only bundles (self tests use this
    ///   to exercise the no-Secure-Enclave path on a Mac that has one).
    /// - Parameter accessibility: ACL accessibility of a new Secure Enclave key (production:
    ///   `defaultAccessibility`; self tests may use AfterFirstUnlock while the Mac is locked).
    static func makeBundle(
        for privateKey: Curve25519.KeyAgreement.PrivateKey,
        requiresUserPresence: Bool,
        createdAt: Date,
        allowSoftwareFallback: Bool,
        secureEnclaveAllowed: Bool = true,
        accessibility: CFString = defaultAccessibility
    ) throws -> VaultKeyBundle {
        let publicKey = privateKey.publicKey.rawRepresentation
        var seError: VaultError?
        if secureEnclaveAllowed && SecureEnclave.isAvailable {
            do {
                let seKey = try makeSecureEnclaveKey(requiresUserPresence: requiresUserPresence, accessibility: accessibility)
                return try makeSecureEnclaveBundle(
                    for: privateKey, secureEnclaveKey: seKey, requiresUserPresence: requiresUserPresence, createdAt: createdAt
                )
            } catch let error as VaultError {
                seError = error
            } catch {
                seError = .secureEnclave("Key wrapping failed (\(VaultErrorMapping.code(of: error))).")
            }
            // Only a real downgrade to Keychain-only protection is an error. A Mac whose keybag is
            // locked can't create WhenUnlocked keys; that is expected and retried later. Without a
            // fallback the caller decides (and logs) what the failure means.
            let reason = seError?.localizedDescription ?? "unknown"
            if !allowSoftwareFallback {
                Log.vault.debug("Secure Enclave key setup failed: \(reason, privacy: .public)")
            } else if seError?.isUnavailableWhileMacLocked == true {
                Log.vault.info("Secure Enclave unusable while this Mac is locked; Keychain-only protection for now")
            } else {
                Log.vault.error("Secure Enclave key setup failed (\(reason, privacy: .public)); falling back to Keychain-only protection")
            }
        } else {
            seError = .secureEnclave("The Secure Enclave is not available.")
        }
        guard allowSoftwareFallback else { throw seError ?? .secureEnclave("Unavailable.") }
        return VaultKeyBundle(
            formatVersion: VaultKeyBundle.currentFormatVersion,
            protection: .keychainOnly,
            vaultPublicKey: publicKey,
            sePrivateKeyBlob: nil,
            sePublicKey: nil,
            ephemeralPublicKey: nil,
            wrappedPrivateKey: nil,
            rawPrivateKey: privateKey.rawRepresentation,
            requiresUserPresence: requiresUserPresence,
            createdAt: createdAt
        )
    }

    /// Recovers the vault private key. For Secure Enclave bundles this runs an SE operation, which
    /// prompts for Touch ID / password if the SE key requires user presence and `context` has not
    /// already been authenticated.
    static func unwrap(_ bundle: VaultKeyBundle, context: LAContext?) throws -> Curve25519.KeyAgreement.PrivateKey {
        let privateKey: Curve25519.KeyAgreement.PrivateKey
        switch bundle.protection {
        case .keychainOnly:
            guard let raw = bundle.rawPrivateKey,
                  let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw)
            else { throw VaultError.keychain(errSecDecode) }
            privateKey = key
        case .secureEnclave:
            guard SecureEnclave.isAvailable else { throw VaultError.secureEnclave("The Secure Enclave is not available.") }
            guard let blob = bundle.sePrivateKeyBlob, let ephemeralData = bundle.ephemeralPublicKey,
                  let wrapped = bundle.wrappedPrivateKey,
                  let ephemeralPublicKey = try? P256.KeyAgreement.PublicKey(x963Representation: ephemeralData)
            else { throw VaultError.keychain(errSecDecode) }

            let seKey: SecureEnclave.P256.KeyAgreement.PrivateKey
            let shared: SharedSecret
            do {
                seKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: blob, authenticationContext: context)
                shared = try seKey.sharedSecretFromKeyAgreement(with: ephemeralPublicKey)
            } catch {
                throw VaultErrorMapping.secureEnclaveError(error)
            }
            let kek = deriveKEK(sharedSecret: shared, ephemeralPublicKey: ephemeralPublicKey, secureEnclavePublicKey: seKey.publicKey)
            do {
                let box = try AES.GCM.SealedBox(combined: wrapped)
                // Not zeroed: the key may keep referencing this buffer (see `wrap`).
                let raw = try AES.GCM.open(box, using: kek, authenticating: wrapAAD(vaultPublicKey: bundle.vaultPublicKey))
                privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: raw)
            } catch {
                throw VaultError.secureEnclave("The vault key could not be unwrapped.")
            }
        }
        guard privateKey.publicKey.rawRepresentation == bundle.vaultPublicKey else {
            throw VaultError.secureEnclave("The vault key does not match its public key.")
        }
        return privateKey
    }

    static func encode(_ bundle: VaultKeyBundle) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(bundle)
    }

    static func decode(_ data: Data) throws -> VaultKeyBundle {
        struct VersionProbe: Decodable { var formatVersion: Int }
        guard let probe = try? JSONDecoder().decode(VersionProbe.self, from: data) else {
            throw VaultError.keychain(errSecDecode)
        }
        guard probe.formatVersion <= VaultKeyBundle.currentFormatVersion else { throw VaultError.unsupportedVersion }
        guard probe.formatVersion >= 1,
              let bundle = try? JSONDecoder().decode(VaultKeyBundle.self, from: data),
              bundle.vaultPublicKey.count == 32
        else { throw VaultError.keychain(errSecDecode) }
        return bundle
    }

    /// "3F9A·1C2B·77E0·9D41"
    static func fingerprint(ofPublicKey publicKey: Data) -> String {
        let digest = Array(SHA256.hash(data: publicKey).prefix(8))
        return stride(from: 0, to: digest.count, by: 2)
            .map { String(format: "%02X%02X", digest[$0], digest[$0 + 1]) }
            .joined(separator: "·")
    }
}

// MARK: - Error mapping

enum VaultErrorMapping {
    static let macLockedMessage = "Not available while this Mac is locked."

    static func code(of error: Error) -> Int { (error as NSError).code }

    static func authenticationError(_ error: Error) -> VaultError {
        if let vaultError = error as? VaultError { return vaultError }
        if let laError = error as? LAError {
            switch laError.code {
            case .userCancel, .appCancel, .systemCancel: return .authenticationCancelled
            default: return .authenticationFailed
            }
        }
        let nsError = error as NSError
        if nsError.domain == LAErrorDomain {
            switch nsError.code {
            case LAError.Code.userCancel.rawValue, LAError.Code.appCancel.rawValue, LAError.Code.systemCancel.rawValue:
                return .authenticationCancelled
            default:
                return .authenticationFailed
            }
        }
        return .authenticationFailed
    }

    /// Maps errors thrown by Secure Enclave operations. Authentication problems surface as
    /// `authenticationCancelled` / `authenticationFailed`, everything else as `secureEnclave`.
    static func secureEnclaveError(_ error: Error) -> VaultError {
        if let vaultError = error as? VaultError { return vaultError }
        let nsError = error as NSError
        if error is LAError || nsError.domain == LAErrorDomain { return authenticationError(error) }
        // Security framework surfaces cancelled authentication as errSecUserCanceled / errSecAuthFailed.
        if nsError.code == Int(errSecUserCanceled) { return .authenticationCancelled }
        if nsError.code == Int(errSecAuthFailed) { return .authenticationFailed }
        // WhenUnlocked keys are unusable while the screen is locked.
        if nsError.code == Int(errSecInteractionNotAllowed) { return .secureEnclave(macLockedMessage) }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            let mapped = secureEnclaveError(underlying)
            if mapped == .authenticationCancelled || mapped == .authenticationFailed { return mapped }
        }
        return .secureEnclave("Secure Enclave operation failed (\(nsError.code)).")
    }
}

// MARK: - KeyVault

/// The vault key manager (SPEC §3).
///
/// * Records are sealed with HPKE to the vault **public** key — sealing works while locked.
/// * Opening needs the private key, which only exists in memory while unlocked. It is recovered by
///   asking this Mac's Secure Enclave to re-derive the key-encryption key (optionally behind
///   Touch ID / password), or — without a Secure Enclave — re-read from the Keychain at unlock.
///   The key bundles kept in memory never contain a raw private key, so a locked vault holds
///   nothing that can decrypt.
/// * Thread-safe: state lives behind an unfair lock; Keychain-mutating operations are serialized.
///   A `lock()` always wins over an `unlock()` that is still waiting for Touch ID (lock epoch).
final class KeyVault: @unchecked Sendable {
    static let rotationAccountSuffix = ".rotation"

    let keychainService: String
    let keychainAccount: String
    /// `false` keeps this vault Keychain-only even on a Mac with a Secure Enclave (self tests).
    let secureEnclaveAllowed: Bool
    /// Accessibility of the Secure Enclave keys this vault creates (production: WhenUnlockedThisDeviceOnly).
    let secureEnclaveAccessibility: CFString

    private struct State: Sendable {
        /// Never contains `rawPrivateKey` (see `VaultKeyBundle.withoutRawPrivateKey`).
        var bundle: VaultKeyBundle?
        var publicKey: Curve25519.KeyAgreement.PublicKey?
        var privateKey: Curve25519.KeyAgreement.PrivateKey?
        /// Key rotation in progress (or interrupted): the next key pair. Kept until every record
        /// has been re-sealed and the new bundle is committed, so no record is ever unreadable.
        /// Never contains `rawPrivateKey` either.
        var pendingBundle: VaultKeyBundle?
        var pendingPublicKey: Curve25519.KeyAgreement.PublicKey?
        var pendingPrivateKey: Curve25519.KeyAgreement.PrivateKey?
        /// Bumped by every `lock()` / `destroy()`. An `unlock()` only applies the recovered key if
        /// the epoch is unchanged since it started, so a lock (sleep, screen lock, idle) that
        /// happens while the user is still in the Touch ID prompt is never undone.
        var lockEpoch: UInt64 = 0
    }

    private enum UnlockOutcome { case applied, vaultChanged, lockedMeanwhile }

    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Serializes operations that read-modify-write the Keychain (never held across `await`).
    private let operationLock = NSLock()
    private let primaryStore: KeychainStore
    private let rotationStore: KeychainStore
    /// Test seam: runs inside `unlock` right before the recovered key is applied.
    private let unlockWillApplyHook = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    convenience init(keychainService: String, keychainAccount: String = "vault-key-v1") {
        self.init(keychainService: keychainService, keychainAccount: keychainAccount, secureEnclaveAllowed: true)
    }

    /// - Parameter secureEnclaveAllowed: `false` forces Keychain-only protection (self tests).
    /// - Parameter secureEnclaveAccessibility: only self tests change this (to exercise the Secure
    ///   Enclave paths while the Mac is locked).
    init(
        keychainService: String, keychainAccount: String, secureEnclaveAllowed: Bool,
        secureEnclaveAccessibility: CFString = VaultKeyWrap.defaultAccessibility
    ) {
        self.keychainService = keychainService
        self.keychainAccount = keychainAccount
        self.secureEnclaveAllowed = secureEnclaveAllowed
        self.secureEnclaveAccessibility = secureEnclaveAccessibility
        primaryStore = KeychainStore(service: keychainService, account: keychainAccount)
        rotationStore = KeychainStore(
            service: keychainService, account: keychainAccount + Self.rotationAccountSuffix,
            label: "Paste Engine Vault Key (rotation)"
        )
    }

    // MARK: Status

    var status: VaultStatus {
        let snapshot = state.withLock { s in (s.bundle, s.privateKey != nil) }
        guard let bundle = snapshot.0 else { return .unprepared }
        return VaultStatus(
            isPrepared: true,
            isUnlocked: snapshot.1,
            hardwareBound: bundle.isHardwareBound,
            requiresUserPresence: bundle.requiresUserPresence,
            keyCreatedAt: bundle.createdAt,
            keyFingerprint: VaultKeyWrap.fingerprint(ofPublicKey: bundle.vaultPublicKey),
            keyProtectionDescription: Self.protectionDescription(for: bundle),
            secureEnclaveAvailable: secureEnclaveAvailable
        )
    }

    /// This vault may use the Secure Enclave and this Mac has one (it may still be unusable right
    /// now, e.g. while the Mac is locked).
    var secureEnclaveAvailable: Bool { secureEnclaveAllowed && SecureEnclave.isAvailable }

    var isPrepared: Bool { state.withLock { $0.bundle != nil } }
    var isUnlocked: Bool { state.withLock { $0.privateKey != nil } }
    var requiresUserPresence: Bool { state.withLock { $0.bundle?.requiresUserPresence ?? false } }
    var hardwareBound: Bool { state.withLock { $0.bundle?.isHardwareBound ?? false } }
    /// A key rotation was started and not yet committed (e.g. the app quit mid-way).
    var hasPendingRotation: Bool { state.withLock { $0.pendingBundle != nil } }
    /// A pending rotation can be completed now (unlocked, and both keys are in memory).
    var canResumeRotation: Bool {
        state.withLock { $0.pendingBundle != nil && $0.pendingPrivateKey != nil && $0.privateKey != nil }
    }

    /// Self-test probe: whether any in-memory key bundle carries a raw private key (must be never).
    var bundlesInMemoryContainRawPrivateKey: Bool {
        state.withLock { $0.bundle?.rawPrivateKey != nil || $0.pendingBundle?.rawPrivateKey != nil }
    }

    /// Self-test seam: `hook` runs inside `unlock` just before the recovered key is applied.
    func setUnlockWillApplyHook(_ hook: (@Sendable () -> Void)?) {
        unlockWillApplyHook.withLock { $0 = hook }
    }

    private static func protectionDescription(for bundle: VaultKeyBundle) -> String {
        switch (bundle.isHardwareBound, bundle.requiresUserPresence) {
        case (true, false): "Secure Enclave + Keychain · this Mac only"
        case (true, true): "Secure Enclave + Touch ID · this Mac only"
        case (false, false): "Keychain · this Mac only"
        case (false, true): "Keychain + Touch ID · this Mac only"
        }
    }

    // MARK: Prepare

    /// Loads the key bundle from the Keychain, or creates a new vault key on first run.
    /// Never shows UI. A freshly created vault is left unlocked (the key is already in memory).
    func prepare() throws {
        try prepare(allowKeychainUI: false)
    }

    /// - Parameter allowKeychainUI: allow the system to ask the user before reading the Keychain
    ///   item (only relevant after the app's code signature changed). `unlock` passes `true`.
    func prepare(allowKeychainUI: Bool) throws {
        try prepare(allowKeychainUI: allowKeychainUI, newVaultRequiresUserPresence: false)
    }

    /// - Parameter newVaultRequiresUserPresence: used only when a new vault key is created (first
    ///   run, or right after an erase): the new key is protected by Touch ID / the login password from
    ///   the start, so an erase that keeps Touch ID on needs no second prompt to re-protect it.
    ///   Creating the protected key never prompts; the new vault is left unlocked as usual.
    func prepare(allowKeychainUI: Bool = false, newVaultRequiresUserPresence: Bool) throws {
        operationLock.lock()
        defer { operationLock.unlock() }
        if state.withLock({ $0.bundle != nil }) { return }

        if let data = try primaryStore.read(allowUI: allowKeychainUI) {
            let bundle = try VaultKeyWrap.decode(data).withoutRawPrivateKey
            guard let publicKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: bundle.vaultPublicKey) else {
                throw VaultError.keychain(errSecDecode)
            }
            let pending = try loadPendingRotation(currentPublicKey: bundle.vaultPublicKey, allowKeychainUI: allowKeychainUI)
            state.withLock { s in
                s.bundle = bundle
                s.publicKey = publicKey
                s.privateKey = nil
                s.pendingBundle = pending?.0
                s.pendingPublicKey = pending?.1
                s.pendingPrivateKey = nil
            }
            Log.vault.info("Vault prepared (hardwareBound: \(bundle.isHardwareBound, privacy: .public), userPresence: \(bundle.requiresUserPresence, privacy: .public), pendingRotation: \(pending != nil, privacy: .public))")
            return
        }

        // First run (or after crypto-shred): create a new vault key pair.
        try? rotationStore.delete()
        let privateKey = Curve25519.KeyAgreement.PrivateKey()
        let bundle = try VaultKeyWrap.makeBundle(
            for: privateKey, requiresUserPresence: newVaultRequiresUserPresence, createdAt: Date(), allowSoftwareFallback: true,
            secureEnclaveAllowed: secureEnclaveAllowed,
            accessibility: secureEnclaveAccessibility
        )
        try persist(bundle, to: primaryStore)
        state.withLock { s in
            let epoch = s.lockEpoch
            s = State()
            s.lockEpoch = epoch
            s.bundle = bundle.withoutRawPrivateKey
            s.publicKey = privateKey.publicKey
            s.privateKey = privateKey
        }
        Log.vault.info("Vault key created (hardwareBound: \(bundle.isHardwareBound, privacy: .public), userPresence: \(bundle.requiresUserPresence, privacy: .public))")
    }

    /// Reads the rotation item (if any). A rotation that was already committed is cleaned up.
    /// A rotation item written by a newer app version is not silently ignored (a later rotation
    /// would overwrite the only copy of a key that records may already be sealed to).
    private func loadPendingRotation(
        currentPublicKey: Data, allowKeychainUI: Bool
    ) throws -> (VaultKeyBundle, Curve25519.KeyAgreement.PublicKey)? {
        guard let pendingData = try rotationStore.read(allowUI: allowKeychainUI) else { return nil }
        let pendingBundle: VaultKeyBundle
        do {
            pendingBundle = try VaultKeyWrap.decode(pendingData).withoutRawPrivateKey
        } catch VaultError.unsupportedVersion {
            throw VaultError.unsupportedVersion
        } catch {
            Log.vault.error("Pending rotation key could not be decoded; ignoring it.")
            return nil
        }
        if pendingBundle.vaultPublicKey == currentPublicKey {
            // The rotation was committed but the marker survived a crash: clean up.
            try? rotationStore.delete()
            return nil
        }
        guard let pendingPublicKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: pendingBundle.vaultPublicKey) else {
            return nil
        }
        return (pendingBundle, pendingPublicKey)
    }

    /// Writes a complete bundle (which may contain a raw private key) and wipes the encoding.
    private func persist(_ bundle: VaultKeyBundle, to store: KeychainStore) throws {
        var encoded = try VaultKeyWrap.encode(bundle)
        defer { encoded.resetBytes(in: 0..<encoded.count) }
        try store.write(encoded)
    }

    /// The complete form of an in-memory bundle: a Keychain-only bundle gets its raw private key
    /// back from the Keychain; Secure Enclave bundles are complete already.
    private func completeBundle(_ bundle: VaultKeyBundle, from store: KeychainStore) throws -> VaultKeyBundle {
        guard bundle.protection == .keychainOnly else { return bundle }
        guard let data = try store.read(allowUI: true) else { throw VaultError.notPrepared }
        let persisted = try VaultKeyWrap.decode(data)
        // The Keychain changed underneath us (erased / rotated by another instance).
        guard persisted.vaultPublicKey == bundle.vaultPublicKey else { throw VaultError.notPrepared }
        return persisted
    }

    // MARK: Lock / unlock

    /// Recovers the private key. Silent unless the vault requires user presence, in which case the
    /// user sees exactly one Touch ID / password prompt. If `lock()` is called while the prompt is
    /// up, the unlock is discarded and throws `.authenticationCancelled`.
    ///
    /// A Keychain-only vault on a Mac with a Secure Enclave is bound to it right after unlocking
    /// (see `bindToSecureEnclaveIfPossible`).
    func unlock(reason: String) async throws {
        try await unlock(reason: reason, bindToSecureEnclave: true)
    }

    /// - Parameter bindToSecureEnclave: `false` skips the Keychain-only → Secure Enclave upgrade
    ///   (self tests use this to exercise `bindToSecureEnclaveIfPossible` on its own).
    func unlock(reason: String, bindToSecureEnclave: Bool) async throws {
        if !isPrepared { try prepare(allowKeychainUI: true) }
        let snapshot = state.withLock { s in (s.bundle, s.pendingBundle, s.privateKey != nil, s.lockEpoch) }
        guard let bundle = snapshot.0 else { throw VaultError.notPrepared }
        if snapshot.2 { return }
        let startEpoch = snapshot.3

        var context: LAContext?
        if bundle.requiresUserPresence {
            context = try await Self.authenticate(reason: reason)
        }
        // The authenticated context must not outlive this unlock.
        defer { context?.invalidate() }

        let privateKey = try VaultKeyWrap.unwrap(try completeBundle(bundle, from: primaryStore), context: context)
        let pendingKey: Curve25519.KeyAgreement.PrivateKey? = snapshot.1.flatMap { pendingBundle in
            do {
                return try VaultKeyWrap.unwrap(try completeBundle(pendingBundle, from: rotationStore), context: context)
            } catch {
                // Vault errors describe the failure without any key material.
                Log.vault.error("Pending rotation key could not be unwrapped: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        if let hook = unlockWillApplyHook.withLock({ $0 }) { hook() }
        let outcome = state.withLock { s -> UnlockOutcome in
            // The vault may have been destroyed or re-keyed while we were authenticating.
            guard s.bundle?.vaultPublicKey == bundle.vaultPublicKey else { return .vaultChanged }
            // …or locked again (sleep / screen lock / idle): the lock wins.
            guard s.lockEpoch == startEpoch else { return .lockedMeanwhile }
            s.privateKey = privateKey
            if let pendingBundle = snapshot.1, s.pendingBundle?.vaultPublicKey == pendingBundle.vaultPublicKey {
                s.pendingPrivateKey = pendingKey
            }
            return .applied
        }
        switch outcome {
        case .applied: break
        case .vaultChanged: throw VaultError.notPrepared
        case .lockedMeanwhile:
            Log.vault.info("Unlock discarded: the vault was locked while authenticating")
            throw VaultError.authenticationCancelled
        }
        Log.vault.info("Vault unlocked")
        if bindToSecureEnclave && !bundle.isHardwareBound && secureEnclaveAvailable {
            upgradeToSecureEnclave(privateKey: privateKey, from: bundle, context: context)
        }
    }

    // MARK: Secure Enclave binding

    /// Minimum time between automatic binding attempts after one failed (Mac still locked).
    static let secureEnclaveRetryInterval: TimeInterval = 60
    private let lastFailedBindingAttempt = OSAllocatedUnfairLock<Date?>(initialState: nil)

    /// Binds a Keychain-only vault to the Secure Enclave outside `unlock`. A vault created while
    /// the Mac was locked (Secure Enclave keys can't be created then) falls back to Keychain-only
    /// protection; without this it would stay that way until the next app launch — with launch at
    /// login, until the next login. Call it when the user unlocks the Mac (screen unlocked /
    /// session became active, with `force`) and from periodic maintenance.
    ///
    /// Silent, and cheap when there is nothing to do: returns at once for unprepared, locked or
    /// already hardware-bound vaults, while a key rotation is pending, without a usable Secure
    /// Enclave, and for vaults that need user presence (the verification unwrap would show a
    /// Touch ID prompt; their next authenticated unlock binds them instead). After a failed
    /// attempt, further attempts wait `secureEnclaveRetryInterval` unless `force` is set.
    ///
    /// Does Secure Enclave and Keychain work (tens of milliseconds): call it off the main thread.
    /// - Returns: whether the vault is hardware-bound afterwards.
    @discardableResult
    func bindToSecureEnclaveIfPossible(force: Bool = false) -> Bool {
        let snapshot = state.withLock { s in (s.bundle, s.privateKey, s.pendingBundle == nil) }
        guard let bundle = snapshot.0 else { return false }
        if bundle.isHardwareBound { return true }
        guard secureEnclaveAvailable, !bundle.requiresUserPresence, let privateKey = snapshot.1, snapshot.2 else {
            return false
        }
        if !force, let last = lastFailedBindingAttempt.withLock({ $0 }),
           Date().timeIntervalSince(last) < Self.secureEnclaveRetryInterval {
            return false
        }
        let bound = upgradeToSecureEnclave(privateKey: privateKey, from: bundle, context: nil)
        lastFailedBindingAttempt.withLock { $0 = bound ? nil : Date() }
        return bound
    }

    /// Re-wraps a Keychain-only vault's private key with a new Secure Enclave key (same vault key,
    /// so no record changes). Silent: creating and wrapping to an SE key needs no authentication;
    /// the verification unwrap uses `context` (the unlock's authenticated context, or `nil` for
    /// vaults without user presence). Failures leave the vault exactly as it was.
    /// - Returns: whether the vault is hardware-bound afterwards.
    @discardableResult
    private func upgradeToSecureEnclave(
        privateKey: Curve25519.KeyAgreement.PrivateKey, from bundle: VaultKeyBundle, context: LAContext?
    ) -> Bool {
        operationLock.lock()
        defer { operationLock.unlock() }
        guard state.withLock({ $0.bundle == bundle && $0.pendingBundle == nil }) else {
            return state.withLock { $0.bundle?.isHardwareBound ?? false }
        }
        do {
            let upgraded = try VaultKeyWrap.makeBundle(
                for: privateKey, requiresUserPresence: bundle.requiresUserPresence, createdAt: bundle.createdAt,
                allowSoftwareFallback: false, accessibility: secureEnclaveAccessibility
            )
            let check = try VaultKeyWrap.unwrap(upgraded, context: context)
            guard check.publicKey.rawRepresentation == bundle.vaultPublicKey else {
                Log.vault.error("Secure Enclave binding skipped: the re-wrapped key did not verify")
                return false
            }
            try persist(upgraded, to: primaryStore)
            let applied = state.withLock { s -> Bool in
                guard s.bundle == bundle else { return false }
                s.bundle = upgraded.withoutRawPrivateKey
                return true
            }
            Log.vault.info("Vault key is now bound to the Secure Enclave")
            return applied
        } catch {
            // Vault errors describe the failure without any key material.
            Log.vault.info("Secure Enclave binding deferred: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Drops the private keys from memory (CryptoKit zeroizes key storage on deallocation) and
    /// cancels any unlock that is still waiting for authentication.
    func lock() {
        let wasUnlocked = state.withLock { s -> Bool in
            let was = s.privateKey != nil
            s.privateKey = nil
            s.pendingPrivateKey = nil
            s.lockEpoch &+= 1
            return was
        }
        if wasUnlocked { Log.vault.info("Vault locked") }
    }

    // MARK: Seal / open

    /// Seals a record to the vault public key. Works while locked.
    /// - Throws: `.notPrepared`, or `POSIXError(.EFBIG)` above `RecordFormat.maximumPayloadBytes`.
    func seal(_ plaintext: Data, kind: RecordKind, id: UUID) throws -> Data {
        let publicKey = try state.withLock { s -> Curve25519.KeyAgreement.PublicKey in
            guard let key = s.publicKey else { throw VaultError.notPrepared }
            return key
        }
        var padded = try RecordFormat.pad(plaintext)
        defer { padded.resetBytes(in: 0..<padded.count) }
        return try Self.sealPadded(padded, to: publicKey, kind: kind, id: id)
    }

    /// Opens a sealed record. Throws `.locked` while locked, `.wrongKind` / `.unsupportedVersion` /
    /// `.corruptRecord` for records that don't belong here or were tampered with.
    func open(_ sealed: Data, kind: RecordKind, id: UUID) throws -> Data {
        let keys = try state.withLock { s -> [Curve25519.KeyAgreement.PrivateKey] in
            guard s.bundle != nil else { throw VaultError.notPrepared }
            guard let key = s.privateKey else { throw VaultError.locked }
            return [key] + (s.pendingPrivateKey.map { [$0] } ?? [])
        }
        let parsed = try RecordFormat.parse(sealed, expectedKind: kind)
        let aad = RecordFormat.associatedData(kind: kind, id: id)
        for key in keys {
            if var padded = try? Self.openPadded(parsed, with: key, aad: aad) {
                defer { padded.resetBytes(in: 0..<padded.count) }
                return try RecordFormat.unpad(padded)
            }
        }
        throw VaultError.corruptRecord
    }

    private static func sealPadded(
        _ padded: Data, to publicKey: Curve25519.KeyAgreement.PublicKey, kind: RecordKind, id: UUID
    ) throws -> Data {
        var sender = try HPKE.Sender(
            recipientKey: publicKey, ciphersuite: .Curve25519_SHA256_ChachaPoly, info: RecordFormat.hpkeInfo
        )
        let ciphertext = try sender.seal(padded, authenticating: RecordFormat.associatedData(kind: kind, id: id))
        return try RecordFormat.assemble(kind: kind, encapsulatedKey: sender.encapsulatedKey, ciphertext: ciphertext)
    }

    private static func openPadded(
        _ parsed: RecordFormat.Parsed, with privateKey: Curve25519.KeyAgreement.PrivateKey, aad: Data
    ) throws -> Data {
        var recipient = try HPKE.Recipient(
            privateKey: privateKey, ciphersuite: .Curve25519_SHA256_ChachaPoly,
            info: RecordFormat.hpkeInfo, encapsulatedKey: parsed.encapsulatedKey
        )
        return try recipient.open(parsed.ciphertext, authenticating: aad)
    }

    // MARK: Touch ID / password

    /// Turns the Touch ID / password requirement on or off. The vault must be unlocked. The user
    /// authenticates first (both directions), then a new Secure Enclave key with the new access
    /// control re-wraps the SAME vault private key — records are not touched. The new wrapping is
    /// verified with the authenticated context before it is persisted, so this can't lock you out.
    func setRequiresUserPresence(_ required: Bool, reason: String) async throws {
        let snapshot = state.withLock { s in (s.bundle, s.privateKey != nil) }
        guard let bundle = snapshot.0 else { throw VaultError.notPrepared }
        guard snapshot.1 else { throw VaultError.locked }
        if bundle.requiresUserPresence == required { return }

        let context = try await Self.authenticate(reason: reason)
        defer { context.invalidate() }
        try applyUserPresenceChange(required, authenticatedContext: context, expectedPublicKey: bundle.vaultPublicKey)
        Log.vault.info("User presence requirement changed (enabled: \(required, privacy: .public))")
    }

    /// Synchronous part of `setRequiresUserPresence` (runs under the operation lock).
    private func applyUserPresenceChange(_ required: Bool, authenticatedContext context: LAContext, expectedPublicKey: Data) throws {
        operationLock.lock()
        defer { operationLock.unlock() }
        let snapshot = state.withLock { s in (s.bundle, s.privateKey, s.pendingBundle, s.pendingPrivateKey) }
        guard let bundle = snapshot.0, bundle.vaultPublicKey == expectedPublicKey else { throw VaultError.notPrepared }
        guard let privateKey = snapshot.1 else { throw VaultError.locked }
        // A pending rotation key that can't be re-wrapped would later be committed with the OLD
        // setting, silently reverting this change. Refuse until the rotation can be completed.
        if snapshot.2 != nil && snapshot.3 == nil {
            throw VaultError.secureEnclave("A key rotation is still pending. Rotate keys again, then change this setting.")
        }
        let newBundle = try VaultKeyWrap.makeBundle(
            for: privateKey, requiresUserPresence: required, createdAt: bundle.createdAt,
            allowSoftwareFallback: !bundle.isHardwareBound, secureEnclaveAllowed: secureEnclaveAllowed,
            accessibility: secureEnclaveAccessibility
        )
        // Prove the new bundle opens with the already-authenticated context (no second prompt).
        let check = try VaultKeyWrap.unwrap(newBundle, context: context)
        guard check.publicKey.rawRepresentation == bundle.vaultPublicKey else {
            throw VaultError.secureEnclave("The re-wrapped key could not be verified.")
        }
        var newPending: VaultKeyBundle?
        if let pendingBundle = snapshot.2, let pendingKey = snapshot.3 {
            newPending = try VaultKeyWrap.makeBundle(
                for: pendingKey, requiresUserPresence: required, createdAt: pendingBundle.createdAt,
                allowSoftwareFallback: !pendingBundle.isHardwareBound, secureEnclaveAllowed: secureEnclaveAllowed,
                accessibility: secureEnclaveAccessibility
            )
        }
        try persist(newBundle, to: primaryStore)
        if let pending = newPending { try persist(pending, to: rotationStore) }
        let committed = newBundle.withoutRawPrivateKey
        let committedPending = newPending?.withoutRawPrivateKey
        state.withLock { s in
            s.bundle = committed
            if let committedPending { s.pendingBundle = committedPending }
        }
    }

    /// One system prompt (Touch ID, Apple Watch or login password).
    static func authenticate(reason: String) async throws -> LAContext {
        let context = LAContext()
        context.localizedReason = reason
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            guard ok else { throw VaultError.authenticationFailed }
        } catch {
            context.invalidate()
            throw VaultErrorMapping.authenticationError(error)
        }
        return context
    }

    // MARK: Crypto-shred

    /// Deletes the Keychain items (which instantly makes every sealed record unreadable) and wipes
    /// the keys from memory. The next `prepare()` creates a brand-new vault key.
    func destroy() throws {
        operationLock.lock()
        defer { operationLock.unlock() }
        var firstError: Error?
        do { try primaryStore.delete() } catch { firstError = error }
        do { try rotationStore.delete() } catch { firstError = firstError ?? error }
        state.withLock { s in
            let epoch = s.lockEpoch &+ 1
            s = State()
            s.lockEpoch = epoch
        }
        if let firstError { throw firstError }
        Log.vault.info("Vault key destroyed")
    }

    // MARK: Key rotation hooks (used by RecordStore.rotateKeys)

    /// Generates the next vault key pair and stores it under the rotation account, keeping the
    /// current key. Idempotent while a rotation is pending. Must be unlocked.
    func beginKeyRotation() throws {
        operationLock.lock()
        defer { operationLock.unlock() }
        let snapshot = state.withLock { s in (s.bundle, s.privateKey != nil, s.pendingBundle, s.pendingPrivateKey != nil) }
        guard let bundle = snapshot.0 else { throw VaultError.notPrepared }
        guard snapshot.1 else { throw VaultError.locked }
        if snapshot.2 != nil {
            guard snapshot.3 else { throw VaultError.secureEnclave("The pending rotation key is unavailable.") }
            return
        }
        let newKey = Curve25519.KeyAgreement.PrivateKey()
        let newBundle = try VaultKeyWrap.makeBundle(
            for: newKey, requiresUserPresence: bundle.requiresUserPresence, createdAt: Date(),
            allowSoftwareFallback: !bundle.isHardwareBound, secureEnclaveAllowed: secureEnclaveAllowed,
            accessibility: secureEnclaveAccessibility
        )
        try persist(newBundle, to: rotationStore)
        let pending = newBundle.withoutRawPrivateKey
        state.withLock { s in
            s.pendingBundle = pending
            s.pendingPublicKey = newKey.publicKey
            s.pendingPrivateKey = newKey
        }
        Log.vault.info("Key rotation started")
    }

    /// Re-seals a record to the pending key. Returns `nil` when the record is already sealed to it.
    /// Throws `.corruptRecord` when neither key opens the record.
    func resealForRotation(_ sealed: Data, kind: RecordKind, id: UUID) throws -> Data? {
        let keys = try state.withLock { s -> (Curve25519.KeyAgreement.PrivateKey, Curve25519.KeyAgreement.PrivateKey, Curve25519.KeyAgreement.PublicKey) in
            guard s.bundle != nil else { throw VaultError.notPrepared }
            guard let current = s.privateKey else { throw VaultError.locked }
            guard s.pendingBundle != nil else { throw VaultError.secureEnclave("No key rotation in progress.") }
            guard let next = s.pendingPrivateKey, let nextPublic = s.pendingPublicKey else {
                throw VaultError.secureEnclave("The pending rotation key is unavailable.")
            }
            return (current, next, nextPublic)
        }
        let parsed = try RecordFormat.parse(sealed, expectedKind: kind)
        let aad = RecordFormat.associatedData(kind: kind, id: id)
        if (try? Self.openPadded(parsed, with: keys.1, aad: aad)) != nil { return nil }
        guard var padded = try? Self.openPadded(parsed, with: keys.0, aad: aad) else { throw VaultError.corruptRecord }
        defer { padded.resetBytes(in: 0..<padded.count) }
        _ = try RecordFormat.unpad(padded) // validate framing before re-sealing
        return try Self.sealPadded(padded, to: keys.2, kind: kind, id: id)
    }

    /// Makes the pending key the vault key (call after every record was re-sealed and swapped in).
    ///
    /// The bundle committed is exactly the one persisted under the rotation account, re-read from
    /// the Keychain: the in-memory copy has no raw private key and must never be written back.
    func commitKeyRotation() throws {
        operationLock.lock()
        defer { operationLock.unlock() }
        let snapshot = state.withLock { s in (s.pendingBundle, s.pendingPublicKey, s.pendingPrivateKey) }
        guard let pendingBundle = snapshot.0, let pendingPublic = snapshot.1 else {
            throw VaultError.secureEnclave("No key rotation in progress.")
        }
        guard let persisted = try rotationStore.read(allowUI: true) else {
            throw VaultError.keychain(errSecItemNotFound)
        }
        let persistedBundle = try VaultKeyWrap.decode(persisted)
        guard persistedBundle.vaultPublicKey == pendingBundle.vaultPublicKey else {
            throw VaultError.keychain(errSecDecode)
        }
        // If the vault was locked meanwhile, the new key simply starts out locked.
        let pendingPrivate = snapshot.2
        try primaryStore.write(persisted)
        // If this delete is lost in a crash, `prepare()` notices that both items hold the same key.
        try? rotationStore.delete()
        let committed = persistedBundle.withoutRawPrivateKey
        state.withLock { s in
            s.bundle = committed
            s.publicKey = pendingPublic
            s.privateKey = pendingPrivate
            s.pendingBundle = nil
            s.pendingPublicKey = nil
            s.pendingPrivateKey = nil
        }
        Log.vault.info("Key rotation committed")
    }

    /// Discards a pending rotation. Only safe while no record has been sealed to the pending key.
    func abandonKeyRotation() {
        operationLock.lock()
        defer { operationLock.unlock() }
        try? rotationStore.delete()
        state.withLock { s in
            s.pendingBundle = nil
            s.pendingPublicKey = nil
            s.pendingPrivateKey = nil
        }
        Log.vault.info("Key rotation abandoned")
    }
}
