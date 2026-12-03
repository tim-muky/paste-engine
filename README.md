# Paste Engine

A native macOS 26 menu-bar app that combines a **clipboard manager** (in the spirit of Pasty) with an **AI prompt manager** (in the spirit of Promptty). Everything it stores sits in an **encrypted, hardware-bound vault** on this Mac.

![Quick Panel](docs/screens/panel-clipboard-light.png)

## Install

You need macOS 26 on Apple silicon, Xcode, and an Apple Development signing certificate in your keychain. There is no prebuilt download; you build it yourself:

```bash
git clone https://github.com/tim-muky/paste-engine.git && cd paste-engine
```

```bash
INSTALL=1 scripts/build.sh
```

This builds a signed release, copies it to `/Applications/Paste Engine.app`, and replaces any running copy. Open it once; after that it starts by itself at login.

On first launch, onboarding asks for two macOS permissions. Only you can grant them:

| Permission | Why | Where |
|---|---|---|
| **Accessibility** | To paste straight into the app you're using (simulated ⌘V). Without it, items are copied and you press ⌘V yourself. | System Settings › Privacy & Security › Accessibility |
| **Paste from Other Apps** | macOS 26 asks before an app reads clipboard content copied in another app. Choose **Always Allow**, or history can't be recorded. | System Settings › Privacy & Security › Paste from Other Apps |

> Always build with the same signing identity (`build.sh` picks your Apple Development certificate). macOS ties the Accessibility permission and the Keychain key to the code signature.

## The menu bar icon and dashboard

![Dashboard](docs/screens/dashboard-light.png)

Paste Engine lives in the menu bar as the app icon's glyph — a translucent card behind a solid one with a sparkle cut out — drawn as a template image so it matches light, dark and tinted menu bars, with pixel-exact shapes on non-Retina displays.

- **Click** it for the **dashboard** (it opens as you press, like the system's menu bar items): search clips and prompts; today's copies and the last seven days (a bar per day, today highlighted); anything that needs attention, with a one-click fix; your recent clips (the last 30 in a list that scrolls with two fingers or ↑ ↓ — five rows tall, or three while something needs attention); favorite prompts; quick actions; and what the vault protects (size, hidden secrets) next to Quit.
- **Picking works like the Quick Panel:** clicking a clip or pressing ↩ pastes it into the app you were in (it is copied instead when you opened the dashboard over Paste Engine's own windows); ⌘↩ or the row's Copy button only copies; hover a row for Copy / Pin (VoiceOver: the row's Copy and Pin actions). Prompts paste, or open their fill form first. ↑ ↓ walk through the search results — or, without a search, through the recent clips and favorite prompts. Esc clears the search, then closes. On a locked vault, ↩ unlocks.
- Clicking elsewhere, switching apps or Spaces, or clicking the icon again closes it. If you go to another app while Touch ID is up, the dashboard closes when the prompt is done instead of pulling focus back. On a short screen only the middle scrolls; the header and quick actions always stay visible.
- **Right-click** (or ⌃-click) for a compact menu: Open Dashboard, Clipboard History, Prompts, Open Library…, Pause / Resume Recording, Lock Now (with Touch ID lock), Settings…, Quit. ⌘-drag moves the icon, as with any menu bar icon.
- The icon shows the state: a pause sign while recording is paused, a padlock while the vault is locked, an exclamation mark if the vault can't be opened. A small glint twinkles briefly whenever a copy is recorded (held still with Reduce Motion).
- **A full menu bar hides icons** — on a MacBook they disappear behind the camera notch. Paste Engine places its icon right beside the system icons, and puts it back there (or where you last ⌘-dragged it) every time it is switched back on. It checks every minute, when displays change and after Space switches whether macOS really shows it — never while the screen is locked or the menu bar is away for a full-screen app — moves it there once more by itself if it was hidden, and otherwise tells you once and in Settings › General ("Move Next to Clock"). ⇧⌘V always works, and with the icon switched off (Settings › General), opening Paste Engine from Spotlight or Finder shows the Library.

![Menu bar icon states](docs/screens/menubar-icon-light.png)

## Everyday use

| Shortcut | Action |
|---|---|
| **⇧⌘V** | Clipboard history (Quick Panel) |
| **⌃⌘P** | Prompts (Quick Panel) |
| ↑ ↓ · ↩ | Select · paste into the frontmost app |
| ⇧↩ / ⌘↩ | Paste the other way (plain text ↔ formatted, file paths, image text) / copy only |
| ⌘1 – ⌘9 | Paste the Nth item |
| ⇥ | Switch Clipboard ↔ Prompts |
| ⌘P · ⌘S · ⌘⌫ · ⌘Z | Pin (or favorite) · save clip as prompt · delete (pinned: press twice) · undo delete |
| ← → | Switch filters (when the search is empty) |
| ⌥↩ | Open the prompt in your AI app (Claude, ChatGPT, Perplexity, Gemini) |
| ⌘O · ⌘, · ⎋ | Library · Settings · clear search / close |

You can change both global shortcuts in Settings › Shortcuts.

### Prompt variables

```
Rewrite {{clipboard}} for {{audience:busy executives}} in a {{tone|friendly|formal}} tone.
```

- `{{name}}` asks you for a value, `{{name:default}}` pre-fills one, and `{{name|A|B}}` offers a choice.
- Built-ins fill themselves in: `{{clipboard}}` `{{date}}` `{{time}}` `{{datetime}}` `{{weekday}}` `{{app}}`. `{{clipboard}}` never inserts a secret or a password-manager copy.
- German aliases also work: `{{zwischenablage}}` `{{datum}}` `{{uhrzeit}}`.

## What runs on its own

- Records text, rich text, images and files, and remembers which app they came from.
- Removes duplicates, sorts clips into types (link, color, code, JSON, email…), and reads the text inside images (OCR).
- **Detects secrets:** API keys, tokens, private keys, card numbers, IBANs, one-time codes and passwords — also in screenshots. They are hidden, deleted after 10 minutes (also while the vault is locked), kept off Universal Clipboard, and wiped from the system clipboard 60 s after you paste them.
- Skips copies from password managers and anything marked concealed or transient.
- **Spots AI prompts you copy** and offers to save them with a title, tags, collection and variables already filled in.
- Cleans up old history (1 month or 500 items by default; pinned items are kept).
- Launches at login, and can lock with Touch ID (auto-lock when idle or asleep).
- Retries a vault that couldn't be opened on its own (after wake / screen unlock), and keeps recording sealed meanwhile.
- Optional weekly **encrypted prompt backups** (Settings › Prompts), restorable on a new Mac with a recovery key only you have.

## Security in one paragraph

Every clip, image and prompt is sealed **individually** with HPKE (X25519 · ChaCha20-Poly1305) to a vault public key, so the app can keep recording while the vault is locked without holding anything that can decrypt. The private key is wrapped by a key in the Mac's **Secure Enclave** and stored in the Keychain for this Mac only. Copying the files to another machine, or reading them from a backup, gets an attacker nothing. Records are length-padded, bound to their slot (no swapping), written `0600`, kept out of Time Machine, and their timestamps are normalized. Settings › Privacy & Security shows the live status and lets you rotate keys or crypto-erase the vault. Full design, threat model and limits: [docs/SECURITY.md](docs/SECURITY.md).

## Development

```bash
swift build                                  # debug build
scripts/build.sh                             # signed release bundle → build/Paste Engine.app
"build/Paste Engine.app/Contents/MacOS/PasteEngine" --self-test   # run all module self tests
"build/Paste Engine.app/Contents/MacOS/PasteEngine" --demo --open=panel   # isolated demo data
scripts/ui-snapshot.sh all /tmp/shots        # render every screen (light + dark) to PNG
"build/Paste Engine.app/Contents/MacOS/PasteEngine" --demo --probe=library-clicks   # click-test the Library lists (also: dashboard-scroll)
```

- `--demo` uses its own vault folder, Keychain item and settings, and never reads the real clipboard.
- `--open=` accepts `panel`, `prompts`, `library`, `settings:<tab>`, `onboarding` or `dashboard`.

| Folder | Contents |
|---|---|
| `Sources/PasteEngine/Core` | Models, preferences, environment |
| `Security` | Vault (HPKE, Secure Enclave, Keychain), encrypted record store, secret detector |
| `Clipboard` | Pasteboard monitor, classifier, image/OCR processing, paste service |
| `Prompts` | Template engine, prompt intelligence, starter library, import/export |
| `System` | Global hot keys, floating panel, HUD, launch at login |
| `DesignSystem` | Theme and shared components (see `docs/design-gallery-*.png`) |
| `App` | Coordinator (`AppModel`), stores, windows, menu bar icon + dashboard panel (`StatusBarController`), demo data, snapshot runner |
| `UI` | Quick Panel, Library, Settings / Onboarding / menu bar dashboard (`UI/Settings/MenuBar`) |

Design and engineering spec: [SPEC.md](SPEC.md). API reference: [docs/API-REFERENCE.md](docs/API-REFERENCE.md). Screens: [docs/screens/](docs/screens/).

## Documentation

- [User Guide](docs/USER-GUIDE.md): every screen, setting and shortcut, plus troubleshooting.
- [Developer Guide](docs/DEVELOPER-GUIDE.md): build, architecture, data flows, testing, conventions.
- [All docs](docs/README.md)

## License

[MIT](LICENSE)
