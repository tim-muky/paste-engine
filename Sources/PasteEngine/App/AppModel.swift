import AppKit
import ApplicationServices
import LocalAuthentication
import Observation
import ServiceManagement
import UniformTypeIdentifiers

/// The app coordinator: owns the vault, stores, clipboard engine and windows, and exposes every
/// user action the UI needs. All UI talks to this object (passed explicitly as `model`).
@MainActor @Observable
final class AppModel {
    // swiftlint:disable:next implicitly_unwrapped_optional
    private(set) static var shared: AppModel!

    static func bootstrap() {
        if shared == nil { shared = AppModel() }
    }

    // MARK: Components

    let preferences: Preferences
    let navigation = NavigationState()
    let clips: ClipStore
    let prompts: PromptStore
    /// Opt-in encrypted prompt backups (Settings › Prompts).
    let promptBackup = PromptBackup()
    @ObservationIgnored let vault: KeyVault
    @ObservationIgnored let records: RecordStore
    @ObservationIgnored let monitor: ClipboardMonitor
    @ObservationIgnored let paster: PasteService
    // swiftlint:disable:next implicitly_unwrapped_optional
    @ObservationIgnored private(set) var windows: WindowManager!
    /// The menu bar icon and its dashboard (nil in self-test and snapshot runs).
    @ObservationIgnored private(set) var statusBar: StatusBarController?
    @ObservationIgnored private let queue = PersistQueue()

    // MARK: Observable state

    private(set) var phase: VaultPhase = .starting
    private(set) var vaultStatus: VaultStatus
    /// Temporarily stop recording copies (menu bar → Pause). While paused the pasteboard is not
    /// polled at all, so nothing is read.
    var isCapturePaused = false {
        didSet {
            guard oldValue != isCapturePaused, servicesStarted, !AppEnvironment.isDemo else { return }
            if isCapturePaused { monitor.stop() } else { monitor.start() }
        }
    }
    private(set) var isAccessibilityTrusted = false
    /// macOS 15.4+ "Paste from Other Apps" setting for this app. `.alwaysDeny` means capture can't work.
    private(set) var pasteboardAccess: NSPasteboard.AccessBehavior = .default
    private(set) var storageBytes: Int64 = 0
    /// Records that could not be decrypted on the last unlock (damaged, tampered, sealed to a lost
    /// key), by kind. Records written by a newer version of the app are not listed.
    private(set) var unreadableRecordIDs: [RecordKind: [UUID]] = [:]
    /// Number of records that could not be decrypted on the last unlock.
    var unreadableRecords: Int { unreadableRecordIDs.values.reduce(0) { $0 + $1.count } }
    /// A long-running vault operation (key rotation, erase) is in progress.
    private(set) var isBusy = false
    /// A key rotation (re-sealing every record) is in progress — `isBusy` is also true during an erase.
    private(set) var isRotatingKeys = false
    /// Hot keys that could not be registered (taken by another app).
    private(set) var hotKeyConflicts: Set<HotKeyID> = []
    /// Last user-facing error, shown by Settings / Library.
    var lastError: String?
    /// macOS's real login item state (the user can change it in System Settings › Login Items).
    private(set) var launchAtLoginStatus: SMAppService.Status = .notRegistered
    /// Whether this copy can be a login item: it runs from /Applications or ~/Applications.
    let launchAtLoginEligible: Bool = LaunchAtLogin.isInApplicationsFolder(Bundle.main.bundlePath)
    /// The menu bar icon is switched on but macOS doesn't show it (a full menu bar — e.g. behind the
    /// camera notch —, or hidden in System Settings). Set by `StatusBarController`.
    private(set) var isMenuBarIconObscured = false

    var isUnlocked: Bool { phase == .unlocked }
    var panelState: QuickPanelState { windows.panelState }
    /// Saved secrets in the (unlocked) history — for "Also delete N saved secrets?".
    var savedSecretCount: Int { clips.sensitiveCount }

    @ObservationIgnored private var maintenanceTimer: Timer?
    @ObservationIgnored private var accessibilityTimer: Timer?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var storageRefreshPending = false
    /// Capture, hot keys, timers and system observers run — independent of whether the vault opened.
    @ObservationIgnored private var servicesStarted = false
    /// Bumped by every lock (and erase): an unlock still in flight when it changes is discarded.
    @ObservationIgnored private var lockGeneration: UInt64 = 0
    /// Erase in progress: captures are refused so nothing is written into the vault being shredded.
    @ObservationIgnored private var isErasing = false
    /// Captures are ingested one at a time, in order (a slow image can't overtake a later copy).
    @ObservationIgnored private var ingestTail: Task<Void, Never>?
    /// A secret we put on the clipboard and will wipe (also wiped right away when quitting).
    @ObservationIgnored private var pendingSensitiveClear: (changeCount: Int, task: Task<Void, Never>)?
    /// The last prompt we rendered onto the clipboard and the clipboard text it was run on.
    @ObservationIgnored private var lastPromptWrite: (changeCount: Int, clipboardText: String?)?
    @ObservationIgnored private var vaultRetryTask: Task<Void, Never>?
    /// The clips removed by the last delete, restorable with ⌘Z until the undo window closes. Their
    /// records are already deleted (a restore re-seals them); only their image blobs wait.
    @ObservationIgnored private var pendingUndo: (items: [ClipItem], task: Task<Void, Never>)?
    static let undoWindow: Duration = .seconds(8)
    @ObservationIgnored private var vaultRetryAttempts = 0
    @ObservationIgnored private var didShowSettingsForFailure = false

    private init() {
        preferences = Preferences()
        vault = KeyVault(keychainService: AppEnvironment.keychainService)
        records = RecordStore(vault: vault, rootDirectory: AppEnvironment.vaultDirectory)
        clips = ClipStore(records: records, preferences: preferences, queue: queue)
        prompts = PromptStore(records: records, queue: queue)
        monitor = ClipboardMonitor(preferences: preferences)
        paster = PasteService(monitor: monitor)
        vaultStatus = vault.status
        windows = WindowManager(model: self)
        monitor.onCapture = { [weak self] content in self?.handleCapture(content) }
        clips.isKnownPrompt = { [weak self] text in
            guard let self, self.prompts.isLoaded else { return false }
            return self.prompts.containsBody(text)
        }
    }

    // MARK: Lifecycle

    func start() async {
        installStatusItemIfNeeded()  // the icon shows right away, whatever the vault is doing
        // Capture, shortcuts and timers don't depend on the vault: they run even when it can't be
        // opened right now (copies are still sealed once the key bundle loads; retries are automatic).
        startServicesIfNeeded()
        do {
            try vault.prepare()
        } catch {
            vaultFailed(error)
            finishLaunch()
            return
        }
        vaultDidPrepare()
        if vault.requiresUserPresence {
            phase = .locked  // stay locked until the user opens something; capture continues sealed
        } else {
            await unlock()
        }
        if AppEnvironment.isDemo { await DemoData.seedIfNeeded(self) }
        finishLaunch()
        if SnapshotRunner.isEnabled { await SnapshotRunner.run(self) }
        if UIProbe.isEnabled { await UIProbe.run(self) }
    }

    private func startServicesIfNeeded() {
        guard !servicesStarted else { return }
        servicesStarted = true
        refreshAccessibility()
        // Demo / snapshot processes must not grab the real global shortcuts (they'd clash with a running
        // copy of the app and report false conflicts).
        if !AppEnvironment.isDemo { applyHotKeys() }
        syncLaunchAtLogin()
        observeSystemEvents()
        observeSensitivePolicy()
        startTimers()
        if !AppEnvironment.isDemo, !isCapturePaused { monitor.start() }
    }

    /// The menu bar icon + dashboard. Not in snapshot runs (they must leave the menu bar alone).
    private func installStatusItemIfNeeded() {
        guard statusBar == nil, !SnapshotRunner.isEnabled, !AppEnvironment.isSelfTest else { return }
        let controller = StatusBarController(model: self)
        statusBar = controller
        controller.install()
    }

    func setMenuBarIconObscured(_ obscured: Bool) {
        if isMenuBarIconObscured != obscured { isMenuBarIconObscured = obscured }
    }

    private func finishLaunch() {
        if !preferences.hasCompletedOnboarding, !AppEnvironment.isDemo, AppEnvironment.openTarget == nil {
            windows.showOnboarding()
        }
        handleOpenFlag()
        refreshStorage()
    }

    /// Flushes pending encrypted writes (called before quitting).
    func flush() async {
        await ingestTail?.value
        await queue.drain()
    }

    private func handleCapture(_ content: CapturedContent) {
        guard !isCapturePaused, !isErasing else { return }
        switch phase {
        case .starting:
            return
        case .failed:
            // Sealing needs only the public key: keep recording while the key bundle is loaded.
            guard vault.isPrepared else { return }
        case .locked, .unlocking, .unlocked:
            break
        }
        // Captures made during a key rotation are fine: their saves queue behind the rotation and seal
        // to whichever key is current when they run (the resume pass re-seals them if it failed).
        let generation = clips.generation  // a capture scheduled before an erase never lands after it
        let previous = ingestTail
        ingestTail = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            let recorded = self.clips.recordedCount
            await self.clips.ingest(content, generation: generation)
            if self.clips.recordedCount != recorded { self.statusBar?.noteCapture() }
            self.scheduleStorageRefresh()
        }
    }

    // MARK: Vault

    /// Decrypts the vault into memory. Shows Touch ID / password when protection is on.
    func unlock() async {
        guard phase != .unlocked, phase != .unlocking, !isErasing else { return }
        phase = .unlocking
        let generation = lockGeneration
        clips.beginAwaitingLoad()
        defer { clips.endAwaitingLoad() }
        do {
            try await vault.unlock(reason: "unlock your clipboard history and prompts")
            await queue.drain()  // anything sealed while locked must be on disk before loading
            let clipResult = try await records.loadAll(ClipItem.self, kind: .clip)
            let promptResult = try await records.loadAll(Prompt.self, kind: .prompt)
            let collectionResult = try await records.loadAll(PromptCollection.self, kind: .collection)
            var damaged: [RecordKind: [UUID]] = [:]
            damaged[.clip] = await damagedRecordIDs(ClipItem.self, kind: .clip,
                                                    loaded: clipResult.items.map(\.id), failures: clipResult.failures)
            damaged[.prompt] = await damagedRecordIDs(Prompt.self, kind: .prompt,
                                                      loaded: promptResult.items.map(\.id), failures: promptResult.failures)
            damaged[.collection] = await damagedRecordIDs(PromptCollection.self, kind: .collection,
                                                          loaded: collectionResult.items.map(\.id), failures: collectionResult.failures)
            // A lock (sleep, screen lock, idle, Lock Now) that landed while records were being decrypted
            // wins: nothing decrypted reaches the stores. From here to `.unlocked` nothing suspends.
            guard generation == lockGeneration, vault.isUnlocked else { throw VaultError.authenticationCancelled }
            unreadableRecordIDs = damaged.filter { !$0.value.isEmpty }
            clips.load(clipResult.items)
            prompts.load(prompts: promptResult.items, collections: collectionResult.items)
            if !preferences.didSeedPrompts {
                if prompts.prompts.isEmpty && prompts.collections.isEmpty { prompts.seed() }
                preferences.didSeedPrompts = true
            }
            reconcileSuggestions()
            phase = .unlocked
            vaultDidPrepare()  // the vault may have been prepared just now (Try Again after a failure)
            vaultRetryAttempts = 0
            cancelVaultRetry()
            startServicesIfNeeded()
            Task { await self.removeOrphanedBlobs() }  // don't make the opening panel wait for it
            Log.vault.info("Vault unlocked: \(clipResult.items.count) clips, \(promptResult.items.count) prompts, \(self.unreadableRecords) unreadable")
        } catch where generation != lockGeneration || (error as? VaultError) == .authenticationCancelled {
            // Cancelled, or locked again while unlocking: quietly locked, no "Couldn't unlock" message.
            vault.lock()
            phase = .locked
            Log.vault.info("Unlock cancelled or superseded by a lock")
        } catch {
            Log.vault.error("Unlock failed: \(error.localizedDescription, privacy: .public)")
            if vault.requiresUserPresence {
                phase = .locked
                HUD.show("Couldn't unlock the vault", systemImage: "lock.trianglebadge.exclamationmark")
            } else if (error as? VaultError)?.isUnavailableWhileMacLocked == true {
                // The Secure Enclave key can't be used while this Mac is locked: wait for it to unlock
                // (copies are still sealed meanwhile) instead of reporting a failure.
                phase = .locked
            } else {
                vaultFailed(error)
            }
        }
        refreshVaultStatus()
    }

    /// Wipes the decryption key and every decrypted item from memory. Only meaningful when
    /// Touch ID / password protection is on (otherwise unlocking is silent).
    func lock() {
        guard vault.requiresUserPresence else { return }
        switch phase {
        case .unlocking:
            // The lock wins: a pending Touch ID prompt is cancelled (`vault.unlock` throws), records
            // being decrypted fail with `.locked`, and `unlock()` settles on `.locked`.
            lockGeneration &+= 1
            vault.lock()
            windows.panelState.fillingPromptID = nil
            refreshVaultStatus()
            Log.vault.info("Lock requested during unlock — the unlock is discarded")
            return
        case .unlocked:
            break
        default:
            return
        }
        lockGeneration &+= 1
        // Open prompt editors save their pending edits synchronously inside `post` (block observers)
        // before the decrypted data is dropped.
        NotificationCenter.default.post(name: .flushPendingEdits, object: nil)
        vault.lock()
        dropDecryptedState()
        phase = .locked
        refreshVaultStatus()
        Log.vault.info("Vault locked")
    }

    /// Lock and erase: every reference to decrypted content goes — the stores, the decoded thumbnail,
    /// file-icon and app-icon caches, the panel's query / selection / fill form and a pending undo.
    /// (Swift does not zero freed heap memory; see docs/SECURITY.md.)
    private func dropDecryptedState() {
        finalizePendingUndo()
        clips.unload()
        prompts.unload()
        ClipThumbnail.purgeCache()
        QuickPanelFileIcons.purge()
        LibraryFileIcons.purge()
        AppIconView.purgeIconCache()
        windows.panelState.reset(to: windows.panelState.tab)
        statusBar?.dashboard.dropDerivedData()
    }

    /// Opens a vault that failed to open (Try Again, automatic retries, opening the panel). Silent
    /// attempts never show a Keychain or Touch ID prompt; a protected vault is then left locked and
    /// asks for Touch ID the next time the user opens something.
    func reopenVault(interactive: Bool) async {
        guard case .failed = phase, !isBusy else { return }
        cancelVaultRetry()
        if !vault.isPrepared {
            do {
                try vault.prepare(allowKeychainUI: interactive)
            } catch {
                vaultFailed(error)
                return
            }
            vaultDidPrepare()
        }
        if vault.requiresUserPresence && !interactive {
            phase = .locked
            refreshVaultStatus()
            return
        }
        await unlock()
    }

    private func vaultDidPrepare() {
        refreshVaultStatus()
        if preferences.requireUnlock != vault.requiresUserPresence {
            preferences.requireUnlock = vault.requiresUserPresence
        }
    }

    /// The vault couldn't be opened. Everything else keeps running; transient problems (Keychain not
    /// available yet, Mac locked) are retried silently, and Settings opens only for problems a retry
    /// can't fix or once retries keep failing.
    private func vaultFailed(_ error: Error) {
        let message = error.localizedDescription
        phase = .failed(message)
        refreshVaultStatus()
        Log.vault.fault("Vault unavailable: \(message, privacy: .public)")
        if Self.isPermanentVaultError(error) {
            showSettingsForFailureOnce()
        } else if !vault.isPrepared {
            // Silent `prepare` retries can never prompt. (A failed unlock of a prepared vault is retried
            // only when the Mac wakes / unlocks: unwrapping a Keychain-only key may show a prompt.)
            scheduleVaultRetry()
        }
    }

    private static func isPermanentVaultError(_ error: Error) -> Bool {
        switch error as? VaultError {
        case .unsupportedVersion?, .corruptRecord?: true
        case .keychain(let status)?: status == errSecDecode
        default: false
        }
    }

    private static let vaultRetryDelays: [Duration] = [.seconds(5), .seconds(15), .seconds(60)]

    private func scheduleVaultRetry() {
        guard vaultRetryTask == nil else { return }
        let attempt = vaultRetryAttempts
        let delay = attempt < Self.vaultRetryDelays.count ? Self.vaultRetryDelays[attempt] : .seconds(300)
        vaultRetryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.vaultRetryTask = nil
            self.vaultRetryAttempts += 1
            await self.reopenVault(interactive: false)
            if case .failed = self.phase, self.vaultRetryAttempts >= Self.vaultRetryDelays.count {
                self.showSettingsForFailureOnce()
            }
        }
    }

    private func cancelVaultRetry() {
        vaultRetryTask?.cancel()
        vaultRetryTask = nil
    }

    private func showSettingsForFailureOnce() {
        guard !didShowSettingsForFailure, !SnapshotRunner.isEnabled else { return }
        didShowSettingsForFailure = true
        windows.showSettings(.privacy)
    }

    /// The Mac woke, its screen unlocked or the session became active: a good moment to open a vault
    /// that failed, or one that waited for the Mac to unlock (Secure Enclave key).
    private func retryVaultAfterSystemEvent() {
        switch phase {
        case .failed:
            Task { await reopenVault(interactive: false) }
        case .locked where vault.isPrepared && !vault.requiresUserPresence:
            Task { await unlock() }
        case .unlocked:
            bindVaultToSecureEnclaveIfPending(force: true)
        default:
            break
        }
    }

    /// A vault created while the Mac was locked (Secure Enclave keys can't be made then) starts out
    /// Keychain-only; bind it to the Secure Enclave as soon as the Mac is unlocked, instead of at
    /// the next launch. Silent and never prompts (Touch ID vaults are bound at their next unlock);
    /// KeyVault throttles failed attempts to one a minute unless `force`.
    private func bindVaultToSecureEnclaveIfPending(force: Bool = false) {
        guard phase == .unlocked, !isBusy, vaultStatus.isSecureEnclaveBindingPending, !vault.requiresUserPresence else { return }
        let vault = vault
        Task.detached(priority: .utility) { [weak self] in  // Secure Enclave + Keychain work: off the main actor
            guard vault.bindToSecureEnclaveIfPossible(force: force) else { return }
            await self?.refreshVaultStatus()
        }
    }

    /// Turns Touch ID / password protection on or off (re-wraps the vault key in the Secure Enclave).
    func setRequireUnlock(_ enabled: Bool) async {
        guard enabled != vault.requiresUserPresence else { return }
        guard phase == .unlocked else {
            preferences.requireUnlock = vault.requiresUserPresence
            return
        }
        do {
            try await vault.setRequiresUserPresence(
                enabled,
                reason: enabled ? "protect your vault with Touch ID" : "turn off Touch ID protection"
            )
            preferences.requireUnlock = enabled
            HUD.show(enabled ? "Vault protected with Touch ID" : "Touch ID protection off",
                     systemImage: enabled ? "touchid" : "lock.open")
        } catch VaultError.authenticationCancelled {
            preferences.requireUnlock = vault.requiresUserPresence
        } catch {
            preferences.requireUnlock = vault.requiresUserPresence
            lastError = error.localizedDescription
        }
        refreshVaultStatus()
    }

    /// Generates a new vault key pair and re-encrypts every record. Copies keep being recorded meanwhile.
    func rotateKeys() async {
        guard phase == .unlocked, !isBusy else { return }
        isBusy = true
        isRotatingKeys = true
        defer {
            isBusy = false
            isRotatingKeys = false
        }
        let records = records
        let failure: String? = await withCheckedContinuation { continuation in
            queue.enqueue {
                do {
                    try await records.rotateKeys()
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: error.localizedDescription)
                }
            }
        }
        if let failure {
            lastError = failure
        } else {
            HUD.show("Vault re-encrypted with new keys", systemImage: "key.fill")
        }
        refreshVaultStatus()
    }

    /// Crypto-shreds the vault (deletes the key, then the files) and starts fresh. When the vault is
    /// protected, this needs Touch ID or the login password first (it is also the way out when the key
    /// itself is unusable), and the new vault is protected again — an erase never turns the lock off.
    func eraseVault() async {
        guard !isBusy, phase != .unlocking else { return }
        let keepTouchID = vault.requiresUserPresence || preferences.requireUnlock
        if keepTouchID {
            do {
                let context = try await KeyVault.authenticate(reason: "erase your vault")
                context.invalidate()
            } catch VaultError.authenticationCancelled {
                return
            } catch {
                lastError = error.localizedDescription
                return
            }
        }
        isBusy = true
        isErasing = true
        finalizePendingUndo()
        cancelVaultRetry()
        lockGeneration &+= 1
        // Work started for the old vault (captures being processed, OCR, queued ingests) is dropped.
        clips.invalidateGeneration()
        let records = records
        let failure: String? = await withCheckedContinuation { continuation in
            queue.enqueue {
                do {
                    try await records.destroyVault()
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: error.localizedDescription)
                }
            }
        }
        dropDecryptedState()
        unreadableRecordIDs = [:]
        preferences.didSeedPrompts = false
        do {
            // A fresh key pair, left unlocked; protected by Touch ID from the start when it was on
            // (the user just authenticated for the erase, so there is no second prompt).
            try vault.prepare(allowKeychainUI: false, newVaultRequiresUserPresence: keepTouchID)
            preferences.requireUnlock = vault.requiresUserPresence
            phase = .locked
            isErasing = false
            isBusy = false
            await unlock()  // the new key is still in memory: no second prompt
        } catch {
            isErasing = false
            isBusy = false
            vaultFailed(error)
        }
        if let failure { lastError = failure } else {
            HUD.show("Vault erased — new keys created", systemImage: "trash")
        }
        refreshVaultStatus()
        refreshStorage()
    }

    func refreshVaultStatus() {
        vaultStatus = vault.status
    }

    private func removeOrphanedBlobs() async {
        await queue.drain()
        guard isUnlocked else { return }
        let stored = await records.recordIDs(kind: .blob)
        guard isUnlocked else { return }
        // Read after the listing: a capture's blob save and its clip insert happen in the same
        // main-actor turn, so any listed blob that is in use is referenced by now.
        let referenced = Set(clips.items.compactMap(\.imageBlobID))
            .union(pendingUndo?.items.compactMap(\.imageBlobID) ?? [])
        let orphans = stored.filter { !referenced.contains($0) }
        guard !orphans.isEmpty else { return }
        let records = records
        queue.enqueue {
            for id in orphans { await records.delete(kind: .blob, id: id) }
        }
        Log.vault.info("Removed \(orphans.count) orphaned image blobs")
    }

    /// IDs of records of `kind` that failed to decrypt in `loadAll`. Each candidate is opened once more:
    /// a record written after the folder was read is not damaged, and one written by a newer version
    /// of the app is never offered for deletion.
    private func damagedRecordIDs<T: Decodable & Sendable>(
        _ type: T.Type, kind: RecordKind, loaded: [UUID], failures: Int
    ) async -> [UUID] {
        guard failures > 0 else { return [] }
        var known = Set(loaded)
        if kind == .clip { known.formUnion(clips.pendingIDs) }
        var damaged: [UUID] = []
        for id in await records.recordIDs(kind: kind) where !known.contains(id) {
            do {
                _ = try await records.load(type, kind: kind, id: id)
            } catch VaultError.unsupportedVersion {
                continue
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                continue
            } catch {
                damaged.append(id)
            }
        }
        return damaged
    }

    /// Deletes the records that couldn't be decrypted (Settings › Privacy, after confirming).
    func removeUnreadableRecords() {
        guard phase == .unlocked, !unreadableRecordIDs.isEmpty else { return }
        let doomed = unreadableRecordIDs
        unreadableRecordIDs = [:]
        let records = records
        queue.enqueue {
            for (kind, ids) in doomed {
                for id in ids { await records.delete(kind: kind, id: id) }
            }
        }
        scheduleStorageRefresh()
        HUD.show("Damaged items removed", systemImage: "trash")
    }

    // MARK: Clipboard actions

    /// Pastes a clip into the paste target (the app that was frontmost when the panel opened).
    /// - Parameter plainText: nil uses "plain text by default", which applies to text clips only —
    ///   images and files always paste as themselves unless plain text is asked for explicitly.
    func paste(_ clip: ClipItem, plainText: Bool? = nil) async {
        let plain = plainText ?? (clip.contentType == .text && preferences.pastePlainTextByDefault)
        await windows.hidePanelForPaste()
        guard let resolved = await resolvePayload(for: clip, plainText: plain) else { return }
        let canAutoPaste = await preparePasteTarget()
        let outcome = await paster.paste(resolved.payload, concealed: clip.isSensitive,
                                         autoPaste: preferences.autoPaste && canAutoPaste)
        clips.markUsed(clip.id, pasted: outcome == .pasted)
        if clip.isSensitive { scheduleSensitiveClear() }
        if let missing = resolved.missingFiles, outcome == .pasted {
            HUD.show(Self.missingFilesNote("Pasted", missing), systemImage: "exclamationmark.triangle")
        } else {
            feedback(outcome, autoPasteBlocked: !canAutoPaste)
        }
    }

    /// ↩ (`alternate: false`) or ⇧↩ (`true`), resolved per kind by `plainTextMode(for:alternate:)`.
    func paste(_ clip: ClipItem, alternate: Bool) async {
        await paste(clip, plainText: plainTextMode(for: clip, alternate: alternate))
    }

    /// Whether ↩ / ⇧↩ paste plain text. Text: ⇧↩ inverts "plain text by default"; images: ⇧↩ pastes the
    /// recognized text (when there is some); files: ⇧↩ pastes their paths.
    func plainTextMode(for clip: ClipItem, alternate: Bool) -> Bool {
        switch clip.contentType {
        case .text: alternate != preferences.pastePlainTextByDefault
        case .image: alternate && !(clip.ocrText ?? "").isEmpty
        case .file: alternate
        }
    }

    /// Label of the ⇧↩ paste (footer hint, "Paste …" menu item), or nil when it would do what ↩ does.
    func alternatePasteLabel(for clip: ClipItem) -> String? {
        switch clip.contentType {
        case .text:
            guard clip.rtfData != nil || clip.htmlData != nil else { return nil }
            return preferences.pastePlainTextByDefault ? "With Formatting" : "Plain Text"
        case .image:
            return (clip.ocrText ?? "").isEmpty ? nil : "Paste Text"
        case .file:
            return "Paste Paths"
        }
    }

    /// Copies a clip to the system clipboard without pasting.
    func copy(_ clip: ClipItem, plainText: Bool = false) async {
        guard let resolved = await resolvePayload(for: clip, plainText: plainText) else { return }
        paster.copy(resolved.payload, concealed: clip.isSensitive)
        clips.markUsed(clip.id, pasted: false)
        if clip.isSensitive { scheduleSensitiveClear() }
        if let missing = resolved.missingFiles {
            HUD.show(Self.missingFilesNote("Copied", missing), systemImage: "exclamationmark.triangle")
        } else {
            HUD.show("Copied", systemImage: "doc.on.doc")
        }
    }

    /// Copies arbitrary text (e.g. a color value). Text that looks like a secret is written concealed
    /// and wiped from the clipboard later, like a pasted secret.
    func copyText(_ text: String, message: String = "Copied") {
        let secret = SensitiveDetector.scan(text) != nil
        paster.copy(.text(text, rtf: nil), concealed: secret)
        if secret { scheduleSensitiveClear() }
        HUD.show(message, systemImage: "doc.on.doc")
    }

    /// "Copy Text from Image": an image whose recognized text holds a secret is copied concealed and
    /// wiped later, never as plain clipboard text.
    func copyRecognizedText(_ clip: ClipItem) {
        guard let text = clip.ocrText, !text.isEmpty else { return }
        let secret = clip.isSensitive || SensitiveDetector.scan(text) != nil
        paster.copy(.text(text, rtf: nil), concealed: secret)
        if secret { scheduleSensitiveClear() }
        HUD.show("Text copied", systemImage: "doc.on.doc")
    }

    func payload(for clip: ClipItem, plainText: Bool) async -> CapturedContent.Payload? {
        switch clip.contentType {
        case .text:
            guard let text = clip.text else { return nil }
            return plainText ? .text(text, rtf: nil, html: nil) : .text(text, rtf: clip.rtfData, html: clip.htmlData)
        case .file:
            if plainText { return .text((clip.filePaths ?? []).joined(separator: "\n"), rtf: nil) }
            return .files(clip.fileURLs)
        case .image:
            if plainText, let ocr = clip.ocrText, !ocr.isEmpty { return .text(ocr, rtf: nil) }
            guard let data = await clips.imageData(for: clip) else { return nil }
            return .image(data, uti: clip.imageUTType ?? "public.png")
        }
    }

    /// The payload to write, after checking that a file clip's files still exist. Shows the HUD and
    /// returns nil when there is nothing to write (all files gone, image unreadable); `missingFiles`
    /// reports files that went missing (only the existing ones are written).
    private func resolvePayload(
        for clip: ClipItem, plainText: Bool
    ) async -> (payload: CapturedContent.Payload, missingFiles: (written: Int, missing: Int)?)? {
        if clip.contentType == .file, !plainText {
            let files = await resolveFiles(clip)
            guard !files.existing.isEmpty else {
                HUD.show(clip.fileURLs.count == 1 ? "This file no longer exists" : "These files no longer exist",
                         systemImage: "questionmark.folder")
                return nil
            }
            return (.files(files.existing), files.missing > 0 ? (files.existing.count, files.missing) : nil)
        }
        guard let payload = await payload(for: clip, plainText: plainText) else {
            HUD.show("Couldn't read this clip", systemImage: "exclamationmark.triangle")
            return nil
        }
        return (payload, nil)
    }

    /// "Pasted 2 of 3 files — 1 missing".
    private static func missingFilesNote(_ verb: String, _ files: (written: Int, missing: Int)) -> String {
        "\(verb) \(files.written) of \(files.written + files.missing) files — \(files.missing) missing"
    }

    /// Checked off the main actor: `fileExists` can stall on unmounted network or external volumes.
    private func resolveFiles(_ clip: ClipItem) async -> (existing: [URL], missing: Int) {
        let urls = clip.fileURLs
        let existing = await Task.detached(priority: .userInitiated) {
            urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        }.value
        return (existing, urls.count - existing.count)
    }

    /// Makes sure a posted ⌘V reaches the paste target and never one of our own windows. When the
    /// panel was opened over the Library / Settings, focus is handed back to the app the user came
    /// from first. false: only copy (the caller shows "Copied — press ⌘V").
    private func preparePasteTarget() async -> Bool {
        if NSApp.isActive {
            guard let pid = windows.panelState.targetPID,
                  let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return false }
            NSApp.yieldActivation(to: app)
            app.activate()
            guard await waitUntilFrontmost(pid: pid, timeout: 1) else { return false }
            try? await Task.sleep(for: .milliseconds(80))  // let it restore its key window
        }
        // A key window of ours (e.g. the panel, if it is somehow still up) would receive the keystroke.
        if let key = NSApp.keyWindow, key.isVisible, key.isKeyWindow { return false }
        return true
    }

    func togglePin(_ clip: ClipItem) { clips.togglePin(clip.id) }
    func rename(_ clip: ClipItem, to title: String?) { clips.rename(clip.id, to: title) }

    /// Deletes clips; ⌘Z (`undoLastDelete`) brings them back for `undoWindow`. The sealed records are
    /// removed right away — only image blobs are kept until the window closes.
    func delete(_ clips: [ClipItem]) {
        delete(ids: Set(clips.map(\.id)))
    }

    func delete(ids: Set<UUID>) {
        guard !ids.isEmpty, phase == .unlocked else { return }
        finalizePendingUndo()
        let removed = clips.delete(ids, keepBlobs: true)
        guard !removed.isEmpty else { return }
        let task = Task { [weak self] in
            try? await Task.sleep(for: Self.undoWindow)
            guard !Task.isCancelled else { return }
            self?.finalizePendingUndo()
        }
        pendingUndo = (removed, task)
        HUD.show(removed.count == 1 ? "Clip deleted — ⌘Z to undo" : "\(Formatters.count(removed.count)) clips deleted — ⌘Z to undo",
                 systemImage: "trash")
        scheduleStorageRefresh()
    }

    /// Whether ⌘Z would restore something right now.
    var canUndoDelete: Bool { pendingUndo != nil && phase == .unlocked }

    /// Restores the clips removed by the last delete (re-sealed, same place by recency, same expiry)
    /// while the undo window is open. Returns their IDs; empty when there is nothing to undo.
    @discardableResult
    func undoLastDelete() -> [UUID] {
        guard let pending = pendingUndo, phase == .unlocked, clips.isLoaded else { return [] }
        pending.task.cancel()
        pendingUndo = nil
        let result = clips.restore(pending.items)
        // Copied again meanwhile: the new copy stays; the old one's image is let go.
        clips.purgeBlobs(result.skipped.compactMap(\.imageBlobID))
        guard !result.restored.isEmpty else { return [] }
        HUD.show(result.restored.count == 1 ? "Clip restored" : "\(Formatters.count(result.restored.count)) clips restored",
                 systemImage: "arrow.uturn.backward")
        scheduleStorageRefresh()
        return result.restored.map(\.id)
    }

    /// Closes the undo window: the deleted clips' image blobs are deleted for good.
    private func finalizePendingUndo() {
        guard let pending = pendingUndo else { return }
        pending.task.cancel()
        pendingUndo = nil
        clips.purgeBlobs(pending.items.compactMap(\.imageBlobID))
    }

    /// Clears the history. Only while unlocked (a confirmation left open across an auto-lock reports
    /// that instead of a false "History cleared"). "Clear everything" also wipes sealed records that
    /// never reached memory, including damaged ones.
    func clearHistory(keepPinned: Bool = true) {
        guard phase == .unlocked, clips.isLoaded else {
            HUD.show("Unlock the vault to clear history", systemImage: "lock.fill")
            return
        }
        finalizePendingUndo()
        var removed: Int
        if keepPinned {
            removed = clips.clear(keepPinned: true)
        } else {
            removed = clips.clearAll()
            removed += unreadableRecordIDs[.clip]?.count ?? 0
            unreadableRecordIDs[.clip] = nil
        }
        guard removed > 0 else {
            HUD.show("Nothing to clear", systemImage: "trash")
            return
        }
        HUD.show(keepPinned ? "History cleared — pinned clips kept" : "History cleared", systemImage: "trash")
        scheduleStorageRefresh()
    }

    /// Deletes every saved secret (Settings, after choosing "Don't save" and confirming).
    func deleteSavedSecrets() {
        guard phase == .unlocked else { return }
        let count = clips.deleteSecrets()
        guard count > 0 else { return }
        HUD.show(count == 1 ? "1 saved secret deleted" : "\(count) saved secrets deleted", systemImage: "eye.slash")
        scheduleStorageRefresh()
    }

    /// Re-applies the secrets policy to saved secrets (also runs by itself whenever it changes).
    func applySensitivePolicy() {
        clips.applySensitivePolicy()
        clips.sweep()
    }

    func setCapturePaused(_ paused: Bool) {
        isCapturePaused = paused
        HUD.show(paused ? "Clipboard recording paused" : "Clipboard recording resumed",
                 systemImage: paused ? "pause.circle" : "record.circle")
    }

    // MARK: Prompt actions

    /// Values for built-in variables, resolved right now.
    func templateContext() -> TemplateContext {
        resolveTemplateContext().context
    }

    /// Values for built-in variables, and whether the live clipboard was held back.
    ///
    /// `{{clipboard}}` is what the user copied, never a secret: content marked concealed or transient
    /// (password managers) and text that looks like a key, password or card number are left out (the
    /// variable then uses its default) — and the history is not used instead, so nothing else slips
    /// in. When the clipboard holds a prompt Paste Engine rendered itself, the clipboard text that
    /// prompt ran on is used again. Demo and snapshot runs never read the real clipboard.
    func resolveTemplateContext() -> (context: TemplateContext, clipboardWithheld: Bool) {
        var clipboardText: String?
        var withheld = false
        if AppEnvironment.isDemo {
            clipboardText = clips.latestText
        } else {
            let pasteboard = monitor.pasteboard  // the pasteboard the app captures from and pastes to
            if let write = lastPromptWrite, pasteboard.changeCount == write.changeCount {
                clipboardText = write.clipboardText
            } else {
                let types = Set((pasteboard.types ?? []).map(\.rawValue))
                let current = pasteboard.string(forType: .string)
                // A copy the monitor skipped for privacy (excluded app — even without a concealed
                // marker —, concealed, transient) is never inserted either.
                let skippedForPrivacy = monitor.lastSkip.map {
                    $0.changeCount == pasteboard.changeCount && [.excludedApp, .concealed, .transient].contains($0.reason)
                } ?? false
                if skippedForPrivacy || Self.shouldWithholdClipboard(types: types, text: current) {
                    withheld = true
                } else if let current, !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    clipboardText = current
                } else {
                    clipboardText = clips.latestText
                }
            }
        }
        let front = NSWorkspace.shared.frontmostApplication
        let frontIsSelf = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        let appName = windows.panelState.targetAppName
            ?? (AppEnvironment.isDemo || frontIsSelf ? nil : front?.localizedName)
        return (TemplateContext(clipboardText: clipboardText, frontmostAppName: appName, now: .now), withheld)
    }

    /// Whether clipboard content must not be inserted into a prompt automatically.
    static func shouldWithholdClipboard(types: Set<String>, text: String?) -> Bool {
        if !types.isDisjoint(with: ClipboardMonitor.concealedTypes) || !types.isDisjoint(with: ClipboardMonitor.transientTypes) {
            return true
        }
        if let text, SensitiveDetector.scan(text) != nil { return true }
        return false
    }

    /// Renders a prompt with the given variable values and pastes / copies / sends it.
    /// - Parameters:
    ///   - context: the built-in values to use (the fill form passes the ones it previewed, so what is
    ///     sent matches what was shown); nil resolves them now.
    ///   - clipboardWithheld: with `context`: whether the clipboard was left out of it (a secret).
    func run(_ prompt: Prompt, values: [String: String] = [:], action: PromptAction, context: TemplateContext? = nil,
             clipboardWithheld: Bool = false) async {
        let resolved = context.map { (context: $0, clipboardWithheld: clipboardWithheld) } ?? resolveTemplateContext()
        let text = PromptTemplate.render(prompt.body, values: values, context: resolved.context)
        let withheldNote: String? = resolved.clipboardWithheld
            && PromptTemplate.variables(in: prompt.body).contains(where: { $0.builtin == .clipboard })
            ? "Clipboard holds a secret — left out" : nil
        // A secret in the rendered prompt (typed into a field, or part of the template) is written
        // concealed and wiped from the clipboard later.
        let secret = SensitiveDetector.scan(text) != nil
        prompts.markUsed(prompt.id)
        switch action {
        case .paste:
            await windows.hidePanelForPaste()
            let canAutoPaste = await preparePasteTarget()
            let outcome = await paster.paste(.text(text, rtf: nil), concealed: secret,
                                             autoPaste: preferences.autoPaste && canAutoPaste)
            notePromptWrite(resolved.context)
            if secret { scheduleSensitiveClear() }
            if let withheldNote, outcome == .pasted {
                HUD.show(withheldNote, systemImage: "eye.slash")
            } else {
                feedback(outcome, autoPasteBlocked: !canAutoPaste)
            }
        case .copy:
            paster.copy(.text(text, rtf: nil), concealed: secret)
            notePromptWrite(resolved.context)
            if secret { scheduleSensitiveClear() }
            HUD.show(withheldNote ?? "Prompt copied", systemImage: withheldNote == nil ? "doc.on.doc" : "eye.slash")
        case let .openInAI(target):
            windows.hidePanel()
            await openInAI(text, target: target ?? preferences.defaultAITarget, concealed: secret) {
                self.notePromptWrite(resolved.context)
            }
        }
    }

    private func notePromptWrite(_ context: TemplateContext) {
        guard let changeCount = paster.lastWriteChangeCount else { return }
        lastPromptWrite = (changeCount, context.clipboardText)
    }

    /// Copies the prompt, opens the AI app and pastes it in once its window is ready. Web targets
    /// (and apps that aren't installed) get the copied prompt and the website: pasting into a browser
    /// by timing is unreliable (focus may be in the address bar, the page still loading).
    func openInAI(_ text: String, target: AITarget, concealed: Bool = false, didCopy: (() -> Void)? = nil) async {
        paster.copy(.text(text, rtf: nil), concealed: concealed)
        didCopy?()
        let written = paster.lastWriteChangeCount
        if concealed { scheduleSensitiveClear() }
        let copiedHint = "Prompt copied — press ⌘V in \(target.title)"
        let workspace = NSWorkspace.shared
        guard let bundleID = target.bundleIdentifier,
              let appURL = workspace.urlForApplication(withBundleIdentifier: bundleID) else {
            workspace.open(target.webURL)
            HUD.show(copiedHint, systemImage: target.systemImage)
            return
        }
        let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let opened = try? await workspace.openApplication(at: appURL, configuration: configuration)
        guard let app = opened ?? NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
            HUD.show(copiedHint, systemImage: target.systemImage)
            return
        }
        guard preferences.autoPaste, paster.isAccessibilityTrusted else {
            HUD.show(copiedHint, systemImage: target.systemImage)
            return
        }
        let readiness = await waitUntilReady(app, timeout: wasRunning ? 4 : 12)
        guard readiness.ready else {
            HUD.show(copiedHint, systemImage: target.systemImage)
            return
        }
        // Give the app's web UI a moment to focus its message box (longer on a cold start).
        let settle: Duration = wasRunning && readiness.windowRightAway ? .milliseconds(400) : .milliseconds(1_500)
        try? await Task.sleep(for: settle)
        // Re-check right before posting: the user may have switched apps, or copied something else.
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              written == nil || paster.pasteboard.changeCount == written else {
            HUD.show(copiedHint, systemImage: target.systemImage)
            return
        }
        paster.sendPasteKeystroke()
        if preferences.playSounds { NSSound(named: "Pop")?.play() }
        HUD.show("Pasted into \(target.title) — press ⌘V if it didn't appear", systemImage: target.systemImage)
    }

    /// Waits until `app` has finished launching, is frontmost and has a focused window (checked through
    /// Accessibility; works for Electron's native windows too).
    private func waitUntilReady(_ app: NSRunningApplication, timeout: TimeInterval) async -> (ready: Bool, windowRightAway: Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        var firstCheck = true
        while Date() < deadline, !app.isTerminated {
            if app.isFinishedLaunching,
               NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
               Self.hasFocusedWindow(app.processIdentifier) {
                return (true, firstCheck)
            }
            firstCheck = false
            try? await Task.sleep(for: .milliseconds(100))
        }
        return (false, false)
    }

    private static func hasFocusedWindow(_ pid: pid_t) -> Bool {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.5)
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &value) == .success
            && value != nil
    }

    private func waitUntilFrontmost(pid: pid_t, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    /// Saves a text clip as a prompt (auto title unless the clip was renamed, tags, collection,
    /// variables). Also used for suggestions. A clip that already is a prompt opens that one instead
    /// of creating a duplicate.
    @discardableResult
    func saveAsPrompt(_ clip: ClipItem) -> Prompt? {
        guard clip.contentType == .text, let text = clip.text, !clip.isSensitive, prompts.isLoaded else { return nil }
        if let existing = prompts.existingPrompt(matching: text, sourceClipID: clip.id) {
            if clip.promptSuggestion != .accepted { clips.setSuggestion(clip.id, .accepted) }
            HUD.show("Already in Prompts", systemImage: "sparkles")
            return existing
        }
        let prompt = prompts.createFromText(text, title: clip.customTitle, sourceClipID: clip.id)
        if clip.promptSuggestion != .accepted { clips.setSuggestion(clip.id, .accepted) }
        HUD.show("Saved to Prompts", systemImage: "sparkles")
        return prompt
    }

    func dismissSuggestion(_ clip: ClipItem) {
        clips.setSuggestion(clip.id, .dismissed)
    }

    /// Suggestions captured while the library was locked may already be prompts.
    private func reconcileSuggestions() {
        for clip in clips.suggestions {
            guard let text = clip.text, prompts.existingPrompt(matching: text, sourceClipID: clip.id) != nil else { continue }
            clips.setSuggestion(clip.id, .accepted)
        }
    }

    /// Exports the prompt library to a user-chosen file.
    func exportPrompts() {
        guard isUnlocked else {
            HUD.show("Unlock the vault to export prompts", systemImage: "lock.fill")
            return
        }
        do {
            let data = try prompts.exportData()
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "Paste Engine Prompts.json"
            panel.allowedContentTypes = [.json]
            NSApp.activate()
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try data.write(to: url, options: .atomic)
            HUD.show("Exported \(Formatters.count(prompts.prompts.count, unit: "prompt"))", systemImage: "square.and.arrow.up")
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Imports a prompt file; prompts already in the library are merged, not duplicated.
    func importPrompts() {
        guard isUnlocked else {
            HUD.show("Unlock the vault to import prompts", systemImage: "lock.fill")
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json] + [Self.backupType].compactMap { $0 }
        panel.allowsMultipleSelection = false
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if url.pathExtension.lowercased() == "pebackup" {
            restorePrompts(fromBackup: url)
            return
        }
        do {
            let result = try prompts.importData(try Data(contentsOf: url))
            HUD.show(Self.importMessage(result), systemImage: "square.and.arrow.down")
            if result.added > 0 { backUpPromptsNow() }
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: Prompt backups

    private static let backupType = UTType(filenameExtension: "pebackup")

    /// Turns on automatic encrypted prompt backups with a new recovery key and writes the first backup.
    /// The caller shows the key once; only its public half is kept.
    func enablePromptBackups() -> BackupRecoveryKey {
        let key = promptBackup.enable()
        backUpPromptsNow()
        return key
    }

    /// Writes a backup now if backups are on and the library changed since the last one.
    func backUpPromptsNow() {
        guard phase == .unlocked, prompts.isLoaded, promptBackup.isEnabled else { return }
        let backup = promptBackup
        let prompts = prompts
        Task { await backup.backUpIfDue(prompts: prompts.prompts, collections: prompts.collections, force: true) }
    }

    /// Shows the backups folder in Finder (the newest backup selected).
    func showPromptBackups() {
        let folder = PromptBackup.folder
        if let newest = BackupArchive.backups(in: folder).first {
            NSWorkspace.shared.activateFileViewerSelecting([newest])
        } else {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            NSWorkspace.shared.open(folder)
        }
    }

    /// Settings › Prompts › Restore: pick a `.pebackup` (the backups folder first), then the recovery key.
    func restorePromptsFromBackup() {
        guard isUnlocked else {
            HUD.show("Unlock the vault to restore prompts", systemImage: "lock.fill")
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Self.backupType].compactMap { $0 }
        panel.allowsMultipleSelection = false
        panel.directoryURL = PromptBackup.folder
        panel.message = "Choose a Paste Engine prompt backup"
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        restorePrompts(fromBackup: url)
    }

    /// Asks for the recovery key (retrying on a typo or the wrong key), decrypts the backup and merges it
    /// into the library like an import (nothing is duplicated).
    private func restorePrompts(fromBackup url: URL) {
        let info: BackupSeal.Info
        do {
            info = try PromptBackup.info(at: url)
        } catch {
            lastError = Self.describe(error)
            return
        }
        let date = info.createdAt.formatted(.dateTime.day().month(.abbreviated).year().hour().minute()
            .locale(Formatters.displayLocale))
        let alert = NSAlert()
        alert.messageText = "Restore prompts from this backup?"
        let intro = "Backup from \(date), made for recovery key \(info.recoveryKeyFingerprint). "
            + "Enter that recovery key. Prompts you already have are merged, not duplicated."
        alert.informativeText = intro
        alert.addButton(withTitle: "Restore")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 24))
        field.placeholderString = "XXXXX-XXXXX-XXXXX-…"
        field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate()
        while alert.runModal() == .alertFirstButtonReturn {
            do {
                let export = try PromptBackup.decryptedExport(from: url, recoveryKey: field.stringValue)
                let result = try prompts.importData(export)
                HUD.show(result.added == 0 && result.merged > 0 ? "Everything in this backup is already in your library"
                                                                 : Self.importMessage(result).replacingOccurrences(of: "Imported", with: "Restored"),
                         systemImage: "clock.arrow.circlepath")
                return
            } catch let error as BackupError where error == .invalidRecoveryKey || error == .wrongRecoveryKey {
                alert.informativeText = intro + "\n\n" + Self.describe(error)  // let the user fix the key
            } catch {
                lastError = Self.describe(error)
                return
            }
        }
    }

    private static func describe(_ error: Error) -> String {
        let localized = error as? LocalizedError
        return [localized?.errorDescription ?? error.localizedDescription, localized?.recoverySuggestion]
            .compactMap { $0 }.joined(separator: " ")
    }

    /// Copies text that must not linger: concealed (kept off other devices, skipped by clipboard
    /// managers) and wiped after the "clear clipboard" delay.
    func copySecret(_ text: String, message: String) {
        paster.copy(.text(text, rtf: nil), concealed: true)
        scheduleSensitiveClear()
        HUD.show(message, systemImage: "doc.on.doc")
    }

    static func importMessage(_ result: PromptStore.ImportResult) -> String {
        if result.added == 0 {
            return result.merged > 0 ? "Everything in this file is already in your library" : "No prompts imported"
        }
        let imported = "Imported \(Formatters.count(result.added, unit: "prompt"))"
        return result.merged > 0 ? "\(imported) · \(Formatters.count(result.merged)) already in your library" : imported
    }

    // MARK: Shortcuts, permissions, login item

    func applyHotKeys() {
        let center = HotKeyCenter.shared
        var conflicts: Set<HotKeyID> = []
        if !center.register(preferences.clipboardHotKey, for: .clipboardPanel, handler: { [weak self] in
            self?.windows.togglePanel(.clipboard)
        }) { conflicts.insert(.clipboardPanel) }
        if !center.register(preferences.promptsHotKey, for: .promptsPanel, handler: { [weak self] in
            self?.windows.togglePanel(.prompts)
        }) { conflicts.insert(.promptsPanel) }
        hotKeyConflicts = conflicts
    }

    func setHotKey(_ combo: KeyCombo, for id: HotKeyID) {
        switch id {
        case .clipboardPanel: preferences.clipboardHotKey = combo
        case .promptsPanel: preferences.promptsHotKey = combo
        }
        applyHotKeys()
    }

    func refreshAccessibility() {
        let access = monitor.pasteboardAccessBehavior
        if access != pasteboardAccess { pasteboardAccess = access }
        let trusted = paster.isAccessibilityTrusted
        if trusted != isAccessibilityTrusted { isAccessibilityTrusted = trusted }
        if !trusted, accessibilityTimer == nil {
            // Poll until granted so the UI flips to "Allowed" the moment the user flips the switch.
            accessibilityTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshAccessibility() }
            }
        } else if trusted {
            accessibilityTimer?.invalidate()
            accessibilityTimer = nil
        }
    }

    func requestAccessibility() {
        paster.requestAccessibilityPermission()
        refreshAccessibility()
    }

    /// System Settings › Privacy & Security › Paste from Other Apps.
    func openPastePrivacySettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Pasteboard",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard",
            "x-apple.systempreferences:com.apple.preference.security",
        ]
        for string in urls {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { break }
        }
    }

    func openAccessibilitySettings() {
        paster.openAccessibilitySettings()
        refreshAccessibility()
    }

    /// The "Open at login" switch. `preferences.launchAtLogin` keeps the user's intent; the switch
    /// itself shows macOS's real state (`SettingsLoginItemState`), with the fix-it when they differ.
    func setLaunchAtLogin(_ enabled: Bool) {
        preferences.launchAtLogin = enabled
        guard !AppEnvironment.isDemo else { return }
        guard launchAtLoginEligible else {
            lastError = "Move Paste Engine to Applications to start it at login."
            refreshLaunchAtLogin()
            return
        }
        preferences.launchAtLoginInitialized = true
        if enabled, LaunchAtLogin.status == .requiresApproval {
            // Registered already and switched off in System Settings: only the user can turn it on
            // there, and registering again would change nothing.
            LaunchAtLogin.openSystemSettings()
            refreshLaunchAtLogin()
            return
        }
        if !LaunchAtLogin.setEnabled(enabled) {
            lastError = LaunchAtLogin.status == .requiresApproval
                ? "Turn on Paste Engine in System Settings › General › Login Items."
                : "macOS didn't accept the login item change. Try again in System Settings › General › Login Items."
        }
        refreshLaunchAtLogin()
    }

    /// Reads macOS's login item status. A definite answer (registered and allowed, or not registered)
    /// becomes the stored intent too, so a login item removed elsewhere is not registered again behind
    /// the user's back; "needs approval" leaves the intent alone (the switch shows it as off).
    func refreshLaunchAtLogin() {
        let status = LaunchAtLogin.status
        if status != launchAtLoginStatus { launchAtLoginStatus = status }
        guard !AppEnvironment.isDemo, launchAtLoginEligible, preferences.launchAtLoginInitialized else { return }
        switch status {
        case .enabled where !preferences.launchAtLogin: preferences.launchAtLogin = true
        case .notRegistered where preferences.launchAtLogin: preferences.launchAtLogin = false
        default: break
        }
    }

    /// Registers the login item once, on the first launch from an Applications folder (default on).
    /// Afterwards macOS's status is the source of truth: a login item the user removed or disabled in
    /// System Settings is never registered again behind their back.
    private func syncLaunchAtLogin() {
        if !AppEnvironment.isDemo, launchAtLoginEligible, !preferences.launchAtLoginInitialized {
            if preferences.launchAtLogin { LaunchAtLogin.setEnabled(true) }
            preferences.launchAtLoginInitialized = true
        }
        refreshLaunchAtLogin()
    }

    func finishOnboarding() {
        preferences.hasCompletedOnboarding = true
        windows.closeOnboarding()
        HUD.show("Press \(preferences.clipboardHotKey.displayString) anytime", systemImage: "command")
    }

    // MARK: Storage

    func refreshStorage() {
        Task {
            await queue.drain()
            storageBytes = await records.storageBytes()
        }
    }

    private func scheduleStorageRefresh() {
        guard !storageRefreshPending else { return }
        storageRefreshPending = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            storageRefreshPending = false
            refreshStorage()
        }
    }

    // MARK: Feedback

    /// - Parameter autoPasteBlocked: ⌘V wasn't sent on purpose (no paste target), not for lack of access.
    private func feedback(_ outcome: PasteOutcome, autoPasteBlocked: Bool = false) {
        switch outcome {
        case .pasted:
            if preferences.playSounds { NSSound(named: "Pop")?.play() }
        case .copied:
            if preferences.autoPaste, !autoPasteBlocked, !paster.isAccessibilityTrusted {
                HUD.show("Copied — allow Accessibility to paste automatically", systemImage: "hand.raised")
            } else {
                HUD.show("Copied — press ⌘V to paste", systemImage: "doc.on.clipboard")
            }
        }
    }

    /// Wipes a secret we put on the clipboard after the configured delay (if it is still there).
    private func scheduleSensitiveClear() {
        let seconds = preferences.clearSensitivePasteboardAfter
        guard seconds > 0, let changeCount = paster.lastWriteChangeCount else { return }
        pendingSensitiveClear?.task.cancel()  // an older one is moot: its change count no longer matches
        let task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            self.paster.clearPasteboard(ifChangeCountIs: changeCount)
            if self.pendingSensitiveClear?.changeCount == changeCount { self.pendingSensitiveClear = nil }
        }
        pendingSensitiveClear = (changeCount, task)
    }

    /// Before quitting: wipes a secret we put on the clipboard now instead of leaving it behind. Still
    /// a no-op when the user copied something else since.
    func clearPendingSensitivePasteboard() {
        guard let pending = pendingSensitiveClear else { return }
        pending.task.cancel()
        pendingSensitiveClear = nil
        paster.clearPasteboard(ifChangeCountIs: pending.changeCount)
    }

    // MARK: Timers & system events

    private func startTimers() {
        maintenanceTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.maintenance() }
        }
        maintenanceTimer?.tolerance = 5
    }

    private func maintenance() {
        clips.sweep()  // also while locked: expired secrets are deleted by ID
        bindVaultToSecureEnclaveIfPending()
        if phase == .unlocked, !isBusy, promptBackup.isEnabled {
            let prompts = prompts
            let backup = promptBackup
            Task { await backup.backUpIfDue(prompts: prompts.prompts, collections: prompts.collections) }
        }
        // Idle auto-lock; also cancels a Touch ID prompt left open.
        guard vault.requiresUserPresence, phase == .unlocked || phase == .unlocking,
              preferences.autoLockMinutes > 0 else { return }
        let anyInput = CGEventType(rawValue: ~0)!
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        if idle >= TimeInterval(preferences.autoLockMinutes * 60) { lock() }
    }

    /// Policy or expiry changes apply to secrets already saved, right away — from Settings or anywhere.
    private func observeSensitivePolicy() {
        withObservationTracking {
            _ = preferences.sensitivePolicy
            _ = preferences.sensitiveExpiryMinutes
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.applySensitivePolicy()
                self.observeSensitivePolicy()
            }
        }
    }

    private func observeSystemEvents() {
        let center = NSWorkspace.shared.notificationCenter
        let lockNames: [Notification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ]
        for name in lockNames {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lockForSystemEvent() }
            })
        }
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.lockForSystemEvent() }
        })
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.retryVaultAfterSystemEvent() }
            })
        }
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.retryVaultAfterSystemEvent() }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshAccessibility()
                self?.refreshLaunchAtLogin()
            }
        })
    }

    private func lockForSystemEvent() {
        clearPendingSensitivePasteboard()  // sleep / screen lock: don't leave a just-pasted secret behind
        windows.hidePanel()
        statusBar?.closeDashboard(animated: false)
        if preferences.lockOnSleep { lock() }
    }

    private func handleOpenFlag() {
        guard let target = AppEnvironment.openTarget else { return }
        let parts = target.split(separator: ":").map(String.init)
        switch parts.first {
        case "panel": windows.showPanel(.clipboard)
        case "prompts": windows.showPanel(.prompts)
        case "library":
            windows.showLibrary(parts.count > 1 && parts[1] == "prompts" ? .prompts(.all) : nil)
        case "settings":
            windows.showSettings(parts.count > 1 ? SettingsTab(rawValue: parts[1]) : nil)
        case "onboarding": windows.showOnboarding()
        case "dashboard":
            // Once the status item has been laid out, so the dashboard hangs from it.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                self.statusBar?.showDashboard()
            }
        default: break
        }
    }
}
