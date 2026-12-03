# How Paste Engine protects your clipboard history

## The short version

Clipboard managers keep a history of everything you copy: passwords, API keys, private messages, bank details. On most clipboard managers, that history is a plain database file. Anyone who gets a copy of the file can read it. That could be malware, a backup that ends up somewhere else, or a stolen laptop disk.

Paste Engine stores each item separately in its own small locked file. The key that unlocks the files is held by the **Secure Enclave**, the security chip inside your Mac (the same chip behind Touch ID and Apple Pay). The result:

- **Copying the files off your Mac gets you nothing useful.** Without your Mac's Secure Enclave the files can't be opened. That applies to a Time Machine backup, a cloud sync folder, a disk image or another computer. The chip never hands out its key, not even to Paste Engine.
- **Other apps can't read your history by reading the files.** All they would see is random bytes.
- **Nobody can quietly edit or swap items.** Each file is sealed and tied to its own slot. A changed byte, or a file moved into another slot, is rejected instead of shown. (Writing a *new* fake item would need the vault's public "drop box" key. That key is kept inside the protected Keychain item and never written anywhere else.)
- **File sizes and dates give away very little.** Every file is padded to a standard size and carries the same fixed date (1 Jan 2001), so the folder doesn't show how long your clips are or when you copied them. What remains visible is listed under "What it does *not* protect against".
- **Paste Engine can save new clips while the vault is locked.** Saving uses a "drop box" key that can only lock items, never unlock them. Capturing keeps working, and nothing that can decrypt your history is in memory while the vault is locked. That also holds on Macs without a Secure Enclave.
- **Optional Touch ID lock.** When it's turned on, opening the history needs Touch ID or your login password. On every Mac with a Secure Enclave (all Apple silicon and T2 Macs), the Secure Enclave enforces this, not just the app. Only when the vault isn't bound to a Secure Enclave is it the app that asks. That happens on a Mac without one, such as a virtual machine, and Settings then shows "Keychain + Touch ID".
- **Secrets are recognised automatically.** API keys, tokens, private keys (also inside Google service-account JSON), card numbers, IBANs, one-time codes, labelled passwords ("Password: …", `DB_PASSWORD=…`) and password-like strings are detected, also inside long texts such as a copied `.env`, config file or JSON export. A copy that a password manager marks as *concealed* always counts as a secret, even when it looks like ordinary words. Secrets are hidden in the interface and, by default, deleted after 10 minutes — also while the vault is locked. Text recognized in screenshots is checked too: a screenshot of a card or an API-key page is hidden and deleted like the same text copied as text.
- **Prompts never pick up a secret from the clipboard.** `{{clipboard}}` leaves out anything concealed, transient or secret-looking, and copies made in an app you excluded; the fill form shows it masked instead.
- **"Erase vault" really erases.** It destroys the key first, which makes every file permanently unreadable at once. Then it deletes the files. When the Touch ID lock is on, erasing needs Touch ID or your login password, and the new vault is protected by Touch ID again.
- **"Rotate keys"** swaps in a brand-new key and re-locks every item with it. It's built so that an interrupted rotation never loses data. A crash, a full disk or a power cut partway through is fine.

## What it does *not* protect against

Paste Engine can't defend against these, and neither can any other app:

- **Malware running as you while the vault is unlocked.** Software running under your user account while the vault is unlocked can read whatever Paste Engine shows. It can also simply read the system clipboard itself. Turn on the Touch ID lock and auto-lock, and keep the time the vault stays unlocked short.
- **Screen capture and screen sharing.** Anything shown on screen can be recorded. Sensitive items are blurred until you hover over them, but a revealed item is visible.
- **The system clipboard itself.** When you copy something, macOS puts it on the shared pasteboard, where every app can read it. Paste Engine can't change that. It does two things to limit exposure:
  - It clears secrets it pasted after 60 seconds, unless something new was copied since — and right away when the Mac sleeps, the screen locks or Paste Engine quits.
  - It marks secrets it writes as *concealed*, so well-behaved clipboard tools skip them.
  - Secrets it writes are kept off Universal Clipboard (current-host-only), so they never reach your other devices.
- **Someone who knows your login password and has your unlocked Mac.** Your Mac account is the root of trust: with it, an attacker can unlock the vault the same way you do.
- **Malware that tampers with your Keychain.** Software running as you could try to replace the vault's Keychain item with a key of its own. New clips would then be sealed to that key, and your old history would show up as unreadable. Such malware can already read the system clipboard live, so this gives it little extra.
- **The shape of the folder.** Files are padded and dated 1 Jan 2001, but some things remain visible:
  - the *number* of items of each kind, including how many are images;
  - a rough size class for each item (powers of two, then 64 KB steps);
  - the order in which files were created (file IDs and the "status changed" time can't be reset by an app).
- **Secret deadlines across a relaunch while locked.** Secrets are deleted on time while the vault is locked: the app keeps their IDs and deadlines (never their content) in memory and deletes the sealed records when due. If the app is relaunched while the vault is locked, that schedule is gone until the next unlock, which then deletes everything overdue at once. A plaintext list of deadlines on disk would reveal which records are secrets, so there deliberately is none.
- **Freed memory.** Locking drops every reference to decrypted data — the stores, decoded thumbnails and image previews, file and app icons keyed by clip content, the panel's search, selection and fill form, the menu bar dashboard's search, selection, recent clips and stats, a pending undo — but Swift and Foundation don't zero freed heap memory, so fragments can remain in the process until they are overwritten.
- **Recovering deleted items until the next key rotation.** Deleting an item (including the automatic deletion of secrets) removes its file. (Undo of a delete re-seals the clip; only an image's encrypted blob waits the 8 seconds of the undo window before it is deleted.) On an SSD with APFS, the old encrypted bytes can survive for a while in free space or in local snapshots. They stay sealed, but the current key could still open them. **Rotate keys** after deleting something sensitive: that makes every earlier copy permanently unreadable.
- **Old copies of the Keychain.** Your login keychain is part of normal Time Machine backups. For a Secure Enclave-bound vault, that copy is useless on any other Mac. On a Mac without a Secure Enclave, it holds the key itself, protected by your login password. Turning Touch ID on re-wraps the *same* key. Rotate keys afterwards if you want earlier Keychain copies to stop working.
- **Content you exported.** Prompt exports (JSON) are deliberately unencrypted so you can share them. Automatic prompt backups are encrypted (see "Encrypted prompt backups" below).
- **A lost or replaced Mac without a backup.** The vault key is bound to this Mac's Secure Enclave and the vault folder is excluded from Time Machine, so the vault itself can't be moved to another Mac. Clipboard history is meant to be disposable. Your prompts aren't: turn on automatic prompt backups, or export your prompts, before replacing this Mac.
- **A compromised macOS or physical attacks on the chip.** These are outside what any app can address.

---

## Technical design

### Building blocks

| Purpose | Mechanism |
|---|---|
| Record encryption | HPKE (RFC 9180), base mode, `Curve25519_SHA256_ChachaPoly`, `info = "PasteEngine/v1/record"`, via CryptoKit |
| Vault key pair | X25519 (software), generated on first run |
| Key protection | Private key wrapped with AES-256-GCM. The key-encryption key (KEK) comes from ECDH with a Secure Enclave P-256 key |
| Key storage | One generic-password Keychain item (`vault-key-v1`), this device only, never synchronised |
| Unlock with presence | `LAContext.evaluatePolicy(.deviceOwnerAuthentication)` and an SE access control `[.privateKeyUsage, .userPresence]` |

### Record files

`~/Library/Application Support/PasteEngine/Vault/{clips,prompts,blobs,collections}/<UUID>.pev`

```
"PEV1" | version (1) | kind (1 clip, 2 prompt, 3 blob, 4 collection)   ← 6-byte header
encapsulatedKey length (UInt16 BE) | encapsulatedKey (32 B)
HPKE ciphertext (ChaCha20-Poly1305, 16-byte tag)
```

- **AAD** is the header plus the record's UUID string. A record copied to another UUID, relabelled as another kind, or tampered with in any byte fails authentication. `loadAll` counts it as a failure and skips it, so it never crashes.
- **What AAD does not cover.** HPKE base mode encrypts *to* a public key and does not authenticate the sender. Anyone holding the vault public key could therefore create a new, valid record for any slot. Integrity against forgery rests on that public key staying inside the Keychain item and the app's memory. It is never written to disk, logged or exported; Settings shows only an 8-byte fingerprint of it.
- **Strict parsing.** Version 1 requires:
  - exactly a 32-byte encapsulated key;
  - a file of at least 312 B (one minimum bucket);
  - a file of at most 256 MiB plus padding and overhead;
  - after decryption, a frame of exactly the canonical bucket size, with zero padding.

  Version 0 is treated as corrupt, not as "newer". Payloads above 256 MiB are refused when sealing (`EFBIG`); the Clipboard module's own limits are far lower.
- **Length hiding.** The plaintext is framed as `UInt32 BE length ‖ payload` and zero-padded to a bucket: the next power of two, at least 256 B. Above 64 KiB, it is rounded up to a multiple of 64 KiB. A 10-byte clip and a 200-byte clip both produce a 312-byte file.
- **Seal while locked.** Sealing needs only the vault *public* key. Each record gets a fresh HPKE ephemeral key, so identical content never produces identical files.
- **Filesystem hygiene:**
  - Directories are `0700` and files are `0600`. Files are created at `0600` from the start (set with `fchmod` on the open descriptor), never wider.
  - Writes are atomic: temp file, then `fsync`, then `rename`.
  - The vault root is excluded from Time Machine.
  - Creation and modification dates of files and folders are reset to 2001-01-01 after every write.
  - Leftover temp files from interrupted writes are removed at startup.
  - A kind folder (`clips`, …) that has been replaced by a symlink is refused, so records can't be redirected out of the protected folder.
- **Defensive reads.** Only canonical `<UPPERCASE-UUID>.pev` names count as records. Each file is opened with `O_NOFOLLOW | O_NONBLOCK` and checked with `fstat`: it must be a regular file no larger than the record maximum. A planted symlink, FIFO or multi-gigabyte file is counted as unreadable without hanging or using memory.
- **Several store instances.** Writes, deletes, rotation and erase take a process-wide lock per vault folder. Two `RecordStore` instances on the same folder therefore can't interleave a save with a rotation. Without the lock, that interleaving permanently lost records sealed to the old key, as reproduced in testing. Every write must still go through `RecordStore`.
- **Encoding.** Values are encoded with `JSONEncoder` defaults (dates as `Double`), and the encoded data is what gets sealed.

### Wrapping the private key with the Secure Enclave

```
SE key        = SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl:
                  kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage (+ .userPresence)])
ephemeral     = P256.KeyAgreement.PrivateKey()                      (one-time, software)
KEK           = HKDF-SHA256(ECDH(ephemeral, SE.pub),
                            salt = ephemeral.pub.x963 ‖ SE.pub.x963,
                            info = "PasteEngine/v1/kek", 32 bytes)
wrapped       = AES-256-GCM(KEK, x25519Private.raw,
                            aad = "PasteEngine/v1/wrap" ‖ x25519Public.raw)
```

- **Wrapping** uses `ephemeral × SE.pub`. It needs no Secure Enclave operation and no authentication.
- **Unwrapping** uses `SE.priv × ephemeral.pub` and runs *inside* the Secure Enclave. The SE key's `dataRepresentation` is an opaque handle that only this Mac's Secure Enclave can use.
- After unwrapping, the recovered private key must match the stored public key, otherwise the unwrap is rejected.

The **key bundle** is versioned Codable JSON. It holds the format version, protection mode, vault public key, SE key handle, SE public key, ephemeral public key, wrapped private key, the user-presence flag and `createdAt`. It is stored as one generic-password item:

- service `app.pasteengine.vault`, account `vault-key-v1`
- label "Paste Engine Vault Key"
- `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`
- not synchronisable

Paste Engine tries the **data-protection keychain** first. When the build has no keychain entitlement (`errSecMissingEntitlement`, −34018), it falls back to the **login keychain**, whose per-item access list trusts only Paste Engine's code signature. Reads and deletes always check both. In the data-protection keychain, reads that must not show UI use an `LAContext` with `interactionNotAllowed`.

**No Secure Enclave** (virtual machines, older Intel Macs, or a temporarily unusable SE): the raw private key is stored in the bundle and the status reports `hardwareBound = false` ("Keychain · this Mac only"). The vault re-wraps the *same* key with a new SE key, verifies it and saves it as soon as the Secure Enclave is usable: at the next unlock, and — for vaults without Touch ID — whenever you unlock your Mac (screen unlocked or session became active) and periodically while the app runs (`bindToSecureEnclaveIfPossible`; after a failed attempt at most once a minute). This happens silently and never prompts: a Touch ID vault waits for its next authenticated unlock. Settings shows such a vault as "Activates when your Mac is unlocked" (`VaultStatus.isSecureEnclaveBindingPending`) rather than "Not available on this Mac". The usual cause is a first launch while the Mac was locked: Secure Enclave keys with the `WhenUnlocked` access setting can't be created then. That case is logged at info level; a real fallback (a Mac without a usable Secure Enclave) is logged as an error with its reason.

**Key bundles in memory never contain a raw private key.** For a Keychain-only bundle, the raw key is re-read from the Keychain at each unlock and then lives only in the unlocked key object. A locked Keychain-only vault therefore holds nothing that can decrypt, just like a Secure Enclave-bound one. Key rotation commits exactly the bundle that was persisted under the rotation account (re-read from the Keychain), never the stripped in-memory copy.

### Lock, unlock and Touch ID

- **`unlock(reason:)`** is silent unless user presence is required. If it is, Paste Engine authenticates once with `LAContext` and passes that same context to `SecureEnclave…PrivateKey(dataRepresentation:authenticationContext:)`, so you see a single prompt.
  - User, app and system cancellation map to `authenticationCancelled`. Anything else maps to `authenticationFailed`.
  - Secure Enclave keys are unusable while the screen is locked, and that case is reported as such.
  - The authenticated `LAContext` is invalidated as soon as the unlock (or the Touch ID change) is done.
  - **A lock always wins.** If `lock()` runs while an unlock is still waiting for Touch ID (sleep, screen lock, idle timer), the unlock is discarded with `authenticationCancelled` and the vault stays locked. A lock-epoch counter enforces this. The same holds while records are being decrypted after Touch ID: the app checks a lock generation after the last decryption step and discards everything it decrypted instead of showing it.
- **`setRequiresUserPresence`** requires the vault to be unlocked and asks you to authenticate in both directions. It then:
  1. creates a new SE key with the new access control,
  2. re-wraps the **same** vault private key, so records are untouched,
  3. checks that the new wrapping opens with the already-authenticated context,
  4. saves it.

  A broken configuration therefore can't lock you out. While a key rotation is pending and its key can't be re-wrapped, the change is refused. Otherwise finishing the rotation would silently revert the setting.
- **`lock()`** drops the in-memory private keys. CryptoKit zeroises key storage when it is freed. The app also drops every decrypted item and purges its caches (see "Freed memory" above). It locks automatically after a set idle time, on sleep and on screen lock.

### Key rotation (crash-safe)

1. A new key pair is generated. Its bundle is stored under a second Keychain account (`vault-key-v1.rotation`). The current key stays in place.
2. Every record is re-sealed into `<UUID>.pev.rekey` temp files. The originals are not touched. If this phase fails, the temp files and the pending key are discarded and nothing has changed.
3. The temp files are renamed over the originals (atomic `rename`). The folders are then flushed to permanent storage (`F_FULLFSYNC`), so a power cut can't later undo renames once the old key is gone.
4. The new bundle becomes `vault-key-v1`, and the rotation item is deleted.

Until step 4, both keys are in the Keychain and opening a record tries both. A crash at any point therefore leaves every record readable. The next unlock finishes the rotation automatically. If a crash happens between the two Keychain writes in step 4, the next launch detects it (both items hold the same key) and cleans up.

### Crypto-shred

When the vault is protected, "Erase vault" first asks for Touch ID or the login password (`.deviceOwnerAuthentication`; it is also the way out when the key itself is unusable). It then deletes both Keychain items first. That one step makes every record permanently unreadable, even if a file copy survives somewhere. Deletion repeats until nothing matches any more, because the login keychain can hold several matching items and older systems delete only the first. It then deletes the record folders and recreates them empty, and creates a brand-new key right away — protected by Touch ID from the start when the lock was on, so no second prompt is needed. Captures, image processing and OCR started for the old vault are dropped instead of being sealed into the new one.

### Encrypted prompt backups

The vault can't leave this Mac, so prompts — unlike disposable clipboard history — need a way to survive a dead logic board, a replaced Mac or "Erase vault". Automatic backups are opt-in and use **public-key sealing**: the app can write backups but never read them.

```
recoveryKey   = 32 random bytes, shown once: 55 Crockford Base32 symbols in 11 groups of 5
                (the last 16 bits are a SHA-256 checksum, so a typo is reported as a typo)
backupKey     = X25519(HKDF-SHA256(recoveryKey, salt = "paste-engine.backup", info = "v1", 32 bytes))
stored        = backupKey.public (+ 8-byte fingerprint)          ← the only thing the app keeps
file          = "PEPB" | version 1 | content 1 | createdAt (Int64 BE) | fingerprint (8 B)    ← AAD
                | HPKE enc (32 B) | HPKE ciphertext of the padded prompt export
HPKE          = base mode, Curve25519_SHA256_ChachaPoly, info = "paste-engine.prompt-backup.v1"
```

- **Writing** needs only the stored public key, so it never prompts. Paste Engine writes a backup during routine maintenance while the vault is unlocked, at most once a week and only when the prompt library changed. Backups go to `~/Library/Application Support/PasteEngine/Backups/Paste Engine Prompts yyyy-MM-dd.pebackup`: `0600`, written atomically, newest four kept. That folder sits next to the excluded `Vault` folder and is deliberately **included** in Time Machine and Migration Assistant.
- **Reading** needs the recovery key. A wrong key is reported as such (fingerprint check). A changed date, content type or fingerprint, or any changed or missing ciphertext byte, fails authentication. Files are read with the same defensive checks as records: regular files only, size-capped.
- **Plaintext size** is hidden in a size bucket, using the same padding as vault records.
- **Turning it on** (Settings › Prompts › Automatic Backups) creates a recovery key and shows it once. Copy writes it to the clipboard concealed and clears it again; Print prints it. Cancel turns backups off again, so backups never exist for a key nobody saw. **Restoring** (Settings › Prompts › Restore…, or Import… with a `.pebackup` file) asks for the recovery key and merges the backup into the library like an import.
- **Losing the recovery key means the backups can't be read.** Neither Paste Engine nor anyone with this Mac can recover them; that is the point.
- **Clipboard history is never backed up.**

### Secret detection (`SensitiveDetector`)

The detector favours precision over recall: a false alarm hides a harmless clip, so every rule relies on strong structure.

| Detected as | Rule |
|---|---|
| Private key | PEM `-----BEGIN … PRIVATE KEY-----` (RSA/EC/DSA/OpenSSH/PKCS#8/encrypted/PGP) with a base64 body token of ≥ 40 characters. Body lines may be separated by line breaks, spaces (a key pasted as one line) or literal `\n` (keys inside JSON, such as Google service-account files). Checked at any text size with a linear byte scanner. Also age and PuTTY keys, and labelled hex keys (`PRIVATE_KEY=0x…`) |
| API key / access token | Known prefixes with exact shapes. Covered: Anthropic, OpenAI, Perplexity, Replicate, AWS (`AKIA`/`ASIA`…), Google API keys and OAuth client secrets (`GOCSPX-`), GitHub, GitLab (all token types), Slack, Discord, Stripe secret keys, SendGrid, Twilio, npm, Hugging Face, PyPI, DigitalOcean, Shopify, Mailgun, Notion, Figma, Atlassian, Postman, Supabase, Databricks, HashiCorp Vault, Telegram bot tokens, `Bearer` headers and others. Also labelled values such as `API_KEY=…`, `client_secret: …` or `AWS_SECRET_ACCESS_KEY=…`, if the value is ≥ 16 characters and random-looking (hex, or high entropy) |
| JWT | Three base64url segments. The header must decode to JSON containing `alg` and the payload must decode to a JSON object |
| Card number | 13–19 digits, optionally separated by spaces or dashes. Must pass the Luhn check *and* match a known issuer range and length. A card number inside longer text counts if it is grouped (`4111 1111 1111 1111`), or if the text also mentions a card or contains an expiry date like `12/28` |
| IBAN | Correct length for the country (about 70 countries) and ISO 7064 mod-97 = 1, either as the whole text or inside a sentence (cut to the country's length, ending on a group boundary) |
| One-time code | The whole text is exactly `123456`, `123 456` or `123-456` |
| Password | Several rules, any of which can match: <br>• **Labelled.** "Password: …", "Passwort lautet …", "Your password is …", `DB_PASSWORD=…`, `"password": "…"`, also in YAML or `.env` lines. The value needs letters *and* digits. It must not be a placeholder, template, env reference, path, code expression, date or version.<br>• **Unlabelled.** One printable-ASCII token of 10–64 characters with letters, a digit **and** a password symbol (`! # $ % & * + = ? @ ^ ~ …`), at least 3 of 4 character classes and Shannon entropy ≥ 3.3 bits/char. Excludes URLs, emails, paths, UUIDs, hashes, identifiers, versions, dates, amounts, file names, code, markup, base64 and spreadsheet references.<br>• **Connection URLs** with an embedded password.<br>• **The Apple Passwords generated format.** |

How much of a text is scanned depends on its size:

- **PEM private keys** are found at any size (linear byte scanner).
- **Up to 256 KB** (`maximumStructuredScanBytes`): every structured rule runs on the whole text — private keys, JWTs, known token prefixes, credentials inside URLs and labelled secrets. A 15 KB `.env`, a 200 KB config or a JSON export with `"client_secret": …` is therefore caught.
- **Up to 10 KB** (`maximumScanBytes`): additionally the whole-text rules (one-time code, card number, IBAN), card numbers and IBANs inside text, and the unlabelled password heuristic. In long texts these carry the most false-positive risk.
- **Above 256 KB** (up to the 2 MB capture limit): one linear pass finds fixed token prefixes (`sk-ant-`, `sk-proj-`, `AKIA`, `ghp_`, `github_pat_`, `xox…-`, `glpat-`, `AIza`, `eyJ` and the other rule prefixes) that start a word. The token and JWT rules then run on short windows from each prefix to the end of its token. At most 256 KB of windows are examined, so crafted input stays cheap.
- **Concealed copies.** Copies marked `org.nspasteboard.ConcealedType` (password managers) that are recorded because "Ignore copies from password managers" is off are stored as `.password` secrets (hidden, auto-deleted) unless a rule finds a more specific kind (`SensitiveDetector.detect(_:markedConcealed:)`).

Captures use `SensitiveDetector.detect`, which moves texts above 10 KB to a background task; the worst case is about 130 ms at 256 KB. Random alphanumeric IDs, such as YouTube, Spotify and Stripe object IDs or document keys, are deliberately *not* flagged as passwords: precision over recall. For the same reason, labelled values that are code rather than secrets are ignored: qualified type names (`privateKey: Curve25519.KeyAgreement.PrivateKey?`), relative file paths, and labels inside words (`1password`). On adversarial inputs (10 KB and 256 KB for the full rules, 2 MB prefix floods for the window scan) every input finishes in well under 0.5 s. The PEM scan handles 2 MB of crafted headers in about 20 ms; before the audit, it took about 4 s per MB.

### Prompts and the clipboard

`{{clipboard}}` in a prompt is what the user copied, never a secret. It is left out (the variable then uses its default, and the history is *not* used instead) when the pasteboard carries a concealed or transient type, when `SensitiveDetector` flags the text, or when the clipboard monitor skipped that exact change for an excluded app, a concealed or a transient copy. The fill form shows "Holds a secret — not inserted" and sends exactly the values it previewed. A rendered prompt that contains a secret (typed into a field) is written concealed and auto-cleared like a pasted secret.

### Process hardening and logging

- **One process per vault.** The running app holds an exclusive `flock` on `.instance.lock` in its support folder, taken before any store is opened. A second copy activates the first one and quits without touching the vault (opening a store cleans up temp files, which would break the first instance's writes).
- The app ships with the Hardened Runtime, which blocks code injection and debugger attachment.
- Clipboard or prompt content and key material are **never** logged. Logs contain only counts, kinds and error codes.
- Decrypted data exists only in memory, and only while the vault is unlocked.

### Verification

`PasteEngine --self-test` runs 487 checks across all modules (no real vault, Keychain item or pasteboard is touched), including 57 Security checks against the real Keychain and Secure Enclave. It uses separate test Keychain items and a temporary folder, and removes both afterwards. The checks cover:

- round trips and tampering
- wrong slot, wrong ID and wrong kind
- strict parsing: encapsulated-key length, version 0, undersized records, canonical padding, the size limit
- padding
- sealing while locked
- persistence across instances
- Secure Enclave wrap and unwrap
- creating a Touch ID key without a prompt
- file permissions and dates
- corrupt files
- rotation, including a simulated crash partway through:
  - for a Secure Enclave-bound vault (using a test access-control setting while the Mac is locked)
  - for a Keychain-only vault, including a restart while a rotation is pending
- no raw private key in memory while a Keychain-only vault is locked
- a lock during an in-flight unlock wins
- defensive reads: oversized, symlinked and FIFO record files, non-canonical names, a symlinked kind folder
- a second store saving during a rotation (no record lost)
- crypto-shred
- binding a Keychain-only vault to the Secure Enclave outside unlock (the screen-unlock retry): no-op while locked, persisted, records still open
- 63 positive and 90 negative secret-detection cases; keys, tokens, JWTs and labelled secrets inside 15 KB – 2 MB texts; concealed copies; timing checks on crafted 2 MB, adversarial 10 KB and 256 KB inputs and 2 MB prefix floods
- encrypted prompt backups: recovery-key format, checksum and forgiving input; seal and open; wrong key, changed header or body, truncation, forged fingerprint, foreign and newer files; the backup folder keeps exactly the newest four files at `0600` and stays in Time Machine

### Security review (October 2026)

An adversarial review of this module found and fixed the following. Every fix has a self-test.

- Keychain-only vaults kept the raw private key in memory while locked.
- A lock during a pending Touch ID unlock was overridden.
- A second `RecordStore` saving during a key rotation lost records permanently. This was reproduced: 81–90 of 120 records lost.
- Rotation renames weren't flushed to permanent storage before the old key was dropped.
- Record parsing was too lenient, and record files were read without type or size checks.
- The PEM pre-scan took about 4 s per MB of crafted text.
- The detector had many false positives (random IDs, prices, coordinates, spreadsheet ranges) and false negatives (service-account JSON, labelled passwords, cards and IBANs inside text).

Conscious non-changes are listed above under "What it does *not* protect against".
