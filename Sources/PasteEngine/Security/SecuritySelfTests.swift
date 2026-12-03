import CoreGraphics
import CryptoKit
import Foundation

/// Self tests for the Security module (`PasteEngine --self-test`).
///
/// Safe on a real Mac: uses the Keychain service `app.pasteengine.selftest` and a temporary
/// directory, never prompts (no user-presence unwraps), and removes every Keychain item and file it
/// created — also when a test fails.
enum SecuritySelfTests {
    static let moduleName = "Security"
    static let keychainService = "app.pasteengine.selftest"

    @MainActor
    static func run() async -> [SelfTestResult] {
        let recorder = SecurityTestRecorder()
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PasteEngine-SecuritySelfTest-\(UUID().uuidString)", isDirectory: true)
        let vaultRoot = tempRoot.appendingPathComponent("Vault", isDirectory: true)

        removeTestKeychainItems()
        defer {
            removeTestKeychainItems()
            try? FileManager.default.removeItem(at: tempRoot)
        }

        formatTests(recorder)
        await vaultTests(recorder)
        await storeTests(recorder, root: vaultRoot)
        await hardeningTests(recorder, root: tempRoot.appendingPathComponent("Hardening", isDirectory: true))
        await detectorTests(recorder)
        backupTests(recorder, root: tempRoot.appendingPathComponent("Backups", isDirectory: true))

        // Verify cleanup worked (the defer repeats it; this records the outcome).
        removeTestKeychainItems()
        let leftovers = testKeychainAccounts.compactMap { account in
            (try? KeychainStore(service: keychainService, account: account).read()) ?? nil
        }
        recorder.check("Cleanup removes test Keychain items", leftovers.isEmpty)
        return recorder.results
    }

    /// Account of the Keychain-only test vault (forced software protection on any Mac).
    static let keychainOnlyAccount = "vault-key-v1.keychain-only-selftest"
    /// Account of the Secure Enclave test vault (test ACL while the Mac is locked).
    static let secureEnclaveAccount = "vault-key-v1.secure-enclave-selftest"

    private static var testKeychainAccounts: [String] {
        ["vault-key-v1", keychainOnlyAccount, secureEnclaveAccount].flatMap { [$0, $0 + KeyVault.rotationAccountSuffix] }
    }

    private static func removeTestKeychainItems() {
        for account in testKeychainAccounts {
            try? KeychainStore(service: keychainService, account: account).delete()
        }
    }

    // MARK: - Record format & padding

    @MainActor
    private static func formatTests(_ r: SecurityTestRecorder) {
        let buckets: [(Int, Int)] = [
            (0, 256), (10, 256), (252, 256), (253, 512), (1_000, 1_024), (65_532, 65_536),
            (65_533, 131_072), (200_000, 262_144), (300_000, 327_680),
        ]
        let wrongBuckets = buckets.filter { RecordFormat.bucketSize(forPayloadCount: $0.0) != $0.1 }
        r.check("Padding buckets (pow2 ≥ 256 B, 64 KiB steps above)", wrongBuckets.isEmpty,
                wrongBuckets.map { "\($0.0)→\(RecordFormat.bucketSize(forPayloadCount: $0.0))" }.joined(separator: ", "))

        do {
            let payload = Data((0..<1_000).map { UInt8($0 & 0xFF) })
            let padded = try RecordFormat.pad(payload)
            let roundTrip = try RecordFormat.unpad(padded)
            var tamperedPadding = padded
            tamperedPadding[padded.count - 1] = 1
            var badLength = padded
            badLength[0] = 0xFF
            let rejectsPadding = (try? RecordFormat.unpad(tamperedPadding)) == nil
            let rejectsLength = (try? RecordFormat.unpad(badLength)) == nil
            r.check("Pad/unpad round trip and validation", padded.count == 1_024 && roundTrip == payload && rejectsPadding && rejectsLength)
        } catch {
            r.check("Pad/unpad round trip and validation", false, "\(error)")
        }

        let header = RecordFormat.header(kind: .clip)
        var futureVersion = header + Data([0, 32]) + Data(count: 64)
        futureVersion[4] = 2
        let short = Data("PEV".utf8)
        let badMagic = Data("XXXX".utf8) + Data([1, 1, 0, 32]) + Data(count: 64)
        let results = [
            r.errorMatches(.corruptRecord) { _ = try RecordFormat.parse(short, expectedKind: .clip) },
            r.errorMatches(.corruptRecord) { _ = try RecordFormat.parse(badMagic, expectedKind: .clip) },
            r.errorMatches(.unsupportedVersion) { _ = try RecordFormat.parse(futureVersion, expectedKind: .clip) },
        ]
        r.check("Header parsing rejects short / foreign / future files", results.allSatisfy(\.0), results.map(\.1).filter { !$0.isEmpty }.joined(separator: "; "))
        r.check("RecordKind folder names", RecordKind.allCases.map(\.folderName) == ["clips", "prompts", "blobs", "collections"])

        // Strict parsing (audit): v1 means exactly a 32-byte X25519 `enc`; version 0 is not "newer".
        func record(encLength: Int, version: UInt8 = 1, bodyBytes: Int = 400) -> Data {
            var data = RecordFormat.header(kind: .clip)
            data[4] = version
            data.append(contentsOf: [UInt8(encLength >> 8), UInt8(encLength & 0xFF)])
            data.append(Data(count: bodyBytes))
            return data
        }
        let strict = [
            r.errorMatches(.corruptRecord) { _ = try RecordFormat.parse(record(encLength: 31), expectedKind: .clip) },
            r.errorMatches(.corruptRecord) { _ = try RecordFormat.parse(record(encLength: 33), expectedKind: .clip) },
            r.errorMatches(.corruptRecord) { _ = try RecordFormat.parse(record(encLength: 0xFFFF, bodyBytes: 70_000), expectedKind: .clip) },
            r.errorMatches(.corruptRecord) { _ = try RecordFormat.parse(record(encLength: 32, version: 0), expectedKind: .clip) },
            r.errorMatches(.corruptRecord) { _ = try RecordFormat.parse(record(encLength: 32, bodyBytes: 32 + 100), expectedKind: .clip) },
            r.errorMatches(.corruptRecord) { _ = try RecordFormat.assemble(kind: .clip, encapsulatedKey: Data(count: 33), ciphertext: Data(count: 272)) },
        ]
        let wellFormed = (try? RecordFormat.parse(record(encLength: 32), expectedKind: .clip))?.encapsulatedKey.count == 32
        r.check("Strict parsing: encapsulated key must be 32 B, version 0 / undersized records rejected",
                strict.allSatisfy(\.0) && wellFormed, strict.map(\.1).filter { !$0.isEmpty }.joined(separator: "; "))

        // Canonical padding (audit): a frame bigger than the bucket for its declared length is rejected.
        do {
            let padded = try RecordFormat.pad(Data(repeating: 7, count: 1_000))
            let oversizedFrame = padded + Data(count: padded.count) // 2048-byte frame claiming 1000 bytes
            let rejectsNonCanonical = (try? RecordFormat.unpad(oversizedFrame)) == nil
            var tooBig = false
            do { _ = try RecordFormat.pad(Data(count: RecordFormat.maximumPayloadBytes + 1)) } catch let error as POSIXError {
                tooBig = error.code == .EFBIG
            }
            r.check("Padding is canonical; payloads above \(RecordFormat.maximumPayloadBytes >> 20) MiB are refused (EFBIG)",
                    rejectsNonCanonical && tooBig, "non-canonical rejected: \(rejectsNonCanonical), oversize refused: \(tooBig)")
        } catch {
            r.check("Padding is canonical; payloads above \(RecordFormat.maximumPayloadBytes >> 20) MiB are refused (EFBIG)", false, "\(error)")
        }
    }

    // MARK: - KeyVault

    @MainActor
    private static func vaultTests(_ r: SecurityTestRecorder) async {
        let vault = KeyVault(keychainService: keychainService)
        do {
            try vault.prepare()
        } catch {
            r.check("Vault prepare (create key)", false, "\(error)")
            return
        }
        let status = vault.status
        let fingerprintOK = status.keyFingerprint.range(of: #"^[0-9A-F]{4}(·[0-9A-F]{4}){3}$"#, options: .regularExpression) != nil
        r.check("Vault prepare creates a key", status.isPrepared && status.isUnlocked && fingerprintOK && status.keyCreatedAt != nil,
                "fingerprint \(status.keyFingerprint)")
        r.check("Secure Enclave status reported", true,
                "hardwareBound=\(status.hardwareBound) seAvailable=\(SecureEnclave.isAvailable) screenLocked=\(isScreenLocked()) protection=\"\(status.keyProtectionDescription)\"")

        // Round trips for several sizes.
        let id = UUID()
        let sizes = [0, 1, 10, 200, 252, 253, 1_000, 4_096, 65_532, 65_533, 200_000]
        var failedSizes: [Int] = []
        for size in sizes {
            let plaintext = randomData(size)
            guard let sealed = try? vault.seal(plaintext, kind: .clip, id: id),
                  let opened = try? vault.open(sealed, kind: .clip, id: id), opened == plaintext
            else { failedSizes.append(size); continue }
        }
        r.check("Seal/open round trip (\(sizes.count) sizes, 0 B – 200 KB)", failedSizes.isEmpty, failedSizes.isEmpty ? "" : "failed: \(failedSizes)")

        guard let sample = try? vault.seal(Data("hello vault".utf8), kind: .clip, id: id) else {
            r.check("Seal sample record", false)
            return
        }
        // Tampering anywhere must fail.
        var tamperedCiphertext = sample
        tamperedCiphertext[sample.count - 20] ^= 0x01
        var tamperedTag = sample
        tamperedTag[sample.count - 1] ^= 0x80
        var tamperedEncKey = sample
        tamperedEncKey[10] ^= 0x01
        let tamper = [
            r.errorMatches(.corruptRecord) { _ = try vault.open(tamperedCiphertext, kind: .clip, id: id) },
            r.errorMatches(.corruptRecord) { _ = try vault.open(tamperedTag, kind: .clip, id: id) },
            r.errorMatches(.corruptRecord) { _ = try vault.open(tamperedEncKey, kind: .clip, id: id) },
            r.errorMatches(.corruptRecord) { _ = try vault.open(Data(sample.prefix(sample.count - 1)), kind: .clip, id: id) },
        ]
        r.check("Tampered record (flipped byte / truncated) is rejected", tamper.allSatisfy(\.0), tamper.map(\.1).filter { !$0.isEmpty }.joined(separator: "; "))

        let wrongID = r.errorMatches(.corruptRecord) { _ = try vault.open(sample, kind: .clip, id: UUID()) }
        r.check("Wrong record ID (AAD) is rejected", wrongID.0, wrongID.1)

        let wrongKind = r.errorMatches(.wrongKind) { _ = try vault.open(sample, kind: .prompt, id: id) }
        var relabeled = sample
        relabeled[5] = RecordKind.prompt.rawValue
        let relabeledKind = r.errorMatches(.corruptRecord) { _ = try vault.open(relabeled, kind: .prompt, id: id) }
        r.check("Wrong kind is rejected (header check + AAD binding)", wrongKind.0 && relabeledKind.0, [wrongKind.1, relabeledKind.1].filter { !$0.isEmpty }.joined(separator: "; "))

        if let small = try? vault.seal(randomData(10), kind: .clip, id: id),
           let medium = try? vault.seal(randomData(200), kind: .clip, id: id),
           let large = try? vault.seal(randomData(300), kind: .clip, id: id),
           let again = try? vault.seal(Data("hello vault".utf8), kind: .clip, id: id) {
            r.check("Padding hides length (10 B and 200 B seal to the same size)", small.count == medium.count && large.count > medium.count,
                    "10 B→\(small.count) B, 200 B→\(medium.count) B, 300 B→\(large.count) B")
            r.check("Sealing is randomized (fresh HPKE ephemeral per record)", again != sample)
        } else {
            r.check("Padding hides length (10 B and 200 B seal to the same size)", false, "seal failed")
        }

        // Locked: seal works, open fails.
        vault.lock()
        let sealedWhileLocked = try? vault.seal(Data("captured while locked".utf8), kind: .clip, id: id)
        let openLocked = r.errorMatches(.locked) { _ = try vault.open(sample, kind: .clip, id: id) }
        r.check("Seal works while locked; open throws .locked", !vault.isUnlocked && sealedWhileLocked != nil && openLocked.0, openLocked.1)

        let lockedToggle = await r.errorMatchesAsync(.locked) { try await vault.setRequiresUserPresence(true, reason: "Self test") }
        r.check("Touch ID toggle requires an unlocked vault (no prompt)", lockedToggle.0, lockedToggle.1)

        do {
            try await vault.unlock(reason: "Paste Engine self test")
            let opened = try vault.open(sealedWhileLocked ?? Data(), kind: .clip, id: id)
            r.check("Unlock (silent) opens records sealed while locked", String(decoding: opened, as: UTF8.self) == "captured while locked")
            try await vault.setRequiresUserPresence(false, reason: "Self test") // no-op: already off, must not prompt
        } catch {
            r.check("Unlock (silent) opens records sealed while locked", false, "\(error)")
        }

        // Persistence: a new instance with the same service.
        let second = KeyVault(keychainService: keychainService)
        do {
            try second.prepare()
            let lockedAfterPrepare = !second.isUnlocked
            try await second.unlock(reason: "Paste Engine self test")
            let opened = try second.open(sample, kind: .clip, id: id)
            let crossSealed = try second.seal(Data("from second".utf8), kind: .clip, id: id)
            let crossOpened = try vault.open(crossSealed, kind: .clip, id: id)
            r.check("Persistence: new KeyVault instance prepares, unlocks and opens old records",
                    lockedAfterPrepare && opened == Data("hello vault".utf8) && crossOpened == Data("from second".utf8)
                        && second.status.keyFingerprint == vault.status.keyFingerprint)
        } catch {
            r.check("Persistence: new KeyVault instance prepares, unlocks and opens old records", false, "\(error)")
        }

        // Not prepared.
        let unprepared = KeyVault(keychainService: keychainService + ".unprepared")
        let np1 = r.errorMatches(.notPrepared) { _ = try unprepared.seal(Data([1]), kind: .clip, id: id) }
        let np2 = r.errorMatches(.notPrepared) { _ = try unprepared.open(sample, kind: .clip, id: id) }
        r.check("Unprepared vault throws .notPrepared", np1.0 && np2.0 && unprepared.status == .unprepared, [np1.1, np2.1].filter { !$0.isEmpty }.joined(separator: "; "))

        // Secure Enclave. Production SE keys use a WhenUnlocked ACL, which the Secure Enclave refuses
        // while the screen is locked; in that case the SE code paths are exercised with an
        // AfterFirstUnlock ACL instead (same keys, same wrapping), and the refusal itself is checked.
        let screenLocked = isScreenLocked()
        let productionSEUsable = productionSecureEnclaveUsable()
        let testAccessibility = productionSEUsable ? VaultKeyWrap.defaultAccessibility : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let aclNote = productionSEUsable ? "" : "; Mac locked → AfterFirstUnlock ACL used for this test"
        if SecureEnclave.isAvailable {
            // Key with user presence: create + wrap without any prompt (never unwrap: that would prompt).
            let start = Date()
            do {
                let seKey = try VaultKeyWrap.makeSecureEnclaveKey(requiresUserPresence: true, accessibility: testAccessibility)
                let vaultKey = Curve25519.KeyAgreement.PrivateKey()
                let wrapped = try VaultKeyWrap.wrap(vaultKey, to: seKey.publicKey)
                let bundle = try VaultKeyWrap.makeSecureEnclaveBundle(
                    for: vaultKey, secureEnclaveKey: seKey, requiresUserPresence: true, createdAt: Date()
                )
                let elapsed = Date().timeIntervalSince(start)
                r.check("SE key with .userPresence: created and used for wrapping without a prompt",
                        wrapped.wrapped.count == 12 + 32 + 16 && wrapped.ephemeralPublicKey.count == 65
                            && bundle.protection == .secureEnclave && bundle.requiresUserPresence && elapsed < 5,
                        String(format: "%.0f ms", elapsed * 1_000) + aclNote)
            } catch {
                r.check("SE key with .userPresence: created and used for wrapping without a prompt", false, "\(error)" + aclNote)
            }

            // Full wrap → unwrap through the Secure Enclave (no user presence → no prompt).
            do {
                let seKey = try VaultKeyWrap.makeSecureEnclaveKey(requiresUserPresence: false, accessibility: testAccessibility)
                let vaultKey = Curve25519.KeyAgreement.PrivateKey()
                let publicBefore = vaultKey.publicKey.rawRepresentation
                let rawBefore = Data(Array(vaultKey.rawRepresentation))
                let bundle = try VaultKeyWrap.decode(VaultKeyWrap.encode(VaultKeyWrap.makeSecureEnclaveBundle(
                    for: vaultKey, secureEnclaveKey: seKey, requiresUserPresence: false, createdAt: Date()
                )))
                // Regression: wrapping must not disturb the in-memory key (CryptoKit buffers can alias).
                let keyIntact = vaultKey.publicKey.rawRepresentation == publicBefore
                    && Data(Array(vaultKey.rawRepresentation)) == rawBefore && bundle.vaultPublicKey == publicBefore
                let unwrapped = try VaultKeyWrap.unwrap(bundle, context: nil)
                var tampered = bundle
                tampered.wrappedPrivateKey?[20] ^= 0x01
                let otherSE = try VaultKeyWrap.makeSecureEnclaveKey(requiresUserPresence: false, accessibility: testAccessibility)
                var foreignSE = bundle
                foreignSE.sePrivateKeyBlob = otherSE.dataRepresentation
                var otherEphemeral = bundle
                otherEphemeral.ephemeralPublicKey = P256.KeyAgreement.PrivateKey().publicKey.x963Representation
                let rejects = [tampered, foreignSE, otherEphemeral].allSatisfy { (try? VaultKeyWrap.unwrap($0, context: nil)) == nil }
                r.check("SE wrap → unwrap round trip; tampered / foreign-SE / swapped-ephemeral bundles fail",
                        keyIntact && unwrapped.rawRepresentation == rawBefore && rejects,
                        "key intact: \(keyIntact)" + aclNote)
            } catch {
                r.check("SE wrap → unwrap round trip; tampered / foreign-SE / swapped-ephemeral bundles fail", false, "\(error)" + aclNote)
            }

            // Production ACL: usable while the Mac is unlocked; refused (and clearly mapped) once the
            // keybag locks — which happens some time after the screen locks, not instantly.
            do {
                _ = try VaultKeyWrap.makeSecureEnclaveKey(requiresUserPresence: false)
                r.check("Production SE ACL (WhenUnlockedThisDeviceOnly)", true, "key created; screen locked: \(screenLocked)")
            } catch let error as VaultError {
                r.check("Production SE ACL (WhenUnlockedThisDeviceOnly)",
                        screenLocked && error == .secureEnclave(VaultErrorMapping.macLockedMessage),
                        "screen locked: \(screenLocked); \(error)")
            } catch {
                r.check("Production SE ACL (WhenUnlockedThisDeviceOnly)", false, "\(error)")
            }
        } else {
            r.check("SE key with .userPresence: created and used for wrapping without a prompt", true, "skipped: no Secure Enclave")
        }

        // Bundle serialization & software fallback unwrap.
        do {
            let key = Curve25519.KeyAgreement.PrivateKey()
            let software = VaultKeyBundle(
                formatVersion: 1, protection: .keychainOnly, vaultPublicKey: key.publicKey.rawRepresentation,
                sePrivateKeyBlob: nil, sePublicKey: nil, ephemeralPublicKey: nil, wrappedPrivateKey: nil,
                rawPrivateKey: key.rawRepresentation, requiresUserPresence: false, createdAt: Date()
            )
            let decoded = try VaultKeyWrap.decode(VaultKeyWrap.encode(software))
            let unwrapped = try VaultKeyWrap.unwrap(decoded, context: nil)
            var future = software
            future.formatVersion = 99
            let futureData = try VaultKeyWrap.encode(future)
            let rejectsFuture = r.errorMatches(.unsupportedVersion) { _ = try VaultKeyWrap.decode(futureData) }
            var mismatched = software
            mismatched.vaultPublicKey = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
            let rejectsMismatch = (try? VaultKeyWrap.unwrap(mismatched, context: nil)) == nil
            r.check("Key bundle encode/decode, Keychain-only fallback unwrap, version + key checks",
                    decoded == software && unwrapped.publicKey.rawRepresentation == key.publicKey.rawRepresentation
                        && rejectsFuture.0 && rejectsMismatch, rejectsFuture.1)
        } catch {
            r.check("Key bundle encode/decode, Keychain-only fallback unwrap, version + key checks", false, "\(error)")
        }

        // Leave a clean slate for the next tests.
        try? vault.destroy()
        try? second.destroy()

        // A Keychain-only vault (fallback) is re-bound to the Secure Enclave at the next unlock.
        do {
            let key = Curve25519.KeyAgreement.PrivateKey()
            let software = VaultKeyBundle(
                formatVersion: 1, protection: .keychainOnly, vaultPublicKey: key.publicKey.rawRepresentation,
                sePrivateKeyBlob: nil, sePublicKey: nil, ephemeralPublicKey: nil, wrappedPrivateKey: nil,
                rawPrivateKey: key.rawRepresentation, requiresUserPresence: false, createdAt: Date()
            )
            try KeychainStore(service: keychainService, account: "vault-key-v1").write(VaultKeyWrap.encode(software))
            let upgrading = KeyVault(keychainService: keychainService)
            try upgrading.prepare()
            let before = upgrading.hardwareBound
            try await upgrading.unlock(reason: "Paste Engine self test")
            let after = upgrading.hardwareBound
            let reloaded = KeyVault(keychainService: keychainService)
            try reloaded.prepare()
            try await reloaded.unlock(reason: "Paste Engine self test")
            let sealed = try upgrading.seal(Data("upgrade".utf8), kind: .prompt, id: id)
            let opened = try reloaded.open(sealed, kind: .prompt, id: id)
            // Upgraded whenever the Secure Enclave is usable; if not, it must really be unusable.
            let consistent = after || !productionSecureEnclaveUsable()
            r.check("Keychain-only fallback is upgraded to Secure Enclave binding at unlock when possible",
                    !before && consistent && reloaded.hardwareBound == after && opened == Data("upgrade".utf8)
                        && upgrading.status.keyFingerprint == VaultKeyWrap.fingerprint(ofPublicKey: key.publicKey.rawRepresentation),
                    "hardwareBound \(before) → \(after)")
            try upgrading.destroy()
        } catch {
            r.check("Keychain-only fallback is upgraded to Secure Enclave binding at unlock when possible", false, "\(error)")
        }

        await secureEnclaveBindingTests(r)
    }

    /// `bindToSecureEnclaveIfPossible` on its own (the screen-unlock / maintenance retry), with the
    /// production ACL when usable, else the AfterFirstUnlock test ACL — deterministic either way.
    @MainActor
    private static func secureEnclaveBindingTests(_ r: SecurityTestRecorder) async {
        let name = "Keychain-only vault is bound to the Secure Enclave outside unlock (screen-unlock retry)"
        let productionUsable = productionSecureEnclaveUsable()
        let accessibility = productionUsable ? VaultKeyWrap.defaultAccessibility : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let store = KeychainStore(service: keychainService, account: secureEnclaveAccount)
        func makeVault() -> KeyVault {
            KeyVault(keychainService: keychainService, keychainAccount: secureEnclaveAccount,
                     secureEnclaveAllowed: true, secureEnclaveAccessibility: accessibility)
        }
        let id = UUID()
        do {
            let key = Curve25519.KeyAgreement.PrivateKey()
            let software = VaultKeyBundle(
                formatVersion: 1, protection: .keychainOnly, vaultPublicKey: key.publicKey.rawRepresentation,
                sePrivateKeyBlob: nil, sePublicKey: nil, ephemeralPublicKey: nil, wrappedPrivateKey: nil,
                rawPrivateKey: key.rawRepresentation, requiresUserPresence: false, createdAt: Date()
            )
            try store.write(VaultKeyWrap.encode(software))
            let vault = makeVault()
            try vault.prepare()
            let pending = vault.status
            // Locked: nothing to bind with (and never a prompt).
            let lockedNoOp = !vault.bindToSecureEnclaveIfPossible(force: true) && !vault.hardwareBound
            try await vault.unlock(reason: "Paste Engine self test", bindToSecureEnclave: false)
            let unlockedStillSoftware = !vault.hardwareBound
            let sealed = try vault.seal(Data("bind later".utf8), kind: .clip, id: id)
            let bound = vault.bindToSecureEnclaveIfPossible(force: true)
            let after = vault.status
            let persisted = try VaultKeyWrap.decode(try store.read() ?? Data())
            let reloaded = makeVault()
            try reloaded.prepare()
            try await reloaded.unlock(reason: "Paste Engine self test")
            let opened = try reloaded.open(sealed, kind: .clip, id: id)

            let expected = SecureEnclave.isAvailable
            let statusOK = pending.secureEnclaveAvailable == expected && pending.isSecureEnclaveBindingPending == expected
                && !after.isSecureEnclaveBindingPending && after.keyFingerprint == pending.keyFingerprint
            let persistedOK = persisted.isHardwareBound == expected && (persisted.rawPrivateKey == nil) == expected
            // A vault that may not use the Secure Enclave never reports a pending binding.
            let forcedSoftware = KeyVault(keychainService: keychainService, keychainAccount: keychainOnlyAccount, secureEnclaveAllowed: false)
            let softwareOK = !forcedSoftware.secureEnclaveAvailable && !forcedSoftware.bindToSecureEnclaveIfPossible(force: true)
                && !VaultStatus.unprepared.isSecureEnclaveBindingPending
            let lockedErrorOK = VaultError.secureEnclave(VaultErrorMapping.macLockedMessage).isUnavailableWhileMacLocked
                && !VaultError.locked.isUnavailableWhileMacLocked
            r.check(name,
                    lockedNoOp && unlockedStillSoftware && bound == expected && reloaded.hardwareBound == expected
                        && statusOK && persistedOK && opened == Data("bind later".utf8) && softwareOK && lockedErrorOK,
                    "SE available \(expected); bound \(bound); pending before \(pending.isSecureEnclaveBindingPending) after \(after.isSecureEnclaveBindingPending)"
                        + (productionUsable ? "" : "; Mac locked → AfterFirstUnlock ACL used for this test"))
            try vault.destroy()
        } catch {
            r.check(name, false, "\(error)")
        }
        try? store.delete()
    }

    // MARK: - RecordStore

    @MainActor
    private static func storeTests(_ r: SecurityTestRecorder, root: URL) async {
        let vault = KeyVault(keychainService: keychainService)
        do { try vault.prepare() } catch {
            r.check("Store setup", false, "\(error)")
            return
        }
        let store = RecordStore(vault: vault, rootDirectory: root)
        let fm = FileManager.default

        // Layout
        let folderModes = RecordKind.allCases.map { posixMode(root.appendingPathComponent($0.folderName).path) }
        let excluded = (try? root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) ?? nil
        r.check("Vault folders are 0700 and excluded from backup",
                folderModes.allSatisfy { $0 == 0o700 } && posixMode(root.path) == 0o700 && excluded == true,
                "modes \(folderModes.map { String($0 ?? 0, radix: 8) }) excluded=\(String(describing: excluded))")

        // Save / load
        let collection = PromptCollection(name: "Self Test", systemImage: "testtube.2", color: .teal)
        let prompts = (0..<5).map { i in
            Prompt(title: "Prompt \(i)", body: "Summarize {{clipboard}} in \(i + 1) bullet points.", collectionID: collection.id, tags: ["test"], useCount: i)
        }
        let clips = (0..<8).map { i in
            ClipItem(contentType: .text, category: .plain, text: "Clip number \(i) " + String(repeating: "·", count: i * 40),
                     sourceBundleID: "com.apple.TextEdit", contentHash: "hash-\(i)")
        }
        let blobID = UUID()
        let blob = randomData(300_000)
        do {
            for prompt in prompts { try await store.save(prompt, kind: .prompt, id: prompt.id) }
            for clip in clips { try await store.save(clip, kind: .clip, id: clip.id) }
            try await store.save(collection, kind: .collection, id: collection.id)
            try await store.saveBlob(blob, id: blobID)

            let loadedPrompt = try await store.load(Prompt.self, kind: .prompt, id: prompts[2].id)
            let loadedBlob = try await store.loadBlob(id: blobID)
            let allPrompts = try await store.loadAll(Prompt.self, kind: .prompt)
            let allClips = try await store.loadAll(ClipItem.self, kind: .clip)
            let allCollections = try await store.loadAll(PromptCollection.self, kind: .collection)
            r.check("RecordStore save/load/loadAll (prompts, clips, collections)",
                    loadedPrompt == prompts[2] && allPrompts.failures == 0 && Set(allPrompts.items) == Set(prompts)
                        && Set(allClips.items) == Set(clips) && allCollections.items == [collection])
            let blobSize = (try? fm.attributesOfItem(atPath: store.fileURL(kind: .blob, id: blobID).path)[.size] as? Int) ?? -1
            r.check("RecordStore blob round trip (300 KB, bucketed on disk)", loadedBlob == blob && blobSize == 8 + 32 + 327_680 + 16,
                    "file \(blobSize) B")
        } catch {
            r.check("RecordStore save/load/loadAll (prompts, clips, collections)", false, "\(error)")
        }

        // Permissions and dates
        let clipURL = store.fileURL(kind: .clip, id: clips[0].id)
        let attributes = (try? fm.attributesOfItem(atPath: clipURL.path)) ?? [:]
        let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
        let created = (attributes[.creationDate] as? Date)?.timeIntervalSinceReferenceDate ?? -1
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? -1
        let folderModified = ((try? fm.attributesOfItem(atPath: store.folderURL(for: .clip).path))?[.modificationDate] as? Date)?
            .timeIntervalSinceReferenceDate ?? -1
        r.check("Record files are 0600 with dates normalized to 2001-01-01",
                mode == 0o600 && abs(created) < 1 && abs(modified) < 1 && abs(folderModified) < 1,
                "mode \(String(mode, radix: 8)) created \(created) modified \(modified) folder \(folderModified)")
        let noTempFiles = RecordKind.allCases.allSatisfy { kind in
            RecordStoreFiles.fileNames(in: store.folderURL(for: kind)).allSatisfy { $0.hasSuffix(".pev") }
        }
        r.check("Atomic writes leave no temp files", noTempFiles)

        // Corrupt file & swapped record are counted, not thrown.
        let corruptID = UUID()
        let swappedID = UUID()
        do {
            try RecordStoreFiles.atomicWrite(Data("definitely not a vault record".utf8), to: store.fileURL(kind: .clip, id: corruptID))
            try RecordStoreFiles.atomicWrite(Data(contentsOf: clipURL), to: store.fileURL(kind: .clip, id: swappedID))
            let all = try await store.loadAll(ClipItem.self, kind: .clip)
            let swappedLoad = await r.errorMatchesAsync(.corruptRecord) { _ = try await store.load(ClipItem.self, kind: .clip, id: swappedID) }
            r.check("Corrupt / swapped files are skipped and counted by loadAll", all.items.count == clips.count && all.failures == 2 && swappedLoad.0,
                    "items \(all.items.count) failures \(all.failures)" + (swappedLoad.1.isEmpty ? "" : "; \(swappedLoad.1)"))
            await store.delete(kind: .clip, id: swappedID)
        } catch {
            r.check("Corrupt / swapped files are skipped and counted by loadAll", false, "\(error)")
        }

        // Delete & inventory
        let throwaway = Prompt(title: "Delete me", body: "x")
        do {
            try await store.save(throwaway, kind: .prompt, id: throwaway.id)
            let before = await store.recordIDs(kind: .prompt)
            await store.delete(kind: .prompt, id: throwaway.id)
            await store.delete(kind: .prompt, id: UUID()) // missing file is fine
            let after = await store.recordIDs(kind: .prompt)
            let bytes = await store.storageBytes()
            r.check("Delete removes the record; recordIDs and storageBytes are consistent",
                    before.contains(throwaway.id) && !after.contains(throwaway.id) && after.count == prompts.count && bytes > 300_000,
                    "\(bytes) bytes")
        } catch {
            r.check("Delete removes the record; recordIDs and storageBytes are consistent", false, "\(error)")
        }

        // Locked store
        vault.lock()
        let lockedLoadAll = await r.errorMatchesAsync(.locked) { _ = try await store.loadAll(Prompt.self, kind: .prompt) }
        let lockedLoad = await r.errorMatchesAsync(.locked) { _ = try await store.load(Prompt.self, kind: .prompt, id: prompts[0].id) }
        let lockedRotate = await r.errorMatchesAsync(.locked) { try await store.rotateKeys() }
        let lockedCapture = Prompt(title: "Captured while locked", body: "y")
        var savedWhileLocked = true
        do { try await store.save(lockedCapture, kind: .prompt, id: lockedCapture.id) } catch { savedWhileLocked = false }
        r.check("Locked store: save works, load/loadAll/rotate throw .locked",
                lockedLoadAll.0 && lockedLoad.0 && lockedRotate.0 && savedWhileLocked,
                [lockedLoadAll.1, lockedLoad.1, lockedRotate.1].filter { !$0.isEmpty }.joined(separator: "; "))
        do { try await vault.unlock(reason: "Paste Engine self test") } catch {
            r.check("Unlock after lock", false, "\(error)")
            return
        }
        let expectedPrompts = Set(prompts + [lockedCapture])

        // Rotation
        let oldFingerprint = vault.status.keyFingerprint
        let snapshot = Dictionary(uniqueKeysWithValues: RecordKind.allCases.flatMap { kind in
            RecordStoreFiles.fileNames(in: store.folderURL(for: kind)).map { name in
                ("\(kind.folderName)/\(name)", (try? Data(contentsOf: store.folderURL(for: kind).appendingPathComponent(name))) ?? Data())
            }
        })
        do {
            try await store.rotateKeys()
            let newFingerprint = vault.status.keyFingerprint
            var unchanged: [String] = []
            for (path, bytes) in snapshot where !path.contains(corruptID.uuidString) {
                let current = (try? Data(contentsOf: root.appendingPathComponent(path))) ?? Data()
                if current == bytes { unchanged.append(path) }
            }
            let allPrompts = try await store.loadAll(Prompt.self, kind: .prompt)
            let allClips = try await store.loadAll(ClipItem.self, kind: .clip)
            let loadedBlob = try await store.loadBlob(id: blobID)
            let fresh = KeyVault(keychainService: keychainService)
            try fresh.prepare()
            try await fresh.unlock(reason: "Paste Engine self test")
            let freshStore = RecordStore(vault: fresh, rootDirectory: root)
            let freshPrompts = try await freshStore.loadAll(Prompt.self, kind: .prompt)
            r.check("rotateKeys re-seals everything, changes ciphertext + fingerprint, persists the new key",
                    newFingerprint != oldFingerprint && unchanged.isEmpty && Set(allPrompts.items) == expectedPrompts
                        && allClips.items.count == clips.count && allClips.failures == 1 && loadedBlob == blob
                        && Set(freshPrompts.items) == expectedPrompts && !fresh.hasPendingRotation && !vault.hasPendingRotation
                        && fresh.status.keyFingerprint == newFingerprint,
                    "\(oldFingerprint) → \(newFingerprint); unchanged files: \(unchanged.count)")
        } catch {
            r.check("rotateKeys re-seals everything, changes ciphertext + fingerprint, persists the new key", false, "\(error)")
        }

        // Interrupted rotation: half the records re-sealed, then the app "crashes".
        var activeVault = vault
        var activeStore = store
        do {
            let beforeFingerprint = vault.status.keyFingerprint
            try vault.beginKeyRotation()
            let clipIDs = await store.recordIDs(kind: .clip).filter { $0 != corruptID }
            for clipID in clipIDs.prefix(clipIDs.count / 2) {
                let url = store.fileURL(kind: .clip, id: clipID)
                if let resealed = try vault.resealForRotation(try Data(contentsOf: url), kind: .clip, id: clipID) {
                    try RecordStoreFiles.atomicWrite(resealed, to: url)
                }
            }
            // Leave a half-staged temp file behind, as a crash would.
            try RecordStoreFiles.atomicWrite(Data([0, 1, 2]), to: store.fileURL(kind: .clip, id: clipIDs[0]).appendingPathExtension("rekey"))

            let restarted = KeyVault(keychainService: keychainService)
            try restarted.prepare()
            let sawPending = restarted.hasPendingRotation
            try await restarted.unlock(reason: "Paste Engine self test")
            let restartedStore = RecordStore(vault: restarted, rootDirectory: root)
            let tempCleaned = !RecordStoreFiles.fileNames(in: restartedStore.folderURL(for: .clip)).contains { $0.hasSuffix(".rekey") }
            var mixedReadable = true
            for clipID in clipIDs {
                if (try? await restartedStore.load(ClipItem.self, kind: .clip, id: clipID)) == nil { mixedReadable = false }
            }
            let resumed = try await restartedStore.loadAll(ClipItem.self, kind: .clip)
            let prompts2 = try await restartedStore.loadAll(Prompt.self, kind: .prompt)
            let after = KeyVault(keychainService: keychainService)
            try after.prepare()
            r.check("Interrupted rotation: every record stays readable, rotation resumes and commits",
                    sawPending && tempCleaned && mixedReadable && resumed.items.count == clips.count && resumed.failures == 1
                        && Set(prompts2.items) == expectedPrompts && !restarted.hasPendingRotation && !after.hasPendingRotation
                        && restarted.status.keyFingerprint != beforeFingerprint
                        && after.status.keyFingerprint == restarted.status.keyFingerprint,
                    "pending=\(sawPending) temp cleaned=\(tempCleaned) mixed readable=\(mixedReadable)")
            activeVault = restarted
            activeStore = restartedStore
        } catch {
            r.check("Interrupted rotation: every record stays readable, rotation resumes and commits", false, "\(error)")
        }

        // Crypto-shred
        do {
            let shredID = UUID()
            let oldSealed = try activeVault.seal(Data("secret".utf8), kind: .clip, id: shredID)
            let oldFingerprint = activeVault.status.keyFingerprint
            try await activeStore.destroyVault()
            let gone = (try KeychainStore(service: keychainService, account: "vault-key-v1").read()) == nil
            var remaining = 0
            for kind in RecordKind.allCases { remaining += await activeStore.recordIDs(kind: kind).count }
            let foldersRecreated = RecordKind.allCases.allSatisfy { fm.fileExists(atPath: activeStore.folderURL(for: $0).path) }
            let unpreparedAfter = !activeVault.isPrepared
            try activeVault.prepare()
            let newFingerprint = activeVault.status.keyFingerprint
            let unreadable = r.errorMatches(.corruptRecord) { _ = try activeVault.open(oldSealed, kind: .clip, id: shredID) }
            r.check("destroyVault: Keychain item + files gone, old ciphertext unreadable, fresh key on next prepare",
                    gone && remaining == 0 && foldersRecreated && unpreparedAfter && newFingerprint != oldFingerprint && unreadable.0,
                    unreadable.1)
            try activeVault.destroy()
        } catch {
            r.check("destroyVault: Keychain item + files gone, old ciphertext unreadable, fresh key on next prepare", false, "\(error)")
        }
    }

    // MARK: - Audit hardening

    @MainActor
    private static func hardeningTests(_ r: SecurityTestRecorder, root: URL) async {
        let fm = FileManager.default
        let id = UUID()

        // 1. Keychain-only vault: a locked vault keeps NO raw private key in memory; unlock re-reads
        //    it from the Keychain; rotation commits a bundle that still carries the raw key.
        let softwareRoot = root.appendingPathComponent("KeychainOnly", isDirectory: true)
        let software = KeyVault(keychainService: keychainService, keychainAccount: keychainOnlyAccount, secureEnclaveAllowed: false)
        do {
            try software.prepare()
            let fresh = software.isUnlocked && !software.hardwareBound && !software.bundlesInMemoryContainRawPrivateKey
            let sealed = try software.seal(Data("software vault".utf8), kind: .clip, id: id)
            software.lock()
            let lockedClean = !software.isUnlocked && !software.bundlesInMemoryContainRawPrivateKey
            let lockedOpen = r.errorMatches(.locked) { _ = try software.open(sealed, kind: .clip, id: id) }
            try await software.unlock(reason: "Paste Engine self test")
            let reopened = try software.open(sealed, kind: .clip, id: id) == Data("software vault".utf8)

            let reloaded = KeyVault(keychainService: keychainService, keychainAccount: keychainOnlyAccount, secureEnclaveAllowed: false)
            try reloaded.prepare()
            let reloadedClean = !reloaded.isUnlocked && !reloaded.bundlesInMemoryContainRawPrivateKey
            try await reloaded.unlock(reason: "Paste Engine self test")
            let crossOpen = try reloaded.open(sealed, kind: .clip, id: id) == Data("software vault".utf8)
            r.check("Keychain-only vault: no raw private key in memory (fresh / locked / reloaded); unlock re-reads it",
                    fresh && lockedClean && lockedOpen.0 && reopened && reloadedClean && crossOpen,
                    "fresh \(fresh) locked \(lockedClean) reopened \(reopened) reloaded \(reloadedClean) cross \(crossOpen)")

            // Rotation with Keychain-only bundles (the commit must persist the complete bundle).
            let store = RecordStore(vault: software, rootDirectory: softwareRoot)
            let prompts = (0..<6).map { Prompt(title: "KC \($0)", body: "body \($0)") }
            for prompt in prompts { try await store.save(prompt, kind: .prompt, id: prompt.id) }
            let before = software.status.keyFingerprint
            try await store.rotateKeys()
            let rotatedClean = !software.bundlesInMemoryContainRawPrivateKey && !software.hasPendingRotation

            // Interrupted rotation, then a "restart": the pending raw key must come back from the Keychain.
            try software.beginKeyRotation()
            let half = prompts.prefix(3)
            for prompt in half {
                let url = store.fileURL(kind: .prompt, id: prompt.id)
                if let resealed = try software.resealForRotation(try Data(contentsOf: url), kind: .prompt, id: prompt.id) {
                    try RecordStoreFiles.atomicWrite(resealed, to: url)
                }
            }
            let restarted = KeyVault(keychainService: keychainService, keychainAccount: keychainOnlyAccount, secureEnclaveAllowed: false)
            try restarted.prepare()
            let pendingClean = restarted.hasPendingRotation && !restarted.bundlesInMemoryContainRawPrivateKey
            try await restarted.unlock(reason: "Paste Engine self test")
            let canResume = restarted.canResumeRotation
            let restartedStore = RecordStore(vault: restarted, rootDirectory: softwareRoot)
            let resumed = try await restartedStore.loadAll(Prompt.self, kind: .prompt)

            let final = KeyVault(keychainService: keychainService, keychainAccount: keychainOnlyAccount, secureEnclaveAllowed: false)
            try final.prepare()
            try await final.unlock(reason: "Paste Engine self test")
            let finalAll = try await RecordStore(vault: final, rootDirectory: softwareRoot).loadAll(Prompt.self, kind: .prompt)
            r.check("Keychain-only rotation (incl. interrupted + restart) commits a usable key; nothing lost",
                    rotatedClean && pendingClean && canResume && Set(resumed.items) == Set(prompts) && resumed.failures == 0
                        && Set(finalAll.items) == Set(prompts) && finalAll.failures == 0 && !final.hasPendingRotation
                        && final.status.keyFingerprint != before && !final.bundlesInMemoryContainRawPrivateKey,
                    "pending clean \(pendingClean) resumable \(canResume) final items \(finalAll.items.count) failures \(finalAll.failures)")
            try await restartedStore.destroyVault()
        } catch {
            r.check("Keychain-only vault / rotation hardening", false, "\(error)")
        }
        try? software.destroy()

        // 1b. The same flows with a Secure Enclave-bound vault (production ACL when usable, else the
        //     AfterFirstUnlock test ACL), so rotation / restart / commit run through the SE path
        //     whatever the lock state of this Mac.
        if SecureEnclave.isAvailable {
            let productionUsable = productionSecureEnclaveUsable()
            let accessibility = productionUsable ? VaultKeyWrap.defaultAccessibility : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let seRoot = root.appendingPathComponent("SecureEnclave", isDirectory: true)
            func makeSEVault() -> KeyVault {
                KeyVault(keychainService: keychainService, keychainAccount: secureEnclaveAccount,
                         secureEnclaveAllowed: true, secureEnclaveAccessibility: accessibility)
            }
            let seVault = makeSEVault()
            do {
                try seVault.prepare()
                let store = RecordStore(vault: seVault, rootDirectory: seRoot)
                let clips = (0..<8).map { ClipItem(contentType: .text, category: .plain, text: "SE \($0)", contentHash: "se\($0)") }
                for clip in clips { try await store.save(clip, kind: .clip, id: clip.id) }
                let before = seVault.status.keyFingerprint
                try await store.rotateKeys()
                try seVault.beginKeyRotation()
                for clip in clips.prefix(4) {
                    let url = store.fileURL(kind: .clip, id: clip.id)
                    if let resealed = try seVault.resealForRotation(try Data(contentsOf: url), kind: .clip, id: clip.id) {
                        try RecordStoreFiles.atomicWrite(resealed, to: url)
                    }
                }
                let restarted = makeSEVault()
                try restarted.prepare()
                seVault.lock()
                try await restarted.unlock(reason: "Paste Engine self test")
                let resumed = try await RecordStore(vault: restarted, rootDirectory: seRoot).loadAll(ClipItem.self, kind: .clip)
                let final = makeSEVault()
                try final.prepare()
                try await final.unlock(reason: "Paste Engine self test")
                let finalAll = try await RecordStore(vault: final, rootDirectory: seRoot).loadAll(ClipItem.self, kind: .clip)
                r.check("Secure Enclave vault: rotation + interrupted rotation + restart commit, nothing lost",
                        seVault.hardwareBound && final.hardwareBound && Set(resumed.items) == Set(clips) && resumed.failures == 0
                            && Set(finalAll.items) == Set(clips) && finalAll.failures == 0 && !final.hasPendingRotation
                            && final.status.keyFingerprint != before,
                        "hardwareBound \(final.hardwareBound); items \(finalAll.items.count) failures \(finalAll.failures)"
                            + (productionUsable ? "" : "; Mac locked → AfterFirstUnlock ACL used for this test"))
                try await RecordStore(vault: final, rootDirectory: seRoot).destroyVault()
            } catch {
                r.check("Secure Enclave vault: rotation + interrupted rotation + restart commit, nothing lost", false, "\(error)")
            }
            try? seVault.destroy()
        }

        // 2. lock() while an unlock is still in flight (e.g. sleep during the Touch ID prompt) wins.
        let racing = KeyVault(keychainService: keychainService)
        do {
            try racing.prepare()
            racing.lock()
            racing.setUnlockWillApplyHook { [racing] in racing.lock() }
            let discarded = await r.errorMatchesAsync(.authenticationCancelled) { try await racing.unlock(reason: "Paste Engine self test") }
            let stillLocked = !racing.isUnlocked
            racing.setUnlockWillApplyHook(nil)
            try await racing.unlock(reason: "Paste Engine self test")
            r.check("lock() during an in-flight unlock wins (unlock discarded, vault stays locked)",
                    discarded.0 && stillLocked && racing.isUnlocked, discarded.1)
        } catch {
            r.check("lock() during an in-flight unlock wins (unlock discarded, vault stays locked)", false, "\(error)")
        }

        // 3. Defensive reads: oversized / symlinked / FIFO / non-canonical files are skipped quickly.
        let storeRoot = root.appendingPathComponent("Store", isDirectory: true)
        let store = RecordStore(vault: racing, rootDirectory: storeRoot)
        do {
            let good = Prompt(title: "Good", body: "kept")
            try await store.save(good, kind: .prompt, id: good.id)
            // Oversized (sparse, no disk use) record file.
            let hugeURL = store.fileURL(kind: .prompt, id: UUID())
            let fd = open(hugeURL.path, O_CREAT | O_WRONLY, 0o600)
            _ = ftruncate(fd, off_t(RecordFormat.maximumRecordFileBytes + 1))
            close(fd)
            // A symlink to a genuine copy of a record that lives OUTSIDE the vault.
            let outside = root.appendingPathComponent("Outside", isDirectory: true)
            try fm.createDirectory(at: outside, withIntermediateDirectories: true)
            let linked = Prompt(title: "Linked", body: "outside")
            try await store.save(linked, kind: .prompt, id: linked.id)
            let linkedURL = store.fileURL(kind: .prompt, id: linked.id)
            let outsideCopy = outside.appendingPathComponent(linkedURL.lastPathComponent)
            try fm.moveItem(at: linkedURL, to: outsideCopy)
            try fm.createSymbolicLink(at: linkedURL, withDestinationURL: outsideCopy)
            // A FIFO (would block a naive reader forever).
            mkfifo(store.fileURL(kind: .prompt, id: UUID()).path, 0o600)
            // A valid record under a non-canonical (lowercase) name.
            let lower = Prompt(title: "Lowercase", body: "name")
            try await store.save(lower, kind: .prompt, id: lower.id)
            let canonical = store.fileURL(kind: .prompt, id: lower.id)
            try fm.moveItem(at: canonical, to: canonical.deletingLastPathComponent().appendingPathComponent(canonical.lastPathComponent.lowercased()))

            let start = Date()
            let all = try await store.loadAll(Prompt.self, kind: .prompt)
            let elapsed = Date().timeIntervalSince(start)
            let ids = await store.recordIDs(kind: .prompt)
            let symlinkRefused: Bool
            do { _ = try await store.load(Prompt.self, kind: .prompt, id: linked.id); symlinkRefused = false } catch { symlinkRefused = true }
            r.check("Defensive reads: oversized / symlinked / FIFO records skipped, lowercase names ignored",
                    all.items == [good] && all.failures == 3 && symlinkRefused && !ids.contains(lower.id) && elapsed < 1,
                    "items \(all.items.count) failures \(all.failures) symlink refused \(symlinkRefused) in \(String(format: "%.0f ms", elapsed * 1_000))")
        } catch {
            r.check("Defensive reads: oversized / symlinked / FIFO records skipped, lowercase names ignored", false, "\(error)")
        }

        // 4. A kind folder replaced by a symlink is refused (records can't be redirected elsewhere).
        do {
            let redirectedRoot = root.appendingPathComponent("Redirected", isDirectory: true)
            let target = root.appendingPathComponent("RedirectTarget", isDirectory: true)
            try fm.createDirectory(at: redirectedRoot, withIntermediateDirectories: true)
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: redirectedRoot.appendingPathComponent(RecordKind.clip.folderName), withDestinationURL: target)
            let redirected = RecordStore(vault: racing, rootDirectory: redirectedRoot)
            var refused = false
            do {
                try await redirected.save(Prompt(title: "x", body: "y"), kind: .clip, id: UUID())
            } catch {
                refused = true
            }
            let leaked = RecordStoreFiles.fileNames(in: target)
            r.check("Symlinked kind folder is refused (nothing written through it)", refused && leaked.isEmpty, "files in target: \(leaked.count)")
        } catch {
            r.check("Symlinked kind folder is refused (nothing written through it)", false, "\(error)")
        }

        // 5. Two RecordStore instances on one root: saves racing a rotation are never lost.
        do {
            let sharedRoot = root.appendingPathComponent("Shared", isDirectory: true)
            let rotating = RecordStore(vault: racing, rootDirectory: sharedRoot)
            let writing = RecordStore(vault: racing, rootDirectory: sharedRoot)
            let existing = (0..<120).map { ClipItem(contentType: .text, category: .plain, text: "existing \($0)", contentHash: "e\($0)") }
            for clip in existing { try await rotating.save(clip, kind: .clip, id: clip.id) }
            let incoming = (0..<120).map { ClipItem(contentType: .text, category: .plain, text: "incoming \($0)", contentHash: "i\($0)") }
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await rotating.rotateKeys() }
                group.addTask {
                    for clip in incoming { try await writing.save(clip, kind: .clip, id: clip.id) }
                }
                try await group.waitForAll()
            }
            let verifier = KeyVault(keychainService: keychainService)
            try verifier.prepare()
            try await verifier.unlock(reason: "Paste Engine self test")
            let all = try await RecordStore(vault: verifier, rootDirectory: sharedRoot).loadAll(ClipItem.self, kind: .clip)
            r.check("Second RecordStore saving during a rotation loses nothing (per-root lock)",
                    all.failures == 0 && all.items.count == existing.count + incoming.count,
                    "items \(all.items.count)/\(existing.count + incoming.count) failures \(all.failures)")
            // Durability primitive used before the rotation commit.
            try RecordStoreFiles.flushToPermanentStorage(rotating.folderURL(for: .clip))
        } catch {
            r.check("Second RecordStore saving during a rotation loses nothing (per-root lock)", false, "\(error)")
        }
        try? racing.destroy()
    }

    // MARK: - SensitiveDetector

    @MainActor
    private static func detectorTests(_ r: SecurityTestRecorder) async {
        let b64 = { (n: Int) -> String in randomData(n).base64EncodedString() }
        let pemBody = (0..<4).map { _ in String(b64(48).prefix(64)) }.joined(separator: "\n")
        func pem(_ label: String) -> String { "-----BEGIN \(label)-----\n\(pemBody)\n-----END \(label)-----\n" }
        let alnum = "A1b2C3d4E5f6G7h8J9k0L1m2N3p4Q5r6S7t8U9v0W1x2Y3z4"
        func token(_ n: Int) -> String { String(String(repeating: alnum, count: n / alnum.count + 1).prefix(n)) }
        func base64url(_ json: String) -> String {
            Data(json.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        let jwt = base64url(#"{"alg":"HS256","typ":"JWT"}"#) + "." + base64url(#"{"sub":"1234567890","name":"Self Test","iat":1516239022}"#)
            + "." + token(43).replacingOccurrences(of: "A", with: "_")
        let filler = String(repeating: "Lorem ipsum dolor sit amet, consectetur adipiscing elit. ", count: 300) // ~17 KB

        let positives: [(String, SensitiveKind, String)] = [
            ("PEM RSA", .privateKey, pem("RSA PRIVATE KEY")),
            ("PEM OpenSSH", .privateKey, pem("OPENSSH PRIVATE KEY")),
            ("PEM EC", .privateKey, pem("EC PRIVATE KEY")),
            ("PEM PKCS#8 encrypted", .privateKey, pem("ENCRYPTED PRIVATE KEY")),
            ("PGP private key block", .privateKey, pem("PGP PRIVATE KEY BLOCK")),
            ("PEM inside >10 KB text", .privateKey, filler + "\n" + pem("PRIVATE KEY") + filler),
            ("Anthropic", .apiKey, "sk-ant-api03-" + token(93)),
            ("OpenAI project", .apiKey, "sk-proj-" + token(64)),
            ("OpenAI legacy", .apiKey, "sk-" + token(48)),
            ("AWS AKIA", .apiKey, "AKIAIOSFODNN7EXAMPLE"),
            ("AWS ASIA", .apiKey, "ASIAY34FZKBOKMUTVV7A"),
            ("Google API key", .apiKey, "AIza" + token(35)),
            ("Stripe secret", .apiKey, "sk_live_" + token(24)),
            ("SendGrid", .apiKey, "SG." + token(22) + "." + token(43)),
            // Built at runtime so secret scanners (e.g. GitHub push protection) don't flag the fixture.
            ("Twilio", .apiKey, "SK" + String(repeating: "0123456789abcdef", count: 2)),
            (".env line", .apiKey, "# config\nOPENAI_API_KEY=sk-proj-" + token(48) + "\nDEBUG=true"),
            ("GitHub classic", .accessToken, "ghp_" + token(36)),
            ("GitHub fine-grained", .accessToken, "github_pat_" + token(22) + "_" + token(59)),
            ("GitLab", .accessToken, "glpat-" + token(20)),
            ("Slack bot", .accessToken, "xoxb-123456789012-1234567890123-" + token(24)),
            ("npm", .accessToken, "npm_" + token(36)),
            ("Hugging Face", .accessToken, "hf_" + token(34)),
            ("Bearer header", .accessToken, "Authorization: Bearer " + token(40)),
            ("JWT", .jwt, jwt),
            ("JWT in header", .jwt, "curl -H \"Authorization: Bearer \(jwt)\" https://api.example.com"),
            ("Visa", .creditCard, "4111 1111 1111 1111"),
            ("Mastercard", .creditCard, "5555-5555-5555-4444"),
            ("Mastercard 2-series", .creditCard, "2223003122003222"),
            ("Amex", .creditCard, "378282246310005"),
            ("Discover", .creditCard, "6011 1111 1111 1117"),
            ("JCB", .creditCard, "3530 1113 3330 0000"),
            ("IBAN DE", .iban, "DE89 3704 0044 0532 0130 00"),
            ("IBAN GB", .iban, "GB82 WEST 1234 5698 7654 32"),
            ("IBAN labelled FR", .iban, "IBAN: FR14 2004 1010 0505 0001 3M02 606"),
            ("IBAN compact NL", .iban, "NL91ABNA0417164300"),
            ("OTP 6 digits", .oneTimeCode, "482913"),
            ("OTP spaced", .oneTimeCode, " 482 913 "),
            ("OTP dashed", .oneTimeCode, "482-913"),
            ("Password symbols", .password, "Xk9#mQ2$vLp7"),
            ("Password troubador", .password, "Tr0ub4dor&3xyz"),
            ("Password generated", .password, "pV7!rT2@qL9#wZ"),
            ("Apple generated password", .password, "cuvxeb-9gyrqi-Fadfov"),
            ("Password assignment", .password, "DB_PASSWORD=zH4%nB8^kD1&"),
            ("DB URL with password", .password, "postgres://admin:S3cr3t-Pa55@db.internal.example.com:5432/app"),
            // Added by the security audit (previously missed).
            ("GCP service-account JSON (escaped \\n PEM)", .privateKey,
             "{\n  \"type\": \"service_account\",\n  \"private_key\": \"-----BEGIN PRIVATE KEY-----\\n" + String(b64(48).prefix(64))
                + "\\n" + String(b64(48).prefix(64)) + "\\n-----END PRIVATE KEY-----\\n\",\n  \"client_email\": \"svc@p.iam.gserviceaccount.com\"\n}"),
            ("PEM pasted as one line", .privateKey, "-----BEGIN OPENSSH PRIVATE KEY----- " + String(b64(60).prefix(70)) + " -----END OPENSSH PRIVATE KEY-----"),
            ("Labelled password", .password, "Password: Sommer2024!"),
            ("Labelled password (German)", .password, "Das Passwort lautet: Sommer2024"),
            ("Password in sentence", .password, "Your temporary password is Abc!2345xyz"),
            ("YAML credentials", .password, "user: admin\npassword: Adm1n!2024\nhost: db.local"),
            ("JSON password", .password, #"{"username": "tim", "password": "S3cure!Pass"}"#),
            (".env alphanumeric password", .password, "DB_HOST=localhost\nDB_PASSWORD=Sommer2024\nDB_PORT=5432"),
            ("AWS secret in .env", .apiKey, "export AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"),
            ("Hex API key in .env", .apiKey, "API_KEY=6f1ed002ab5595859014ebf0951522d9"),
            ("Labelled private key (hex)", .privateKey, "PRIVATE_KEY=0x4c0883a69102937d6231471b5dbb6204fe512961708279f2a4a3f8c5a1f0c1e2"),
            ("Card with expiry in text", .creditCard, "Card: 4111 1111 1111 1111 exp 12/28 CVC 123"),
            ("Unseparated card + expiry", .creditCard, "4111111111111111 12/28 123"),
            ("IBAN inside text", .iban, "IBAN DE89 3704 0044 0532 0130 00, BIC COBADEFFXXX"),
            ("Compact IBAN inside sentence", .iban, "Bitte an DE89370400440532013000 überweisen"),
            ("Google OAuth client secret", .apiKey, "GOCSPX-" + token(28)),
            ("Perplexity", .apiKey, "pplx-" + token(48)),
            ("GitLab deploy token", .accessToken, "gldt-" + token(20)),
            ("Discord webhook", .accessToken, "https://discord.com/api/webhooks/123456789012345678/" + token(68)),
        ]
        let negatives: [(String, String)] = [
            ("Prose", "Let's meet tomorrow at the café to talk about the new design."),
            ("German prose with price", "Bitte überweise 1.299,00 € bis zum 19.10.2026."),
            ("Swift code", "func greet(name: String) -> String { return \"Hi \\(name)\" }"),
            ("JS one-liner", "Array.from(items)[0];"),
            ("JSON", #"{"name": "Paste Engine", "version": 1}"#),
            ("Markdown", "# Release Notes\n- Faster search"),
            ("URL", "https://developer.apple.com/documentation/cryptokit/hpke"),
            ("Bare domain path", "github.com/apple/swift-crypto"),
            ("Email", "Jane.Doe42@Example.com"),
            ("UUID", "E621E1F8-C36C-495A-93FC-0C247A3E6E5F"),
            ("Git SHA", "9fceb02d0ae598e95dc970b74767f19372d61af8"),
            ("Short SHA", "9fceb02"),
            ("SHA-256", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
            ("Phone intl", "+49 170 1234567"),
            ("Phone US", "(555) 123-4567"),
            ("Phone compact", "+491701234567"),
            ("Date", "2026-10-19"),
            ("ISO timestamp", "2026-10-19T14:30:00Z"),
            ("Price", "$1,299.99"),
            ("Price with code", "EUR1.299,00"),
            ("Unix path", "/Users/jane/Documents/Report-2024.pdf"),
            ("Windows path", "C:\\Users\\Jane\\Desktop\\notes.txt"),
            ("camelCase", "getUserProfileById2"),
            ("snake_case", "user_profile_v2"),
            ("Acronym identifier", "parseHTMLString2Doc"),
            ("Product name", "iPhone15ProMax"),
            ("Report name", "Q3-2024-Report"),
            ("Hyphenated word", "COVID-19-Impfung"),
            ("Version", "v2.14.3-beta.1"),
            ("Base64 image", "iVBORw0KGgoAAAANSUhEUgAAAAEAAAAB"),
            ("Data URL", "data:image/png;base64,iVBORw0KGgoAAAANSUhEUg=="),
            ("Hashtag", "#Summer2024!"),
            ("Five digits", "12345"),
            ("Seven digits", "1234567"),
            ("Luhn-invalid card", "4111 1111 1111 1112"),
            ("Unknown issuer", "1234 5678 9012 3452"),
            ("Bad IBAN checksum", "DE00 3704 0044 0532 0130 00"),
            ("Short word", "Passwort"),
            ("sk- in prose", "Use the sk-learn library for this."),
            ("Bearer in prose", "Send the bearer token in the Authorization header."),
            ("Fake JWT", "abc.def.ghi"),
            ("Publishable key", "pk_live_" + token(24)),
            ("Public key PEM", pem("PUBLIC KEY")),
            ("PEM header in prose", "Paste the text that starts with -----BEGIN RSA PRIVATE KEY----- into the field."),
            ("Placeholder DB URL", "postgres://user:password@localhost:5432/app"),
            ("Large normal text", filler),
            ("Whitespace only", "   \n\t "),
            ("IPv6", "2001:0db8:85a3:0000:0000:8a2e:0370:7334"),
            ("MAC address", "00:1A:2B:3C:4D:5E"),
            ("Model name", "Mixtral-8x7B-Instruct-v0.1"),
            ("Model version", "claude-3-5-sonnet-20241022"),
            ("Shortcut", "Ctrl+Shift+V"),
            ("Hardware model", "MacBookPro18,3"),
            ("Order number", "Order#A12-77812"),
            ("Postcode + city", "München-80331"),
            ("Locale", "en_US.UTF-8"),
            ("Target triple", "arm64-apple-macos26.0"),
            ("Git branch", "feature/JIRA-1234-add-login"),
            // Added by the security audit (previously flagged as passwords).
            ("Spotify track ID", "4uLU6hMCjMI75M1A2tKUQC"),
            ("Stripe customer ID", "cus_NffrFeUfNV2Hib"),
            ("Stripe payment intent", "pi_3MtwBwLkdIwHu7ix28a3tqPa"),
            ("Google Docs ID", "1BxiMVs0XRA5nFMdKvBdBZjgmUUqptlbs74OgvE2upms"),
            ("IPFS CID", "QmXoypizjW3WknFiJnKLwHCnL72vedxjQkDDP1mXWo6uco"),
            ("Spreadsheet range", "Sheet1!A1:B20"),
            ("Opening hours", "Mo-Fr:9-18Uhr"),
            ("Dimensions", "Höhe:120cm;Breite:80cm"),
            ("Name with umlauts", "Dr.Müller-Lüdenscheidt"),
            ("Coordinates", "N47°36'22\"E8°32'09\""),
            ("Price per month", "€12,99/Monat"),
            ("Base64 text", "SGVsbG8gV29ybGQ="),
            ("Symbols", "Ω≈ç√∫˜µ≤≥÷"),
            ("Windows env path", "%APPDATA%\\Roaming"),
            // Code and prose around the new labelled-secret rule.
            ("Swift property", "var password: String?"),
            ("Env lookup", "const password = process.env.DB_PASSWORD;"),
            ("Validation", "password: z.string().min(8)"),
            ("CI secret reference", "token: ${{ secrets.GITHUB_TOKEN }}"),
            ("Masked password", "password: '********'"),
            ("Config numbers", "PASSWORD_MIN_LENGTH=12\nTOKEN_TTL=3600"),
            ("Prose: password rules", "Password: must be at least 8 characters"),
            ("Prose: token validity", "Token is valid until 2024-12-31"),
            ("Token budget", "max_tokens: 4096, temperature=0.7"),
            ("Placeholder key", "api_key: YOUR_API_KEY_HERE"),
            ("Member path", "client_secret: process.env.CLIENT_SECRET"),
            ("Invoice", "Rechnung Nr. 2024-10-4711 vom 19.10.2026, Betrag 1.299,00 €"),
            ("Order with long number", "Order 4532015112830366 shipped"),
            ("Timestamps", "Timestamp 1729350000000 and 1729350000123"),
            // Code that larger scans now see (structured rules run up to 256 KB).
            ("Swift declaration with a type path", "let privateKey: Curve25519.KeyAgreement.PrivateKey = makeKey()"),
            ("Swift optional type path", "var privateKey: Curve25519.KeyAgreement.PrivateKey?"),
            ("Bundle-ID map (1password)", #""com.1password.1password": "1Password","#),
            ("Tokenizer path in a config", #""token_model": "MT-bi-en-id-th-vi-0/MT/tokenizer.pat""#),
        ]

        var positiveFailures: [String] = []
        for (name, expected, text) in positives {
            let got = SensitiveDetector.scan(text)
            if got != expected { positiveFailures.append("\(name): got \(got.map(\.rawValue) ?? "nil")") }
        }
        r.check("SensitiveDetector detects \(positives.count) secrets with the right kind", positiveFailures.isEmpty,
                positiveFailures.joined(separator: "; "))

        var negativeFailures: [String] = []
        for (name, text) in negatives {
            if let got = SensitiveDetector.scan(text) { negativeFailures.append("\(name): \(got.rawValue)") }
        }
        r.check("SensitiveDetector ignores \(negatives.count) ordinary texts", negativeFailures.isEmpty,
                negativeFailures.joined(separator: "; "))

        let start = Date()
        let huge = String(repeating: filler, count: 60) // ~1 MB
        let hugeResult = SensitiveDetector.scan(huge)
        let elapsed = Date().timeIntervalSince(start)
        r.check("SensitiveDetector skips large texts quickly (1 MB)", hugeResult == nil && elapsed < 0.5, String(format: "%.0f ms", elapsed * 1_000))

        // Long texts (copied .env / config / JSON export / source / log files): structured rules
        // run in full up to 256 KB, token prefixes are found at any size.
        let configLine = "# Paste Engine sample configuration, nothing secret on this line\n"
        func config(bytes: Int) -> String { String(repeating: configLine, count: bytes / configLine.utf8.count + 1) }
        let anthropicLine = "ANTHROPIC_API_KEY=sk-ant-api03-" + token(93) + "\n"
        let longPositives: [(String, SensitiveKind, String)] = [
            ("sk-ant- line in a 15 KB config", .apiKey, config(bytes: 7_000) + anthropicLine + config(bytes: 7_000)),
            ("sk-ant- line in a 200 KB config", .apiKey, config(bytes: 100_000) + anthropicLine + config(bytes: 100_000)),
            ("\"client_secret\" in a 40 KB JSON export", .apiKey,
             "{\"items\": [\"" + config(bytes: 40_000).replacingOccurrences(of: "\n", with: "\", \"")
                + "\"], \"client_secret\": \"a8F3kL9mQ2xZ7vB4nR6tY1wE\"}"),
            ("JWT in a 60 KB log", .jwt, config(bytes: 30_000) + "token=" + jwt + "\n" + config(bytes: 30_000)),
            ("AKIA key in a 1 MB log (prefix windows)", .apiKey, config(bytes: 600_000) + "aws_access_key_id = AKIAIOSFODNN7EXAMPLE\n" + config(bytes: 400_000)),
            ("ghp_ token at the end of a 2 MB text", .accessToken, config(bytes: 2_000_000) + "GITHUB_TOKEN=ghp_" + token(36)),
            ("JWT in a 1 MB text", .jwt, config(bytes: 500_000) + "Authorization: Bearer " + jwt + "\n" + config(bytes: 500_000)),
        ]
        var longFailures: [String] = []
        for (name, expected, text) in longPositives {
            let got = SensitiveDetector.scan(text)
            if got != expected { longFailures.append("\(name): got \(got.map(\.rawValue) ?? "nil")") }
        }
        let longNegatives: [(String, String)] = [
            ("300 KB prose mentioning sk-learn and Bearer tokens",
             String(repeating: filler, count: 18) + "Use the sk-learn library. Send the bearer token in the header. SKIP this."),
            ("1 MB of identifiers", String(repeating: "user_profile_v2 getUserById AKIA_DOCS ghp-notes eyJson\n", count: 19_000)),
        ]
        for (name, text) in longNegatives {
            if let got = SensitiveDetector.scan(text) { longFailures.append("\(name): \(got.rawValue)") }
        }
        r.check("SensitiveDetector finds keys / tokens / labelled secrets in long texts (15 KB – 2 MB)",
                longFailures.isEmpty, longFailures.joined(separator: "; "))

        // Copies marked concealed by a password manager are secrets whatever they look like;
        // `detect` moves large scans off the calling (main) actor.
        let concealedPassphrase = await SensitiveDetector.detect("correct horse battery staple", markedConcealed: true)
        let plainPassphrase = await SensitiveDetector.detect("correct horse battery staple")
        let concealedCard = await SensitiveDetector.detect("4111 1111 1111 1111", markedConcealed: true)
        let largeDetected = await SensitiveDetector.detect(config(bytes: 100_000) + anthropicLine)
        r.check("detect(): concealed copies count as passwords; specific kinds and large-text scans kept",
                concealedPassphrase == .password && plainPassphrase == nil && concealedCard == .creditCard && largeDetected == .apiKey,
                "concealed \(concealedPassphrase.map(\.rawValue) ?? "nil"), plain \(plainPassphrase.map(\.rawValue) ?? "nil"), "
                    + "card \(concealedCard.map(\.rawValue) ?? "nil"), large \(largeDetected.map(\.rawValue) ?? "nil")")

        // Crafted input against the PEM pre-scan (runs on texts of ANY size; was ~4 s per MB).
        let craftedStart = Date()
        let crafted = String(repeating: "-----BEGIN PRIVATE KEY-----", count: 80_000) // ~2 MB, the Clipboard text limit
        let craftedResult = SensitiveDetector.scan(crafted)
        let keyAfterFakes = String(repeating: "-----BEGIN PRIVATE KEY-----!!", count: 9_000) + "\n" + pemBody + "\n"
        let keyAfterFakesResult = SensitiveDetector.scan(keyAfterFakes)
        let keyAtEnd = String(repeating: "x", count: 2_000_000) + "\n" + pem("PRIVATE KEY")
        let keyAtEndResult = SensitiveDetector.scan(keyAtEnd)
        let craftedElapsed = Date().timeIntervalSince(craftedStart)
        r.check("SensitiveDetector PEM scan is linear on crafted 2 MB input (key after 9k fake headers still found)",
                craftedResult == nil && keyAfterFakesResult == .privateKey && keyAtEndResult == .privateKey && craftedElapsed < 0.5,
                String(format: "%.0f ms", craftedElapsed * 1_000))

        // Worst cases for the regex rules on the largest scanned text (10 KB).
        let adversarial = [
            String(repeating: "password: x ", count: 850), String(repeating: "token_aaaaaaaaaaaaaaaaaaaaaaaa", count: 340),
            String(repeating: "DE12 ", count: 2_040), String(repeating: "4111 ", count: 2_040),
            String(repeating: "https://u:pppp", count: 730), String(repeating: "eyJaaaaaaaaa.", count: 780),
            "Bearer " + String(repeating: "a", count: 10_200),
        ]
        let regexStart = Date()
        let adversarialHits = adversarial.compactMap { SensitiveDetector.scan($0) }
        let regexElapsed = Date().timeIntervalSince(regexStart)
        r.check("SensitiveDetector rules stay fast on adversarial 10 KB inputs", regexElapsed < 0.5,
                String(format: "%d inputs in %.0f ms (%d flagged)", adversarial.count, regexElapsed * 1_000, adversarialHits.count))

        // The same worst cases at the structured-rule limit (256 KB), and floods of token prefixes
        // against the large-text window scan (2 MB, the Clipboard text limit).
        let structuredLimit = SensitiveDetector.maximumStructuredScanBytes
        func fill(_ unit: String, _ bytes: Int) -> String { String(repeating: unit, count: max(1, bytes / unit.utf8.count)) }
        let adversarialLarge = [
            fill("password: x ", structuredLimit), fill("token_aaaaaaaaaaaaaaaaaaaaaaaa", structuredLimit),
            fill("https://u:pppp", structuredLimit), fill("eyJaaaaaaaaa.", structuredLimit),
            "Bearer " + String(repeating: "a", count: structuredLimit - 8), fill("aws_secret_key = ", structuredLimit),
            fill("sk-.", 2_000_000), fill("eyJ ", 2_000_000), fill("SK ", 2_000_000), fill("ghp_", 2_000_000),
            "ghp_" + String(repeating: "a", count: 2_000_000), fill("sk-ant-x ", 2_000_000),
        ]
        var slowest = (0.0, 0)
        let largeStart = Date()
        for (index, text) in adversarialLarge.enumerated() {
            let itemStart = Date()
            _ = SensitiveDetector.scan(text)
            let itemElapsed = Date().timeIntervalSince(itemStart)
            if itemElapsed > slowest.0 { slowest = (itemElapsed, index) }
        }
        let largeElapsed = Date().timeIntervalSince(largeStart)
        r.check("SensitiveDetector stays fast on adversarial 256 KB / 2 MB inputs (< 0.5 s each)", slowest.0 < 0.5,
                String(format: "%d inputs in %.0f ms; slowest #%d %.0f ms", adversarialLarge.count, largeElapsed * 1_000,
                       slowest.1, slowest.0 * 1_000))

        let failures = SensitiveDetectorRules.compileFailures.withLock { $0 }
        r.check("SensitiveDetector patterns compile", failures.isEmpty, failures.joined(separator: ", "))
    }

    // MARK: - Encrypted prompt backups

    @MainActor
    private static func backupTests(_ r: SecurityTestRecorder, root: URL) {
        let fm = FileManager.default

        // Recovery key: 55 Crockford symbols in groups of five, checksummed, forgiving parser.
        let key = BackupRecoveryKey.generate()
        let other = BackupRecoveryKey.generate()
        let display = key.displayString
        let groups = display.split(separator: "-")
        let formatOK = groups.count == 11 && groups.allSatisfy { $0.count == 5 }
            && display.replacingOccurrences(of: "-", with: "").allSatisfy { BackupRecoveryKey.alphabet.contains($0) }
        let reparsed = try? BackupRecoveryKey(displayString: display)
        let sloppy = try? BackupRecoveryKey(displayString: " " + display.lowercased().replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "0", with: "o").replacingOccurrences(of: "1", with: "l") + "\n")
        var typo = Array(display)
        let typoIndex = typo.firstIndex { $0 != "-" } ?? 0
        typo[typoIndex] = typo[typoIndex] == "7" ? "8" : "7"
        let typoRejected = r.backupErrorMatches(.invalidRecoveryKey) { _ = try BackupRecoveryKey(displayString: String(typo)) }
        let shortRejected = r.backupErrorMatches(.invalidRecoveryKey) { _ = try BackupRecoveryKey(displayString: String(display.dropLast(6))) }
        r.check("Backup recovery key: 11×5 Crockford symbols, round trip, forgiving input, typos rejected by checksum",
                formatOK && reparsed?.publicKey == key.publicKey && sloppy?.publicKey == key.publicKey
                    && key.publicKey != other.publicKey && key.publicKey.count == 32 && typoRejected.0 && shortRejected.0,
                [typoRejected.1, shortRejected.1].filter { !$0.isEmpty }.joined(separator: "; "))

        // Seal / open: only the public key is needed to write; the right recovery key reads it back.
        let marker = "PASTE-ENGINE-BACKUP-PLAINTEXT-MARKER"
        let plaintext = Data(("{\"prompts\": [\"" + marker + "\"]}" + String(repeating: " ", count: 3_000)).utf8)
        let createdAt = Date(timeIntervalSince1970: 1_792_000_000)
        do {
            let sealed = try BackupSeal.seal(plaintext, to: key.publicKey, createdAt: createdAt)
            let opened = try BackupSeal.open(sealed, recoveryKey: try BackupRecoveryKey(displayString: display))
            let info = try BackupSeal.info(sealed)
            let leaks = sealed.range(of: Data(marker.utf8)) != nil
            let small = try BackupSeal.seal(Data(count: 10), to: key.publicKey)
            let medium = try BackupSeal.seal(Data(count: 200), to: key.publicKey)
            r.check("Backup seal → open round trip with the recovery key; header readable without it; no plaintext on disk",
                    opened.plaintext == plaintext && opened.createdAt == createdAt && info.createdAt == createdAt
                        && info.recoveryKeyFingerprint == key.fingerprint && !leaks && small.count == medium.count,
                    "\(sealed.count) B sealed")

            // Wrong key, changed header, changed / truncated ciphertext, foreign and future files.
            var changedDate = sealed
            changedDate[10] ^= 0x01
            var changedBody = sealed
            changedBody[sealed.count - 30] ^= 0x01
            var forgedFingerprint = sealed
            forgedFingerprint.replaceSubrange(14..<22, with: BackupSeal.fingerprint(of: other.publicKey))
            var future = sealed
            future[4] = 2
            let checks = [
                r.backupErrorMatches(.wrongRecoveryKey) { _ = try BackupSeal.open(sealed, recoveryKey: other) },
                r.backupErrorMatches(.damaged) { _ = try BackupSeal.open(changedDate, recoveryKey: key) },
                r.backupErrorMatches(.damaged) { _ = try BackupSeal.open(changedBody, recoveryKey: key) },
                r.backupErrorMatches(.damaged) { _ = try BackupSeal.open(Data(sealed.prefix(sealed.count - 1)), recoveryKey: key) },
                r.backupErrorMatches(.damaged) { _ = try BackupSeal.open(forgedFingerprint, recoveryKey: other) },
                r.backupErrorMatches(.notABackup) { _ = try BackupSeal.open(Data("{\"format\": \"paste-engine.prompts\"}".utf8), recoveryKey: key) },
                r.backupErrorMatches(.unsupportedVersion) { _ = try BackupSeal.open(future, recoveryKey: key) },
            ]
            r.check("Backup open fails cleanly: wrong key, changed header / body, truncated, forged fingerprint, foreign, newer",
                    checks.allSatisfy(\.0), checks.map(\.1).filter { !$0.isEmpty }.joined(separator: "; "))
        } catch {
            r.check("Backup seal → open round trip with the recovery key; header readable without it; no plaintext on disk", false, "\(error)")
        }

        // Folder: atomic 0600 files, one per day, newest four kept, other files untouched.
        do {
            let folder = root.appendingPathComponent("Prompt Backups", isDirectory: true)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let day: TimeInterval = 86_400
            let base = Date(timeIntervalSince1970: 1_790_000_000)
            var written: [URL] = []
            for index in 0..<6 {
                let payload = Data("backup \(index)".utf8)
                written.append(try BackupArchive.write(payload, sealedTo: key.publicKey, in: folder, date: base.addingTimeInterval(Double(index) * day)))
            }
            // A second backup on the newest day replaces that day's file.
            let replaced = try BackupArchive.write(Data("backup 5b".utf8), sealedTo: key.publicKey, in: folder,
                                                   date: base.addingTimeInterval(5 * day + 3_600))
            let unrelated = folder.appendingPathComponent("Notes.txt")
            try Data("keep me".utf8).write(to: unrelated)
            BackupArchive.prune(folder)
            let remaining = BackupArchive.backups(in: folder)
            let expected = Array(written.suffix(4).reversed())
            let newest = try BackupArchive.open(remaining.first ?? folder, recoveryKey: key)
            let modes = remaining.compactMap { posixMode($0.path) }
            let tempFiles = RecordStoreFiles.fileNames(in: folder).filter { $0.hasSuffix(".tmp") }
            let excluded = (try? folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) ?? nil
            r.check("Backup folder keeps exactly the newest 4 (0600, atomic, one per day), ignores other files, stays in Time Machine",
                    remaining.map(\.lastPathComponent) == expected.map(\.lastPathComponent) && replaced == written[5]
                        && newest.plaintext == Data("backup 5b".utf8) && modes == Array(repeating: 0o600, count: 4)
                        && posixMode(folder.path) == 0o700 && fm.fileExists(atPath: unrelated.path) && tempFiles.isEmpty
                        && excluded != true,
                    remaining.map(\.lastPathComponent).joined(separator: ", "))
        } catch {
            r.check("Backup folder keeps exactly the newest 4 (0600, atomic, one per day), ignores other files, stays in Time Machine", false, "\(error)")
        }
    }

    // MARK: - Helpers

    static func randomData(_ count: Int) -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let base = buffer.baseAddress, buffer.count > 0 else { return errSecSuccess }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, base)
        }
        if status != errSecSuccess {
            for i in 0..<count { data[i] = UInt8.random(in: 0...255) }
        }
        return data
    }

    /// Whether Secure Enclave keys with the production ACL can be created right now (they can't
    /// once the Mac's keybag is locked, i.e. some time after the screen locks).
    static func productionSecureEnclaveUsable() -> Bool {
        guard SecureEnclave.isAvailable else { return false }
        return (try? VaultKeyWrap.makeSecureEnclaveKey(requiresUserPresence: false)) != nil
    }

    /// True while the login session's screen is locked (informational; see above).
    static func isScreenLocked() -> Bool {
        guard let info = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return info["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    private static func posixMode(_ path: String) -> Int? {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber).map { $0.intValue & 0o777 }
    }
}

/// Collects results for `SecuritySelfTests`.
@MainActor
final class SecurityTestRecorder {
    private(set) var results: [SelfTestResult] = []

    func check(_ name: String, _ passed: Bool, _ detail: String = "") {
        results.append(SelfTestResult(module: SecuritySelfTests.moduleName, name: name, passed: passed, detail: detail))
    }

    /// Runs `body` and reports whether it threw `expected`.
    func errorMatches(_ expected: VaultError, _ body: () throws -> Void) -> (Bool, String) {
        do {
            try body()
            return (false, "expected \(expected), no error")
        } catch let error as VaultError {
            return (error == expected, error == expected ? "" : "expected \(expected), got \(error)")
        } catch {
            return (false, "expected \(expected), got \(error)")
        }
    }

    /// Runs `body` and reports whether it threw the backup error `expected`.
    func backupErrorMatches(_ expected: BackupError, _ body: () throws -> Void) -> (Bool, String) {
        do {
            try body()
            return (false, "expected \(expected), no error")
        } catch let error as BackupError {
            return (error == expected, error == expected ? "" : "expected \(expected), got \(error)")
        } catch {
            return (false, "expected \(expected), got \(error)")
        }
    }

    func errorMatchesAsync(_ expected: VaultError, _ body: () async throws -> Void) async -> (Bool, String) {
        do {
            try await body()
            return (false, "expected \(expected), no error")
        } catch let error as VaultError {
            return (error == expected, error == expected ? "" : "expected \(expected), got \(error)")
        } catch {
            return (false, "expected \(expected), got \(error)")
        }
    }
}
