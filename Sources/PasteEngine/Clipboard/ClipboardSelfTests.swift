import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Self tests for the clipboard engine. Safe on a real Mac: they only use a private, uniquely named
/// pasteboard (released at the end), a throw-away UserDefaults suite stored inside a temp directory
/// and that temp directory itself (both deleted at the end). They never touch `NSPasteboard.general`
/// and never post keystrokes.
enum ClipboardSelfTests {
    private static let module = "Clipboard"
    /// Name of the suite used by earlier versions of these tests (a plist in ~/Library/Preferences).
    /// cfprefsd re-creates an empty stub of a removed named suite asynchronously — often after the
    /// process has exited — so the tests now keep their defaults in an absolute-path suite inside the
    /// temp directory instead, and only delete this legacy stub.
    private static let legacyDefaultsSuite = "app.pasteengine.selftest.clipboard"

    @MainActor
    static func run() async -> [SelfTestResult] {
        var results: [SelfTestResult] = []
        func record(_ name: String, _ passed: Bool, _ detail: String = "") {
            results.append(SelfTestResult(module: module, name: name, passed: passed, detail: detail))
        }

        // Pure logic.
        classifierTable(record)
        colorParsing(record)

        // Pasteboard-backed tests use a private pasteboard + throw-away defaults in a temp directory.
        removeLegacyDefaultsStub()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("app.pasteengine.selftest.\(UUID().uuidString)", isDirectory: true)
        let prefsDir = tempDir.appendingPathComponent("prefs", isDirectory: true)
        try? FileManager.default.createDirectory(at: prefsDir, withIntermediateDirectories: true)
        // An absolute path as the suite name makes cfprefsd store the plist at "<path>.plist".
        let defaultsSuite = prefsDir.appendingPathComponent("defaults").path
        guard let defaults = UserDefaults(suiteName: defaultsSuite) else {
            record("Test defaults suite", false, "could not create suite")
            try? FileManager.default.removeItem(at: tempDir)
            return results
        }
        defaults.removePersistentDomain(forName: defaultsSuite)
        let preferences = Preferences(defaults: defaults)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("app.pasteengine.selftest.\(UUID().uuidString)"))

        let image = makeTestImage(width: 1200, height: 400, text: "Paste Engine 2026")
        let png = image.flatMap { encode($0, as: .png) }
        let tiff = image.flatMap { encode($0, as: .tiff) }

        extractTests(record, pasteboard: pasteboard, preferences: preferences, tempDir: tempDir, png: png)
        await monitorTests(record, pasteboard: pasteboard, preferences: preferences)
        await pasteServiceTests(record, pasteboard: pasteboard, preferences: preferences, tempDir: tempDir, png: png)
        await imageTests(record, png: png, tiff: tiff)
        keyboardLayoutTests(record)

        // Cleanup.
        pasteboard.clearContents()
        pasteboard.releaseGlobally()
        defaults.removePersistentDomain(forName: defaultsSuite)
        _ = CFPreferencesAppSynchronize(defaultsSuite as CFString)
        try? FileManager.default.removeItem(at: tempDir)
        return results
    }

    /// Deletes the empty plist stub left in ~/Library/Preferences by earlier versions of these tests.
    private static func removeLegacyDefaultsStub() {
        guard let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else { return }
        let plist = library.appendingPathComponent("Preferences/\(legacyDefaultsSuite).plist")
        guard FileManager.default.fileExists(atPath: plist.path) else { return }
        try? FileManager.default.removeItem(at: plist)
    }

    // MARK: - Classifier

    private static func classifierTable(_ record: (String, Bool, String) -> Void) {
        let cases: [(text: String, rtf: Bool, expected: ClipCategory)] = [
            // Links
            ("https://www.apple.com/macos/", false, .link),
            ("http://example.com/path?q=1&b=2#frag", false, .link),
            ("www.example.org", false, .link),
            ("ftp://files.example.com/pub/file.zip", false, .link),
            ("  https://claude.ai/new  \n", false, .link),
            ("https://apple.com", true, .link),
            ("https://example.com and more text", false, .plain),
            ("example.com", false, .plain),
            ("Visit https://apple.com today", false, .plain),
            // Email
            ("jane.doe+news@example.co.uk", false, .email),
            ("mailto:hello@example.com", false, .email),
            ("not an email @ all", false, .plain),
            ("user@localhost", false, .plain),
            // Phone
            ("+49 30 12345678", false, .phone),
            ("(555) 123-4567", false, .phone),
            ("+1-202-555-0143", false, .phone),
            ("0151 2345 6789", false, .phone),
            ("123-45", false, .plain),
            ("2026-10-19", false, .plain),
            // Color
            ("#5B5BF6", false, .color),
            ("#fff", false, .color),
            ("#8B5CF680", false, .color),
            ("rgb(91, 91, 246)", false, .color),
            ("rgba(91,91,246,0.5)", false, .color),
            ("rgb(91 91 246 / 50%)", false, .color),
            ("hsl(250, 89%, 66%)", false, .color),
            ("hsla(250deg 89% 66% / .8)", false, .color),
            ("#12345", false, .plain),
            ("#ggg", false, .plain),
            ("rgb(1, 2)", false, .plain),
            // Number
            ("1,234,567.89", false, .number),
            ("1.234.567,89", false, .number),
            ("€ 1.234,56", false, .number),
            ("$1,299.00", false, .number),
            ("42%", false, .number),
            ("-3.14", false, .number),
            ("12,5 %", false, .number),
            ("1234567", false, .number),
            ("6.02e23", false, .number),
            ("1.2.3", false, .plain),
            ("192.168.1.1", false, .plain),
            // Path
            ("/Users/tim/Library/Application Support/PasteEngine", false, .path),
            ("~/Downloads/report.pdf", false, .path),
            ("file:///Users/tim/Desktop/a.txt", false, .path),
            ("/imagine a cat wearing a tiny hat", false, .plain),
            ("// TODO: refactor", false, .plain),
            // JSON
            (#"{"name": "Paste Engine", "version": 1}"#, false, .json),
            ("[1, 2, 3]", false, .json),
            ("{\n  \"a\": [true, null]\n}", false, .json),
            ("[TODO] buy milk", false, .plain),
            ("{not: json}", false, .plain),
            // Code
            ("struct ContentView: View {\n    var body: some View {\n        Text(\"Hello\")\n    }\n}", false, .code),
            ("func greet(name: String) -> String {\n    return \"Hello, \\(name)\"\n}", false, .code),
            ("def greet(name):\n    print(f\"Hello {name}\")\n    return name", false, .code),
            ("const add = (a, b) => a + b;", false, .code),
            ("SELECT id, name FROM users WHERE active = 1;", false, .code),
            ("git commit -m \"Initial commit\"", false, .code),
            ("brew install --cask firefox", false, .code),
            ("<div class=\"card\"><p>Hello</p></div>", false, .code),
            (".card {\n  color: red;\n  padding: 8px;\n}", false, .code),
            ("fn main() {\n    println!(\"Hello\");\n}", false, .code),
            ("package main\n\nimport \"fmt\"\n\nfunc main() {\n\tfmt.Println(\"hi\")\n}", false, .code),
            ("ls -la ~/Downloads | grep pdf", false, .code),
            ("interface User {\n  id: number;\n  name: string;\n}", false, .code),
            ("console.log(\"debug\", value);", false, .code),
            ("let total = items.reduce(0, +)", true, .code),
            // Prose that must NOT be code
            ("I came; I saw; I conquered.", false, .plain),
            ("Let me know if you need anything else; I'm happy to help.", false, .plain),
            ("Please return the book by Friday (or earlier if possible).", false, .plain),
            ("Wir treffen uns morgen um 10 Uhr; bitte bring den Laptop mit.", false, .plain),
            ("Make sure the meeting notes are -really- clear before sending.", false, .plain),
            ("Note: the function returns a value; see the docs for details.", false, .plain),
            ("Dear team,\n\nthanks for the great work this week. Let's keep it up!\n\nBest,\nTim", false, .plain),
            ("- Buy milk\n- Call mom\n- Fix bike", false, .plain),
            ("The ratio is 3:1 -> good enough for now", false, .plain),
            ("Shopping list: eggs, milk (2x), bread", false, .plain),
            ("Open the door and find the keys; then go home.", false, .plain),
            ("Summary => revenue up 12% && costs down 3%", false, .plain),
            ("Translate the following text to German:\n\n{{clipboard}}", false, .plain),
            ("Siehe Anhang (PDF) und Bild(er) im Ordner.", false, .plain),
            ("Select one from the list where possible.", false, .plain),
            ("Name <a@b.com>", false, .plain),
            ("/giphy cats", false, .plain),
            ("C:\\Users\\tim\\file.txt", false, .path),
            ("map(x => x * 2).filter(Boolean)", false, .code),
            ("SELECT\n  u.id\nFROM users u\nJOIN orders o ON o.user_id = u.id\nWHERE o.total > 100;", false, .code),
            ("<!DOCTYPE html>\n<html>\n<body></body>\n</html>", false, .code),
            // Rich text / plain fallbacks
            ("Quarterly report summary", true, .richText),
            ("Quarterly report summary", false, .plain),
            ("   ", false, .plain),
        ]
        var failures: [String] = []
        for c in cases {
            let got = ContentClassifier.classify(c.text, hasRTF: c.rtf)
            if got != c.expected {
                let label = c.text.replacingOccurrences(of: "\n", with: "⏎").prefix(40)
                failures.append("\"\(label)\" → \(got.rawValue) (expected \(c.expected.rawValue))")
            }
        }
        record("Classifier table (\(cases.count) cases)", failures.isEmpty,
               failures.isEmpty ? "all categories + tricky negatives" : failures.joined(separator: "; "))
        record("Classifier regexes compile", ContentClassifier.allPatternsCompiled, "")

        // A 2 MB clip must classify quickly (code heuristic only scans a prefix).
        let big = String(repeating: "lorem ipsum dolor sit amet; ", count: 75_000)
        let start = Date()
        _ = ContentClassifier.classify(big, hasRTF: false)
        let elapsed = Date().timeIntervalSince(start)
        record("Classifier handles 2 MB text", elapsed < 1.5, String(format: "%.0f ms", elapsed * 1000))
    }

    private static func colorParsing(_ record: (String, Bool, String) -> Void) {
        let cases: [(String, RGBAColor?)] = [
            ("#fff", RGBAColor(red: 1, green: 1, blue: 1, alpha: 1)),
            ("#000000", RGBAColor(red: 0, green: 0, blue: 0, alpha: 1)),
            ("#5B5BF6", RGBAColor(red: 91 / 255, green: 91 / 255, blue: 246 / 255, alpha: 1)),
            ("#8B5CF680", RGBAColor(red: 139 / 255, green: 92 / 255, blue: 246 / 255, alpha: 128 / 255)),
            ("#f008", RGBAColor(red: 1, green: 0, blue: 0, alpha: 136 / 255)),
            ("rgb(255, 0, 0)", RGBAColor(red: 1, green: 0, blue: 0, alpha: 1)),
            ("rgba(0, 128, 255, 0.5)", RGBAColor(red: 0, green: 128 / 255, blue: 1, alpha: 0.5)),
            ("rgb(100% 50% 0% / 25%)", RGBAColor(red: 1, green: 0.5, blue: 0, alpha: 0.25)),
            ("RGB(10 20 30)", RGBAColor(red: 10 / 255, green: 20 / 255, blue: 30 / 255, alpha: 1)),
            ("rgb(0 0 0 / 0.4);", RGBAColor(red: 0, green: 0, blue: 0, alpha: 0.4)),
            ("hsl(0, 100%, 50%)", RGBAColor(red: 1, green: 0, blue: 0, alpha: 1)),
            ("hsl(120deg 100% 25%)", RGBAColor(red: 0, green: 0.5, blue: 0, alpha: 1)),
            ("hsla(240, 100%, 50%, 0.3)", RGBAColor(red: 0, green: 0, blue: 1, alpha: 0.3)),
            ("hsl(0.5turn 100% 50%)", RGBAColor(red: 0, green: 1, blue: 1, alpha: 1)),
            ("hsl(210 50 40)", RGBAColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1)),
            ("hsl(-120, 100%, 50%)", RGBAColor(red: 0, green: 0, blue: 1, alpha: 1)),
            ("#ggg", nil), ("#12345", nil), ("rgb(1,2)", nil), ("rgb(1 2 3 4)", nil), ("rgb(1, 2 3)", nil),
            ("hsl(calc(1), 2%, 3%)", nil), ("rgba(1,2,3) x", nil), ("red", nil), ("rgb(a, b, c)", nil),
        ]
        var failures: [String] = []
        for (input, expected) in cases {
            let got = ContentClassifier.color(from: input)
            let ok: Bool
            switch (got, expected) {
            case (nil, nil): ok = true
            case let (g?, e?):
                ok = abs(g.red - e.red) < 0.005 && abs(g.green - e.green) < 0.005
                    && abs(g.blue - e.blue) < 0.005 && abs(g.alpha - e.alpha) < 0.005
            default: ok = false
            }
            if !ok {
                let desc = got.map { String(format: "(%.3f, %.3f, %.3f, %.3f)", $0.red, $0.green, $0.blue, $0.alpha) } ?? "nil"
                failures.append("\(input) → \(desc)")
            }
        }
        record("Color parsing (\(cases.count) cases)", failures.isEmpty,
               failures.isEmpty ? "hex 3/4/6/8, rgb(a) comma+space, hsl(a) units" : failures.joined(separator: "; "))
    }

    // MARK: - Extraction (private pasteboard)

    @MainActor
    private static func extractTests(_ record: (String, Bool, String) -> Void, pasteboard pb: NSPasteboard,
                                     preferences: Preferences, tempDir: URL, png: Data?) {
        func put(_ build: (NSPasteboardItem) -> Void) {
            pb.clearContents()
            let item = NSPasteboardItem()
            build(item)
            pb.writeObjects([item])
        }
        func examine(_ app: NSRunningApplication? = nil) -> ClipboardMonitor.Examination {
            ClipboardMonitor.examine(pb, preferences: preferences, frontmostApp: app)
        }
        let rtf = makeRTF("Bold text")

        // Plain string.
        put { $0.setString("Hello Paste Engine", forType: .string) }
        if let c = ClipboardMonitor.extract(from: pb, preferences: preferences, frontmostApp: nil),
           case .text(let s, let r, let h) = c.payload {
            record("Extract plain string", s == "Hello Paste Engine" && r == nil && h == nil && c.changeCount == pb.changeCount, "")
        } else {
            record("Extract plain string", false, "nothing captured")
        }

        // String + RTF, kept / dropped per preference.
        preferences.captureRichText = true
        put { $0.setString("Bold text", forType: .string); $0.setData(rtf, forType: .rtf) }
        let kept: Bool = { if case .text(_, let r, _)? = examine().content?.payload { return r == rtf }; return false }()
        preferences.captureRichText = false
        let dropped: Bool = { if case .text(let s, let r, _)? = examine().content?.payload { return r == nil && s == "Bold text" }; return false }()
        preferences.captureRichText = true
        record("Extract string + RTF (kept / dropped by preference)", kept && dropped, "kept=\(kept) dropped=\(dropped)")

        // RTF only → plain text derived from RTF.
        put { $0.setData(rtf, forType: .rtf) }
        let derived: Bool = { if case .text(let s, let r, _)? = examine().content?.payload { return s.contains("Bold text") && r != nil }; return false }()
        record("Extract RTF-only content", derived, "")

        // String + HTML only (Chromium / Electron): raw HTML kept with captureRichText, never read without.
        let html = Data("<p><b>Bold</b> and <a href=\"https://example.com\">a link</a></p>".utf8)
        put { $0.setString("Bold and a link", forType: .string); $0.setData(html, forType: .html) }
        let htmlKept: Bool = {
            if case .text(let s, let r, let h)? = examine().content?.payload { return s == "Bold and a link" && r == nil && h == html }
            return false
        }()
        preferences.captureRichText = false
        let htmlDropped: Bool = {
            if case .text(let s, _, let h)? = examine().content?.payload { return s == "Bold and a link" && h == nil }
            return false
        }()
        preferences.captureRichText = true
        put { $0.setString("Bold", forType: .string); $0.setData(rtf, forType: .rtf); $0.setData(html, forType: .html) }
        let both: Bool = { if case .text(_, let r, let h)? = examine().content?.payload { return r == rtf && h == html }; return false }()
        record("Extract string + HTML (kept / dropped by preference; RTF + HTML both kept)", htmlKept && htmlDropped && both,
               "kept=\(htmlKept) dropped=\(htmlDropped) rtf+html=\(both)")

        // File URL (+ disabled by preference).
        let fileURL = tempDir.appendingPathComponent("selftest file.txt")
        try? Data("x".utf8).write(to: fileURL)
        pb.clearContents()
        pb.writeObjects([fileURL as NSURL])
        let filesOK: Bool = {
            if case .files(let urls)? = examine().content?.payload {
                return urls.map(\.standardizedFileURL.path) == [fileURL.standardizedFileURL.path]
            }
            return false
        }()
        preferences.captureFiles = false
        let filesSkipped = examine().skipReason == .filesDisabled
        preferences.captureFiles = true
        record("Extract file URL (and skip when disabled)", filesOK && filesSkipped, "files=\(filesOK) skipped=\(filesSkipped)")

        // PNG image (+ disabled, + too large).
        if let png {
            put { $0.setData(png, forType: .png) }
            let imageOK: Bool = { if case .image(let d, let uti)? = examine().content?.payload { return d == png && uti == UTType.png.identifier }; return false }()
            preferences.captureImages = false
            let imageSkipped = examine().skipReason == .imagesDisabled
            preferences.captureImages = true
            put { $0.setData(Data(count: ClipboardMonitor.maxImageBytes + 1), forType: .png) }
            let tooLarge = examine().skipReason == .imageTooLarge
            record("Extract PNG image (disabled / > 25 MB skipped)", imageOK && imageSkipped && tooLarge,
                   "image=\(imageOK) disabled=\(imageSkipped) tooLarge=\(tooLarge)")

            // Image + URL string → image; image + prose → text.
            put { $0.setData(png, forType: .png); $0.setString("https://example.com/cat.png", forType: .string) }
            let imageWithURL: Bool = { if case .image? = examine().content?.payload { return true }; return false }()
            put { $0.setData(png, forType: .tiff); $0.setString("A paragraph of copied text", forType: .string) }
            let imageWithProse: Bool = { if case .text(let s, _, _)? = examine().content?.payload { return s == "A paragraph of copied text" }; return false }()
            record("Image + URL string → image; image + prose → text", imageWithURL && imageWithProse,
                   "url→image=\(imageWithURL) prose→text=\(imageWithProse)")

            imageChoiceTests(record, pasteboard: pb, preferences: preferences, put: put)
            attachmentTests(record, pasteboard: pb, preferences: preferences, png: png, put: put)
        } else {
            record("Extract PNG image", false, "could not render test image")
        }

        // Concealed (pref-dependent), transient (always), marker (always).
        preferences.ignoreConcealed = true
        put { $0.setString("hunter2", forType: .string); $0.setData(Data(), forType: AppEnvironment.concealedPasteboardType) }
        let concealedSkipped = examine().skipReason == .concealed
        put { $0.setString("hunter2", forType: .string); $0.setData(Data(), forType: .init("com.agilebits.onepassword")) }
        let onePasswordSkipped = examine().skipReason == .concealed
        preferences.ignoreConcealed = false
        put { $0.setString("hunter2", forType: .string); $0.setData(Data(), forType: AppEnvironment.concealedPasteboardType) }
        let concealedContent = examine().content
        let concealedCaptured = concealedContent != nil
        put { $0.setString("plain text", forType: .string) }
        let plainNotConcealed = examine().content?.isConcealed == false
        preferences.ignoreConcealed = true
        record("Concealed type → nil when ignoreConcealed", concealedSkipped && onePasswordSkipped && concealedCaptured,
               "skipped=\(concealedSkipped) 1P=\(onePasswordSkipped) capturedWhenOff=\(concealedCaptured)")
        record("Concealed copy recorded (setting off) is marked isConcealed; plain copies aren't",
               concealedContent?.isConcealed == true && plainNotConcealed,
               "concealed=\(String(describing: concealedContent?.isConcealed)) plain=\(plainNotConcealed)")

        preferences.ignoreConcealed = false
        var transientResults: [String] = []
        for type in ["org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType",
                     "de.petermaurer.TransientPasteboardType", "com.typeit4me.clipping", "Pasteboard generator type"] {
            // Written the way other apps do it (legacy declareTypes, which also accepts non-UTI names).
            pb.declareTypes([.string, NSPasteboard.PasteboardType(type)], owner: nil)
            pb.setString("temp", forType: .string)
            pb.setData(Data(), forType: NSPasteboard.PasteboardType(type))
            if examine().skipReason != .transient { transientResults.append(type) }
        }
        preferences.ignoreConcealed = true
        record("Transient / auto-generated → nil always", transientResults.isEmpty,
               transientResults.isEmpty ? "5 marker types" : "not skipped: \(transientResults.joined(separator: ", "))")

        put { $0.setString("ours", forType: .string); $0.setData(Data(), forType: AppEnvironment.markerPasteboardType) }
        record("Own marker type → nil", examine().skipReason == .ownWrite, "")

        // Whitespace-only, too-large text, empty pasteboard.
        put { $0.setString(" \n\t  \n", forType: .string) }
        let whitespace = examine().skipReason == .whitespaceOnly
        put { $0.setString(String(repeating: "a", count: ClipboardMonitor.maxTextBytes + 1), forType: .string) }
        let tooBig = examine().skipReason == .textTooLarge
        pb.clearContents()
        let empty = examine().skipReason == .empty
        record("Whitespace-only / > 2 MB / empty → nil", whitespace && tooBig && empty,
               "whitespace=\(whitespace) tooBig=\(tooBig) empty=\(empty)")

        // Excluded source app (uses a running system app; only the test preferences are changed).
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
            ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first,
           let bundleID = app.bundleIdentifier {
            put { $0.setString("from an app", forType: .string) }
            let captured = examine(app).content
            let sourceOK = captured?.sourceBundleID == bundleID && captured?.sourceAppName == app.localizedName
            let original = preferences.excludedBundleIDs
            preferences.excludedBundleIDs = original + [bundleID]
            let excluded = examine(app).skipReason == .excludedApp
            preferences.excludedBundleIDs = original
            record("Source app recorded; excluded app → nil", sourceOK && excluded, "app=\(bundleID) source=\(sourceOK) excluded=\(excluded)")

            // An excluded app that was frontmost since the last poll (copy, then a quick app switch).
            preferences.excludedBundleIDs = original + [bundleID]
            let recentExcluded = ClipboardMonitor.examine(pb, preferences: preferences, frontmostApp: nil, recentApps: [app])
                .skipReason == .excludedApp
            preferences.excludedBundleIDs = original
            let recentAllowed = ClipboardMonitor.examine(pb, preferences: preferences, frontmostApp: nil, recentApps: [app])
                .content?.sourceBundleID == nil   // attribution stays with the frontmost app
            record("Excluded app frontmost since the last poll → nil", recentExcluded && recentAllowed,
                   "excluded=\(recentExcluded) attributionUnchanged=\(recentAllowed)")
        } else {
            record("Source app recorded; excluded app → nil", true, "skipped: no Finder/Dock process found")
        }

        // Exclusion covers nested IDs (menu bar extras, helpers), bounded by the dot, case-insensitive.
        let defaults = Preferences.defaultExcludedBundleIDs
        let nested = ClipboardMonitor.isExcluded("com.apple.Passwords.MenuBarExtra", by: defaults)
        let exact = ClipboardMonitor.isExcluded("com.apple.Passwords", by: defaults)
        let bounded = !ClipboardMonitor.isExcluded("com.apple.PasswordsX", by: defaults)
        let caseless = ClipboardMonitor.isExcluded("COM.APPLE.passwords", by: defaults)
        let nothing = !ClipboardMonitor.isExcluded(nil, by: defaults) && !ClipboardMonitor.isExcluded("", by: defaults)
            && !ClipboardMonitor.isExcluded("com.apple.Safari", by: defaults + [""])
        record("Exclusion matches nested bundle IDs only below a dot", nested && exact && bounded && caseless && nothing,
               "nested=\(nested) exact=\(exact) bounded=\(bounded) caseless=\(caseless) empty=\(nothing)")

        // nspasteboard.org source marker: tightens exclusion, refines attribution only for installed apps.
        let sourceType = NSPasteboard.PasteboardType(ClipboardMonitor.sourceMarkerType)
        put { $0.setString("hunter2", forType: .string); $0.setString("com.apple.Passwords", forType: sourceType) }
        let markerExcluded = examine().skipReason == .excludedApp
        put { $0.setString("hunter2", forType: .string); $0.setString(" com.apple.Passwords.MenuBarExtra\n", forType: sourceType) }
        let markerNestedExcluded = examine().skipReason == .excludedApp
        put { $0.setString("from Finder", forType: .string); $0.setString("com.apple.finder", forType: sourceType) }
        let finderSource = examine().content
        let markerAttributed = finderSource?.sourceBundleID == "com.apple.finder" && finderSource?.sourceAppName?.isEmpty == false
        put { $0.setString("spoofed", forType: .string); $0.setString("com.example.not-installed-\(UUID().uuidString)", forType: sourceType) }
        let unknownIgnored: Bool = { let c = examine().content; return c != nil && c?.sourceBundleID == nil }()
        record("Source marker: excluded writer → nil; installed writer attributed; unknown ignored",
               markerExcluded && markerNestedExcluded && markerAttributed && unknownIgnored,
               "excluded=\(markerExcluded) nested=\(markerNestedExcluded) attributed=\(markerAttributed) (\(finderSource?.sourceAppName ?? "nil")) unknown=\(unknownIgnored)")
    }

    /// Every present image representation is tried; compact originals beat TIFF; a raw TIFF that is
    /// too large is kept as PNG when that fits.
    @MainActor
    private static func imageChoiceTests(_ record: (String, Bool, String) -> Void, pasteboard pb: NSPasteboard,
                                         preferences: Preferences, put: ((NSPasteboardItem) -> Void) -> Void) {
        func examine() -> ClipboardMonitor.Examination {
            ClipboardMonitor.examine(pb, preferences: preferences, frontmostApp: nil)
        }
        guard let photo = makeTestImage(width: 600, height: 400, text: "JPEG"),
              let jpeg = encode(photo, as: .jpeg), let smallTIFF = encode(photo, as: .tiff) else {
            record("Image representation choice", false, "could not render test images")
            return
        }
        let oversized = Data(count: ClipboardMonitor.maxImageBytes + 1)
        func pickedJPEG() -> Bool {
            if case .image(let d, let uti)? = examine().content?.payload { return d == jpeg && uti == UTType.jpeg.identifier }
            return false
        }
        put { $0.setData(oversized, forType: .png); $0.setData(jpeg, forType: .init(UTType.jpeg.identifier)) }
        let afterLargePNG = pickedJPEG()
        put { $0.setData(oversized, forType: .tiff); $0.setData(jpeg, forType: .init(UTType.jpeg.identifier)) }
        let afterLargeTIFF = pickedJPEG()
        put { $0.setData(smallTIFF, forType: .tiff); $0.setData(jpeg, forType: .init(UTType.jpeg.identifier)) }
        let overSmallTIFF = pickedJPEG()
        put { $0.setData(oversized, forType: .png); $0.setData(oversized, forType: .init(UTType.jpeg.identifier)) }
        let allTooLarge = examine().skipReason == .imageTooLarge
        record("Image: tries every representation, prefers JPEG over TIFF, all too large → skipped",
               afterLargePNG && afterLargeTIFF && overSmallTIFF && allTooLarge,
               "bigPNG→jpeg=\(afterLargePNG) bigTIFF→jpeg=\(afterLargeTIFF) tiff+jpeg→jpeg=\(overSmallTIFF) allTooLarge=\(allTooLarge)")

        // TIFF-only (NSImage / WebKit copies): > 25 MB of raw pixels, but the PNG fits.
        if let big = makeTestImage(width: 3200, height: 2200, text: "Raw TIFF"), let rawTIFF = encode(big, as: .tiff),
           rawTIFF.count > ClipboardMonitor.maxImageBytes {
            put { $0.setData(rawTIFF, forType: .tiff) }
            let result = examine().content?.payload
            let pngOK: Bool = {
                if case .image(let d, let uti)? = result {
                    return uti == UTType.png.identifier && d.count <= ClipboardMonitor.maxImageBytes
                        && ImageProcessing.pixelSize(d).map { $0 == (3200, 2200) } == true
                }
                return false
            }()
            record("Image: raw TIFF > 25 MB captured as PNG", pngOK, "tiff=\(rawTIFF.count / 1_048_576) MB")
        } else {
            record("Image: raw TIFF > 25 MB captured as PNG", false, "could not render an uncompressed TIFF > 25 MB")
        }
    }

    /// Cocoa text views put U+FFFC in the plain text for every attachment and the image only in RTFD.
    @MainActor
    private static func attachmentTests(_ record: (String, Bool, String) -> Void, pasteboard pb: NSPasteboard,
                                        preferences: Preferences, png: Data, put: ((NSPasteboardItem) -> Void) -> Void) {
        func examine() -> ClipboardMonitor.Examination {
            ClipboardMonitor.examine(pb, preferences: preferences, frontmostApp: nil)
        }
        let wrapper = FileWrapper(regularFileWithContents: png)
        wrapper.preferredFilename = "picture.png"
        let attachment = NSAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper))
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        textView.isRichText = true
        textView.importsGraphics = true
        func copySelection(_ content: NSAttributedString) {
            textView.textStorage?.setAttributedString(content)
            textView.setSelectedRange(NSRange(location: 0, length: content.length))
            pb.clearContents()
            _ = textView.writeSelection(to: pb, types: textView.writablePasteboardTypes)
        }

        copySelection(attachment)
        let placeholderString = pb.string(forType: .string) == ClipboardMonitor.attachmentPlaceholder
        let hasImageType = ClipboardMonitor.imageTypes.contains { (pb.types ?? []).contains(.init($0.identifier)) }
        let imageOK: Bool = {
            if case .image(let d, _)? = examine().content?.payload { return ImageProcessing.pixelSize(d).map { $0 == (1200, 400) } == true }
            return false
        }()
        preferences.captureImages = false
        let disabled = examine().skipReason == .imagesDisabled
        preferences.captureImages = true
        record("Text-view image attachment → image, never a U+FFFC text clip", imageOK && disabled,
               "image=\(imageOK) disabled=\(disabled) (string=U+FFFC: \(placeholderString), image type: \(hasImageType))")

        let mixed = NSMutableAttributedString(string: "Hi ")
        mixed.append(attachment)
        mixed.append(NSAttributedString(string: " there"))
        copySelection(mixed)
        let mixedOK: Bool = {
            if case .text(let s, _, _)? = examine().content?.payload {
                return !s.contains(ClipboardMonitor.attachmentPlaceholder) && s.hasPrefix("Hi") && s.hasSuffix("there")
            }
            return false
        }()
        put { $0.setString("\u{FFFC} \u{FFFC}\n", forType: .string) }
        let placeholdersOnly = examine().skipReason == .whitespaceOnly
        record("Text with attachments stored without U+FFFC; placeholders alone → nil", mixedOK && placeholdersOnly,
               "mixed=\(mixedOK) placeholdersOnly=\(placeholdersOnly)")
    }

    // MARK: - Monitor polling

    @MainActor
    private static func monitorTests(_ record: (String, Bool, String) -> Void, pasteboard pb: NSPasteboard,
                                     preferences: Preferences) async {
        pb.clearContents()
        let monitor = ClipboardMonitor(preferences: preferences, pasteboard: pb)
        let service = PasteService(monitor: monitor)
        var captured: [CapturedContent] = []
        monitor.onCapture = { captured.append($0) }
        func texts() -> [String] {
            captured.compactMap { if case .text(let s, _, _) = $0.payload { return s }; return nil }
        }
        /// Waits (up to `timeout`) for a delivery the timer may have started.
        func waitUntil(_ timeout: Duration = .seconds(2), _ condition: () -> Bool) async {
            let deadline = ContinuousClock.now + timeout
            while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        }

        // A stopped monitor (paused, demo mode) never reads the pasteboard, even when asked to poll.
        pb.clearContents()
        pb.setString("while not started", forType: .string)
        let idle = monitor.checkForChanges() == nil

        // Deterministic poll: no suspension between the write and the poll, so the timer can't race it.
        monitor.start()
        pb.clearContents()
        pb.setString("manual poll", forType: .string)
        let task = monitor.checkForChanges()
        await task?.value
        let manualOK = task != nil && texts() == ["manual poll"]
        let again = monitor.checkForChanges()   // unchanged pasteboard → no read, no duplicate
        await again?.value
        let noDuplicate = again == nil && captured.count == 1
        record("Monitor poll delivers once per change (read off main); idle when stopped", idle && manualOK && noDuplicate,
               "idle=\(idle) captures=\(captured.count)")

        // A read that goes stale before delivery (the pasteboard changed meanwhile) is dropped; the
        // newer content is captured by the next poll.
        captured.removeAll()
        pb.clearContents()
        pb.setString("older", forType: .string)
        let staleTask = monitor.checkForChanges()
        pb.clearContents()   // still on the main actor: the older read cannot have been delivered yet
        pb.setString("newer", forType: .string)
        await staleTask?.value
        let staleDropped = staleTask != nil && !texts().contains("older")
        await monitor.checkForChanges()?.value
        await waitUntil { texts().contains("newer") }
        let newerOK = texts() == ["newer"]
        record("Monitor drops a stale read; next poll captures the newer content", staleDropped && newerOK,
               "staleDropped=\(staleDropped) captured=\(texts())")

        // A change skipped for privacy is remembered with its change count ({{clipboard}} leaves it out).
        pb.declareTypes([.string, NSPasteboard.PasteboardType("org.nspasteboard.TransientType")], owner: nil)
        pb.setString("one-time code 123456", forType: .string)
        let skippedTask = monitor.checkForChanges()
        let skip = monitor.lastSkip
        record("Monitor remembers the last change it skipped and why",
               skippedTask == nil && skip?.reason == .transient && skip?.changeCount == pb.changeCount,
               "reason=\(skip?.reason.rawValue ?? "nil")")

        // Timer-driven polling on the main run loop.
        captured.removeAll()
        monitor.start()
        let running = monitor.isRunning
        pb.clearContents()
        pb.setString("timer capture", forType: .string)
        try? await Task.sleep(for: .milliseconds(900))
        let timerOK: Bool = { if case .text(let s, _, _)? = captured.first?.payload { return s == "timer capture" }; return false }()

        // Our own write (PasteService → noteOwnWrite + marker) is not re-captured.
        service.copy(.text("own write", rtf: nil), concealed: false)
        try? await Task.sleep(for: .milliseconds(900))
        let ownSkipped = captured.count == 1

        monitor.stop()
        pb.clearContents()
        pb.setString("while stopped", forType: .string)
        try? await Task.sleep(for: .milliseconds(700))
        let stoppedOK = captured.count == 1 && !monitor.isRunning
        record("Monitor timer (0.3 s, .common) captures; skips own writes; stop() halts",
               running && timerOK && ownSkipped && stoppedOK,
               "running=\(running) timer=\(timerOK) ownSkipped=\(ownSkipped) stopped=\(stoppedOK)")

        // Restart baselines: content present before start() is not captured.
        monitor.start()
        try? await Task.sleep(for: .milliseconds(500))
        monitor.stop()
        record("Monitor start() does not capture pre-existing content", captured.count == 1, "captures=\(captured.count)")
    }

    // MARK: - Paste service

    @MainActor
    private static func pasteServiceTests(_ record: (String, Bool, String) -> Void, pasteboard pb: NSPasteboard,
                                          preferences: Preferences, tempDir: URL, png: Data?) async {
        let monitor = ClipboardMonitor(preferences: preferences, pasteboard: pb)
        let service = PasteService(monitor: monitor)
        let types: () -> Set<String> = { Set((pb.types ?? []).map(\.rawValue)) }
        record("PasteService uses the monitor's pasteboard by default", service.pasteboard === pb, "")

        // Text + RTF, concealed.
        let rtf = makeRTF("Secret")
        let count = service.copy(.text("Secret", rtf: rtf), concealed: true)
        let t = types()
        let textOK = count == pb.changeCount && service.lastWriteChangeCount == count && pb.string(forType: .string) == "Secret" && pb.data(forType: .rtf) == rtf
            && t.contains(AppEnvironment.markerPasteboardType.rawValue) && t.contains(AppEnvironment.concealedPasteboardType.rawValue)
        let notRecaptured = ClipboardMonitor.examine(pb, preferences: preferences, frontmostApp: nil).skipReason == .ownWrite
        record("copy(text+rtf, concealed) writes marker + concealed types", textOK && notRecaptured,
               "written=\(textOK) ownWriteSkipped=\(notRecaptured)")

        service.copy(.text("Plain", rtf: nil), concealed: false)
        let plainTypes = types()
        record("copy(text) without concealed omits the concealed type",
               plainTypes.contains(AppEnvironment.markerPasteboardType.rawValue)
                   && !plainTypes.contains(AppEnvironment.concealedPasteboardType.rawValue)
                   && !plainTypes.contains(NSPasteboard.PasteboardType.rtf.rawValue)
                   && !plainTypes.contains(NSPasteboard.PasteboardType.html.rawValue), "")

        // HTML (Chromium / Electron formatting) is written back as-is, next to RTF when both exist.
        let html = Data("<h1>Title</h1><ul><li>one</li></ul>".utf8)
        service.copy(.text("Title one", rtf: nil, html: html), concealed: false)
        let htmlOK = pb.data(forType: .html) == html && pb.string(forType: .string) == "Title one"
            && pb.data(forType: .rtf) == nil
        service.copy(.text("Title one", rtf: rtf, html: html), concealed: false)
        let bothOK = pb.data(forType: .html) == html && pb.data(forType: .rtf) == rtf
        record("copy(text + html) writes public.html (and RTF when present)", htmlOK && bothOK, "html=\(htmlOK) both=\(bothOK)")

        // Image: original + lazily converted TIFF.
        if let png {
            service.copy(.image(png, uti: UTType.png.identifier), concealed: false)
            let imageTypes = types()
            let original = pb.data(forType: .png) == png
            let tiffData = pb.data(forType: .tiff)
            let tiffOK = tiffData.map { ImageProcessing.detectedType($0) == .tiff && ImageProcessing.pixelSize($0).map { $0 == (1200, 400) } == true } ?? false
            record("copy(image) writes PNG + readable TIFF representation",
                   original && tiffOK && imageTypes.contains(AppEnvironment.markerPasteboardType.rawValue),
                   "png=\(original) tiff=\(tiffOK) (\(tiffData?.count ?? 0) bytes)")
        }

        // Files.
        let fileURL = tempDir.appendingPathComponent("paste.txt")
        try? Data("y".utf8).write(to: fileURL)
        service.copy(.files([fileURL]), concealed: false)
        let urls = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        record("copy(files) writes file URLs + marker",
               urls.map(\.standardizedFileURL.path) == [fileURL.standardizedFileURL.path]
                   && types().contains(AppEnvironment.markerPasteboardType.rawValue), "urls=\(urls.count)")

        // clearPasteboard only when the change count still matches.
        let written = service.copy(.text("wipe me", rtf: nil), concealed: true)
        service.clearPasteboard(ifChangeCountIs: written - 1)
        let keptWhenStale = pb.string(forType: .string) == "wipe me"
        service.clearPasteboard(ifChangeCountIs: written)
        let cleared = pb.string(forType: .string) == nil && (pb.types ?? []).isEmpty
        record("clearPasteboard(ifChangeCountIs:) respects the change count", keptWhenStale && cleared,
               "keptWhenStale=\(keptWhenStale) cleared=\(cleared)")

        // paste without auto-paste never sends keys.
        let outcome = await service.paste(.text("no keys", rtf: nil), concealed: false, autoPaste: false)
        record("paste(autoPaste: false) → .copied", outcome == .copied && pb.string(forType: .string) == "no keys", "")

        // Keystroke construction (built, never posted).
        if let events = service.makePasteKeyEvents() {
            let code = events.down.getIntegerValueField(.keyboardEventKeycode)
            let expected = Int64(ClipboardKeyboardLayout.pasteKeyCode)
            let flagsOK = events.down.flags == PasteService.pasteEventFlags && events.up.flags == PasteService.pasteEventFlags
                && !events.down.flags.contains(.maskShift) && events.down.flags.contains(.maskCommand)
            let typesOK = events.down.type == .keyDown && events.up.type == .keyUp
            record("⌘V events: layout key code, ⌘ only (no ⇧)", code == expected && flagsOK && typesOK,
                   "keyCode=\(code) flags=0x\(String(events.down.flags.rawValue, radix: 16))")
        } else {
            record("⌘V events: layout key code, ⌘ only (no ⇧)", false, "CGEvent creation failed")
        }
        record("Accessibility state readable", true, "trusted=\(service.isAccessibilityTrusted)")
    }

    // MARK: - Image processing

    @MainActor
    private static func imageTests(_ record: (String, Bool, String) -> Void, png: Data?, tiff: Data?) async {
        guard let png, let tiff else {
            record("Image processing", false, "could not render test image")
            return
        }
        let size = ImageProcessing.pixelSize(png)
        record("pixelSize", size.map { $0 == (1200, 400) } == true, size.map { "\($0.width)×\($0.height)" } ?? "nil")

        let thumb = ImageProcessing.thumbnailPNG(png)
        let thumbSize = thumb.flatMap(ImageProcessing.pixelSize)
        let thumbOK = thumbSize.map { max($0.width, $0.height) <= 360 && max($0.width, $0.height) >= 300 && $0.height > 0 } == true
            && thumb.flatMap(ImageProcessing.detectedType) == .png
        record("thumbnailPNG ≤ 360 px, PNG", thumbOK, thumbSize.map { "\($0.width)×\($0.height), \(thumb?.count ?? 0) bytes" } ?? "nil")

        if let small = makeTestImage(width: 100, height: 50, text: "").flatMap({ encode($0, as: .png) }) {
            let smallThumb = ImageProcessing.thumbnailPNG(small).flatMap(ImageProcessing.pixelSize)
            record("thumbnailPNG never upscales", smallThumb.map { $0 == (100, 50) } == true,
                   smallThumb.map { "\($0.width)×\($0.height)" } ?? "nil")
        }

        let normalizedTIFF = ImageProcessing.normalized(tiff, uti: UTType.tiff.identifier)
        let tiffOK = normalizedTIFF.uti == UTType.png.identifier
            && ImageProcessing.detectedType(normalizedTIFF.data) == .png
            && ImageProcessing.pixelSize(normalizedTIFF.data).map { $0 == (1200, 400) } == true
        let normalizedPNG = ImageProcessing.normalized(png, uti: UTType.png.identifier)
        let pngUnchanged = normalizedPNG.data == png && normalizedPNG.uti == UTType.png.identifier
        let garbage = Data("definitely not an image".utf8)
        let garbageUnchanged = ImageProcessing.normalized(garbage, uti: UTType.tiff.identifier).data == garbage
        record("normalized: TIFF → PNG, PNG unchanged, garbage unchanged", tiffOK && pngUnchanged && garbageUnchanged,
               "tiff→png=\(tiffOK) (\(tiff.count)→\(normalizedTIFF.data.count) bytes) png=\(pngUnchanged) garbage=\(garbageUnchanged)")
        record("Undecodable data → nil thumbnail / size",
               ImageProcessing.thumbnailPNG(garbage) == nil && ImageProcessing.pixelSize(garbage) == nil
                   && ImageProcessing.thumbnailPNG(Data()) == nil, "")

        let text = await ImageProcessing.recognizeText(png)
        let found = text?.lowercased().contains("paste engine") == true
        record("OCR finds \"Paste Engine\"", found, text.map { "recognized: \($0.replacingOccurrences(of: "\n", with: " ⏎ "))" } ?? "nil")

        if let blank = makeTestImage(width: 400, height: 200, text: "").flatMap({ encode($0, as: .png) }) {
            let none = await ImageProcessing.recognizeText(blank)
            record("OCR on a blank image → nil", none == nil, none ?? "nil")
        }
    }

    // MARK: - Keyboard layout

    @MainActor
    private static func keyboardLayoutTests(_ record: (String, Bool, String) -> Void) {
        let found = ClipboardKeyboardLayout.keyCode(for: "v")
        let code = ClipboardKeyboardLayout.pasteKeyCode
        ClipboardKeyboardLayout.invalidateCache()
        let again = ClipboardKeyboardLayout.pasteKeyCode
        let layout = ClipboardKeyboardLayout.currentLayoutName ?? "unknown layout"
        record("Keyboard layout: key code for \"v\"", code < 128 && code == again,
               "keyCode=\(code) (\(found == nil ? "fallback kVK_ANSI_V" : "from layout")) layout=\(layout)")
    }

    // MARK: - Fixtures

    /// White canvas with large black text, drawn with CoreGraphics + CoreText.
    private static func makeTestImage(width: Int, height: Int, text: String) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if !text.isEmpty {
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, CGFloat(height) * 0.28, nil)
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1),
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            let bounds = CTLineGetImageBounds(line, ctx)
            ctx.textPosition = CGPoint(x: (CGFloat(width) - bounds.width) / 2 - bounds.minX,
                                       y: (CGFloat(height) - bounds.height) / 2 - bounds.minY)
            CTLineDraw(line, ctx)
        }
        return ctx.makeImage()
    }

    private static func encode(_ image: CGImage, as type: UTType) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    private static func makeRTF(_ text: String) -> Data {
        let attributed = NSAttributedString(string: text, attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
        return (try? attributed.data(from: NSRange(location: 0, length: attributed.length),
                                     documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])) ?? Data()
    }
}
