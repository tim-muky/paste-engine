# Paste Engine — Product & Engineering Spec

> The original local project folder (`copy-past-engin `) ends with a space — **always quote paths.** A fresh clone of the repository (`paste-engine`) doesn't have this quirk.

Native macOS 26 (Tahoe) menu‑bar app that merges a **clipboard manager** (Pasty‑class) with an **AI prompt manager** (Promptty‑class), stored in an **encrypted, hardware‑bound vault**.

Three non‑negotiables from the owner:
1. **Visually clean, top‑notch design** — feels like a first‑party Apple app on Tahoe (Liquid Glass, SF Symbols, perfect spacing, light + dark).
2. **Extra encryption where the copied content is saved** — clipboard history is a classic exfiltration target; ours must be useless if the files are copied off the Mac or read by another process.
3. **As autonomous as possible** — zero maintenance: smart defaults, auto‑categorize, auto‑cleanup, auto‑detect prompts and secrets, launch at login, paste straight into the frontmost app.

---

## 1. Features

### Clipboard (Pasty parity +)
- Captures text, rich text (RTF and/or HTML kept for formatted paste), images, file references. Polls `NSPasteboard.general.changeCount` every 0.3 s.
- Records the source app (frontmost app at copy time) with its icon.
- Auto‑classifies: link, email, phone, color (hex/rgb/hsl → swatch), code, JSON, number, path, plain, rich text, image, file.
- **OCR**: text inside copied images is recognised (Vision) and searchable; "Copy text from image" action.
- Dedupe: copying something already in history moves it to the top (copyCount += 1).
- Pinned items never expire. Custom titles (rename a clip).
- Retention: max items (default 500) + max age (default 1 month), pinned exempt. Runs automatically.
- ⇧↩ pastes the other way: plain text — or, with "Paste as plain text by default" on, with formatting; files: their paths; images: their recognized text. "Plain text by default" applies to text only: images and files always paste as themselves on ↩. Paste into the frontmost app automatically (Accessibility; falls back to "Copied — press ⌘V"). Opened over Paste Engine's own windows, a pick goes to the last other app; with no such app it is only copied (footer says "Copy").
- Undo: ⌘Z right after deleting restores the clip(s) for 8 s (panel and Library). Pinned clips need a second ⌘⌫ within 2 s (the Library asks first).
- Respects nspasteboard.org markers (concealed / transient / auto‑generated) → password‑manager copies are never recorded. Default excluded apps: password managers (see `Preferences.defaultExcludedBundleIDs`).
- **Secret detection** (API keys, tokens, private keys, JWTs, card numbers w/ Luhn, IBAN w/ mod‑97, OTP codes, password‑like strings): policy *Don't save* / *Save hidden & auto‑delete after N min* (default, 10 min) / *Save hidden*. Hidden = blurred until hover/reveal. After pasting a secret, the system clipboard is wiped after 60 s (if unchanged), and right away on sleep, screen lock or quit. When we write a secret to the pasteboard we add `org.nspasteboard.ConcealedType` so other clipboard managers skip it, and keep it current-host-only (off Universal Clipboard). Secrets keep expiring on time while the vault is locked. Text recognized in screenshots is scanned too.

### Prompts (Promptty parity +)
- Library of prompts: title, body, collection (name + SF Symbol + color), tags, favorite, notes, use count, last used.
- **Template variables**: `{{name}}`, `{{name:default}}`, `{{name|option A|option B}}` (choice). Built‑ins auto‑filled: `{{clipboard}}` (the current clipboard text — never concealed, transient, secret‑looking or from an excluded app; then the variable's default), `{{date}}`, `{{time}}`, `{{datetime}}`, `{{weekday}}`, `{{app}}` (frontmost app). Aliases: `clip`, `zwischenablage`, `datum`, `today`, `uhrzeit`, `zeit`.
- Fill form before paste (inline in the panel, live preview).
- **Auto‑suggest prompts from the clipboard**: copied text that scores as an AI prompt appears under "Suggested" with one‑key Save; saving auto‑titles, auto‑tags, auto‑assigns a collection, and converts `[ALL CAPS PLACEHOLDERS]` to `{{variables}}`.
- **Open in AI**: copy the (filled) prompt and open Claude/ChatGPT/Perplexity/Gemini. Native apps: auto‑paste once their window is ready (falls back to "press ⌘V"). Web targets: the prompt is copied and the website opens with a ⌘V hint. Copy / Open in on a prompt with variables opens the fill form first, with that action preset.
- Seed library on first run (~10 excellent starter prompts using `{{clipboard}}`).
- Import / export JSON. Import merges: prompts already in the library (same body) are not duplicated, collections with the same name are merged.
- Optional automatic encrypted backups of the prompt library (weekly, sealed to a recovery key shown once; restore on any Mac).

### Shared surfaces
- **Quick Panel** (⇧⌘V clipboard, ⌃⌘P prompts — both customizable): Spotlight‑style floating glass panel.
- **Menu bar icon + dashboard** (`App/StatusBarController`, `UI/Settings/MenuBar/Dashboard*`): an `NSStatusItem` with a code-drawn template icon (translucent back card + solid front card with the sparkle cut out, on whole points; hand-tuned @1x symbols; paused / locked / failed variants; a ~0.6 s pulse per recorded copy, static under Reduce Motion). A press (on mouse-down) toggles the dashboard — a borderless, non-activating glass panel (380 pt, height to content, at most the room below the menu bar on that screen (≤ 860 pt); only the middle scrolls, header and footer always show) hanging under the icon: header (key protection, status pill, lock while unlocked, settings), live search (top 5 clips + 3 prompts), today + last-7-days tiles (linear bars with weekday initials — derived in memory from the unlocked stores when it opens, never persisted), needs attention (only when something does), recent clips (5, or 3 next to attention items / the suggestion banner), suggestion banner, favorite prompts, quick actions, vault size / hidden secrets and Quit; unlock card when locked, error card when failed. Keys and clicks follow the Quick Panel: ↩ / click pastes into the previous app (copies without one), ⌘↩ copies, ↑↓ walk search results or recent clips + favorites, ↩ unlocks a locked vault, Esc clears then closes. Closes on icon press, outside click, Esc, app or Space switch (while Touch ID is up such a switch is remembered and closes it afterwards instead of refocusing). Right-press / ⌃-press: compact menu.
- **Icon visibility (autonomy)**: macOS hides status items that don't fit (behind the notch on MacBooks). AppKit's `NSStatusItem Preferred Position` default is written before *every* show (AppKit deletes it whenever the item is hidden; a re-shown item would otherwise land far left): the position AppKit still has, else the last position seen visible, else next to the system items. With the icon off at launch no item is created. The item is checked after layout, on display and Space changes and every 60 s — never while the screen is locked (lock notifications + the session's lock state; waking the display doesn't count) or the displays sleep: window present, on a screen, not inside the notch gap between `auxiliaryTopLeftArea` and `auxiliaryTopRightArea`, with the menu bar confirmed on screen by the window list (readings while it is away for a full-screen app count for nothing; `occlusionState` isn't used — macOS 26 never reports status item windows as visible); two readings in a row. Hidden → moved next to the system items once automatically, then `AppModel.isMenuBarIconObscured` + a HUD (once per episode, at most once per launch) + Settings › General ("Move Next to Clock"). Logs booleans only. Demo runs remove their status-item keys from the shared standard defaults at launch, quit and SIGTERM / SIGINT.
- **Library window**: full management of history, prompts, collections, tags.
- **Settings window**, **Onboarding** (first launch).
- Lock / Touch ID (optional), Pause capture, Launch at login (default on; registered from /Applications or ~/Applications, the switch shows macOS's real state).
- The app menu has "Settings… ⌘,".

---

## 2. Design language

**Platform look**: macOS 26 Liquid Glass. Use `glassEffect(_:in:)`, `GlassEffectContainer`, `.buttonStyle(.glass)` / `.glassProminent` where they read well; standard materials elsewhere. Must look great in light **and** dark mode. No custom fonts — SF Pro / SF Mono / SF Rounded for numerals/badges.

**Brand**: indigo → violet gradient (`#5B5BF6 → #8B5CF6`), prompts lean violet/magenta (`#A855F7`), clipboard leans indigo/blue. Accent sparingly: selection, primary buttons, focus.

**Category tints**: link blue, email cyan, phone green, color = actual swatch, code mint, json teal, number orange, path brown/orange, image pink, file orange, rich text purple, plain gray. Sensitive = red/amber.

**Metrics**: spacing 2/4/8/12/16/24/32; radii row 10, chip 8, card 14, panel 24. Rows ≈ 44 pt with a 28 pt icon tile (rounded rect 7 pt radius, tinted 15 % fill + tinted symbol) or the source app icon with a small category badge. Hairline separators at 6–8 % opacity.

**Motion**: quick springs (`.snappy` / `.smooth`, ~0.2–0.3 s). Panel appears with a subtle fade + 0.97→1 scale. Selection highlight moves smoothly. Nothing bouncy or slow.

**Typography**: search field 20 pt light; row title `.body`; row subtitle `.caption` secondary; preview text 13 pt (SF Mono for code/json). Key hints use small keycaps.

**Copy**: short, friendly, precise ("Pasted into Safari", "Copied — press ⌘V", "Vault locked").

### Quick Panel layout (≈ 780 × 500, radius 24, glass)
```
╭───────────────────────────────────────────────────────────────────╮
│  🔍  Search clipboard…                        ( Clipboard | Prompts ) │  header 56 pt
│  (All) (Pinned) (Text) (Links) (Images) (Files) (Code)   🔒 Encrypted │  chips 34 pt
├──────────────────────────────┬────────────────────────────────────┤
│ ▣ Title of clip         ⌘1  │  Large preview (text / image /      │
│   Safari · 2m               │  color swatch / file list)          │
│ ▣ …                         │  ────────────                       │
│                              │  meta: app icon · time · 1,204 chars│
├──────────────────────────────┴────────────────────────────────────┤
│ ↩ Paste in Notes  ⇧ ↩ Plain  ⌘ P Pin  ⌘ S Save as Prompt  ⇥ Prompts │  footer 34 pt
╰───────────────────────────────────────────────────────────────────╯
```
Keyboard: ↑/↓ select · ←/→ (empty search) switch filters · ↩ paste · ⇧↩ paste the other way (plain / with formatting, file paths, image text) · ⌘↩ copy only · ⌥↩ open in AI (prompts) · ⌘1–9 paste Nth · ⇥/⇧⇥ switch tab · ⌘P pin/favorite · ⌘S save clip as prompt · ⌘⌫ delete (pinned: press twice) · ⌘Z undo delete · ⌘O open library · ⌘, settings · ⎋ clear search, then close. Clicking outside closes. Prompt with variables → right pane becomes the fill form; ⇥ moves between fields there.

---

## 3. Security architecture (the "extra encryption")

**Threats**: (a) someone copies `~/Library/Application Support/PasteEngine` (backup, malware, another account, a stolen disk image); (b) another process on the Mac reads the files; (c) tampering / swapping records; (d) secrets lingering in history or on the system clipboard.

**Design — sealed‑box vault, hardware‑bound key:**
1. **Per‑record public‑key encryption.** A vault key pair (X25519, software) is created on first run. Every record (clip, image blob, prompt, collection) is sealed independently with **HPKE** (`HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly`, base mode, info `"PasteEngine/v1/record"`) to the vault **public** key. Writing never needs the private key ⇒ the app can keep capturing while the vault is *locked* ("write‑only" mode), and nothing that can decrypt is in memory then.
2. **AAD binding.** AAD = file header (magic `PEV1`, version, kind byte) + record UUID string. A record cannot be swapped into another slot or kind.
3. **Length hiding.** Plaintext is framed (`UInt32 BE length` + payload) and zero‑padded to a bucket (next power of two, min 256 B; above 64 KiB round up to 64 KiB multiples) before sealing.
4. **Hardware‑bound private key.** The vault private key is wrapped with a KEK derived via ECDH between a **Secure Enclave P‑256 key** and an ephemeral software P‑256 key → HKDF‑SHA256 (salt = ephemeralPub ‖ sePub, info `"PasteEngine/v1/kek"`) → AES‑256‑GCM. *Wrapping uses ephemeralPriv × sePub (no SE operation, no auth); unwrapping uses sePriv × ephemeralPub (SE operation, may require auth).* The SE key never leaves the chip; its opaque `dataRepresentation` is only usable on this Mac's Secure Enclave.
5. **Keychain.** The key bundle (SE key blob, ephemeral public key, wrapped private key, vault public key, flags, createdAt) is stored as one generic‑password item: service `AppEnvironment.keychainService`, account `vault-key-v1`, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, never synchronizable. Try the data‑protection keychain first (`kSecUseDataProtectionKeychain`); on `errSecMissingEntitlement` (‑34018) fall back to the login keychain, whose ACL trusts only this app's code signature. Read must check both.
6. **Optional Touch ID lock.** When enabled, the SE key is (re)created with access control `[.privateKeyUsage, .userPresence]` → decrypting requires Touch ID / password. Before enabling, authenticate once with `LAContext` (avoid lock‑out). Unlock: `LAContext.evaluatePolicy(.deviceOwnerAuthentication)` → pass that context to `SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation:authenticationContext:)` so the user sees one prompt. Auto‑lock after idle minutes and on sleep / screen lock; lock wipes the private key and all decrypted items (and the caches derived from them) from memory. A lock that lands while an unlock is in flight — waiting for Touch ID or decrypting — wins.
7. **No Secure Enclave** (VMs, old Intel): store the raw private key in the bundle (Keychain‑only protection) and report `hardwareBound = false`.
8. **Files**: `~/Library/Application Support/PasteEngine/Vault/{clips,prompts,blobs,collections}/<UUID>.pev`. Directories `0700`, files `0600`, written atomically, excluded from Time Machine (`isExcludedFromBackup`), creation/modification dates normalized to `2001‑01‑01` (no timeline leakage). Undecryptable records are skipped and counted, never crash.
9. **Key rotation** (Settings → "Rotate keys"): new vault key pair, every record re‑sealed (write new → swap), new bundle committed last.
10. **Crypto‑shred** (Settings → "Erase vault"): needs Touch ID / the login password when the lock is on; delete the Keychain item (instantly makes every file unreadable) then remove files; the new vault keeps Touch ID on.
11. **Process hardening**: Hardened Runtime (no DYLD injection / debugger attach), no content ever logged, decrypted data only in memory while unlocked, one process per vault (`flock` instance lock).

---

## 4. Code layout & ownership

Single SwiftPM executable target `PasteEngine` (Swift 6.3 compiler, **Swift 5 language mode**, macOS 26 only, no third‑party dependencies). Build the app bundle with `scripts/build.sh` (signs with the Apple Development identity).

```
Sources/PasteEngine/
  Core/          (owner: lead — read‑only for agents) Models, Preferences, Environment, Log
  Security/      Module A: KeyVault, KeychainStore, RecordStore, SensitiveDetector, SecuritySelfTests
  Clipboard/     Module B: ClipboardMonitor, ContentClassifier, ImageProcessing, PasteService, KeyboardLayout, ClipboardSelfTests
  Prompts/       Module C: PromptTemplate, PromptIntelligence, PromptSeedLibrary, PromptExchange, PromptSelfTests
  System/        Module D: HotKeyCenter, KeyCombo+Display, HotKeyRecorder, FloatingPanel, HUD, LaunchAtLogin, SystemSelfTests
  DesignSystem/  Module E: Theme, components (+ scripts/make-icon.swift → Resources/AppIcon.icns)
  App/           wave 2 (lead): Main, PasteEngineApp, AppModel, ClipStore, PromptStore, WindowManager, DemoData
  UI/            wave 3: QuickPanel/, Library/, Settings/ (incl. Onboarding/, MenuBar/ = the dashboard)
```
**Dependency rule for wave 1**: modules A–E depend only on `Core/` and Apple frameworks — never on each other. (D and E may both define tiny private helpers; prefer `private`/`fileprivate` for helpers to avoid name clashes across modules.)

**Typecheck a module in isolation** (other agents are writing other folders concurrently, so a full `swift build` may fail for reasons that are not yours):
```bash
xcrun swiftc -typecheck -target arm64-apple-macos26.0 -swift-version 5 \
  Sources/PasteEngine/Core/*.swift Sources/PasteEngine/<Module>/*.swift
```
**Run a module's self tests for real** (needed for Keychain / Secure Enclave): compile Core + your module + a tiny `main.swift` in the scratchpad into a binary, codesign it with the Apple Development identity (`security find-identity -v -p codesigning`), run it. Keychain items created by tests must use a test service name and be deleted afterwards.

**Unfamiliar / new APIs**: verify in the SDK interfaces instead of guessing, e.g.
`$(xcrun --show-sdk-path)/System/Library/Frameworks/SwiftUICore.framework/Modules/SwiftUICore.swiftmodule/arm64e-apple-macos.swiftinterface` (Liquid Glass lives here), `.../SwiftUI.framework/Modules/SwiftUI.swiftmodule/...`, `.../CryptoKit.framework/Modules/CryptoKit.swiftmodule/...`.

---

## 5. Module contracts (wave 1)

Implement these signatures exactly (you may add more API; never change Core). Every module also ships `enum <Module>SelfTests { @MainActor static func run() async -> [SelfTestResult] }` (module names: `Security`, `Clipboard`, `Prompts`, `System`) — `App/Main.swift` calls `SecuritySelfTests`, `ClipboardSelfTests`, `PromptSelfTests`, `SystemSelfTests`.

### Module A — Security (`Sources/PasteEngine/Security/`)
```swift
enum RecordKind: UInt8, CaseIterable, Sendable { case clip = 1, prompt = 2, blob = 3, collection = 4
    var folderName: String }                       // "clips" "prompts" "blobs" "collections"

enum VaultError: Error, LocalizedError { case locked, notPrepared, authenticationCancelled, authenticationFailed,
    keychain(OSStatus), corruptRecord, wrongKind, unsupportedVersion, secureEnclave(String) }

struct VaultStatus: Equatable, Sendable {
    var isPrepared: Bool
    var isUnlocked: Bool
    var hardwareBound: Bool            // Secure Enclave wraps the key
    var requiresUserPresence: Bool     // Touch ID / password needed to unlock
    var keyCreatedAt: Date?
    var keyFingerprint: String         // e.g. "3F9A·1C2B·77E0·9D41" (SHA-256 of public key, first 8 bytes)
    var keyProtectionDescription: String   // "Secure Enclave + Keychain · this Mac only"
    static let algorithmDescription = "HPKE · X25519 · ChaCha20-Poly1305"
}

final class KeyVault: @unchecked Sendable {        // thread-safe (internal lock)
    init(keychainService: String, keychainAccount: String = "vault-key-v1")
    var status: VaultStatus { get }
    var isUnlocked: Bool { get }
    var requiresUserPresence: Bool { get }
    func prepare() throws                            // load or create key bundle; never prompts
    func unlock(reason: String) async throws         // silent unless requiresUserPresence
    func lock()                                      // wipe private key from memory
    func seal(_ plaintext: Data, kind: RecordKind, id: UUID) throws -> Data   // works while locked
    func open(_ sealed: Data, kind: RecordKind, id: UUID) throws -> Data      // .locked if locked
    func setRequiresUserPresence(_ required: Bool, reason: String) async throws // must be unlocked; authenticates first when enabling
    func destroy() throws                            // crypto-shred: delete Keychain item, wipe memory
    // + whatever rotation hooks RecordStore needs
}

actor RecordStore {
    init(vault: KeyVault, rootDirectory: URL)        // creates folders 0700, excludes from backup
    func save<T: Encodable & Sendable>(_ value: T, kind: RecordKind, id: UUID) throws
    func saveBlob(_ data: Data, id: UUID) throws
    func load<T: Decodable & Sendable>(_ type: T.Type, kind: RecordKind, id: UUID) throws -> T
    func loadBlob(id: UUID) throws -> Data
    func loadAll<T: Decodable & Sendable>(_ type: T.Type, kind: RecordKind) throws -> (items: [T], failures: Int)
    func delete(kind: RecordKind, id: UUID)          // missing file is fine
    func deleteAll(kind: RecordKind)
    func recordIDs(kind: RecordKind) -> [UUID]
    func storageBytes() -> Int64
    func rotateKeys() throws                         // must be unlocked
    func destroyVault() throws                       // vault.destroy() + delete all files
}

enum SensitiveDetector {
    static func scan(_ text: String) -> SensitiveKind?                          // nil = not sensitive; precision over recall
    static func detect(_ text: String, markedConcealed: Bool = false) async -> SensitiveKind?  // captures: > 10 KB off-main
}
```
JSON encoding: `JSONEncoder` with `.iso8601` dates? — use default `deferredToDate` (Double) for speed, consistently in save/load.

### Module B — Clipboard (`Sources/PasteEngine/Clipboard/`)
```swift
struct CapturedContent: Sendable {
    enum Payload: Sendable { case text(String, rtf: Data?, html: Data? = nil), image(Data, uti: String), files([URL]) }
    var payload: Payload
    var sourceBundleID: String?
    var sourceAppName: String?
    var changeCount: Int
    var capturedAt: Date
    var isConcealed: Bool = false   // marked concealed by the source (recorded only when ignoreConcealed is off)
}

@MainActor final class ClipboardMonitor {
    init(preferences: Preferences)
    var onCapture: ((CapturedContent) -> Void)?
    private(set) var isRunning: Bool
    func start()                                   // 0.3 s timer in .common run-loop mode
    func stop()
    func noteOwnWrite(changeCount: Int)            // skip our own writes
    @discardableResult func checkForChanges() -> Task<Void, Never>?  // no-op while stopped; content read off main
    private(set) var lastSkip: (changeCount: Int, reason: SkipReason)?
}
// Skips: our marker type; concealed/transient/auto-generated types when preferences.ignoreConcealed
//   (org.nspasteboard.ConcealedType, org.nspasteboard.TransientType, org.nspasteboard.AutoGeneratedType,
//    de.petermaurer.TransientPasteboardType, com.typeit4me.clipping, Pasteboard generator type,
//    com.agilebits.onepassword, net.antelle.keeweb) — transient/auto-generated are ALWAYS skipped;
//   excluded source apps — an excluded ID also covers IDs nested under it (com.apple.Passwords →
//   com.apple.Passwords.MenuBarExtra), and every app that was frontmost since the last poll plus the
//   org.nspasteboard.source writer are checked too; images when !captureImages; files when !captureFiles;
//   RTF/HTML dropped when !captureRichText (HTML > 8 MB dropped); whitespace-only text (U+FFFC attachment
//   placeholders ignored); text > 2 MB.
// Images: every representation is tried in the order PNG → GIF → HEIC → JPEG → WebP → TIFF; the first
//   ≤ 25 MB wins; a raw TIFF up to 160 MB is kept as PNG if that fits 25 MB. RTFD with a single image
//   attachment → image.
// Priority: file URLs → image (when there is no string, or the string is just a URL) → text(+rtf/html).

enum ContentClassifier {
    static func classify(_ text: String, hasRTF: Bool) -> ClipCategory
    static func color(from text: String) -> RGBAColor?
}

enum ImageProcessing {
    static func normalized(_ data: Data, uti: String) -> (data: Data, uti: String)  // TIFF/BMP → PNG; else unchanged
    static func thumbnailPNG(_ data: Data, maxPixelSize: Int = 360) -> Data?
    static func pixelSize(_ data: Data) -> (width: Int, height: Int)?
    static func recognizeText(_ data: Data) async -> String?   // Vision, accurate, auto language, nil if nothing
}

enum PasteOutcome: Equatable, Sendable { case pasted, copied }

@MainActor final class PasteService {
    init(monitor: ClipboardMonitor)
    var isAccessibilityTrusted: Bool { get }
    func requestAccessibilityPermission()          // AXIsProcessTrustedWithOptions(prompt)
    func openAccessibilitySettings()
    @discardableResult func copy(_ payload: CapturedContent.Payload, concealed: Bool) -> Int  // returns changeCount
    func paste(_ payload: CapturedContent.Payload, concealed: Bool, autoPaste: Bool) async -> PasteOutcome
    func sendPasteKeystroke()                      // ⌘ + the key that types "v" in the current layout
    func clearPasteboard(ifChangeCountIs changeCount: Int)
}
```

### Module C — Prompts (`Sources/PasteEngine/Prompts/`)
```swift
enum BuiltinVariable: String, CaseIterable, Sendable { case clipboard, date, time, datetime, weekday, app
    var aliases: [String] }
struct PromptVariable: Identifiable, Hashable, Sendable {
    var id: String { key }
    let key: String              // normalized lower-case name used for values dict
    let name: String             // as written
    let displayName: String      // "Target audience"
    let defaultValue: String?
    let options: [String]        // non-empty → choice
    let builtin: BuiltinVariable?
    let isMultiline: Bool
}
struct TemplateContext: Sendable { var clipboardText: String?; var frontmostAppName: String?; var now: Date = .now }
enum PromptTemplate {
    static func variables(in body: String) -> [PromptVariable]          // unique by key, first-appearance order
    static func initialValues(for variables: [PromptVariable], context: TemplateContext) -> [String: String]
    static func render(_ body: String, values: [String: String], context: TemplateContext) -> String
    static func tokenRanges(in body: String) -> [Range<String.Index>]    // for highlighting
    static func hasVariables(_ body: String) -> Bool
}
enum PromptIntelligence {
    static let suggestionThreshold: Double                               // ~0.6
    static func promptScore(for text: String, sourceBundleID: String?) -> Double   // 0…1, EN + DE heuristics
    static func suggestedTitle(for body: String) -> String              // ≤ 48 chars
    static func suggestedTags(for body: String) -> [String]             // ≤ 3, lower-case
    static func suggestedCollectionName(for body: String) -> String?    // one of PromptSeedLibrary collection names
    static func normalizePlaceholders(_ body: String) -> String         // [TARGET AUDIENCE] → {{target audience}} (not markdown links)
}
enum PromptSeedLibrary {
    static func collections() -> [PromptCollection]   // Writing, Coding, Marketing, Productivity, Analysis
    static func prompts(for collections: [PromptCollection]) -> [Prompt]  // ~10, great quality, many use {{clipboard}}
}
enum PromptExchange {
    static func export(prompts: [Prompt], collections: [PromptCollection]) throws -> Data   // pretty JSON, versioned
    static func `import`(_ data: Data) throws -> (prompts: [Prompt], collections: [PromptCollection]) // fresh IDs, remapped
    // PromptStore.importData merges: prompts with the same (normalized) body as one in the library are not
    // added again (favorite / use count / tags merged), collections with the same name are merged.
}
```

### Module D — System (`Sources/PasteEngine/System/`)
```swift
enum HotKeyID: UInt32, CaseIterable, Sendable { case clipboardPanel = 1, promptsPanel = 2 }
@MainActor final class HotKeyCenter {
    static let shared: HotKeyCenter
    @discardableResult func register(_ combo: KeyCombo, for id: HotKeyID, handler: @escaping @MainActor () -> Void) -> Bool
    func unregister(_ id: HotKeyID)
    func suspendAll(); func resumeAll()            // while recording a shortcut
}
extension KeyCombo {
    init?(event: NSEvent)                          // from a keyDown; nil for modifier-only
    var keyCaps: [String]                          // ["⌃","⌥","⇧","⌘","V"] (layout-aware key name)
    var displayString: String                      // "⇧⌘V"
    var isValidGlobalShortcut: Bool                // needs ⌘/⌃/⌥ unless F-key
}
struct HotKeyRecorder: View { init(combo: Binding<KeyCombo>) }   // click → "Type shortcut…", Esc cancels
final class FloatingPanel: NSPanel {               // non-activating, borderless-looking, glass-ready
    init(contentRect: NSRect)
    var onResignKey: (() -> Void)?
    func present(on screen: NSScreen?)              // centered horizontally, top edge at ~22% from top; fade + scale in
    func dismiss(animated: Bool)
}
@MainActor enum HUD { static func show(_ message: String, systemImage: String) }  // glass capsule near bottom-center, auto-hides ~1.4 s, click-through
@MainActor enum LaunchAtLogin { static var isEnabled: Bool { get }; @discardableResult static func setEnabled(_ on: Bool) -> Bool }
@MainActor enum ScreenLocator { static func screenWithMouse() -> NSScreen? }
```

### Module E — Design system (`Sources/PasteEngine/DesignSystem/`)
```swift
enum Theme {
    enum Spacing { static let xxs, xs, s, m, l, xl, xxl: CGFloat }   // 2 4 8 12 16 24 32
    enum Radius { static let chip, row, card, panel: CGFloat }      // 8 10 14 24
    static let brand: Color; static let brandSecondary: Color; static let promptAccent: Color
    static let brandGradient: LinearGradient
}
extension ClipCategory { var tint: Color }
extension SensitiveKind { var tint: Color }
extension CollectionColor { var color: Color }
struct IconTile: View { init(systemName: String, tint: Color, size: CGFloat = 28) }
struct AppIconView: View { init(bundleID: String?, size: CGFloat = 16) }        // cached NSWorkspace icons
struct ClipThumbnail: View { init(item: ClipItem, size: CGFloat = 28) }         // app icon/thumbnail/swatch/tile + badge
struct KeyCap: View { init(_ label: String) }
struct ShortcutHint: View { init(keys: [String], label: String) }
struct FilterChip: View { init(title: String, systemImage: String? = nil, isSelected: Bool, tint: Color = Theme.brand, action: @escaping () -> Void) }
struct TagChip: View { init(_ text: String, tint: Color = .secondary, onRemove: (() -> Void)? = nil) }
struct StatusPill: View { init(text: String, systemImage: String, tint: Color) }
struct EmptyStateView: View { init(systemImage: String, title: String, message: String, actionTitle: String? = nil, action: (() -> Void)? = nil) }
struct SectionHeader: View { init(_ title: String, count: Int? = nil) }
struct ColorSwatch: View { init(color: RGBAColor, size: CGFloat = 28) }
struct BrandMark: View { init(size: CGFloat = 22) }
struct TemplateHighlightedText: View { init(_ template: String, font: Font = .body) }  // {{tokens}} rendered as tinted runs
struct SegmentedTabs<T: Hashable>: View { init(selection: Binding<T>, items: [(T, String, String)]) } // (value, title, symbol), glass pill
extension View {
    func sensitiveMasked(_ isSensitive: Bool, label: String? = nil) -> some View   // blur + reveal on hover
    func glassCard(cornerRadius: CGFloat = Theme.Radius.card) -> some View
}
enum RelativeTime { static func short(_ date: Date, now: Date = .now) -> String }  // "now" "2m" "3h" "Yesterday" "12 Oct"
enum Formatters { static func bytes(_ n: Int64) -> String; static func count(_ n: Int) -> String }
```
Plus `scripts/make-icon.swift` (run with `swift scripts/make-icon.swift`) generating `Resources/AppIcon.icns` via `iconutil`: macOS squircle on the Apple icon grid (824 px body on 1024 canvas), brand gradient, crisp white glyph (stacked cards + sparkle), soft inner highlight.
