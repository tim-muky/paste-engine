import AppKit
import SwiftUI

/// Icon of the app with `bundleID` (looked up via Launch Services, cached). Unknown or nil bundle IDs
/// show a quiet `app.dashed` placeholder.
struct AppIconView: View {
    let bundleID: String?
    let size: CGFloat

    init(bundleID: String?, size: CGFloat = 16) {
        self.bundleID = bundleID
        self.size = max(8, size)
    }

    var body: some View {
        Group {
            if let image = AppIconView.icon(forBundleID: bundleID) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .antialiased(true)
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: size * 0.78, weight: .regular))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    // MARK: Lookup (shared, cached)

    /// Cached app icon for a bundle identifier; nil when no such app is installed.
    @MainActor
    static func icon(forBundleID bundleID: String?) -> NSImage? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        let key = bundleID as NSString
        if let cached = AppIconCacheStore.icons.object(forKey: key) { return cached.image }
        let image = appURL(forBundleID: bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
        AppIconCacheStore.icons.setObject(AppIconCacheStore.Entry(image), forKey: key)
        return image
    }

    /// Localized display name of the app ("Safari"), if installed.
    @MainActor
    static func appName(forBundleID bundleID: String?) -> String? {
        guard let url = appURL(forBundleID: bundleID) else { return nil }
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    @MainActor
    static func appURL(forBundleID bundleID: String?) -> URL? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    /// Drops cached icons (e.g. after apps were installed / removed).
    @MainActor
    static func purgeIconCache() {
        AppIconCacheStore.icons.removeAllObjects()
    }
}

private enum AppIconCacheStore {
    /// Boxes the lookup result so negative lookups ("not installed") are cached too.
    final class Entry {
        let image: NSImage?
        init(_ image: NSImage?) { self.image = image }
    }

    static let icons: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 256
        return cache
    }()
}
