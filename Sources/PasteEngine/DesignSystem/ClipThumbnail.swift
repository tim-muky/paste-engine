import AppKit
import SwiftUI

/// Leading visual for a clip row / card:
///   • sensitive → red/amber tile with the `SensitiveKind` symbol (key, card, …; content never previewed).
///     The padlock is reserved for vault state (Locked / Encrypted pills), so it is never used here.
///   • image with thumbnail → rounded aspect-fill thumbnail with hairline border
///   • color → `ColorSwatch`
///   • everything else → category `IconTile`
/// With a known source app, a small app-icon badge (≈ 40 %) sits on the bottom-trailing corner.
struct ClipThumbnail: View {
    let item: ClipItem
    let size: CGFloat
    /// Show the source-app badge (default true). Turn off where the app icon is shown elsewhere.
    var showsAppBadge: Bool = true

    init(item: ClipItem, size: CGFloat = 28) {
        self.item = item
        self.size = max(12, size)
    }

    init(item: ClipItem, size: CGFloat = 28, showsAppBadge: Bool) {
        self.init(item: item, size: size)
        self.showsAppBadge = showsAppBadge
    }

    var body: some View {
        base
            .frame(width: size, height: size)
            .overlay(alignment: .bottomTrailing) {
                // Only badge apps that are actually installed (no dashed placeholder on a tiny badge).
                if showsAppBadge, let bundleID = item.sourceBundleID,
                   AppIconView.icon(forBundleID: bundleID) != nil {
                    ClipThumbnailAppBadge(bundleID: bundleID, size: badgeSize)
                        .offset(x: badgeSize * 0.28, y: badgeSize * 0.28)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(accessibilityText))
    }

    private var badgeSize: CGFloat { max(10, (size * 0.42).rounded()) }

    @ViewBuilder
    private var base: some View {
        if let kind = item.sensitiveKind {
            IconTile(systemName: kind.systemImage, tint: kind.tint, size: size)
        } else if item.contentType == .image, let image = ClipThumbnail.thumbnailImage(for: item) {
            let shape = RoundedRectangle(cornerRadius: min(size * 0.25, 12), style: .continuous)
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(shape)
                .overlay(shape.strokeBorder(Theme.hairlineStrong, lineWidth: 0.5))
        } else if item.category == .color, let color = item.color {
            ColorSwatch(color: color, size: size)
        } else {
            IconTile(systemName: item.category.systemImage, tint: item.category.tint, size: size)
        }
    }

    private var accessibilityText: String {
        if let kind = item.sensitiveKind { return "\(kind.label), hidden" }
        if let app = item.sourceAppName, !app.isEmpty { return "\(item.category.displayName) from \(app)" }
        return item.category.displayName
    }

    // MARK: Thumbnail decoding (cached; decoding PNG data on every render would be wasteful)

    /// Decoded thumbnail for an image clip, served from a process-wide cache.
    /// The cached images are decrypted vault content: `purgeCache()` must run whenever the vault locks
    /// or is erased (AppModel does this together with unloading the stores).
    @MainActor
    static func thumbnailImage(for item: ClipItem) -> NSImage? {
        guard let key = cacheKey(for: item), let data = item.thumbnailPNG else { return nil }
        if let cached = ClipThumbnailCache.images.object(forKey: key) { return cached }
        guard let image = NSImage(data: data), image.isValid else { return nil }
        ClipThumbnailCache.images.setObject(image, forKey: key, cost: data.count)
        return image
    }

    /// Drops every decoded thumbnail. Call on lock and on vault erase so no decrypted image survives
    /// the unlocked session (SECURITY.md: decrypted data only lives in memory while unlocked).
    @MainActor
    static func purgeCache() {
        ClipThumbnailCache.images.removeAllObjects()
    }

    /// Lookup-only probe (never decodes or inserts): whether a decoded thumbnail for `item` is cached.
    /// For self-tests asserting that `purgeCache()` ran.
    @MainActor
    static func hasCachedThumbnail(for item: ClipItem) -> Bool {
        guard let key = cacheKey(for: item) else { return false }
        return ClipThumbnailCache.images.object(forKey: key) != nil
    }

    private static func cacheKey(for item: ClipItem) -> NSString? {
        guard let data = item.thumbnailPNG, !data.isEmpty else { return nil }
        return "\(item.id.uuidString)-\(data.count)" as NSString
    }
}

private enum ClipThumbnailCache {
    static let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 400
        cache.totalCostLimit = 48 * 1_024 * 1_024
        return cache
    }()
}

/// App icon badge with a thin ring that separates it from the thumbnail underneath.
private struct ClipThumbnailAppBadge: View {
    let bundleID: String
    let size: CGFloat

    var body: some View {
        // Modern app icons occupy ~80 % of their canvas (macOS grid); hug that squircle with the ring.
        let ringSide = size * 0.84
        AppIconView(bundleID: bundleID, size: size)
            .background {
                RoundedRectangle(cornerRadius: ringSide * 0.26, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor))
                    .frame(width: ringSide + 2, height: ringSide + 2)
                    .shadow(color: .black.opacity(0.18), radius: 0.8, y: 0.3)
            }
    }
}
