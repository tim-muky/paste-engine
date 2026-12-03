PASTE ENGINE — API REFERENCE (one SwiftPM target, Swift 5 mode, all declarations internal)
Everything below compiles today (generated from a symbol graph of the module, then checked). Items marked "extra" go beyond SPEC §5. "INTERNAL" helpers exist but app code should not call them.

════════ CORE (Sources/PasteEngine/Core) — read-only ════════
enum AppEnvironment {
  static let bundleIdentifier: String          // "app.pasteengine.mac"
  static let appName: String                   // "Paste Engine"
  static let arguments: [String]
  static let snapshotDirectory: URL?           // --snapshot=<dir>
  static let isDemo: Bool                      // --demo or snapshot
  static let isSelfTest: Bool                  // --self-test
  static let openTarget: String?               // --open=panel|prompts|library|settings|onboarding
  static let demoInstanceSuffix: String
  static var supportDirectory: URL { get }     // ~/Library/Application Support/PasteEngine (or -Demo)
  static var vaultDirectory: URL { get }       // supportDirectory/Vault
  static var instanceLockFile: URL { get }     // supportDirectory/.instance.lock (flock: one process per vault)
  static var keychainService: String { get }   // "app.pasteengine.vault" (demo: "app.pasteengine.vault.demo"+suffix)
  static let demoDefaultsSuite: String
  static let defaults: UserDefaults            // .standard, or the demo suite
  static let markerPasteboardType: NSPasteboard.PasteboardType     // "app.pasteengine.marker"
  static let concealedPasteboardType: NSPasteboard.PasteboardType  // "org.nspasteboard.ConcealedType"
}
enum Log { static let app, vault, clipboard, prompts, ui: Logger }   // never log content

enum ClipContentType: String, Codable, Sendable, CaseIterable { case text, image, file }
enum ClipCategory: String, Codable, Sendable, CaseIterable, Identifiable {
  case plain, richText, link, email, phone, color, code, json, number, path, image, file
  var id: String; var displayName: String; var systemImage: String }
struct RGBAColor: Codable, Hashable, Sendable { var red, green, blue, alpha: Double
  init(red: Double, green: Double, blue: Double, alpha: Double = 1) }
enum SensitiveKind: String, Codable, Sendable, CaseIterable {
  case privateKey, apiKey, accessToken, jwt, creditCard, iban, password, oneTimeCode
  var label: String /* "API key"… */; var systemImage: String }
enum PromptSuggestionState: String, Codable, Sendable { case none, suggested, accepted, dismissed }
struct ClipItem: Identifiable, Codable, Hashable, Sendable {
  var id: UUID; var contentType: ClipContentType; var category: ClipCategory
  var text: String?; var rtfData: Data?; var htmlData: Data? /* Chromium/Electron formatting; never rendered */; var filePaths: [String]?
  var imageBlobID: UUID?; var imageUTType: String?; var thumbnailPNG: Data?; var imageWidth: Int?; var imageHeight: Int?
  var ocrText: String?; var color: RGBAColor?; var customTitle: String?
  var sourceBundleID: String?; var sourceAppName: String?
  var createdAt: Date; var lastUsedAt: Date; var copyCount: Int; var pasteCount: Int; var isPinned: Bool
  var sensitiveKind: SensitiveKind?; var expiresAt: Date?; var contentHash: String
  var promptScore: Double; var promptSuggestion: PromptSuggestionState
  init(id: UUID = UUID(), contentType: ClipContentType, category: ClipCategory, text: String? = nil, rtfData: Data? = nil, htmlData: Data? = nil, filePaths: [String]? = nil, imageBlobID: UUID? = nil, imageUTType: String? = nil, thumbnailPNG: Data? = nil, imageWidth: Int? = nil, imageHeight: Int? = nil, ocrText: String? = nil, color: RGBAColor? = nil, customTitle: String? = nil, sourceBundleID: String? = nil, sourceAppName: String? = nil, createdAt: Date = .now, lastUsedAt: Date = .now, copyCount: Int = 1, pasteCount: Int = 0, isPinned: Bool = false, sensitiveKind: SensitiveKind? = nil, expiresAt: Date? = nil, contentHash: String, promptScore: Double = 0, promptSuggestion: PromptSuggestionState = .none)
  init(from decoder: Decoder) throws          // lenient
  var isSensitive: Bool; var fileURLs: [URL]; var displayTitle: String; var previewText: String /* ≤4000 chars */
  var searchText: String /* lower-cased, text/OCR bounded to searchablePrefix (50_000) */; var characterCount: Int; var wordCount: Int; var lineCount: Int
  var hasFormatting: Bool /* rtfData or htmlData */; static let searchablePrefix: Int /* displayTitle scans an 8 KB head */ }
struct Prompt: Identifiable, Codable, Hashable, Sendable {
  var id: UUID; var title: String; var body: String; var collectionID: UUID?; var tags: [String]; var isFavorite: Bool
  var notes: String; var createdAt: Date; var updatedAt: Date; var lastUsedAt: Date?; var useCount: Int; var sourceClipID: UUID?
  init(id: UUID = UUID(), title: String, body: String, collectionID: UUID? = nil, tags: [String] = [], isFavorite: Bool = false, notes: String = "", createdAt: Date = .now, updatedAt: Date = .now, lastUsedAt: Date? = nil, useCount: Int = 0, sourceClipID: UUID? = nil)
  var searchText: String; var snippet: String /* 1 line, ≤180 */; func frecency(now: Date = .now) -> Double }
enum CollectionColor: String, Codable, Sendable, CaseIterable, Identifiable { case blue, indigo, purple, pink, red, orange, yellow, green, mint, teal, gray; var id: String }
struct PromptCollection: Identifiable, Codable, Hashable, Sendable { var id: UUID; var name: String; var systemImage: String; var color: CollectionColor; var sortIndex: Int; var createdAt: Date
  init(id: UUID = UUID(), name: String, systemImage: String = "folder", color: CollectionColor = .indigo, sortIndex: Int = 0, createdAt: Date = .now) }
struct KeyCombo: Codable, Hashable, Sendable { var keyCode: UInt32; var carbonModifiers: UInt32
  init(keyCode: UInt32, carbonModifiers: UInt32)
  static let cmd: UInt32 /*0x100*/, shift /*0x200*/, option /*0x800*/, control /*0x1000*/
  static let defaultClipboard: KeyCombo /* ⇧⌘V */; static let defaultPrompts: KeyCombo /* ⌃⌘P */ }
enum RetentionPeriod: String, Codable, Sendable, CaseIterable, Identifiable { case day, week, month, quarter, year, forever; var id: String; var title: String; var interval: TimeInterval? }
enum SensitivePolicy: String, Codable, Sendable, CaseIterable, Identifiable { case skip, expire, keep; var id: String; var title: String; var explanation: String }
enum AITarget: String, Codable, Sendable, CaseIterable, Identifiable { case claude, chatgpt, perplexity, gemini; var id: String; var title: String; var bundleIdentifier: String?; var webURL: URL; var systemImage: String }
struct SelfTestResult: Sendable { var module: String; var name: String; var passed: Bool; var detail: String
  init(module: String, name: String, passed: Bool, detail: String = "") }
@MainActor @Observable final class Preferences {   // each property persists on didSet
  init(defaults: UserDefaults = AppEnvironment.defaults)
  var launchAtLogin: Bool /*true*/; var showMenuBarIcon: Bool /*true*/; var playSounds: Bool /*false*/; var hasCompletedOnboarding: Bool
  var clipboardHotKey: KeyCombo; var promptsHotKey: KeyCombo; var autoPaste: Bool /*true*/; var pastePlainTextByDefault: Bool; var panelResetsOnOpen: Bool /*true*/
  var historyLimit: Int /*500*/; var retention: RetentionPeriod /*.month*/; var captureImages, captureFiles, captureRichText, recognizeTextInImages: Bool /*true*/
  var ignoreConcealed: Bool /*true*/; var excludedBundleIDs: [String]; var sensitivePolicy: SensitivePolicy /*.expire*/; var sensitiveExpiryMinutes: Int /*10*/
  var clearSensitivePasteboardAfter: Int /*60 s, 0 = never*/; var requireUnlock: Bool; var autoLockMinutes: Int /*15*/; var lockOnSleep: Bool /*true*/
  var suggestPrompts: Bool /*true*/; var defaultAITarget: AITarget /*.claude*/; var didSeedPrompts: Bool
  var launchAtLoginInitialized: Bool   // the login item was set up once (first launch from Applications); macOS's state wins afterwards
  static let defaultExcludedBundleIDs: [String]   // incl. com.apple.Passwords and com.apple.Passwords.MenuBarExtra
  func isExcluded(bundleID: String?) -> Bool }    // exact or nested ID ("com.apple.Passwords" covers ".MenuBarExtra"), case-insensitive

════════ A — SECURITY (Sources/PasteEngine/Security) ════════
enum RecordKind: UInt8, CaseIterable, Sendable { case clip = 1, prompt = 2, blob = 3, collection = 4
  var folderName: String }   // "clips" "prompts" "blobs" "collections"
enum VaultError: Error, LocalizedError, Equatable {   // extra: Equatable
  case locked, notPrepared, authenticationCancelled, authenticationFailed, keychain(OSStatus), corruptRecord, wrongKind, unsupportedVersion, secureEnclave(String)
  var errorDescription: String? { get }              // user-facing messages
  var isUnavailableWhileMacLocked: Bool { get } }     // == .secureEnclave(macLockedMessage): transient, retry after the Mac is unlocked
struct VaultStatus: Equatable, Sendable {
  init(isPrepared: Bool, isUnlocked: Bool, hardwareBound: Bool, requiresUserPresence: Bool, keyCreatedAt: Date? = nil, keyFingerprint: String, keyProtectionDescription: String, secureEnclaveAvailable: Bool = false)
  var isPrepared, isUnlocked, hardwareBound, requiresUserPresence: Bool; var keyCreatedAt: Date?
  var keyFingerprint: String              // "3F9A·1C2B·77E0·9D41"; "—" if unprepared
  var keyProtectionDescription: String    // "Secure Enclave + Keychain · this Mac only" | "Secure Enclave + Touch ID · this Mac only" | "Keychain · this Mac only" | "Keychain + Touch ID · this Mac only" | "Not set up"
  var secureEnclaveAvailable: Bool        // this Mac has a Secure Enclave the vault may use (false when unprepared)
  var isSecureEnclaveBindingPending: Bool { get }   // isPrepared && !hardwareBound && secureEnclaveAvailable → UI: "Activates when your Mac is unlocked"
  static let algorithmDescription: String // "HPKE · X25519 · ChaCha20-Poly1305"
  static let unprepared: VaultStatus }    // extra
final class KeyVault: @unchecked Sendable {   // thread-safe
  convenience init(keychainService: String, keychainAccount: String = "vault-key-v1")
  init(keychainService: String, keychainAccount: String, secureEnclaveAllowed: Bool, secureEnclaveAccessibility: CFString = VaultKeyWrap.defaultAccessibility)  // tests only
  static let rotationAccountSuffix: String   // ".rotation"
  let keychainService: String; let keychainAccount: String; let secureEnclaveAllowed: Bool; let secureEnclaveAccessibility: CFString
  var status: VaultStatus { get }
  var isPrepared: Bool { get }; var isUnlocked: Bool { get }; var requiresUserPresence: Bool { get }; var hardwareBound: Bool { get }
  var hasPendingRotation: Bool { get }; var canResumeRotation: Bool { get }
  var secureEnclaveAvailable: Bool { get }       // secureEnclaveAllowed && SecureEnclave.isAvailable
  func prepare() throws                          // = prepare(allowKeychainUI: false). Loads or creates the key with no UI; a fresh vault is left UNLOCKED
  func prepare(allowKeychainUI: Bool) throws
  func prepare(allowKeychainUI: Bool = false, newVaultRequiresUserPresence: Bool) throws   // a NEW key (first run / after erase) is Touch ID-protected from the start; no prompt
  func unlock(reason: String) async throws       // silent unless requiresUserPresence (then ONE prompt); calls prepare(allowKeychainUI: true) if needed; throws .authenticationCancelled if lock() happened meanwhile; .secureEnclave("Not available while this Mac is locked.") is retryable
  func unlock(reason: String, bindToSecureEnclave: Bool) async throws   // false skips the Keychain-only → SE upgrade (self tests)
  @discardableResult func bindToSecureEnclaveIfPossible(force: Bool = false) -> Bool
                                                 // Keychain-only → Secure Enclave outside unlock; call OFF the main thread on screen unlock
                                                 // (force: true) and from maintenance. No-op (never a prompt) when locked, bound, rotation pending,
                                                 // user presence required, or no SE. Throttled by secureEnclaveRetryInterval (60 s) after a failure.
                                                 // Returns hardwareBound afterwards.
  func lock()                                    // wipes private keys, cancels a pending unlock
  func seal(_ plaintext: Data, kind: RecordKind, id: UUID) throws -> Data   // works while locked; .notPrepared; POSIXError(.EFBIG) > 256 MiB
  func open(_ sealed: Data, kind: RecordKind, id: UUID) throws -> Data      // .locked / .notPrepared / .wrongKind / .unsupportedVersion / .corruptRecord
  func setRequiresUserPresence(_ required: Bool, reason: String) async throws // must be unlocked (.locked, no prompt); always authenticates first; re-wraps the same key
  static func authenticate(reason: String) async throws -> LAContext
  func destroy() throws                          // crypto-shred: deletes Keychain items, wipes memory
  // rotation hooks (used by RecordStore; don't call directly)
  func beginKeyRotation() throws; func resealForRotation(_ sealed: Data, kind: RecordKind, id: UUID) throws -> Data?; func commitKeyRotation() throws; func abandonKeyRotation()
  // test seams: var bundlesInMemoryContainRawPrivateKey: Bool; func setUnlockWillApplyHook(_ hook: (@Sendable () -> Void)?)
}
actor RecordStore {
  init(vault: KeyVault, rootDirectory: URL)      // creates folders (0700, excluded from backup), removes stale temp files
  nonisolated let vault: KeyVault; nonisolated let rootDirectory: URL
  static let normalizedDate: Date                // 2001-01-01 UTC
  nonisolated func folderURL(for kind: RecordKind) -> URL
  nonisolated func fileURL(kind: RecordKind, id: UUID) -> URL      // <root>/<folder>/<UUID>.pev
  func save<T: Encodable & Sendable>(_ value: T, kind: RecordKind, id: UUID) throws   // works while locked
  func saveBlob(_ data: Data, id: UUID) throws                                        // works while locked
  func load<T: Decodable & Sendable>(_ type: T.Type, kind: RecordKind, id: UUID) throws -> T   // missing → CocoaError(.fileReadNoSuchFile); symlink → throws
  func loadBlob(id: UUID) throws -> Data
  func loadAll<T: Decodable & Sendable>(_ type: T.Type, kind: RecordKind) throws -> (items: [T], failures: Int)  // sorted by UUID; resumes an interrupted rotation; .locked
  func delete(kind: RecordKind, id: UUID)        // missing is fine; does NOT delete a clip's image blob
  func deleteAll(kind: RecordKind)
  func recordIDs(kind: RecordKind) -> [UUID]     // canonical <UUID>.pev names only
  func storageBytes() -> Int64
  func rotateKeys() throws                       // must be unlocked; synchronous inside the actor
  @discardableResult func resumeInterruptedRotation() throws -> Bool   // extra
  func destroyVault() throws                     // vault.destroy() + delete all files
}
// JSON: default JSONEncoder/JSONDecoder (dates as Double). All writes MUST go through RecordStore (rotation lock).
enum SensitiveDetector {
  static let maximumScanBytes: Int              // 10 KB: whole-text + heuristic rules (OTP, card, IBAN, password-like) only up to here
  static let maximumStructuredScanBytes: Int    // 256 KB: keys, tokens, JWTs, credential URLs, labelled secrets scanned in full
  static let maximumLargeTextWindowBytes: Int   // above 256 KB: token/JWT rules on windows at fixed prefixes (sk-ant-, AKIA, ghp_, eyJ…), ≤ 256 KB of windows
  static func scan(_ text: String) -> SensitiveKind?   // pure, thread-safe; PEM keys at any size; up to ~100 ms at 256 KB
  static func detect(_ text: String, markedConcealed: Bool = false) async -> SensitiveKind? }
                                                // use this for captures: > 10 KB scanned off the caller's actor; markedConcealed → .password if no rule matched
enum RecordFormat {   // INTERNAL file format
  static let magic: [UInt8] /*"PEV1"*/, version: UInt8 /*1*/, headerLength: Int /*6*/, fileExtension: String /*"pev"*/, hpkeInfo: Data
  static let encapsulatedKeyLength /*32*/, tagLength /*16*/, minimumBucket /*256*/, largeBucketStep /*64 KiB*/, maximumPayloadBytes: Int /*256 MiB*/
  static var maximumRecordFileBytes: Int
  static func header(kind: RecordKind) -> Data; static func associatedData(kind: RecordKind, id: UUID) -> Data
  static func assemble(kind: RecordKind, encapsulatedKey: Data, ciphertext: Data) throws -> Data
  struct Parsed { var kind: RecordKind; var encapsulatedKey: Data; var ciphertext: Data }
  static func parse(_ sealed: Data, expectedKind: RecordKind) throws -> Parsed
  static func bucketSize(forPayloadCount payloadCount: Int) -> Int; static func pad(_ payload: Data) throws -> Data; static func unpad(_ padded: Data) throws -> Data }
// INTERNAL helpers: struct KeychainStore: Sendable (init(service:account:label:), read(allowUI:), write(_:) -> Location, delete()),
//   struct VaultKeyBundle: Codable, enum VaultKeyWrap, enum VaultErrorMapping (static let macLockedMessage), enum RecordStoreFiles, enum SensitiveDetectorRules
// Encrypted prompt backups (sealed to a recovery key the app never stores; see docs/SECURITY.md)
struct BackupRecoveryKey: Sendable {
  static func generate() -> BackupRecoveryKey
  init(displayString: String) throws             // forgiving (case, spaces/dashes, O→0, I/L→1); BackupError.invalidRecoveryKey on typos (16-bit checksum)
  var displayString: String { get }              // 55 Crockford Base32 symbols, 11 groups of 5 — show ONCE, then drop
  var publicKey: Data { get }                    // X25519 raw 32 B — the only thing to persist (Preferences)
  var fingerprint: String { get } }              // "3F9A·1C2B·77E0·9D41"
enum BackupError: LocalizedError, Equatable { case notABackup, unsupportedVersion, invalidRecoveryKey, wrongRecoveryKey, damaged, tooLarge }
enum BackupSeal {   // "PEPB" | v1 | content | createdAt | fingerprint(8) | HPKE enc | ciphertext; AAD = header
  static func seal(_ plaintext: Data, to recoveryPublicKey: Data, createdAt: Date = Date()) throws -> Data   // public key only
  static func info(_ sealed: Data) throws -> Info  /* createdAt, recoveryKeyFingerprint — no key needed */
  static func open(_ sealed: Data, recoveryKey: BackupRecoveryKey) throws -> (plaintext: Data, createdAt: Date) }
enum BackupArchive {  // "<folder>/Paste Engine Prompts yyyy-MM-dd.pebackup", 0600, atomic, newest 4 kept
  static let fileExtension: String /*"pebackup"*/, defaultKeepCount: Int /*4*/
  @discardableResult static func write(_ plaintext: Data, sealedTo recoveryPublicKey: Data, in folder: URL, date: Date = Date(), keep: Int = 4) throws -> URL
  static func backups(in folder: URL) -> [URL]   // newest first
  static func prune(_ folder: URL, keep: Int = 4); static func info(at url: URL) throws -> BackupSeal.Info
  static func open(_ url: URL, recoveryKey: BackupRecoveryKey) throws -> (plaintext: Data, createdAt: Date) }
enum SecuritySelfTests { @MainActor static func run() async -> [SelfTestResult]  // Keychain service "app.pasteengine.selftest"
  static let moduleName: String; static let keychainService: String }

════════ B — CLIPBOARD (Sources/PasteEngine/Clipboard) ════════
struct CapturedContent: Sendable {
  enum Payload: Sendable { case text(String, rtf: Data?, html: Data? = nil), image(Data, uti: String), files([URL]) }
                                                 // `.text(x, rtf: y)` still builds; pattern matches need 3 elements
  var payload: Payload; var sourceBundleID: String?; var sourceAppName: String?; var changeCount: Int; var capturedAt: Date
  var isConcealed: Bool = false                  // source marked it org.nspasteboard.ConcealedType (recorded only when ignoreConcealed is off)
  init(payload: CapturedContent.Payload, sourceBundleID: String? = nil, sourceAppName: String? = nil, changeCount: Int, capturedAt: Date, isConcealed: Bool = false) }
extension CapturedContent.Payload { var contentType: ClipContentType { get }; var logDescription: String { get } /* content-free */ }
@MainActor final class ClipboardMonitor {
  enum SkipReason: String, Sendable, CaseIterable { case empty, ownWrite, transient, concealed, excludedApp, filesDisabled, imagesDisabled, imageTooLarge, whitespaceOnly, textTooLarge, unsupported, superseded }
  enum Examination: Sendable { case captured(CapturedContent), skipped(SkipReason); var content: CapturedContent? { get }; var skipReason: SkipReason? { get } }
  static let pollInterval: TimeInterval /*0.3*/; static let maxImageBytes: Int /*25 MB*/; static let maxTextBytes: Int /*2 MB*/; static let maxRTFBytes: Int /*8 MB*/
  static let maxHTMLBytes: Int /*8 MB*/; static let maxRawTIFFBytes: Int /*160 MB: kept as PNG if that fits 25 MB*/; static let appSwitchGrace: TimeInterval
  static let sourceMarkerType: String /*"org.nspasteboard.source"*/; static let attachmentPlaceholder: String /*U+FFFC*/
  static let transientTypes: Set<String>; static let concealedTypes: Set<String>
  static let imageTypes: [UTType]                // [.png, .gif, .heic, .jpeg, .webP, .tiff] — every representation tried, first ≤ 25 MB wins
  init(preferences: Preferences, pasteboard: NSPasteboard = .general)
  var onCapture: ((CapturedContent) -> Void)?    // called on the main actor; do heavy work in Task.detached
  private(set) var isRunning: Bool
  let pasteboard: NSPasteboard
  var pasteboardAccessBehavior: NSPasteboard.AccessBehavior { get }   // .alwaysDeny → capture impossible; show a hint
  func start()                                   // ignores content already on the pasteboard
  func stop()
  func noteOwnWrite(changeCount: Int)
  @discardableResult func checkForChanges() -> Task<Void, Never>?   // poll now; no-op while stopped; content is read off main, onCapture fires later (await the task)
  private(set) var lastSkip: (changeCount: Int, reason: SkipReason)?  // the last change it didn't record, and why ({{clipboard}} withholding)
  static func extract(from pasteboard: NSPasteboard, preferences: Preferences, frontmostApp: NSRunningApplication?) -> CapturedContent?
  static func examine(_ pasteboard: NSPasteboard, preferences: Preferences, frontmostApp: NSRunningApplication?, recentApps: [NSRunningApplication] = []) -> Examination
  static func preflight(_ pasteboard: NSPasteboard, preferences: Preferences, frontmostApp: NSRunningApplication?, recentApps: [NSRunningApplication]) -> Preflight  // metadata only (main actor)
  nonisolated static func read(_ pasteboard: NSPasteboard, plan: ReadPlan) -> Examination   // content reads (background)
  struct ReadPlan: Sendable; enum Preflight: Sendable { case skipped(SkipReason), read(ReadPlan) }
  nonisolated static func isExcluded(_ bundleID: String?, by excluded: [String]) -> Bool    // exact or nested, case-insensitive
  static func isSingleURL(_ string: String) -> Bool }
enum ContentClassifier {   // pure, text only (set .image/.file from payload.contentType)
  static func classify(_ text: String, hasRTF: Bool) -> ClipCategory
  static func color(from text: String) -> RGBAColor?
  static func isCode(_ text: String) -> Bool
  static func codeAnalysis(_ text: String) -> (score: Int, signals: Int)
  static var allPatternsCompiled: Bool { get } }
enum ImageProcessing {     // nonisolated; sync funcs are CPU-bound → call off main
  static let passthroughTypes: Set<String>
  static func normalized(_ data: Data, uti: String) -> (data: Data, uti: String)   // TIFF/BMP → PNG; also corrects a wrong UTI
  static func thumbnailPNG(_ data: Data, maxPixelSize: Int = 360) -> Data?           // never upscales
  static func pixelSize(_ data: Data) -> (width: Int, height: Int)?
  static func recognizeText(_ data: Data) async -> String?                           // Vision; runs detached; nil if no text
  static func detectedType(_ data: Data) -> UTType?
  static func converted(_ data: Data, to type: UTType) -> Data? }
enum PasteOutcome: Equatable, Sendable { case pasted, copied }
@MainActor final class PasteService {
  static let keystrokeDelay: Duration            // 60 ms
  static let pasteEventFlags: CGEventFlags       // ⌘ only (+ left-⌘ device bit)
  init(monitor: ClipboardMonitor, pasteboard: NSPasteboard? = nil)   // nil = monitor.pasteboard
  let monitor: ClipboardMonitor; let pasteboard: NSPasteboard
  private(set) var lastWriteChangeCount: Int?
  var isAccessibilityTrusted: Bool { get }       // no change notification; poll ~1/s in onboarding/settings
  func requestAccessibilityPermission()
  func openAccessibilitySettings()
  @discardableResult func copy(_ payload: CapturedContent.Payload, concealed: Bool) -> Int   // writes marker (+ concealed type, current-host-only = off Universal Clipboard); text also writes RTF / public.html; calls monitor.noteOwnWrite; images also offer lazy PNG/TIFF
  func paste(_ payload: CapturedContent.Payload, concealed: Bool, autoPaste: Bool) async -> PasteOutcome  // hide the panel first
  func sendPasteKeystroke()
  func makePasteKeyEvents() -> (down: CGEvent, up: CGEvent)?   // builds without posting (tests)
  func clearPasteboard(ifChangeCountIs changeCount: Int) }     // no-op if the user copied something since
@MainActor enum ClipboardKeyboardLayout {   // file KeyboardLayout.swift
  static let fallbackPasteKeyCode: CGKeyCode /*9*/; static var pasteKeyCode: CGKeyCode { get } /*cached*/
  static var currentLayoutName: String? { get }; static func keyCode(for character: Character) -> CGKeyCode?; static func invalidateCache() }
enum ClipboardSelfTests { @MainActor static func run() async -> [SelfTestResult] }

════════ C — PROMPTS (Sources/PasteEngine/Prompts) ════════
enum BuiltinVariable: String, CaseIterable, Sendable { case clipboard, date, time, datetime, weekday, app
  var aliases: [String] { get }; var allNames: [String] { get }; var displayName: String { get }; var systemImage: String { get }; var explanation: String { get }
  init?(variableName: String)                    // case-insensitive, "_"/"-" treated as spaces
  func value(in context: TemplateContext) -> String }
struct PromptVariable: Identifiable, Hashable, Sendable {
  init(key: String, name: String, displayName: String, defaultValue: String?, options: [String], builtin: BuiltinVariable?, isMultiline: Bool)
  var id: String { get } /* = key */; let key: String; let name: String; let displayName: String; let defaultValue: String?; let options: [String]; let builtin: BuiltinVariable?; let isMultiline: Bool
  var isChoice: Bool { get }; var isBuiltin: Bool { get }; var fallbackValue: String? { get } /* default ?? options.first */ }
struct TemplateContext: Sendable { var clipboardText: String?; var frontmostAppName: String?; var now: Date; var locale: Locale; var timeZone: TimeZone
  init(clipboardText: String? = nil, frontmostAppName: String? = nil, now: Date = .now, locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent) }
enum PromptTemplate {
  static func variables(in body: String) -> [PromptVariable]       // unique by key, first-appearance order
  static func initialValues(for variables: [PromptVariable], context: TemplateContext) -> [String: String]
  static func render(_ body: String, values: [String: String], context: TemplateContext) -> String   // substituted values are never re-expanded; a blank value falls back to the token's default / first option
  static func tokenRanges(in body: String) -> [Range<String.Index>] // well-formed tokens only (engine grammar)
  static func hasVariables(_ body: String) -> Bool
  static func normalizedKey(_ name: String) -> String
  static func displayName(for name: String) -> String              // "target_audience" → "Target audience"
  static func isValidVariableName(_ name: String) -> Bool }
enum PromptIntelligence {   // pure, thread-safe
  static let suggestionThreshold: Double /*0.6*/; static let minimumLength: Int /*40*/; static let maximumLength: Int /*12_000*/
  static let aiAppBundleIDs: Set<String>; static let browserBundleIDs: Set<String>
  static func promptScore(for text: String, sourceBundleID: String?) -> Double
  static func promptScoreSignals(for text: String, sourceBundleID: String?) -> [(name: String, weight: Double)]   // diagnostics
  static func suggestedTitle(for body: String) -> String           // ≤48 chars, never empty
  static func suggestedTags(for body: String) -> [String]          // ≤3, lower-case
  static func suggestedTags(for body: String, collectionName: String?) -> [String]   // never the collection's own name
  static func tags(_ tags: [String], excludingCollectionNamed name: String?) -> [String]   // display: hide tags that repeat the collection
  static func suggestedCollectionName(for body: String) -> String? // one of PromptSeedLibrary.CollectionName.all
  static func normalizePlaceholders(_ body: String) -> String }
enum PromptSeedLibrary {
  enum CollectionName { static let writing /*"Writing"*/, coding, marketing, productivity, analysis: String; static let all: [String] }
  static func collections() -> [PromptCollection]                  // 5, deterministic IDs
  static func prompts(for collections: [PromptCollection]) -> [Prompt]   // 12 prompts, IDs 5EED0000-…
  static func isSeedPrompt(id: UUID) -> Bool }
enum PromptExchange {
  static let formatIdentifier: String /*"paste-engine.prompts"*/; static let currentVersion: Int /*1*/; static let fileExtension: String /*"json"*/
  static let maximumFileSize: Int /*20 MB*/; static let maximumPrompts: Int /*20_000*/; static let maximumCollections: Int /*1_000*/; static let maximumBodyLength: Int /*500_000*/
  enum ExchangeError: LocalizedError, Equatable { case empty, tooLarge, invalidJSON, unsupportedFormat, unsupportedVersion(Int), nothingToImport, exportFailed
    var errorDescription: String? { get }; var recoverySuggestion: String? { get } }
  static func export(prompts: [Prompt], collections: [PromptCollection]) throws -> Data   // pretty JSON, sorted keys, drops sourceClipID
  static func `import`(_ data: Data) throws -> (prompts: [Prompt], collections: [PromptCollection])   // fresh UUIDs, remapped collections
  static func suggestedFileName(date: Date = .now) -> String }    // "Paste Engine Prompts YYYY-MM-DD.json"
enum PromptSelfTests { @MainActor static func run() async -> [SelfTestResult] }
@MainActor @Observable final class PromptBackup {   // opt-in weekly encrypted backups; keeps only the recovery PUBLIC key
  static let interval: TimeInterval /*7 days*/; static var folder: URL { get } /* supportDirectory/Backups */
  private(set) var isEnabled: Bool; private(set) var recoveryKeyFingerprint: String?; private(set) var lastBackupAt: Date?; private(set) var lastError: String?
  func enable() -> BackupRecoveryKey             // new key: show displayString once, then drop it
  func disable()                                 // existing files stay
  func backUpIfDue(prompts: [Prompt], collections: [PromptCollection], force: Bool = false) async   // only when changed
  static func info(at url: URL) throws -> BackupSeal.Info
  static func decryptedExport(from url: URL, recoveryKey: String) throws -> Data }   // → PromptStore.importData

════════ D — SYSTEM (Sources/PasteEngine/System) ════════
enum HotKeyID: UInt32, CaseIterable, Sendable { case clipboardPanel = 1, promptsPanel = 2 }
@MainActor final class HotKeyCenter {
  static let shared: HotKeyCenter
  nonisolated static let signature: OSType       // 'PEng'
  @discardableResult func register(_ combo: KeyCombo, for id: HotKeyID, handler: @escaping @MainActor () -> Void) -> Bool  // false: invalid/system-reserved combo, used by our other id, or Carbon failure; the previous registration stays
  func unregister(_ id: HotKeyID); func unregisterAll()
  func suspendAll(); func resumeAll()            // nesting counter
  var isSuspended: Bool { get }
  func combo(for id: HotKeyID) -> KeyCombo?; func isRegistered(_ id: HotKeyID) -> Bool; func id(for combo: KeyCombo) -> HotKeyID?
  // raw-id API (self tests): register(_:rawID:handler:) -> Bool, unregister(rawID:), isRegistered(rawID:), isActive(rawID:), dispatch(rawID:) -> Bool
}
enum KeyComboIssue: Equatable, Sendable { case modifierOnly, missingModifier, reservedBySystem; var message: String { get } }  // "Add a key" / "Add ⌘, ⌥ or ⌃" / "Used by macOS"
extension KeyCombo {
  init?(event: NSEvent)                          // keyDown/keyUp; nil for modifier-only or other event types
  static let carbonModifierBits: UInt32
  static func carbonModifierMask(for flags: NSEvent.ModifierFlags) -> UInt32
  static func modifierSymbols(for carbonMask: UInt32) -> [String]   // ⌃ ⌥ ⇧ ⌘ order
  var eventModifierFlags: NSEvent.ModifierFlags { get }
  var keyDisplayName: String { get }             // layout-aware on the main thread
  var keyCaps: [String] { get }                  // ["⌃","⌥","⇧","⌘","V"]
  var displayString: String { get }              // "⇧⌘V"
  var referenceKeyCaps: [String] { get }         // US names
  var spokenDescription: String { get }          // "Shift Command V"
  var usesFunctionKey: Bool { get }
  var isValidGlobalShortcut: Bool { get }        // needs ⌘/⌃/⌥ unless F-key; also false if not a real key or reserved by macOS
  var globalShortcutIssue: KeyComboIssue? { get }
  var isReservedBySystem: Bool { get } }
// INTERNAL helper: enum KeyComboKeyTable { modifierKeyCodes, isModifierKey(_:), functionKeyNumber(for:), isLayoutIndependent(_:), displayName(for:), referenceName(for:), spokenName(for:) }
struct HotKeyRecorder: View { init(combo: Binding<KeyCombo>, defaultCombo: KeyCombo? = nil, validator: ((KeyCombo) -> String?)? = nil) }  // validator returns a rejection reason or nil; suspends hot keys while recording
@MainActor final class FloatingPanel: NSPanel {   // non-activating, becomes key, clear window; content draws its own glass (radius 24)
  init(contentRect: NSRect)
  var onResignKey: (() -> Void)?; var onCancel: (() -> Void)?   // ⎋ not handled by content
  var topOffsetFraction: CGFloat /*0.22*/; var fadeInDuration: TimeInterval /*0.12*/; var fadeOutDuration: TimeInterval /*0.1*/; var appearScale: CGFloat /*0.97; 1 disables*/
  var isPresented: Bool { get }
  func present(on screen: NSScreen?)             // nil = screen with mouse; shown already → refocus only
  func dismiss(animated: Bool)                   // safe to repeat / call from onResignKey
  @discardableResult func setContent<V: View>(_ view: V) -> NSHostingView<V>
  func refreshShadow()
  static func presentationOrigin(size: NSSize, visibleFrame: NSRect, topOffsetFraction: CGFloat = 0.22) -> NSPoint
  // overrides: canBecomeKey true, canBecomeMain false, resignKey(), cancelOperation(_:)
}
@MainActor enum HUD {
  nonisolated static let displayDuration: TimeInterval /*1.4*/; nonisolated static let bottomOffsetFraction: CGFloat /*0.14*/; nonisolated static let panelSize: NSSize /*640×104*/
  static func show(_ message: String, systemImage: String)   // click-through, never key, VoiceOver-announced; never pass clip content
  static func hide()
  static func panelFrame(visibleFrame: NSRect, panelSize: NSSize = HUD.panelSize) -> NSRect
  static func capsule(message: String, systemImage: String) -> some View }
@MainActor enum LaunchAtLogin {
  static var status: SMAppService.Status { get }; static var isEnabled: Bool { get }; static var requiresApproval: Bool { get }
  nonisolated static func isInApplicationsFolder(_ bundlePath: String) -> Bool   // /Applications or ~/Applications, never AppTranslocation
  static var statusDescription: String { get }   // "Enabled" | "Off" | "Needs approval in System Settings" | "Unavailable" (.notFound) | "Unknown"
  @discardableResult static func setEnabled(_ on: Bool) -> Bool   // true only when the requested state is reached
  static func openSystemSettings() }
@MainActor enum ScreenLocator { static func screenWithMouse() -> NSScreen?; static func screen(containing point: NSPoint) -> NSScreen? }
enum SystemSelfTests { @MainActor static func run() async -> [SelfTestResult] }   // briefly suspends hot keys

════════ E — DESIGN SYSTEM (Sources/PasteEngine/DesignSystem) — all Views are @MainActor ════════
enum Theme {
  enum Spacing { static let xxs /*2*/, xs /*4*/, s /*8*/, m /*12*/, l /*16*/, xl /*24*/, xxl: CGFloat /*32*/ }
  enum Radius { static let chip /*8*/, row /*10*/, card /*14*/, panel /*24*/, tile /*7*/, keycap /*5*/, badge: CGFloat /*4*/
    static func concentric(_ outer: CGFloat, inset padding: CGFloat) -> CGFloat }
  enum Size { static let rowHeight /*44*/, compactRowHeight /*32*/, iconTile /*28*/, rowHorizontalPadding /*10*/, panelHeader /*56*/, chipBar /*34*/, footer /*34*/, chipHeight /*26*/, pillHeight /*20*/, keycapHeight /*18*/, hairlineWidth: CGFloat /*0.5*/; static let quickPanel: CGSize /*780×500*/ }
  enum Typography { static let searchField, rowTitle, rowSubtitle, preview, previewMono, keycap, chip, pill, badge, sectionHeader, numeric, metadataLabel, metadataValue, emptyTitle, emptyMessage: Font }
  enum Motion { static let snappy /*snappy 0.22*/, smooth /*0.28*/, hover /*easeOut 0.12*/, selection /*snappy 0.18*/, panelAppear /*smooth 0.24*/, panelDisappear: Animation /*easeIn 0.14*/
    static let panelInitialScale: CGFloat /*0.97*/; static let panelAppearDuration: TimeInterval /*0.24*/
    static func respecting(reduceMotion: Bool, _ animation: Animation = snappy) -> Animation? }
  static let brand, brandSecondary, promptAccent, clipboardAccent: Color
  static let brandGradient, promptGradient, brandTileGradient: LinearGradient
  static let success, warning, danger, secure: Color
  static let hairline, hairlineStrong, subtleFill, hoverFill, pressedFill, selectionFill, selectionStroke, cardFill: Color
  static func hex(_ rgb: UInt32, opacity: Double = 1) -> Color
  static func adaptive(light: UInt32, dark: UInt32) -> Color
  static func adaptiveOverlay(_ alpha: CGFloat, highContrast: CGFloat) -> Color }
extension ClipCategory { var tint: Color { get } }
extension SensitiveKind { var tint: Color { get } }
extension CollectionColor { var color: Color { get } }
extension Color { init(rgbaColor c: RGBAColor) }
struct IconTile: View { init(systemName: String, tint: Color, size: CGFloat = 28) }
struct AppIconView: View { init(bundleID: String?, size: CGFloat = 16)
  static func icon(forBundleID bundleID: String?) -> NSImage?; static func appName(forBundleID bundleID: String?) -> String?
  static func appURL(forBundleID bundleID: String?) -> URL?; static func purgeIconCache() }
struct ClipThumbnail: View { init(item: ClipItem, size: CGFloat = 28); init(item: ClipItem, size: CGFloat = 28, showsAppBadge: Bool)
  static func thumbnailImage(for item: ClipItem) -> NSImage?     // badge hangs ~3 pt past the bottom-trailing corner
  static func purgeCache()                       // decoded thumbnails are vault content: purged on lock / erase
  static func hasCachedThumbnail(for item: ClipItem) -> Bool }   // lookup-only (self tests)
struct KeyCap: View { init(_ label: String); static func spokenName(for label: String) -> String }
struct ShortcutHint: View { init(keys: [String], label: String) }
struct FilterChip: View { init(title: String, systemImage: String? = nil, isSelected: Bool, tint: Color = Theme.brand, action: @escaping () -> Void) }
struct TagChip: View { init(_ text: String, tint: Color = .secondary, onRemove: (() -> Void)? = nil) }
struct StatusPill: View { init(text: String, systemImage: String, tint: Color) }
struct InlineBadge: View { init(_ text: String, tint: Color = .secondary, systemImage: String? = nil) }
struct EmptyStateView: View { init(systemImage: String, title: String, message: String, actionTitle: String? = nil, action: (() -> Void)? = nil)
  init(systemImage: String, title: String, message: String, tint: Color, actionTitle: String? = nil, action: (() -> Void)? = nil) }
struct SectionHeader: View { init(_ title: String, count: Int? = nil) }
struct ColorSwatch: View { init(color: RGBAColor, size: CGFloat = 28)
  static func hexString(for c: RGBAColor) -> String /*"#5B5BF6" / "#FF000080"*/; static func rgbString(for c: RGBAColor) -> String }
struct BrandMark: View { init(size: CGFloat = 22) }
struct BrandSparkle: Shape { init(waist: CGFloat = 0.2); var waist: CGFloat; func path(in rect: CGRect) -> Path }
struct TemplateHighlightedText: View { init(_ template: String, font: Font = .body)
  static func highlighted(_ template: String, font: Font? = nil, tint: Color = Theme.promptAccent) -> AttributedString
  static func tokenRanges(in template: String) -> [Range<String.Index>]; static func tokenNames(in template: String) -> [String] }   // own regex; may differ slightly from PromptTemplate
struct SegmentedTabs<T: Hashable>: View { enum Style { case glass, inset }
  init(selection: Binding<T>, items: [(T, String, String)])              // (value, title, SF Symbol), glass track
  init(selection: Binding<T>, items: [(T, String, String)], style: Style, tint: Color = Theme.brand) }
struct Card<Content: View>: View { init(title: String? = nil, padding: CGFloat = Theme.Spacing.m, cornerRadius: CGFloat = Theme.Radius.card, @ViewBuilder content: @escaping () -> Content) }
struct MetadataRow: View { init(_ label: String, value: String, systemImage: String? = nil); init(_ label: String, value: String, bundleID: String?)
  init(_ label: String, value: String, systemImage: String? = nil, monospacedValue: Bool) }
struct HairlineDivider: View { init(axis: Axis = .horizontal, inset: CGFloat = 0) }
struct SelectionHighlight: View { init(cornerRadius: CGFloat = Theme.Radius.row, tint: Color = Theme.brand) }
struct HoverIconButtonStyle: ButtonStyle { init(size: CGFloat = 24, tint: Color? = nil) }      // .buttonStyle(.hoverIcon) / .hoverIcon(size:tint:)
struct SubtleButtonStyle: ButtonStyle { init(tint: Color? = nil) }                           // .buttonStyle(.subtle) / .subtle(tint:)
struct BrandFilledButtonStyle: ButtonStyle { init() }                                         // .buttonStyle(.brandFilled)
extension ButtonStyle where Self == HoverIconButtonStyle { static var hoverIcon: HoverIconButtonStyle; static func hoverIcon(size: CGFloat, tint: Color? = nil) -> HoverIconButtonStyle }
extension ButtonStyle where Self == SubtleButtonStyle { static var subtle: SubtleButtonStyle; static func subtle(tint: Color) -> SubtleButtonStyle }
extension ButtonStyle where Self == BrandFilledButtonStyle { static var brandFilled: BrandFilledButtonStyle }
struct BrandLinkButtonStyle: ButtonStyle { init(tint: Color = Theme.brand) }               // .buttonStyle(.brandLink) / .brandLink(tint:) — use instead of .link (always system blue)
extension View {
  func sensitiveMasked(_ isSensitive: Bool, label: String? = nil) -> some View           // blur, reveal on hover
  func sensitiveMasked(_ isSensitive: Bool, label: String? = nil, isRevealed: Bool) -> some View
  func sensitiveMasked(_ kind: SensitiveKind?) -> some View                              // "API key hidden"
  func glassCard(cornerRadius: CGFloat = Theme.Radius.card) -> some View
  func tintedGlass(_ tint: Color, cornerRadius: CGFloat = Theme.Radius.card, interactive: Bool = true) -> some View
  func materialCard(cornerRadius: CGFloat = Theme.Radius.card, material: Material = .regularMaterial) -> some View
  func cardBackground(cornerRadius: CGFloat = Theme.Radius.card) -> some View            // use inside the glass panel (no glass on glass)
  func hoverHighlight(cornerRadius: CGFloat = Theme.Radius.row, isSelected: Bool = false, tint: Color = Theme.brand) -> some View }
enum RelativeTime { static func short(_ date: Date, now: Date = .now) -> String            // "now" "2m" "3h" "Yesterday" "Monday" "12 Oct" ["12 Oct 2024"] — row timestamps
  static func short(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String; static func full(_ date: Date) -> String
  static func ago(_ date: Date, now: Date = .now) -> String   // after a verb: "just now" "5m ago" "3h ago" "yesterday" "on Monday" "on 12 Oct"
  static func ago(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String }
enum Formatters { static var displayLocale: Locale { get } /* "en_<region>" */; static func bytes(_ n: Int64) -> String; static func count(_ n: Int) -> String
  static func count(_ n: Int, unit singular: String, plural: String? = nil) -> String }   // "1,204 characters"

════════ F — APP (Sources/PasteEngine/App) — coordinator; all @MainActor ════════
@Observable final class AppModel {               // AppModel.shared; every UI action goes through it
  let preferences: Preferences; let clips: ClipStore; let prompts: PromptStore; let promptBackup: PromptBackup
  private(set) var phase: VaultPhase; private(set) var vaultStatus: VaultStatus; var isUnlocked: Bool { get }
  private(set) var isBusy: Bool /* rotation or erase */; private(set) var isRotatingKeys: Bool
  private(set) var unreadableRecordIDs: [RecordKind: [UUID]]; var unreadableRecords: Int { get }; func removeUnreadableRecords()
  private(set) var launchAtLoginStatus: SMAppService.Status; let launchAtLoginEligible: Bool; func refreshLaunchAtLogin(); func setLaunchAtLogin(_ enabled: Bool)
  func unlock() async; func lock(); func reopenVault(interactive: Bool) async   // Try Again / silent retries (never prompt when !interactive)
  func eraseVault() async                        // Touch ID / login password first when protected; keeps Touch ID on; one prompt
  func paste(_ clip: ClipItem, plainText: Bool? = nil) async   // nil: plain-text default applies to TEXT clips only
  func paste(_ clip: ClipItem, alternate: Bool) async; func plainTextMode(for: ClipItem, alternate: Bool) -> Bool; func alternatePasteLabel(for: ClipItem) -> String?
  func copy(_ clip: ClipItem, plainText: Bool = false) async; func copyText(_ text: String, message: String = "Copied")   // secret-looking text → concealed + auto-cleared
  func copyRecognizedText(_ clip: ClipItem); func copySecret(_ text: String, message: String)
  func delete(_ clips: [ClipItem]); func delete(ids: Set<UUID>)   // undo window (undoWindow = 8 s): records deleted now, image blobs kept
  @discardableResult func undoLastDelete() -> [UUID]; var canUndoDelete: Bool { get }
  func clearHistory(keepPinned: Bool = true)     // unlocked only; "Clear everything" also wipes sealed leftovers
  var savedSecretCount: Int { get }; func deleteSavedSecrets(); func applySensitivePolicy()   // policy changes apply by themselves
  func resolveTemplateContext() -> (context: TemplateContext, clipboardWithheld: Bool)   // {{clipboard}}: never concealed/transient/secret/excluded-app copies
  static func shouldWithholdClipboard(types: Set<String>, text: String?) -> Bool
  func run(_ prompt: Prompt, values: [String: String] = [:], action: PromptAction, context: TemplateContext? = nil, clipboardWithheld: Bool = false) async
  func openInAI(_ text: String, target: AITarget, concealed: Bool = false, didCopy: (() -> Void)? = nil) async   // native: paste once its window is ready; web: copy + ⌘V hint
  @discardableResult func saveAsPrompt(_ clip: ClipItem) -> Prompt?   // existing prompt → "Already in Prompts"; keeps the clip's custom title
  func importPrompts(); func exportPrompts(); static func importMessage(_ r: PromptStore.ImportResult) -> String   // import also restores .pebackup
  func enablePromptBackups() -> BackupRecoveryKey; func backUpPromptsNow(); func showPromptBackups(); func restorePromptsFromBackup()
  func clearPendingSensitivePasteboard() }       // quit / sleep / screen lock: wipe a just-pasted secret now
@Observable final class ClipStore {
  private(set) var items: [ClipItem] /* newest first */; private(set) var isLoaded: Bool; private(set) var generation: Int; private(set) var revision: Int
  func item(_ id: UUID?) -> ClipItem?; func items(in ids: Set<UUID>) -> [ClipItem]   // one pass, history order
  func filtered(_ filter: ClipFilter, query: String) -> [ClipItem]   // ranked once, small result cache
  func ingest(_ content: CapturedContent, generation: Int? = nil) async   // text: SensitiveDetector.detect(markedConcealed:) off-main above 10 KB
  @discardableResult func delete(_ ids: Set<UUID>, keepBlobs: Bool = false) -> [ClipItem]
  @discardableResult func restore(_ removed: [ClipItem]) -> (restored: [ClipItem], skipped: [ClipItem]); func purgeBlobs(_ blobIDs: [UUID])
  @discardableResult func clear(keepPinned: Bool) -> Int; @discardableResult func clearAll() -> Int; @discardableResult func deleteSecrets() -> Int
  func applySensitivePolicy(now: Date = .now); func sweep(now: Date = .now)   // secrets expire while locked too (in-memory ID → deadline schedule)
  func imageData(for: ClipItem) async -> Data?; func previewImage(for: ClipItem) async -> NSImage? /* ≤ 2048 px, never cached after unload */; func purgeImageCache()
  func load(_ items: [ClipItem]); func unload(); func invalidateGeneration() }
@Observable final class PromptStore {
  func importData(_ data: Data) throws -> ImportResult   // struct ImportResult { added, merged } — merges by body
  func createFromText(_ text: String, title: String? = nil, sourceClipID: UUID? = nil) -> Prompt   // tags never repeat the collection name
  func existingPrompt(matching text: String, sourceClipID: UUID?) -> Prompt?; func containsBody(_ text: String) -> Bool
  nonisolated static func promptTitle(for clip: ClipItem) -> String   // the title a suggestion is saved with
  nonisolated static func normalizedTag(_ raw: String) -> String; nonisolated static func cleanTags(_ tags: [String]) -> [String] }
final class WindowManager {
  func showPanel(_ tab: PanelTab, preselectPrompt: UUID? = nil, fill: Bool = false, fillAction: PromptAction = .paste)   // preselect is applied BEFORE openCount changes
  func hidePanel(); func hidePanel(animated: Bool); func hidePanelForPaste() async   // paste actions MUST use hidePanelForPaste (no fade: ⌘V would hit the panel)
  func showLibrary(_ route: LibraryRoute? = nil); func showSettings(_ tab: SettingsTab? = nil) }
@Observable final class QuickPanelState {        // tab, query, filters, selection, fillingPromptID, fillAction, pendingPreselect,
  var targetAppName: String?; var targetBundleID: String?; var targetPID: pid_t?; var opensOverOwnWindow: Bool
  var hasPasteTarget: Bool { get } }             // false → a pick is only copied (footer says "Copy")
// Menu bar (App/StatusBarController, StatusItemIcon, StatusItemVisibility, DashboardPanel, DashboardModel):
// AppModel: private(set) var statusBar: StatusBarController? (nil in self-test / snapshot runs);
//           private(set) var isMenuBarIconObscured: Bool; func setMenuBarIconObscured(_:)
@MainActor final class StatusBarController {    // NSStatusItem + dashboard; press → dashboard (on mouse-down, via a local monitor
                                                 // that swallows the event; button action = fallback / VoiceOver), right / ⌃-press → menu
  let dashboard: DashboardState; func install(); func noteCapture()   // icon pulse (AppModel calls it when ClipStore.recordedCount changes)
  func toggleDashboard(); func showDashboard(); func closeDashboard(animated: Bool = true)
  func perform(_ action: @escaping @MainActor () -> Void)   // closes the dashboard at once, then runs the action
  func pick(_ item: DashboardState.Result)       // ↩ / click: clip → paste into the app you were in (copy without a paste target);
                                                 // prompt → usePrompt(_, action: .paste)
  func copyItem(_ item: DashboardState.Result)   // ⌘↩ / Copy button: copy only (prompts with fields: fill form preset to Copy)
  func usePrompt(_ prompt: Prompt, action: PromptAction = .paste)   // fields → Quick Panel fill form; none → paste / copy
  func unlockFromDashboard(); func dashboardHeightDidChange()       // after Touch ID: refocus, or close if the user went elsewhere
  static func positionToSeed(existing: Double?, lastVisible: Double?) -> Double?   // written before every show (AppKit deletes it on hide)
  func moveNextToSystemItems()                   // re-seeds "NSStatusItem Preferred Position <autosave name>" and recreates the item
  func currentAssessment() -> StatusItemVisibility.Assessment
  func checkVisibility() }                       // after layout, display / Space changes, every 60 s; never while locked; logs booleans only
enum StatusItemIcon { enum Variant { normal, paused, locked, failed }; static let size /* 18 × 18 pt */
  @MainActor static func image(_ variant: Variant, pulse: CGFloat = 0) -> NSImage    // template, whole-point geometry, @1x-tuned symbols, cached
  @MainActor static func bitmap(_ variant: Variant, pulse: CGFloat = 0, scale: Int) -> NSImage? }   // previews of a given backing scale
enum StatusItemVisibility { struct Screen { frame; auxiliaryTopLeftArea?; auxiliaryTopRightArea?; var notchRect: NSRect? }
  enum Verdict { visible, noWindow, offScreen, underNotch; var isObscured: Bool }   // no occlusion: macOS 26 never reports it for status items
  enum Assessment { visible, hidden, inconclusive }
  static func verdict(itemFrame: NSRect?, screens: [Screen]) -> Verdict
  static func assess(_ verdict: Verdict, menuBarOnScreen: Bool?) -> Assessment     // menu bar away (full screen, auto-hide) → inconclusive
  struct WindowInfo { layer; bounds; ownerPID; alpha }                              // CGWindowList: no titles, no content
  static func menuBarOnScreen(windows:screenFrame:primaryHeight:menuBarLayer:) -> Bool?
  static func ownerPID(at:windows:primaryHeight:) -> pid_t?; static func isSessionLocked() -> Bool }
final class DashboardPanel: FloatingPanel {      // 380 pt, non-activating key panel, top edge fixed under the icon
  func place(anchor:on:height:) -> CGFloat       // returns the room below the menu bar (→ DashboardState.availableHeight)
  static func frame(anchor: NSRect?, visibleFrame: NSRect, contentHeight: CGFloat, width: CGFloat = 380) -> NSRect
  static func availableHeight(anchor: NSRect?, visibleFrame: NSRect) -> CGFloat }
struct DashboardStats { today; week: [Day] /* last 7 days (rolling), oldest first */; weekTotal; hiddenSecrets; autoDeletedSecrets; storageBytes
  static func compute(clips:autoDeletedSecrets:storageBytes:now:calendar:locale:) -> DashboardStats   // DST-safe day buckets
  static func barHeight(_ count: Int, peak: Int, maxHeight: CGFloat) -> CGFloat }                     // linear, 4 pt minimum, 2 pt empty stub
enum DashboardAttention { clipboardBlocked, recordingPaused, vaultLocked, accessibility, shortcutConflict([String]), secureEnclavePending
  static func items(phase:isCapturePaused:pasteboardAccessDenied:accessibilityTrusted:autoPaste:conflictingShortcuts:secureEnclavePending:) }
@Observable final class DashboardState {         // cached: derived on open + coalesced store changes while open; dropped on close / lock
  var selection: Int?; var availableHeight: CGFloat; static let maxHeight /* 860 */; var heightLimit, scrollHeight, totalHeight
  private(set) var hasPasteTarget: Bool; private(set) var targetAppName: String?   // captured on open
  func prepareForOpen(_ model: AppModel); func didClose(); func dropDerivedData(); func refresh(_ model: AppModel, now: Date = .now)
  func refreshResults(_ model: AppModel)         // query changed: new results, selection on the first one
  func items(for model: AppModel) -> [Result]; func selectedItem(_:) -> Result?; func visibleRecent(_:) -> [ClipItem]
  func moveSelection(by:count:); static func movedSelection(_:by:count:) -> Int?
  static func recentRowCount(attentionCount:suggestionCount:) -> Int   // 5, or 3 while attention items / suggestions show
  static func scrollHeight(body:header:footer:limit:) -> CGFloat; static func favoritePrompts(_:limit:now:) -> [Prompt] }
// Demo runs: the status item's autosave keys (standard defaults, shared with the installed app's bundle ID) are removed at launch,
// on quit and on SIGTERM / SIGINT.
// ClipStore additions: recordedCount (copies recorded since launch), autoDeletedSecretCount (secrets swept on schedule; in memory only)
// FloatingPanel is subclassable; var keepsFrameOnPresent. HUD.show(_:systemImage:duration:) for longer hints (long text wraps to 2 lines).
enum InstanceLock { static func acquireOrExit() }   // in Main before anything opens the vault
enum AppSelfTests { static func run() async -> [SelfTestResult] }   // throwaway Keychain service "app.pasteengine.selftest.app"
// UI/Shared: enum ClipActions { sourceAppName(of:), excludableSource(of:model:), stopRecording(from:name:model:), dragItemProvider(for:model:) }
// UI/Library: LibrarySection.sourceApp(bundleID), LibraryImageViewer(model:clip:onClose:) — full-size image viewer sheet

════════ WIRING CHEAT-SHEET (from the module notes, checked against the code) ════════
• Vault: `let vault = KeyVault(keychainService: AppEnvironment.keychainService); try vault.prepare(); let store = RecordStore(vault: vault, rootDirectory: AppEnvironment.vaultDirectory)`. If `!vault.requiresUserPresence`, call `try await vault.unlock(reason:)` right away (silent); otherwise show "Vault locked". On idle, sleep or screen lock, call `vault.lock()` and drop decrypted items. Capture keeps saving while locked.
• Clip images: call `store.saveBlob(normalizedData, id: blobID)` and set `ClipItem.imageBlobID`. When deleting a clip, also call `store.delete(kind: .blob, id:)`.
• Hashing: no module provides a hash helper. The coordinator must compute `ClipItem.contentHash` itself (e.g. CryptoKit SHA256 hex) for dedupe.
• Capture: `let monitor = ClipboardMonitor(preferences: prefs); let paste = PasteService(monitor: monitor); monitor.onCapture = {...}; monitor.start()`. In `onCapture`, use a `Task.detached` to call `ImageProcessing.normalized`/`thumbnailPNG`/`pixelSize`, `await recognizeText` (only when `prefs.recognizeTextInImages`), `ContentClassifier.classify`/`color(from:)`, `await SensitiveDetector.detect(text, markedConcealed:)`, `PromptIntelligence.promptScore`, then `store.save`.
• Pasting: `await windows.hidePanelForPaste()` (never the animated hide: a ⌘V posted during the fade lands in the panel), then `await paste.paste(payload, concealed: item.isSensitive, autoPaste: prefs.autoPaste)`. `.pasted` → HUD "Pasted into <app>"; `.copied` → "Copied — press ⌘V". For sensitive items, save `paste.lastWriteChangeCount` and after `prefs.clearSensitivePasteboardAfter` seconds call `paste.clearPasteboard(ifChangeCountIs:)`.
• Hot keys: `HotKeyCenter.shared.register(prefs.clipboardHotKey, for: .clipboardPanel) { … }` at launch and whenever the preference changes. If it returns false, revert the preference and show a HUD.
• Quick Panel: `FloatingPanel(contentRect: NSRect(origin: .zero, size: Theme.Size.quickPanel))`, then `setContent(...)`, `onResignKey = { panel.dismiss(animated: true) }`, `present(on: ScreenLocator.screenWithMouse())`. Never call `NSApp.activate`, and don't add a second appear animation in SwiftUI.
• Seeding: `let cols = PromptSeedLibrary.collections(); let ps = PromptSeedLibrary.prompts(for: cols)`. Save both, then set `prefs.didSeedPrompts = true`.
• Self tests from the real app: `SelfTestRunner.runAll()` calls Security, Clipboard, Prompts, System, DesignSystem, QuickPanel, App and StatusBar `*SelfTests.run()` when `AppEnvironment.isSelfTest` (scripts/ui-stubs provide an empty QuickPanelSelfTests for single-folder snapshot builds). Run the binary with `perl -e 'alarm 300; exec { $ARGV[0] } @ARGV or die "exec failed: $!"' "<path>"`, because the project path contains a space.