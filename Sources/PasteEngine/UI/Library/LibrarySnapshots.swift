import AppKit
import SwiftUI

/// Library screens for `--snapshot` (see `SnapshotRunner`).
///
/// `NavigationSplitView` sidebars and toolbar glass don't render in offscreen captures, so the window
/// shots lay the Library's real columns (`LibrarySidebar` | list | detail) side by side in a stand-in
/// window frame; the detail and component shots render the real views on their own.
@MainActor
enum LibrarySnapshots {
    static func shots(_ model: AppModel) -> [SnapshotShot] {
        let clips = model.clips.items
        let image = clips.first { $0.contentType == .image }
        let code = clips.first { $0.category == .code }
        let secret = clips.first { $0.isSensitive }
        let suggestion = model.clips.suggestions.first
        let prompt = model.prompts.prompts.first { PromptTemplate.hasVariables($0.body) && $0.body.contains("|") }
            ?? model.prompts.prompts.first
        let topApp = LibrarySourceApp.top(in: clips, limit: 1, keeping: nil).first
        let appClip = topApp.flatMap { app in clips.first { $0.sourceBundleID == app.bundleID } }

        var shots: [SnapshotShot] = []
        let windows: [(String, LibrarySection, ClipItem?, Prompt?)] = [
            ("library-history", .clips(.all), image, nil),
            ("library-code", .clips(.code), code, nil),
            ("library-hidden", .clips(.sensitive), secret, nil),
            ("library-suggestions", .suggestions, suggestion, nil),
            ("library-app", .sourceApp(topApp?.bundleID ?? ""), appClip, nil),
            ("library-prompts", .prompts(.all), nil, prompt),
            ("library-empty-recent", .prompts(.recent), nil, nil),
        ]
        for (name, section, clip, prompt) in windows {
            shots.append(SnapshotShot(name: name, size: NSSize(width: 1080, height: 700), host: .panel) {
                AnyView(LibrarySnapshotWindow(model: model, section: section,
                                              clipSelection: Set([clip?.id].compactMap { $0 }),
                                              promptSelection: prompt?.id))
            })
        }

        let details: [(String, ClipItem?)] = [
            ("text", clips.first { $0.customTitle != nil && $0.contentType == .text }),
            ("color", clips.first { $0.category == .color }),
            ("files", clips.first { $0.contentType == .file }),
            ("link", clips.first { $0.category == .link }),
        ]
        for case let (name, clip?) in details {
            shots.append(component("library-clip-\(name)", NSSize(width: 600, height: 580)) {
                LibraryClipDetail(model: model, clip: clip, onDelete: {}, onSaveAsPrompt: {}, onPreview: { _ in })
            })
        }
        // The whole sidebar (the window shots cut it off at the window height).
        shots.append(component("library-sidebar", NSSize(width: 240, height: 1180)) {
            LibrarySidebar(model: model, selection: .constant(topApp.map { .sourceApp($0.bundleID) } ?? .clips(.all)))
                .background(Theme.subtleFill)
        })
        if let image {
            shots.append(component("library-image-viewer", NSSize(width: 900, height: 620)) {
                LibraryImageViewer(model: model, clip: image, onClose: {})
            })
        }
        if let prompt {
            shots.append(component("library-editor-narrow", NSSize(width: 380, height: 520)) {
                LibraryPromptEditor(model: model, promptID: prompt.id, focusTitleOnAppear: false,
                                    onDelete: { _ in }, onSelect: { _ in })
            })
        }
        shots.append(component("library-multi-select", NSSize(width: 560, height: 520)) {
            LibraryMultiClipSummary(model: model, clips: Array(clips.prefix(4)), onDelete: {})
        })
        if let collection = model.prompts.collections.first {
            shots.append(component("library-collection-style", NSSize(width: 360, height: 300), cornerRadius: 12) {
                LibraryCollectionStylePopover(collection: collection) { _ in }
            })
        }
        // The demo vault is always open; the lock screen renders its locked variant for `.unlocked` too.
        shots.append(component("library-lock", NSSize(width: 860, height: 600)) {
            LibraryLockView(model: model)
        })
        return shots
    }

    private static func component<V: View>(_ name: String, _ size: NSSize, cornerRadius: CGFloat = 16,
                                           @ViewBuilder _ content: @escaping @MainActor () -> V) -> SnapshotShot {
        SnapshotShot(name: name, size: size, host: .panel, cornerRadius: cornerRadius) {
            AnyView(content().background(Color(nsColor: .windowBackgroundColor)))
        }
    }
}

// MARK: - Stand-in window

/// The three Library columns in a window frame drawn with plain views: floating sidebar with traffic
/// lights, list column with the navigation title, and a toolbar row of controls above the detail.
private struct LibrarySnapshotWindow: View {
    let model: AppModel
    let section: LibrarySection
    @State var clipSelection: Set<UUID>
    @State var promptSelection: UUID?
    @State private var scrollTarget: UUID?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            LibrarySidebar(model: model, selection: .constant(section))
                .padding(.top, 40)
                .frame(width: 228)
                .background(colorScheme == .dark ? Color(white: 0.17) : Color(white: 0.955))
                .overlay(alignment: .topLeading) { trafficLights.padding(.leading, 13).padding(.top, 13) }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: Theme.Size.hairlineWidth))
                .padding(8)
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 15, weight: .bold))
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20)
                .frame(height: 56)
                HairlineDivider()
                list
            }
            .frame(width: 330)
            HairlineDivider(axis: .vertical)
            VStack(spacing: 0) {
                toolbar
                    .frame(height: 56)
                detail
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(Theme.brand)
    }

    // MARK: Columns

    @ViewBuilder private var list: some View {
        switch section {
        case .clips, .sourceApp:
            LibraryClipList(model: model, clips: clips, selection: $clipSelection,
                            scrollTarget: $scrollTarget,
                            emptyState: LibraryEmptyContent(systemImage: "doc.on.clipboard", title: "Nothing here yet",
                                                            message: "Copy something and it appears here."),
                            onDelete: { _ in }, onRename: { _ in }, onSaveAsPrompt: { _ in }, onPreview: { _ in })
        case .suggestions:
            LibrarySuggestionList(model: model, clips: model.clips.suggestions, selection: $clipSelection,
                                  isSearching: false, onDelete: { _ in })
        case let .prompts(filter):
            LibraryPromptList(model: model, prompts: model.prompts.filtered(filter, query: ""),
                              selection: $promptSelection, scrollTarget: $scrollTarget,
                              emptyState: LibraryEmptyContent(systemImage: "clock", title: "Nothing used yet",
                                                              message: "Prompts you use show up here."),
                              onDelete: { _ in }, onSelect: { _ in })
        }
    }

    @ViewBuilder private var detail: some View {
        if section.isPrompts {
            if let id = promptSelection {
                LibraryPromptEditor(model: model, promptID: id, focusTitleOnAppear: false,
                                    onDelete: { _ in }, onSelect: { _ in })
            } else {
                LibraryDetailPlaceholder(systemImage: "text.bubble", title: "No prompt selected",
                                         message: "Pick a prompt to edit it, or press ⌘N to write a new one.",
                                         actionTitle: "New Prompt", action: {})
            }
        } else if let id = clipSelection.first, let clip = model.clips.item(id) {
            LibraryClipDetail(model: model, clip: clip, onDelete: {}, onSaveAsPrompt: {}, onPreview: { _ in })
        } else {
            LibraryDetailPlaceholder(systemImage: "doc.on.clipboard", title: "No clip selected",
                                     message: "Pick a clip to see its full content, details and actions.")
        }
    }

    // MARK: Chrome stand-ins

    private var trafficLights: some View {
        HStack(spacing: 8) {
            ForEach([0xFF5F57, 0xFEBC2E, 0x28C840], id: \.self) { rgb in
                Circle()
                    .fill(Theme.hex(UInt32(rgb)))
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
                    .frame(width: 12, height: 12)
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            toolbarButton(["square.and.pencil"])
            toolbarButton(["arrow.up.arrow.down", "chevron.down"])
            toolbarButton(["gearshape"])
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                Text(searchPrompt).foregroundStyle(.tertiary)
                Spacer(minLength: 0)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 12)
            .frame(width: 220, height: 34)
            .background(Capsule(style: .continuous).fill(Theme.subtleFill))
            .overlay(Capsule(style: .continuous).strokeBorder(Theme.hairline, lineWidth: Theme.Size.hairlineWidth))
        }
        .padding(.horizontal, 14)
    }

    private func toolbarButton(_ symbols: [String]) -> some View {
        HStack(spacing: 4) {
            ForEach(symbols, id: \.self) { symbol in
                Image(systemName: symbol)
                    .font(.system(size: symbol == "chevron.down" ? 9 : 14, weight: symbol == "chevron.down" ? .bold : .regular))
            }
        }
        .foregroundStyle(.secondary)
        .frame(minWidth: 34, minHeight: 34)
        .padding(.horizontal, symbols.count > 1 ? 6 : 0)
        .background(Capsule(style: .continuous).fill(Theme.subtleFill))
        .overlay(Capsule(style: .continuous).strokeBorder(Theme.hairline, lineWidth: Theme.Size.hairlineWidth))
    }

    // MARK: Titles (same wording as LibraryView)

    private var clips: [ClipItem] {
        switch section {
        case let .clips(filter): model.clips.filtered(filter, query: "")
        case let .sourceApp(bundleID): model.clips.items.filter { $0.sourceBundleID == bundleID }
        case .suggestions, .prompts: []
        }
    }

    private var title: String {
        switch section {
        case let .clips(filter): filter == .all ? "History" : filter.title
        case let .sourceApp(bundleID): LibraryText.appName(forBundleID: bundleID, in: model.clips.items)
        case .suggestions: "Suggested"
        case let .prompts(filter):
            switch filter {
            case .all: "All Prompts"
            case .favorites: "Favorites"
            case .recent: "Recent"
            case let .collection(id): model.prompts.collection(id)?.name ?? "Collection"
            case let .tag(tag): "#\(tag)"
            }
        }
    }

    private var subtitle: String {
        switch section {
        case .clips, .sourceApp: Formatters.count(clips.count, unit: "clip")
        case .suggestions: Formatters.count(model.clips.suggestions.count, unit: "suggestion")
        case let .prompts(filter): Formatters.count(model.prompts.filtered(filter, query: "").count, unit: "prompt")
        }
    }

    private var searchPrompt: String {
        switch section {
        case .clips(.all): "Search History"
        case .suggestions: "Search Suggestions"
        case .prompts(.all): "Search Prompts"
        default: "Search \(title)"
        }
    }
}
