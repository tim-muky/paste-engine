import AppKit
import SwiftUI

/// Self tests for the design system. Pure in-memory checks: no windows, no pasteboard, no vault.
enum DesignSystemSelfTests {
    private static let module = "DesignSystem"

    @MainActor
    static func run() async -> [SelfTestResult] {
        var results: [SelfTestResult] = []
        results += thumbnailCacheTests()
        results += glyphConventionTests()
        results += relativeTimeTests()
        return results
    }

    private static func result(_ name: String, _ passed: Bool, _ detail: String = "") -> SelfTestResult {
        SelfTestResult(module: module, name: name, passed: passed, detail: detail)
    }

    // MARK: Thumbnail cache (decrypted image data must not outlive the unlocked session)

    @MainActor
    private static func thumbnailCacheTests() -> [SelfTestResult] {
        guard let png = samplePNG() else {
            return [result("Thumbnail cache purge", false, "could not encode a sample PNG")]
        }
        let item = ClipItem(contentType: .image, category: .image, thumbnailPNG: png,
                            imageWidth: 4, imageHeight: 4, contentHash: "design-system-self-test")
        let decoded = ClipThumbnail.thumbnailImage(for: item) != nil
        let cachedAfterDecode = ClipThumbnail.hasCachedThumbnail(for: item)
        ClipThumbnail.purgeCache()
        let cachedAfterPurge = ClipThumbnail.hasCachedThumbnail(for: item)
        let empty = ClipItem(contentType: .image, category: .image, contentHash: "design-system-self-test-empty")
        return [
            result("Thumbnail decodes and is cached", decoded && cachedAfterDecode,
                   "decoded=\(decoded) cached=\(cachedAfterDecode)"),
            result("purgeCache() drops decoded thumbnails", !cachedAfterPurge),
            result("Thumbnail probe never inserts", !ClipThumbnail.hasCachedThumbnail(for: empty)
                   && ClipThumbnail.thumbnailImage(for: empty) == nil),
        ]
    }

    private static func samplePNG() -> Data? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        // Device-RGB color: a catalog color (e.g. .systemPurple) logs colorspace warnings in a bitmap rep.
        let fill = NSColor(deviceRed: 0.49, green: 0.36, blue: 0.96, alpha: 1)
        for x in 0..<4 { for y in 0..<4 { rep.setColor(fill, atX: x, y: y) } }
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: Relative time ("Copied 5m ago", not "Copied Yesterday")

    private static func relativeTimeTests() -> [SelfTestResult] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let locale = Locale(identifier: "en_DE")
        // Tuesday 20 Oct 2026, 15:00 local.
        let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 20, hour: 15))!
        func ago(_ seconds: TimeInterval) -> String {
            RelativeTime.ago(now.addingTimeInterval(-seconds), now: now, calendar: calendar, locale: locale)
        }
        let cases: [(String, String)] = [
            (ago(10), "just now"), (ago(5 * 60), "5m ago"), (ago(3 * 3_600), "3h ago"),
            (ago(26 * 3_600), "yesterday"), (ago(4 * 86_400), "on Friday"), (ago(30 * 86_400), "on 20 Sept"),
        ]
        let wrong = cases.filter { $0.0 != $0.1 && !($0.1 == "on 20 Sept" && $0.0 == "on 20 Sep") }
        return [result("RelativeTime.ago reads inline after a verb", wrong.isEmpty,
                       wrong.map { "\($0.0) ≠ \($0.1)" }.joined(separator: ", "))]
    }

    // MARK: Glyph convention (padlock = vault state only)

    private static func glyphConventionTests() -> [SelfTestResult] {
        // Sensitive clips show their kind's symbol; a padlock there would read as "more locked"
        // next to the Encrypted / Locked status pills.
        let padlocked = SensitiveKind.allCases.filter { $0.systemImage.hasPrefix("lock") }
        return [
            result("Sensitive kinds never use the vault padlock glyph", padlocked.isEmpty,
                   padlocked.map { "\($0.rawValue)=\($0.systemImage)" }.joined(separator: ", ")),
            result("Sensitive kind symbols exist", SensitiveKind.allCases.allSatisfy {
                NSImage(systemSymbolName: $0.systemImage, accessibilityDescription: nil) != nil
            }),
        ]
    }
}
