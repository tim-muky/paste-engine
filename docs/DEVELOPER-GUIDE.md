# Paste Engine — Developer Guide

How the app is put together and how to work on it. This guide sits between the other docs:

| Doc | Covers |
|---|---|
| [USER-GUIDE.md](USER-GUIDE.md) | What the app does, screen by screen. |
| [../SPEC.md](../SPEC.md) | Product and design spec, module contracts. |
| [API-REFERENCE.md](API-REFERENCE.md) | Every type and signature in the module. |
| [SECURITY.md](SECURITY.md) | Threat model and crypto design. |
| **This guide** | Build, run, architecture, data flows, testing, conventions. |

---

## Contents

1. [Before you start](#1-before-you-start)
2. [Building](#2-building)
3. [Running safely](#3-running-safely)
4. [Project layout](#4-project-layout)
5. [Architecture](#5-architecture)
6. [Data flows](#6-data-flows)
7. [Storage](#7-storage)
8. [Concurrency](#8-concurrency)
9. [Testing](#9-testing)
10. [Logging](#10-logging)
11. [Conventions and pitfalls](#11-conventions-and-pitfalls)
12. [Recipes](#12-recipes)

---

## 1. Before you start

- **Quote every path.** The original local project folder (`copy-past-engin `) ends with a space, and some tools fail silently on it; for example `perl -e 'exec @ARGV'` doesn't work there, use `exec { $ARGV[0] } @ARGV or die` instead. A fresh clone (`paste-engine`) doesn't have this quirk.
- **Your real data lives in the installed app's vault.** Test with `--demo` (see [Running safely](#3-running-safely)). A plain launch of a dev build opens the same vault, Keychain item and settings as `/Applications/Paste Engine.app`.
- **Sign every build with the same identity.** macOS ties the Accessibility permission and the Keychain item's access list to the code signature. An ad-hoc or differently signed build loses both.
- **Source:** [github.com/tim-muky/paste-engine](https://github.com/tim-muky/paste-engine), MIT-licensed (see [LICENSE](../LICENSE)).

---

## 2. Building

### Requirements

| | |
|---|---|
| macOS | 26.0 or later (`LSMinimumSystemVersion`, `.macOS("26.0")`) |
| Toolchain | Xcode with Swift 6 tools (`swift-tools-version:6.0`); the target compiles in **Swift 5 language mode** |
| Architecture | arm64 only |
| Dependencies | None. Apple frameworks only: AppKit, Carbon, CryptoKit, LocalAuthentication, Security, ServiceManagement, Vision |
| Signing | An "Apple Development" or "Developer ID Application" certificate in your keychain |

There is one SwiftPM target, the executable `PasteEngine`. There is no Xcode project and no XCTest target.

### Commands

```bash
swift build                    # debug build of the binary only (no app bundle)
```

```bash
scripts/build.sh               # signed release bundle → build/Paste Engine.app
```

```bash
INSTALL=1 scripts/build.sh     # …and install to /Applications, replacing the running copy
```

### What `scripts/build.sh` does

1. `swift build -c $CONFIG --arch arm64`.
2. Assembles `build/Paste Engine.app`: binary, `Info.plist`, `AppIcon.icns`, `PkgInfo`.
3. Compiles `Resources/Assets.xcassets` to `Assets.car` with `actool` (accent color). If that fails it warns and the system accent is used.
4. Signs with `codesign --force --options runtime` (hardened runtime) and the entitlements file, then verifies with `codesign --verify --strict`.
5. With `INSTALL=1`: quits the running app, `pkill -x PasteEngine`, then `ditto` to `/Applications/Paste Engine.app`.

| Variable | Default | Meaning |
|---|---|---|
| `CONFIG` | `release` | `release` or `debug`. |
| `INSTALL` | unset | `1` installs to `/Applications`. |
| `SIGN_IDENTITY` | first "Developer ID Application" or "Apple Development" identity | Falls back to ad-hoc (`-`) when none is found. Avoid that: see above. |

### Bundle facts

- Bundle ID `app.pasteengine.mac`, version 1.0.0 (build 1).
- `LSUIElement = true`: no Dock icon by default. The app switches to `.regular` while a window is open and back to `.accessory` when the last one closes.
- `NSSupportsAutomaticTermination` and `NSSupportsSuddenTermination` are off, so the quit-time flush always runs.
- **Not sandboxed.** The entitlements file is an empty dictionary; the hardened runtime comes from the codesign flag.
- No usage-description keys in `Info.plist`.

### App icon

`swift scripts/make-icon.swift` (run from the project root) renders `Resources/AppIcon.icns` and `docs/icon-preview.png` from vector code. Its geometry matches `DesignSystem/BrandMark.swift`.

---

## 3. Running safely

The binary is `build/Paste Engine.app/Contents/MacOS/PasteEngine`. It understands these flags (parsed in `Core/Environment.swift`):

| Flag | What it does |
|---|---|
| `--self-test` | Runs every module's self-tests and exits 0 (all passed) or 1. Doesn't take the instance lock, build `AppModel` or show a status item, so it is safe while the real app runs. |
| `--demo` | Isolated run: support folder `PasteEngine-Demo`, Keychain service `app.pasteengine.vault.demo`, defaults suite `app.pasteengine.demo`. Re-seeded with demo data on every launch. **Never reads the real clipboard**, registers no global hot keys, doesn't touch the login item, doesn't auto-show onboarding. |
| `--open=<target>` | Opens a screen on launch: `panel`, `prompts`, `library`, `library:prompts`, `settings`, `settings:<general\|shortcuts\|clipboard\|privacy\|prompts\|about>`, `onboarding`, `dashboard` (after 600 ms, so it can hang from the icon). Also suppresses first-run onboarding. |
| `--snapshot=<dir>` | Implies demo. Renders every screen in light and dark to `<dir>`, then deletes its throwaway vault, Keychain item and defaults and exits. `SNAPSHOT_ONLY=prefix1,prefix2` limits it to shots whose names start with those prefixes. |
| `--probe=<name>` | With `--demo`. Drives real UI in-process and prints a verdict: `library-clicks` (clicks Library list rows, prints `OK`/`STUCK` and main-thread busy time) or `dashboard-scroll` (prints `MOVED`/`NOT MOVED`). Always exits 0; read stdout. |

```bash
"build/Paste Engine.app/Contents/MacOS/PasteEngine" --self-test
```

```bash
"build/Paste Engine.app/Contents/MacOS/PasteEngine" --demo --open=panel
```

```bash
"build/Paste Engine.app/Contents/MacOS/PasteEngine" --demo --probe=library-clicks
```

A second instance activates the running copy and exits. Demo and real instances use different support folders, so they can run side by side.

---

## 4. Project layout

```
Package.swift
Resources/            Info.plist, entitlements, AppIcon.icns, Assets.xcassets
scripts/
  build.sh            build, sign, optionally install
  ui-snapshot.sh      render one UI area (or all) to PNG without a full build
  ui-stubs/           stand-ins for the UI areas ui-snapshot.sh leaves out
  make-icon.swift     renders the app icon
docs/                 this guide, user guide, API reference, security, screenshots
Sources/PasteEngine/
  Core/               models, preferences, environment, logging
  Security/           KeyVault, KeychainStore, RecordFormat, RecordStore, SensitiveDetector, BackupSeal
  Clipboard/          ClipboardMonitor, ContentClassifier, ImageProcessing, PasteService, KeyboardLayout
  Prompts/            PromptTemplate, PromptIntelligence, PromptSeedLibrary, PromptExchange, PromptBackup
  System/             HotKeyCenter, HotKeyRecorder, KeyCombo+Display, FloatingPanel, HUD, LaunchAtLogin, ScreenLocator
  DesignSystem/       Theme and shared components
  App/                AppModel (coordinator), stores, windows, status bar + dashboard, demo, snapshots, probes
  UI/
    QuickPanel/       the floating panel
    Library/          the Library window
    Settings/         settings panes, Onboarding/, MenuBar/ (the dashboard views)
    Shared/           helpers used by more than one UI area
```

**Dependency rule.** `Security`, `Clipboard`, `Prompts`, `System` and `DesignSystem` depend only on `Core` and Apple frameworks, never on each other. `App` wires them together. `UI` talks to `App` (mostly `AppModel`).

**Naming.** Files are `<Area><Thing>.swift` (`LibraryClipList.swift`, `SettingsPrivacyPane.swift`). Each module has a `<Module>SelfTests.swift`; each UI area has an `<Area>Snapshots.swift`. Every file name is unique across the tree.

---

## 5. Architecture

### Object graph

```mermaid
graph TD
  Main["Main (@main)<br/>InstanceLock"] --> App["PasteEngineApp<br/>(SwiftUI App, delegate)"]
  App --> AM["AppModel.shared<br/>(@MainActor coordinator)"]
  AM --> Prefs[Preferences]
  AM --> Nav[NavigationState]
  AM --> Vault["KeyVault<br/>(Keychain + Secure Enclave)"]
  AM --> RS["RecordStore (actor)<br/>sealed .pev files"]
  AM --> Q[PersistQueue]
  AM --> CS[ClipStore]
  AM --> PS[PromptStore]
  AM --> PB[PromptBackup]
  AM --> Mon[ClipboardMonitor]
  AM --> Paste["PasteService"]
  AM --> WM[WindowManager]
  AM --> SB["StatusBarController<br/>(icon + dashboard)"]
  CS --> Q
  PS --> Q
  Q --> RS
  RS --> Vault
  WM --> FP["FloatingPanel<br/>QuickPanelView → QuickPanelController"]
  WM --> Win["Library / Settings / Onboarding<br/>NSWindows"]
  AM -.-> HK["HotKeyCenter.shared<br/>(Carbon hot keys)"]
  AM -.-> HUD["HUD (static)"]
```

- `AppModel` is the only object the UI needs. It is passed explicitly as `model`.
- `HotKeyCenter` uses Carbon `RegisterEventHotKey`, which needs no Accessibility permission.
- The SwiftUI scene is just `Settings { EmptyView() }` plus the "Settings… ⌘," command. All real windows are `NSWindow`/`NSPanel`s built by `WindowManager` with `NSHostingController`.

### Startup

1. **`Main.main`** (`App/PasteEngineApp.swift`): with `--self-test`, run the tests and exit. Otherwise take the instance lock (`flock` on `<support>/.instance.lock`). This must happen before any `RecordStore` exists, because a store's init deletes leftover temp files.
2. **`PasteEngineApp.init`** calls `AppModel.bootstrap()`. `AppModel.init` creates, in order: `Preferences`, `KeyVault`, `RecordStore`, `ClipStore` + `PromptStore` (sharing one `PersistQueue`), `ClipboardMonitor`, `PasteService`, `WindowManager`. It wires `monitor.onCapture → handleCapture`.
3. **`applicationWillFinishLaunching`** sets the activation policy to `.accessory`.
4. **`applicationDidFinishLaunching`** starts `AppModel.start()`:
   1. Install the status item (if enabled).
   2. Start services: accessibility polling, hot keys, login item sync, system-event observers, the 20-second maintenance timer, and the clipboard monitor.
   3. `vault.prepare()`. On error → `.failed`.
   4. If the vault needs Touch ID → `.locked`; otherwise `unlock()`.
   5. Seed demo data (demo only), then onboarding / `--open`, then the snapshot or probe runner if asked.

**Capture runs whatever the vault state is.** While locked, new clips are sealed straight to disk with the vault's public key.

### Vault phases

`AppModel.phase` is a `VaultPhase` (`App/Navigation.swift`). Every surface renders from it.

```mermaid
stateDiagram-v2
  [*] --> starting
  starting --> locked: vault needs Touch ID
  starting --> unlocking: unprotected vault
  starting --> failed: prepare() threw
  locked --> unlocking: unlock()
  unlocking --> unlocked: records loaded
  unlocking --> locked: cancelled / superseded / SE unavailable
  unlocking --> failed: other error
  unlocked --> locked: lock() (only with Touch ID lock)
  failed --> unlocking: reopenVault (Try Again / auto-retry)
  failed --> locked: reopenVault, protected + non-interactive
```

---

## 6. Data flows

### A copy being captured

1. **Poll.** A 0.3 s timer on the main run loop (`.common` mode) compares `NSPasteboard.general.changeCount`. Our own writes are recognized by the `app.pasteengine.marker` type and a list of recent own change counts.
2. **Preflight** (main thread, metadata only): skip empty, own, transient/auto-generated, concealed (if enabled) and excluded-app copies. Excluded apps include any app that was frontmost since the last poll. Preference values are snapshotted into a `ReadPlan` so the next step never touches `Preferences` off the main actor.
3. **Read** in `Task.detached`. Priority: file URLs → image (if there's no meaningful text) → RTFD with a single image → text (with RTF/HTML). Size limits apply. If the pasteboard changed mid-read the result is dropped.
4. **`AppModel.handleCapture`** drops it while paused, erasing or starting, then serializes ingests through the `ingestTail` task chain.
5. **`ClipStore.ingest`**: secret detection (policy), SHA-256 dedupe (`bumpExisting`), classification, prompt scoring; for images: hash, normalize, thumbnail, OCR (detached).
6. **Persist**: `queue.enqueue { records.save(item, kind: .clip) }`. `RecordStore` seals with the vault public key and writes atomically. While locked the clip is not kept in memory.
7. `statusBar.noteCapture()` pulses the icon.

### A paste from the Quick Panel

1. The hot key calls `windows.togglePanel`. `showPanel` closes the dashboard, forces a clipboard check, records the **paste target** (the frontmost app, or the last external app if Paste Engine is in front), resets panel state and shows the panel on the screen under the mouse. A locked vault triggers `unlock()`; a failed one a silent `reopenVault`.
2. ↩ → `QuickPanelController.paste` → `AppModel.paste`:
   1. Hide the panel **without a fade** and wait 30 ms. With a fade, ⌘V would land in the panel's own search field.
   2. Resolve the payload: check files exist (off-main), load the image blob.
   3. Re-activate the target app (wait up to 1 s, then 80 ms).
   4. `PasteService.paste` writes the pasteboard (marker type; concealed type and current-host-only for secrets; `noteOwnWrite`), waits 60 ms and posts ⌘V as a `CGEvent` if auto-paste is on and Accessibility is trusted. The ⌘V key code is looked up for the current keyboard layout.
   5. `clips.markUsed`; for secrets, schedule the clipboard wipe; HUD or sound.

### Lock and unlock

- **`unlock()`**: phase → `.unlocking`, remember `lockGeneration`, `vault.unlock` (Touch ID via `LAContext` when protected), `queue.drain()`, load all clips, prompts and collections, then discard the result if the generation changed meanwhile. Load the stores, seed prompts once, → `.unlocked`.
- **`lock()`** only applies with Touch ID lock on. During `.unlocking` it bumps the generation (a lock wins over an unlock in flight). From `.unlocked` it posts `.flushPendingEdits`, locks the vault and calls **`dropDecryptedState()`**, which clears the stores, image/icon/thumbnail caches, panel state, pending undo and dashboard data.
- **Triggers:** the idle check in the maintenance timer; system sleep, display sleep, session resign and `com.apple.screenIsLocked`. These always wipe a pending secret from the clipboard and hide the panel and dashboard, but only lock if "Lock when Mac sleeps" is on.

### Recovering a vault that couldn't open

- `didWake`, session-became-active and `com.apple.screenIsUnlocked` call `retryVaultAfterSystemEvent`: `.failed` → `reopenVault(interactive: false)`; `.locked` with an unprotected, prepared vault (the Secure Enclave was unavailable while the screen was locked) → `unlock()`.
- `vaultFailed` treats `unsupportedVersion`, `corruptRecord` and `errSecDecode` as permanent and opens Settings › Privacy once. Otherwise an unprepared vault retries silently at 5 s, 15 s, 60 s, then every 5 minutes, and opens Settings once after 3 failures.
- Non-interactive retries never show a Keychain or Touch ID prompt.

---

## 7. Storage

### Files

```
~/Library/Application Support/PasteEngine/          (PasteEngine-Demo with --demo)
  .instance.lock                                    flock + PID
  Vault/                                            0700, excluded from Time Machine
    clips/<UUID>.pev                                0600, sealed, padded, dates set to 2001-01-01
    prompts/<UUID>.pev
    collections/<UUID>.pev
    blobs/<UUID>.pev                                image data
  Backups/                                          0700, included in Time Machine
    Paste Engine Prompts <yyyy-MM-dd>.pebackup      newest 4 kept
```

During key rotation, `*.pev.rekey` temp files appear next to the records. Record format, padding and AAD binding are described in [SECURITY.md](SECURITY.md).

### Preferences

`UserDefaults.standard` (domain `app.pasteengine.mac`; demo: suite `app.pasteengine.demo`, snapshots: `app.pasteengine.demo.snapshot-<pid>`).

- User settings use `pe.*` keys, all declared in `Core/Preferences.swift` (`enum Key`). Every property writes through in its `didSet`.
- Prompt backups use `promptBackupEnabled`, `promptBackupPublicKey`, `lastPromptBackupAt`, `lastPromptBackupDigest` (`Prompts/PromptBackup.swift`).
- The status item uses `pe.statusItem*` keys. AppKit always writes the item's position to the standard domain, so demo runs use their own autosave name and remove it on quit, SIGTERM and SIGINT.
- Window frames: autosave names `PasteEngine.Library` and `PasteEngine.Settings`.

### Keychain

| Item | Service | Account |
|---|---|---|
| Vault key bundle | `app.pasteengine.vault` | `vault-key-v1` (plus `vault-key-v1.rotation` during rotation) |
| Demo | `app.pasteengine.vault.demo` (snapshots: `…demo.snapshot-<pid>`) | same |
| Self-tests | `app.pasteengine.selftest`, `app.pasteengine.selftest.app` | test-specific; deleted afterwards |

Label: "Paste Engine Vault Key". Accessible when unlocked, this device only, never synchronized.

### Data model

`Core/Models.swift` holds every persisted type (`ClipItem`, `Prompt`, `PromptCollection`, …). These are encoded inside sealed records, so **decoding must be tolerant**: a new field must decode with `decodeIfPresent` and a default, or older records stop opening.

---

## 8. Concurrency

- **Main actor** for almost everything: `AppModel`, both stores, `Preferences`, `ClipboardMonitor`, `PasteService`, `WindowManager`, `StatusBarController`, `QuickPanelController`, `PersistQueue`, `HUD`.
- **`RecordStore` is an `actor`**, plus a process-wide lock per vault root.
- **`KeyVault`** is `@unchecked Sendable`, guarded by an `OSAllocatedUnfairLock`.
- **Off the main thread** (`Task.detached`): pasteboard reads, image hashing/normalizing/thumbnails/OCR, secret scans over 10 KB, file-existence checks, Secure Enclave binding.
- **`PersistQueue`** chains saves in strict FIFO order, so two saves of the same record can't overtake each other and leave a stale version on disk. `drain()` runs before loading (unlock), before measuring storage, during orphan cleanup and at quit. Rotation and erase go through it too.
- **Generation counters** guard races: `lockGeneration` (lock vs. unlock in flight), `clips.generation` (erase vs. ingest), the monitor's read generation, the load generation.
- **Quit**: `applicationShouldTerminate` returns `.terminateLater`, posts `.flushPendingEdits`, wipes a pending secret from the clipboard, drains the queue, then replies.

Timers and notification observers deliver on `.main` and enter the actor with `MainActor.assumeIsolated`.

---

## 9. Testing

There is no XCTest target. The app tests itself.

### Self-tests

```bash
"build/Paste Engine.app/Contents/MacOS/PasteEngine" --self-test
```

`SelfTestRunner.runAll()` (in `App/PasteEngineApp.swift`) calls each suite's `static func run() async -> [SelfTestResult]` in order, prints `✓/✗ [module] name — detail` per check and `N/M passed`, and exits 0 or 1.

| Suite | Covers | Isolation |
|---|---|---|
| Security | Record format, vault, Secure Enclave binding, record store, hardening, secret detector, backups | Own Keychain service and temp folder; checks its own cleanup |
| Clipboard | Classifier, colors, payload extraction, monitor, PasteService, images, keyboard layout | Private named pasteboard and temp defaults; never touches the real clipboard |
| Prompts | Template parsing and rendering, prompt scoring, seed library, import/export | Pure |
| System | Key combos, hot keys (simulated Carbon events), floating panel, HUD, recorder, environment | |
| DesignSystem | Theme and components | |
| QuickPanel | Panel controller behavior | |
| App | Stores, flows against a throwaway vault, defaults and queue | Throwaway vault |
| StatusBar | Icon, visibility rules, dashboard model | Pure |

The Security suite needs a real, signed binary (Keychain and Secure Enclave), which is why tests run from the built app.

### Screenshots

```bash
scripts/ui-snapshot.sh all /tmp/shots
```

`ui-snapshot.sh <QuickPanel|Library|Settings|all> <outDir>` compiles a small `PasteEngineSnapshot.app` with `swiftc` (not SwiftPM) from all non-UI sources, the chosen `UI/<area>` and `UI/Shared`. The areas you didn't choose are replaced by `scripts/ui-stubs/<Area>Stub.swift`, so one area can be rendered while another is half-finished. It then runs `--demo --snapshot=<outDir>` with a 300-second timeout.

Each area's `<Area>Snapshots.swift` returns a list of `SnapshotShot`s (name, size, window or panel host, setup, content). Windows render nearly transparent and never take focus. Output is `<name>-light.png` and `<name>-dark.png`; the committed set is in [`docs/screens/`](screens/).

**Limits:** Liquid Glass, blur and `NavigationSplitView` sidebars don't render offscreen. Views check `SnapshotRunner.isEnabled` and paint stand-ins. Snapshots also can't show clicks or scrolling; use the probes for those.

### UI probes

`--demo --probe=library-clicks` and `--demo --probe=dashboard-scroll` drive the real views in-process and print `OK`/`STUCK` or `MOVED`/`NOT MOVED`. Use them after touching list interaction or scrolling. They need no screen-recording or Accessibility permission.

---

## 10. Logging

`os.Logger` with subsystem `app.pasteengine.mac` and categories `app`, `vault`, `clipboard`, `prompts`, `ui` (`Core/Log.swift`).

**Never log clipboard content, prompt text, keys, or anything derived from them.** Log counts, kinds, durations and error codes only. `privacy: .public` is reserved for content-free values such as skip reasons and payload shapes (`"text+rtf"`, `"files(2)"`).

```bash
log stream --predicate 'subsystem == "app.pasteengine.mac"' --level debug
```

---

## 11. Conventions and pitfalls

**Where code goes**
- New UI goes in `UI/<Area>/`. Helpers used by more than one area go in `UI/Shared/`, because `ui-snapshot.sh` only compiles the chosen area plus `Shared`.
- Any UI symbol referenced from `App/` needs a stand-in in `scripts/ui-stubs/<Area>Stub.swift`, or the snapshot build breaks.
- UI reads and changes state through `AppModel`. Navigation goes through `NavigationState`, `LibraryRoute` and `SettingsTab` (`App/Navigation.swift`).

**Design**
- Use `Theme` tokens for spacing, radii and colors. No custom fonts.
- No glass on glass, except floating controls. Use fills inside glass.
- Check light and dark mode (the snapshot script renders both).

**Things that have bitten before**
- **`.onDrag` on `List` rows swallows clicks.** Use `.itemProvider` for drags from list rows. Reproduce with `--probe=library-clicks`.
- **Paste with a fade** lands ⌘V in the panel's own search field. Pastes hide the panel without animation.
- **Closed windows are released, not hidden.** A retained SwiftUI tree keeps re-rendering in the background.
- **Panel state must be set before `openCount` changes**, or the panel opens with stale state.
- **Never read `Preferences` off the main actor.** Snapshot what you need first (the `ReadPlan` pattern in `ClipboardMonitor`).
- **Every pasteboard write goes through `PasteService`**, which adds the marker type and calls `noteOwnWrite`. Otherwise Paste Engine records its own pastes.
- **New caches of decrypted data must be cleared in `dropDecryptedState()`**, or they survive a lock.
- **Editors must save on `.flushPendingEdits`**, using a block observer with `queue: nil`, so lock and quit don't lose typing.
- **Demo runs must never** read the real clipboard, register global hot keys or touch the login item.
- **Secure Enclave key creation fails while the Mac's session is locked** (`-25308`). The app retries on unlock; don't treat it as permanent.

---

## 12. Recipes

### Add a setting

1. `Core/Preferences.swift`: add the property with a `didSet` that writes to `defaults`, a `Key` constant (`pe.<name>`), and its default in `init`.
2. Add the control to the right pane in `UI/Settings/Settings<Pane>Pane.swift`, using the components in `SettingsComponents.swift`.
3. If the value is used off the main actor (for example during a clipboard read), add it to the snapshot that is passed along, not a direct `Preferences` read.
4. Add a shot to `SettingsSnapshots.swift` if the pane's layout changes, and document it in [USER-GUIDE.md](USER-GUIDE.md#12-settings-reference).

### Add a clip category

1. `Core/Models.swift`: add a case to `ClipCategory` with its `displayName` and `systemImage`.
2. `DesignSystem/Theme.swift`: give it a tint in the `ClipCategory` extension.
3. `Clipboard/ContentClassifier.swift`: add the detection rule in the right place in the order (single-line checks run before JSON and code).
4. `App/Navigation.swift`: decide which `ClipFilter` it belongs to in `matches(_:)`.
5. Add a preview for it in `UI/QuickPanel/QuickPanelClipPreview.swift` and `UI/Library/LibraryClipDetail.swift` if plain text isn't enough.
6. Add classifier checks to `ClipboardSelfTests.swift`.

The category is stored as its raw string, so existing records keep decoding. The reverse doesn't hold: `ClipItem` decodes the category with `decodeIfPresent(ClipCategory.self, …)`, which throws on an unknown raw value. An older build can't open a clip saved with the new category: `RecordStore.loadAll` skips it and counts it as damaged, and Settings › Privacy & Security then offers to **remove** it. Upgrades are fine. Don't run an older build against a vault that has such clips.

### Add a self-test suite

1. Write `enum <Name>SelfTests { @MainActor static func run() async -> [SelfTestResult] }`.
2. Call it from `SelfTestRunner.runAll()` in `App/PasteEngineApp.swift`.
3. If it lives under `UI/`, add an empty version to the matching `scripts/ui-stubs/` file (as `QuickPanelStub.swift` does).
4. Tests that touch the Keychain must use a test service name and delete what they create.

### Add a screen to the snapshot set

Add a `SnapshotShot` to the area's `<Area>Snapshots.swift`, run `scripts/ui-snapshot.sh <Area> <dir>`, check both PNGs, and copy them into `docs/screens/` if they should be part of the docs.

### Before you ship a change

```bash
scripts/build.sh && "build/Paste Engine.app/Contents/MacOS/PasteEngine" --self-test
```

```bash
scripts/ui-snapshot.sh all /tmp/shots
```

Then try it with `--demo`, and install with `INSTALL=1 scripts/build.sh` only once it's right.
