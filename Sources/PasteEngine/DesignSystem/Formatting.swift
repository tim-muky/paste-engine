import Foundation

// MARK: - RelativeTime

/// Compact timestamps for list rows: "now", "2m", "3h", "Yesterday", "Monday", "12 Oct", "12 Oct 2024".
///
/// The app's copy is English, so words are English; day/month ordering follows the user's region
/// (`Formatters.displayLocale`, e.g. en_DE → "12 Oct", en_US → "Oct 12").
enum RelativeTime {
    static func short(_ date: Date, now: Date = .now) -> String {
        short(date, now: now, calendar: .autoupdatingCurrent, locale: Formatters.displayLocale)
    }

    /// Deterministic variant (tests / previews).
    static func short(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let elapsed = now.timeIntervalSince(date)
        // Future dates (clock changes, sync skew) and the first 45 s read as "now".
        if !elapsed.isFinite || elapsed < 45 { return "now" }
        if elapsed < 3_600 {
            return "\(max(1, Int((elapsed / 60).rounded())))m"
        }

        let startOfToday = calendar.startOfDay(for: now)
        let hours = Int(elapsed / 3_600)
        // Same calendar day, or a few hours ago across midnight → hours are most useful.
        if date >= startOfToday || hours < 6 {
            return "\(max(1, hours))h"
        }

        guard let startOfYesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday) else {
            return dayMonth(date, now: now, calendar: calendar, locale: locale)
        }
        if date >= startOfYesterday { return "Yesterday" }

        if let weekAgo = calendar.date(byAdding: .day, value: -6, to: startOfToday), date >= weekAgo {
            return formatted(date, template: "EEEE", calendar: calendar, locale: locale)
        }
        return dayMonth(date, now: now, calendar: calendar, locale: locale)
    }

    /// For use inline after a verb ("Copied …", "Last used …", "Edited …"): "just now", "5m ago",
    /// "3h ago", "yesterday", "on Monday", "on 12 Oct", "on 12 Oct 2024". Row timestamps keep `short`.
    static func ago(_ date: Date, now: Date = .now) -> String {
        ago(date, now: now, calendar: .autoupdatingCurrent, locale: Formatters.displayLocale)
    }

    /// Deterministic variant (tests / previews).
    static func ago(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let compact = short(date, now: now, calendar: calendar, locale: locale)
        let elapsed = now.timeIntervalSince(date)
        if compact == "now" { return "just now" }
        if compact == "Yesterday" { return "yesterday" }
        // "5m" / "3h" (the only forms that end in a unit letter right after a digit).
        if elapsed.isFinite, compact.range(of: #"^\d+[mh]$"#, options: .regularExpression) != nil {
            return "\(compact) ago"
        }
        return "on \(compact)"
    }

    /// Full, unambiguous timestamp for tooltips / metadata ("12 Oct 2026 at 14:05").
    static func full(_ date: Date) -> String {
        // Some regions add an ordinal dot ("20. Oct 2026"); match the compact form used by `short`.
        date.formatted(.dateTime.day().month(.abbreviated).year().hour().minute()
            .locale(Formatters.displayLocale))
            .replacingOccurrences(of: #"(\d)\. "#, with: "$1 ", options: .regularExpression)
    }

    private static func dayMonth(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return formatted(date, template: sameYear ? "dMMM" : "dMMMyyyy", calendar: calendar, locale: locale)
    }

    private static func formatted(_ date: Date, template: String, calendar: Calendar, locale: Locale) -> String {
        let key = "\(template)|\(locale.identifier)|\(calendar.identifier)|\(calendar.timeZone.identifier)" as NSString
        let formatter: DateFormatter
        if let cached = formatterCache.object(forKey: key) {
            formatter = cached
        } else {
            formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.locale = locale
            formatter.setLocalizedDateFormatFromTemplate(template)
            formatterCache.setObject(formatter, forKey: key)
        }
        // Some regions add punctuation ("12. Oct"); keep the compact form tidy.
        return formatter.string(from: date).replacingOccurrences(of: ".", with: "")
    }

    /// DateFormatter is thread-safe for formatting once configured; NSCache is thread-safe.
    private static let formatterCache: NSCache<NSString, DateFormatter> = {
        let cache = NSCache<NSString, DateFormatter>()
        cache.countLimit = 16
        return cache
    }()
}

// MARK: - Formatters

enum Formatters {
    /// English (the app's language) with the user's region for ordering and number symbols.
    static var displayLocale: Locale {
        let region = Locale.autoupdatingCurrent.region?.identifier ?? "US"
        return Locale(identifier: "en_\(region)")
    }

    /// "12 KB", "1.4 MB" (file-style byte counts).
    static func bytes(_ n: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useBytes, .useKB, .useMB, .useGB, .useTB]
        formatter.isAdaptive = true
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: max(0, n))
    }

    /// "1,204" (grouped, region-aware).
    static func count(_ n: Int) -> String {
        n.formatted(.number.grouping(.automatic).locale(displayLocale))
    }

    /// "1,204 characters" / "1 character".
    static func count(_ n: Int, unit singular: String, plural: String? = nil) -> String {
        "\(count(n)) \(n == 1 ? singular : (plural ?? singular + "s"))"
    }
}
