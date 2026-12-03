import AppKit
import CoreGraphics
import Foundation

/// Sample content for `--demo` launches (screenshots / QA). Never used for real data:
/// demo mode runs on its own vault folder, Keychain item and defaults suite.
///
/// Every demo launch starts from the same fresh history (relative ages, the demo secret not yet
/// expired): plain `--demo` runs share one demo vault, so the previous run's clips are cleared first
/// instead of piling up (a killed process never runs quit-time cleanup, so it happens at launch).
@MainActor
enum DemoData {
    static func seedIfNeeded(_ model: AppModel) async {
        guard AppEnvironment.isDemo, model.isUnlocked else { return }
        if !model.clips.items.isEmpty { model.clips.clearAll() }
        let now = Date()
        func at(_ minutesAgo: Double) -> Date { now.addingTimeInterval(-minutesAgo * 60) }

        let day: Double = 24 * 60
        // Oldest first: ingesting moves each item to the top, so the list ends up newest first.
        // The first few are from earlier this week (one per app, so they don't change which app is
        // "top" in the Library) — they give the dashboard's 7-day chart a realistic shape.
        let samples: [(CapturedContent.Payload, String, String, Double)] = [
            (.text("Draft: Paste Engine launch post — why your clipboard deserves encryption", rtf: nil),
             "com.apple.TextEdit", "TextEdit", 6 * day + 90),
            (.text("+49 30 1234 5678", rtf: nil), "com.apple.AddressBook", "Contacts", 5 * day + 200),
            (.text("Café Luna, Torstraße 45, 10119 Berlin", rtf: nil), "com.apple.Maps", "Maps", 3 * day + 300),
            (.text("Renew the Apple Developer membership before Nov 30", rtf: nil),
             "com.apple.reminders", "Reminders", 3 * day + 120),
            (.text("Design review — Thursday 10:00–11:00, Room Aurora", rtf: nil), "com.apple.iCal", "Calendar", 2 * day + 60),
            (.text("Can you send me the final pricing deck before Friday?", rtf: nil),
             "com.apple.MobileSMS", "Messages", day + 180),
            (.text("Let's move the launch review to Thursday 14:00 — I'll send the updated deck tonight.", rtf: nil),
             "com.tinyspeck.slackmacgap", "Slack", 600),
            (.text("#7C5CFF", rtf: nil), "com.figma.Desktop", "Figma", 420),
            (.text("""
                func debounce<T>(_ interval: Duration, action: @escaping (T) -> Void) -> (T) -> Void {
                    var task: Task<Void, Never>?
                    return { value in
                        task?.cancel()
                        task = Task { try? await Task.sleep(for: interval); action(value) }
                    }
                }
                """, rtf: nil), "com.apple.dt.Xcode", "Xcode", 300),
            (.files([URL(fileURLWithPath: "/Users/Shared/Q4 Roadmap.pdf"),
                     URL(fileURLWithPath: "/Users/Shared/Brand Assets.zip")]), "com.apple.finder", "Finder", 240),
            (.text("""
                You are a senior product marketer. Write three App Store subtitle options (max 30 characters each) \
                for [APP NAME], a [CATEGORY] app for [TARGET AUDIENCE]. Tone: confident, clear, no buzzwords. \
                Output as a numbered list with the character count after each option.
                """, rtf: nil), "com.apple.Safari", "Safari", 60),
            (.text("https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views", rtf: nil),
             "com.apple.Safari", "Safari", 35),
            (.text("{\n  \"plan\": \"pro\",\n  \"seats\": 12,\n  \"renewal\": \"2026-11-30\"\n}", rtf: nil),
             "com.microsoft.VSCode", "Visual Studio Code", 20),
            (.text("Meeting notes — Q4 planning\n• Ship onboarding v2 by Nov 15 (Tim)\n• Budget review with finance next week\n• Decide on pricing test: €0.99 vs €1.49", rtf: nil),
             "com.apple.Notes", "Notes", 8),
            (.image(demoImage(), uti: "public.png"), "com.apple.Preview", "Preview", 3),
            (.text("sk-ant-api03-Demo7Q2xVb9LmZr4TfW1nKcP8sHjY3uE6aGdR0oIqXwNzBtM-demoKEY0000", rtf: nil),
             "com.apple.Terminal", "Terminal", 2),  // fresh, so the 10-min auto-delete hasn't swept it yet
            (.text("Thanks so much — this looks great. Let's ship it! 🚀", rtf: nil), "com.apple.mail", "Mail", 1),
        ]

        for (payload, bundleID, appName, minutesAgo) in samples {
            let content = CapturedContent(
                payload: payload, sourceBundleID: bundleID, sourceAppName: appName,
                changeCount: 0, capturedAt: at(minutesAgo)
            )
            await model.clips.ingest(content)
        }
        if let pinned = model.clips.items.first(where: { $0.category == .color }) {
            model.clips.togglePin(pinned.id)
        }
        if let meeting = model.clips.items.first(where: { $0.text?.hasPrefix("Meeting notes") == true }) {
            model.clips.rename(meeting.id, to: "Q4 planning notes")
        }
    }

    /// A small gradient "screenshot" with text, so OCR and thumbnails have something to show.
    private static func demoImage() -> Data {
        let width = 1200, height = 750
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return Data() }
        let colors = [CGColor(red: 0.23, green: 0.23, blue: 0.86, alpha: 1),
                      CGColor(red: 0.69, green: 0.29, blue: 0.92, alpha: 1)] as CFArray
        if let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        }
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        let title = NSAttributedString(string: "Launch Checklist", attributes: [
            .font: NSFont.systemFont(ofSize: 84, weight: .bold), .foregroundColor: NSColor.white,
        ])
        title.draw(at: NSPoint(x: 90, y: 470))
        let body = NSAttributedString(string: "Screenshots ready · Pricing approved · Press kit sent", attributes: [
            .font: NSFont.systemFont(ofSize: 40, weight: .medium), .foregroundColor: NSColor.white.withAlphaComponent(0.85),
        ])
        body.draw(at: NSPoint(x: 90, y: 360))
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { return Data() }
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }
}
