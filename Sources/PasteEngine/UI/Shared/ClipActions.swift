import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Clip actions offered by both the Quick Panel and the Library (kept here so neither UI folder
/// depends on the other).
@MainActor
enum ClipActions {
    /// Display name of the app a clip was copied from.
    static func sourceAppName(of clip: ClipItem) -> String {
        if let name = clip.sourceAppName, !name.isEmpty { return name }
        return AppIconView.appName(forBundleID: clip.sourceBundleID) ?? clip.sourceBundleID ?? "Unknown app"
    }

    /// The source app of `clip` when recording from it can still be turned off (known, not Paste Engine
    /// itself, not excluded yet).
    static func excludableSource(of clip: ClipItem, model: AppModel) -> (bundleID: String, name: String)? {
        guard let bundleID = clip.sourceBundleID, !bundleID.isEmpty,
              bundleID != Bundle.main.bundleIdentifier,
              !model.preferences.isExcluded(bundleID: bundleID) else { return nil }
        return (bundleID, sourceAppName(of: clip))
    }

    /// Adds the app to Settings › Privacy › Excluded Apps (same rules as the settings list: never our own
    /// bundle, no duplicates). Clips already recorded from it stay in the history.
    static func stopRecording(from bundleID: String, name: String, model: AppModel) {
        guard bundleID != Bundle.main.bundleIdentifier, !model.preferences.isExcluded(bundleID: bundleID) else { return }
        model.preferences.excludedBundleIDs.append(bundleID)
        HUD.show("Won't record from \(name)", systemImage: "hand.raised")
    }

    /// Drag representation of a clip (text with its formatting, the first existing file, or the image,
    /// decrypted only when the drop target asks for it). Nil for secrets and while the vault is locked:
    /// like the clipboard's concealed type, a secret never lands on the drag pasteboard.
    static func dragItemProvider(for clip: ClipItem, model: AppModel) -> NSItemProvider? {
        guard model.isUnlocked, !clip.isSensitive else { return nil }
        switch clip.contentType {
        case .text:
            guard let text = clip.text, !text.isEmpty else { return nil }
            let provider = NSItemProvider(object: text as NSString)
            if clip.category == .link, let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
               let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
                provider.registerObject(url as NSURL, visibility: .all)  // a link drops as a link (webloc, tab…)
            }
            if let rtf = clip.rtfData {
                provider.registerDataRepresentation(forTypeIdentifier: UTType.rtf.identifier, visibility: .all) { completion in
                    completion(rtf, nil)
                    return nil
                }
            }
            if let html = clip.htmlData {
                provider.registerDataRepresentation(forTypeIdentifier: UTType.html.identifier, visibility: .all) { completion in
                    completion(html, nil)
                    return nil
                }
            }
            provider.suggestedName = ClipText.title(for: clip)
            return provider
        case .file:
            guard let url = clip.fileURLs.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
                return nil
            }
            return NSItemProvider(contentsOf: url)
        case .image:
            guard clip.imageBlobID != nil else { return nil }
            let provider = NSItemProvider()
            let type = clip.imageUTType ?? UTType.png.identifier
            provider.registerDataRepresentation(forTypeIdentifier: type, visibility: .all) { completion in
                let progress = Progress(totalUnitCount: 1)
                Task { @MainActor in
                    let data = await model.clips.imageData(for: clip)
                    completion(data, data == nil ? CocoaError(.fileReadUnknown) : nil)
                    progress.completedUnitCount = 1
                }
                return progress
            }
            provider.suggestedName = ClipText.title(for: clip)
            return provider
        }
    }
}
