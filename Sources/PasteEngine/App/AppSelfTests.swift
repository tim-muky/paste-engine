import AppKit
import Foundation

/// Self tests for the App layer: clip/prompt stores, secret handling, search, prompt gating and the
/// clipboard rules for prompts. Runs on a throwaway vault (own Keychain service and account, a temp
/// folder, its own defaults suite), never the real vault; everything is destroyed afterwards.
@MainActor
enum AppSelfTests {
    static let module = "App"
    static let keychainService = "app.pasteengine.selftest.app"
    static let defaultsSuite = "app.pasteengine.selftest.app"

    static func run() async -> [SelfTestResult] {
        let r = Recorder()

        pureTests(r)

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pe-app-selftest-\(UUID().uuidString)", isDirectory: true)
        let vault = KeyVault(keychainService: keychainService, keychainAccount: "vault-key-v1", secureEnclaveAllowed: false)
        try? vault.destroy()  // leftovers of a killed run
        guard let defaults = UserDefaults(suiteName: defaultsSuite) else {
            r.check("throwaway defaults suite", false)
            return r.results
        }
        defaults.removePersistentDomain(forName: defaultsSuite)
        do {
            try vault.prepare()
        } catch {
            r.check("throwaway vault", false, "\(error)")
            return r.results
        }
        let records = RecordStore(vault: vault, rootDirectory: root)
        let preferences = Preferences(defaults: defaults)
        preferences.recognizeTextInImages = false  // OCR is driven by hand below
        let queue = PersistQueue()

        await clipStoreTests(records: records, preferences: preferences, queue: queue, r)
        await lockedExpiryTests(records: records, preferences: preferences, queue: queue, r)
        await imageTests(records: records, preferences: preferences, queue: queue, r)
        await concealedAndUndoTests(records: records, preferences: preferences, queue: queue, r)
        await promptStoreTests(records: records, queue: queue, r)
        await panelTests(r)

        await queue.drain()
        try? await records.destroyVault()
        try? vault.destroy()
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: defaultsSuite)  // one empty, fixed-name plist stays behind
        return r.results
    }

    @MainActor
    final class Recorder {
        private(set) var results: [SelfTestResult] = []
        func check(_ name: String, _ passed: Bool, _ detail: String = "") {
            results.append(SelfTestResult(module: AppSelfTests.module, name: name, passed: passed, detail: detail))
        }
    }

    // MARK: Pure

    private static func pureTests(_ r: Recorder) {
        // Prompt gate: structured prompts with code fences / XML sections are scored, code is not.
        func suggested(_ text: String) -> Bool {
            let category = ContentClassifier.classify(text, hasRTF: false)
            guard ClipStore.mayBePrompt(text, category: category) else { return false }
            return PromptIntelligence.promptScore(for: text, sourceBundleID: nil) >= PromptIntelligence.suggestionThreshold
        }
        let fence = "```"
        let positives: [(String, String)] = [
            ("Role/Task prompt with a swift block", """
            ## Role
            You are a senior iOS engineer reviewing pull requests.

            ## Task
            Review the following Swift code for bugs, performance issues and style problems. Explain each issue briefly and suggest a fix.

            \(fence)swift
            func load() async throws -> [Item] {
                let data = try await api.fetch()
                return try JSONDecoder().decode([Item].self, from: data)
            }
            \(fence)

            ## Output
            A numbered list of issues, most severe first.
            """),
            ("XML-sectioned prompt", """
            <instructions>
            You are a helpful assistant. Summarize the document below in five bullet points for a busy executive, then list any open questions.
            </instructions>
            <document>{{clipboard}}</document>
            """),
            ("review prompt with a python block", """
            Review the code below and point out any bugs or edge cases it misses. Suggest a corrected version and explain your changes in plain language.

            \(fence)python
            def average(values):
                return sum(values) / len(values)
            \(fence)
            """),
            ("coding-rules prompt with a ts block", """
            You are an expert TypeScript developer. Follow these rules when writing code for this project:
            - Always use strict types and never use any.
            - Prefer small, pure functions with descriptive names.
            - Write a unit test for every new function.

            Example of the preferred style:
            \(fence)ts
            export function sum(values: number[]): number {
              return values.reduce((a, b) => a + b, 0);
            }
            \(fence)
            """),
        ]
        for (name, text) in positives {
            let category = ContentClassifier.classify(text, hasRTF: false)
            r.check("prompt gate scores: \(name)", ClipStore.mayBePrompt(text, category: category), "category \(category.rawValue)")
            r.check("suggested end to end: \(name)", suggested(text),
                  String(format: "score %.2f", PromptIntelligence.promptScore(for: text, sourceBundleID: nil)))
        }
        let negatives: [(String, String)] = [
            ("python f-string prompt in code", """
            prompt = f\"\"\"You are a helpful assistant. Summarize the following text in three sentences:
            {text}
            \"\"\"
            response = client.messages.create(model="claude", max_tokens=500, messages=[{"role": "user", "content": prompt}])
            print(response.content)
            """),
            ("swift multi-line string prompt", """
            let prompt = \"\"\"
            You are a helpful assistant. Rewrite the text below in a friendly tone.
            \"\"\"
            let reply = try await client.send(prompt)
            """),
            ("JS template-literal prompt", """
            const prompt = `You are a helpful assistant. Translate the following into French: ${text}`;
            const reply = await openai.chat.completions.create({ messages: [{ role: "user", content: prompt }] });
            """),
            ("forum answer with a swift block", """
            You can use a DispatchGroup to wait for all requests before updating the UI. Here is an example:

            \(fence)swift
            let group = DispatchGroup()
            for url in urls {
                group.enter()
                fetch(url) { _ in group.leave() }
            }
            group.notify(queue: .main) { reload() }
            \(fence)

            This works because notify runs once every enter has a matching leave.
            """),
            ("XML data", "<note>\n<to>Tove</to>\n<from>Jani</from>\n<heading>Reminder</heading>\n<body>Don't forget me this weekend!</body>\n</note>"),
            ("plain Swift code", "import SwiftUI\n\nstruct ContentView: View {\n    var body: some View {\n        Text(\"Hello\")\n    }\n}"),
        ]
        for (name, text) in negatives {
            r.check("not suggested: \(name)", !suggested(text))
        }

        // {{clipboard}} never receives secrets or password-manager content.
        let key = "sk-ant-api03-Demo7Q2xVb9LmZr4TfW1nKcP8sHjY3uE6aGdR0oIqXwNzBtM-demoKEY0000"
        let plain: Set<String> = ["public.utf8-plain-text"]
        r.check("clipboard: API key withheld", AppModel.shouldWithholdClipboard(types: plain, text: key))
        r.check("clipboard: card number withheld", AppModel.shouldWithholdClipboard(types: plain, text: "4111 1111 1111 1111"))
        r.check("clipboard: KeeWeb content withheld",
              AppModel.shouldWithholdClipboard(types: plain.union(["net.antelle.keeweb"]), text: "hunter"))
        r.check("clipboard: concealed content withheld",
              AppModel.shouldWithholdClipboard(types: plain.union([AppEnvironment.concealedPasteboardType.rawValue]), text: "x"))
        r.check("clipboard: transient content withheld",
              AppModel.shouldWithholdClipboard(types: plain.union(["org.nspasteboard.TransientType"]), text: "x"))
        r.check("clipboard: ordinary text passes",
              !AppModel.shouldWithholdClipboard(types: plain, text: "Can we move the review to Thursday?"))

        // Titles look only at a bounded head (a 2 MB single-line clip must not stall search / rows).
        let huge = ClipItem(contentType: .text, category: .plain, text: String(repeating: "abcdefghij", count: 200_000), contentHash: "h")
        let start = Date()
        let title = huge.displayTitle
        let search = huge.searchText
        let elapsed = Date().timeIntervalSince(start)
        r.check("2 MB clip: title + search text are bounded", title.count == 200 && search.count < 60_000 && elapsed < 0.25,
              String(format: "%.0f ms", elapsed * 1_000))
        let padded = ClipItem(contentType: .text, category: .plain, text: "\n\n   \nSecond line\nthird", contentHash: "p")
        r.check("title skips blank leading lines", padded.displayTitle == "Second line", padded.displayTitle)

        // Suggestion state precedence when merging duplicates.
        r.check("suggestion merge: dismissed beats suggested", ClipStore.mergedSuggestion(.suggested, .dismissed) == .dismissed)
        r.check("suggestion merge: accepted beats everything", ClipStore.mergedSuggestion(.dismissed, .accepted) == .accepted)

        // Tag spelling.
        r.check("tags normalized", PromptStore.cleanTags(["#Marketing ", "marketing", "  Social   Media "]) == ["marketing", "social media"],
              PromptStore.cleanTags(["#Marketing ", "marketing", "  Social   Media "]).joined(separator: ","))
    }

    // MARK: Clip store

    private static func content(_ text: String, minutesAgo: Double = 0, app: String? = "com.apple.Notes") -> CapturedContent {
        CapturedContent(payload: .text(text, rtf: nil), sourceBundleID: app, sourceAppName: app == nil ? nil : "Notes",
                        changeCount: 0, capturedAt: Date().addingTimeInterval(-minutesAgo * 60))
    }

    private static func clipStoreTests(records: RecordStore, preferences: Preferences, queue: PersistQueue,
                                       _ r: Recorder) async {
        preferences.sensitivePolicy = .expire
        preferences.sensitiveExpiryMinutes = 10
        let store = ClipStore(records: records, preferences: preferences, queue: queue)
        store.load([])

        // Recency order holds even when a capture finishes late.
        await store.ingest(content("first copy", minutesAgo: 10))
        await store.ingest(content("latest copy", minutesAgo: 0))
        await store.ingest(content("middle copy (finished late)", minutesAgo: 5))
        let order = store.items.prefix(3).compactMap(\.text)
        r.check("items stay newest first when a capture finishes late",
              order == ["latest copy", "middle copy (finished late)", "first copy"], order.joined(separator: " | "))

        // Search ranking: title prefix > title contains > body only; recency within a rank.
        await store.ingest(content("Weekly report mentions plan B", minutesAgo: 4))
        await store.ingest(content("{\n  \"plan\": \"pro\",\n  \"seats\": 12\n}", minutesAgo: 3))
        await store.ingest(content("plan ahead for the launch", minutesAgo: 2))
        await store.ingest(content("Groceries\nmilk, eggs, plan dinner", minutesAgo: 1))
        let ranked = store.filtered(.all, query: "plan").compactMap { $0.text?.prefix(14).description }
        r.check("search: prefix, then title hits (JSON by its collapsed title), then body hits",
              ranked == ["plan ahead for", "{\n  \"plan\": \"p", "Weekly report ", "Groceries\nmilk"], ranked.joined(separator: " | "))
        let cachedAgain = store.filtered(.all, query: "plan").count
        await store.ingest(content("plan the offsite", minutesAgo: 0))
        r.check("search results refresh after a change (cache invalidated)",
              store.filtered(.all, query: "plan").count == cachedAgain + 1)

        // Secrets: hidden, expiring, never found or ranked by their content.
        let key = "sk-ant-api03-Demo7Q2xVb9LmZr4TfW1nKcP8sHjY3uE6aGdR0oIqXwNzBtM-demoKEY0000"
        await store.ingest(content(key))
        let secret = store.items.first { $0.isSensitive }
        r.check("secret saved hidden with a deadline", secret?.expiresAt != nil)
        r.check("secret not findable by its content", store.filtered(.all, query: "sk-ant").isEmpty)
        r.check("secret findable by what it is", store.filtered(.all, query: "api key").first?.id == secret?.id)

        // Policy changes apply to secrets already saved.
        preferences.sensitivePolicy = .keep
        store.applySensitivePolicy()
        r.check("policy → keep removes the deadline", store.item(secret?.id)?.expiresAt == nil)
        preferences.sensitivePolicy = .expire
        store.applySensitivePolicy()
        r.check("policy → expire sets a deadline", store.item(secret?.id)?.expiresAt != nil)
        let granted = store.item(secret?.id)?.expiresAt
        store.applySensitivePolicy(now: Date().addingTimeInterval(300))  // e.g. locked and unlocked 5 min later
        r.check("re-applying the policy keeps the granted deadline", store.item(secret?.id)?.expiresAt == granted)
        preferences.sensitiveExpiryMinutes = 1
        let now = Date()
        store.applySensitivePolicy(now: now)
        r.check("shortened expiry pulls deadlines in",
                (store.item(secret?.id)?.expiresAt).map { $0 <= now.addingTimeInterval(60) } ?? false)
        store.sweep(now: now.addingTimeInterval(61))
        r.check("…and the secret is deleted when due", store.item(secret?.id) == nil)
        preferences.sensitiveExpiryMinutes = 10

        // Prompt suggestions: copies made in Paste Engine itself are never suggested.
        preferences.suggestPrompts = true
        let promptText = "You are an experienced SEO copywriter. Write five meta descriptions (max 155 characters) for [PRODUCT], targeting [AUDIENCE]. Use an active voice and include a call to action."
        await store.ingest(content(promptText, app: AppEnvironment.bundleIdentifier))
        r.check("own-app copy not suggested", store.items.first?.promptSuggestion == PromptSuggestionState.none)
        store.isKnownPrompt = { $0 == promptText + " " }
        let known = promptText + " "
        await store.ingest(content(known, app: "com.apple.Safari"))
        r.check("prompt already in the library is recorded as accepted",
              store.items.first?.promptSuggestion == .accepted, "\(store.items.first?.promptSuggestion.rawValue ?? "-")")
        store.isKnownPrompt = nil

        // Duplicate merge keeps the user's decision and doesn't revive suggestions.
        let merger = ClipStore(records: records, preferences: preferences, queue: queue)
        let older = ClipItem(contentType: .text, category: .plain, text: "same", createdAt: Date(timeIntervalSinceNow: -600),
                             lastUsedAt: Date(timeIntervalSinceNow: -600), contentHash: "dup", promptSuggestion: .dismissed)
        let newer = ClipItem(contentType: .text, category: .plain, text: "same", contentHash: "dup", promptSuggestion: .suggested)
        merger.load([older, newer])
        r.check("merge: dismissed survives a locked re-copy", merger.items.count == 1 && merger.items.first?.promptSuggestion == .dismissed
              && merger.suggestions.isEmpty)
        let accepted = ClipItem(contentType: .text, category: .plain, text: "same2", createdAt: Date(timeIntervalSinceNow: -600),
                                lastUsedAt: Date(timeIntervalSinceNow: -600), contentHash: "dup2", promptSuggestion: .accepted)
        let again = ClipItem(contentType: .text, category: .plain, text: "same2", contentHash: "dup2", promptSuggestion: .suggested)
        merger.load([accepted, again])
        r.check("merge: accepted survives a locked re-copy", merger.items.first?.promptSuggestion == .accepted)

        // Erase: work started for the old vault is dropped.
        let generation = store.generation
        store.invalidateGeneration()
        await store.ingest(content("captured before an erase"), generation: generation)
        r.check("capture from before an erase is dropped", !store.items.contains { $0.text == "captured before an erase" })

        // Clear: counts, and "clear everything" also wipes records that never reached memory.
        let pinnedID = store.items.first?.id
        if let pinnedID { store.togglePin(pinnedID) }
        let total = store.items.count
        let cleared = store.clear(keepPinned: true)
        r.check("clear history keeps pinned and reports the count", cleared == total - 1 && store.items.count == 1)
        let stray = ClipItem(contentType: .text, category: .plain, text: "sealed leftover", contentHash: "stray")
        try? await records.save(stray, kind: .clip, id: stray.id)
        store.clearAll()
        await queue.drain()
        let left = await records.recordIDs(kind: .clip)
        r.check("clear everything wipes sealed leftovers on disk", store.items.isEmpty && left.isEmpty, "\(left.count) left")
    }

    // MARK: Expiry while locked

    private static func lockedExpiryTests(records: RecordStore, preferences: Preferences, queue: PersistQueue,
                                          _ r: Recorder) async {
        preferences.sensitivePolicy = .expire
        preferences.sensitiveExpiryMinutes = 1
        // Captured while locked (store never loaded), already past its deadline.
        let locked = ClipStore(records: records, preferences: preferences, queue: queue)
        let before = Set(await records.recordIDs(kind: .clip))
        await locked.ingest(content("4111 1111 1111 1111", minutesAgo: 5))
        await queue.drain()
        let written = Set(await records.recordIDs(kind: .clip)).subtracting(before)
        locked.sweep()
        await queue.drain()
        let after = Set(await records.recordIDs(kind: .clip))
        r.check("secret captured while locked is deleted when due", written.count == 1 && after.isDisjoint(with: written),
              "written \(written.count)")

        // In memory when the vault locked, mid-countdown.
        let store = ClipStore(records: records, preferences: preferences, queue: queue)
        store.load([])
        await store.ingest(content("Password: Tr0ub4dor&3-horse", minutesAgo: 0))
        let id = store.items.first { $0.isSensitive }?.id
        store.unload()
        store.sweep(now: Date().addingTimeInterval(120))
        await queue.drain()
        let remaining = await records.recordIDs(kind: .clip)
        r.check("secret locked mid-countdown is deleted when due", id != nil && !remaining.contains(id!))
        preferences.sensitiveExpiryMinutes = 10
        await records.deleteAll(kind: .clip)
    }

    // MARK: Images

    private static func png(width: Int, height: Int) -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return Data() }
        context.setFillColor(CGColor(red: 0.3, green: 0.3, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { return Data() }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) ?? Data()
    }

    private static func imageTests(records: RecordStore, preferences: Preferences, queue: PersistQueue,
                                   _ r: Recorder) async {
        preferences.sensitivePolicy = .expire
        let store = ClipStore(records: records, preferences: preferences, queue: queue)
        store.load([])
        let capture = CapturedContent(payload: .image(png(width: 3_000, height: 1_000), uti: "public.png"),
                                      sourceBundleID: "com.apple.Preview", sourceAppName: "Preview", changeCount: 0, capturedAt: .now)
        await store.ingest(capture)
        guard let image = store.items.first(where: { $0.contentType == .image }) else {
            r.check("image captured", false, "")
            return
        }
        let data = await store.imageData(for: image)
        r.check("image readable right after capture (read-after-write)", data != nil)
        let preview = await store.previewImage(for: image)
        r.check("preview is downsampled", preview.map { max($0.size.width, $0.size.height) <= CGFloat(ClipStore.previewMaxPixelSize) } ?? false,
              preview.map { "\(Int($0.size.width))×\(Int($0.size.height))" } ?? "nil")

        // A screenshot whose recognized text holds a card number is hidden, expires and isn't searchable.
        let ocr = "VISA\n4111 1111 1111 1111\nVALID THRU 12/29"
        let kind = SensitiveDetector.scan(ocr)
        r.check("recognized card text is detected", kind != nil)
        store.applyRecognizedText(ocr, sensitiveKind: kind, to: image)
        let flagged = store.item(image.id)
        r.check("screenshot with a secret is hidden and expires", flagged?.isSensitive == true && flagged?.expiresAt != nil)
        r.check("screenshot secret not searchable", store.filtered(.all, query: "4111").isEmpty)

        // "Don't save": a new screenshot holding a secret is dropped.
        preferences.sensitivePolicy = .skip
        let second = CapturedContent(payload: .image(png(width: 40, height: 40), uti: "public.png"),
                                     sourceBundleID: nil, sourceAppName: nil, changeCount: 0, capturedAt: .now)
        await store.ingest(second)
        if let small = store.items.first(where: { $0.contentType == .image && $0.id != image.id }) {
            store.applyRecognizedText(ocr, sensitiveKind: kind, to: small)
            r.check("\"Don't save\" drops a screenshot holding a secret", store.item(small.id) == nil)
        } else {
            r.check("\"Don't save\" drops a screenshot holding a secret", false, "second image missing")
        }
        preferences.sensitivePolicy = .expire
        store.clearAll()
        await queue.drain()
    }

    // MARK: Concealed copies, large texts, undo of a delete

    private static func concealedAndUndoTests(records: RecordStore, preferences: Preferences, queue: PersistQueue,
                                              _ r: Recorder) async {
        preferences.sensitivePolicy = .expire
        let store = ClipStore(records: records, preferences: preferences, queue: queue)
        store.load([])
        func text(_ value: String, rtf: Data? = nil, concealed: Bool = false) -> CapturedContent {
            CapturedContent(payload: .text(value, rtf: rtf, html: nil), sourceBundleID: nil, sourceAppName: nil,
                            changeCount: 0, capturedAt: .now, isConcealed: concealed)
        }
        // 1. unmarked copy → visible; 2. the same text again, marked concealed → becomes a secret.
        await store.ingest(text("correct horse battery staple", rtf: Data([1])))
        let before = store.items.first
        await store.ingest(text("correct horse battery staple", concealed: true))
        let after = store.items.first
        r.check("a re-copy marked concealed hides the clip (formatting dropped, deadline set)",
                before?.sensitiveKind == nil && before?.rtfData != nil && after?.id == before?.id
                    && after?.sensitiveKind == .password && after?.rtfData == nil && after?.expiresAt != nil,
                "before \(String(describing: before?.sensitiveKind)) after \(String(describing: after?.sensitiveKind))")
        // 3. a new concealed passphrase → secret with a deadline.
        await store.ingest(text("tulip mango orbit seven", concealed: true))
        r.check("a new concealed copy is saved as a secret", store.items.first?.sensitiveKind == .password
                && store.items.first?.expiresAt != nil)
        // 4. a 50 KB config with a key (scanned off the main actor).
        let config = String(repeating: "# config line, nothing to see here\n", count: 1_500)
            + "OPENAI_API_KEY=sk-proj-" + String(repeating: "A1b2C3d4", count: 8)
        await store.ingest(text(config))
        r.check("a key inside a 50 KB text is found", store.items.first?.sensitiveKind == .apiKey,
                "\(String(describing: store.items.first?.sensitiveKind))")
        store.clearAll()

        // Undo of a delete: same place, re-sealed, image blob kept until the window closes.
        let capture = CapturedContent(payload: .image(png(width: 60, height: 40), uti: "public.png"),
                                      sourceBundleID: nil, sourceAppName: nil, changeCount: 0,
                                      capturedAt: Date().addingTimeInterval(-120))
        await store.ingest(capture)
        await store.ingest(text("newest"))
        guard let image = store.items.first(where: { $0.contentType == .image }), let blobID = image.imageBlobID else {
            r.check("undo: image captured", false)
            return
        }
        let removed = store.delete([image.id], keepBlobs: true)
        await queue.drain()
        let blobKept = (try? await records.loadBlob(id: blobID)) != nil
        let result = store.restore(removed)
        await queue.drain()
        let reloaded = (try? await records.loadAll(ClipItem.self, kind: .clip))?.items ?? []
        r.check("undo delete restores the clip in place, re-sealed, with its image",
                blobKept && result.restored.count == 1 && store.items.map(\.contentType) == [.text, .image]
                    && reloaded.contains { $0.id == image.id },
                "blobKept=\(blobKept) restored=\(result.restored.count) reloaded=\(reloaded.count)")
        let again = store.delete([image.id], keepBlobs: true)
        await store.ingest(capture)  // copied again meanwhile
        let skipped = store.restore(again)
        r.check("undo skips a clip that was copied again meanwhile", skipped.restored.isEmpty && skipped.skipped.count == 1
                && store.items.filter { $0.contentType == .image }.count == 1)
        store.purgeBlobs([blobID])
        await queue.drain()
        r.check("closing the undo window deletes the image blob", (try? await records.loadBlob(id: blobID)) == nil)

        // A preview that finishes decoding after the vault locked is never cached.
        if let current = store.items.first(where: { $0.contentType == .image }) {
            store.unload()
            let preview = await store.previewImage(for: current)
            r.check("no decoded preview after lock", preview == nil)
        }
        store.load([])
        store.clearAll()
        await queue.drain()
    }

    // MARK: Prompt store

    private static func promptStoreTests(records: RecordStore, queue: PersistQueue, _ r: Recorder) async {
        let store = PromptStore(records: records, queue: queue)
        store.load(prompts: [], collections: [])
        store.seed()
        let count = store.prompts.count
        do {
            let exported = try store.exportData()
            let result = try store.importData(exported)
            r.check("re-importing an export adds nothing", result.added == 0 && result.merged == count && store.prompts.count == count,
                  "added \(result.added), merged \(result.merged)")
            let file = try PromptExchange.export(
                prompts: [Prompt(title: "Tag test", body: "A unique body used only by the tag import test.", tags: ["#Marketing ", "SEO"])],
                collections: [])
            _ = try store.importData(file)
            let tags = store.prompts.first { $0.title == "Tag test" }?.tags ?? []
            r.check("imported tags are normalized", tags == ["marketing", "seo"], tags.joined(separator: ","))
        } catch {
            r.check("prompt import / export", false, "\(error)")
        }

        let seeded = store.prompts.first { PromptSeedLibrary.isSeedPrompt(id: $0.id) }
        r.check("a copied prompt body is recognized as already saved",
              seeded.map { store.containsBody("\n" + $0.body + "  \n") } ?? false)

        let titled = store.createFromText("You are an experienced SEO copywriter. Write a meta description.", title: "  My SEO brief ")
        r.check("Save as Prompt keeps the clip's custom title", titled.title == "My SEO brief", titled.title)
        let untitled = store.createFromText("You are an experienced SEO copywriter. Write a product description.", title: "   ")
        r.check("blank custom title falls back to the automatic one", !untitled.title.trimmingCharacters(in: .whitespaces).isEmpty
              && untitled.title != "   ", untitled.title)

        if let coding = store.collections.first(where: { $0.name == PromptSeedLibrary.CollectionName.coding }) {
            let inCoding = Set(store.prompts.filter { $0.collectionID == coding.id }.map(\.id))
            let found = Set(store.filtered(.all, query: "coding").map(\.id))
            r.check("prompt search finds a collection by name", inCoding.isSubset(of: found) && !inCoding.isEmpty,
                  "\(inCoding.count) in collection, \(found.count) found")
        } else {
            r.check("prompt search finds a collection by name", false, "no Coding collection")
        }
        r.check("\"#code\" searches like \"code\"",
              store.filtered(.all, query: "#code").map(\.id) == store.filtered(.all, query: "code").map(\.id))

        // Saved prompts never get a tag that only repeats their collection's name.
        let samples = [
            "Review this Swift code for bugs and performance issues. Explain each problem and suggest a fix:\n\n[CODE]",
            "Write a friendly LinkedIn post announcing [PRODUCT] for [AUDIENCE]. Keep it under 150 words with a call to action.",
            "Rewrite the following email so it sounds polite but firm, and keep it short:\n\n[EMAIL]",
        ]
        let echoed = samples.map { store.createFromText($0) }.filter { prompt in
            guard let name = store.collection(prompt.collectionID)?.name.lowercased() else { return false }
            return prompt.tags.contains(name)
        }
        r.check("auto tags never repeat the collection name", echoed.isEmpty, echoed.map(\.title).joined(separator: ", "))
        store.unload()
        await queue.drain()
        await records.deleteAll(kind: .prompt)
        await records.deleteAll(kind: .collection)
    }

    // MARK: Panel

    private static func panelTests(_ r: Recorder) async {
        guard NSScreen.main != nil else { return }
        // Before a paste the panel must be gone synchronously, not after its fade (⌘V would hit it).
        let panel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40))
        panel.fadeInDuration = 0
        panel.present(on: NSScreen.main)
        panel.dismiss(animated: false)
        r.check("panel hides synchronously before a paste", !panel.isVisible && !panel.isKeyWindow)
        panel.close()
    }
}
