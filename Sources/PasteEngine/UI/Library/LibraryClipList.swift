import AppKit
import SwiftUI

// MARK: - Clip list

/// Content column for clipboard sections: multi-selectable list of rich clip rows. Rows can be dragged
/// into other apps (never secrets); Space / ⌘Y previews the selected file or image clip.
struct LibraryClipList: View {
    let model: AppModel
    let clips: [ClipItem]
    @Binding var selection: Set<UUID>
    @Binding var scrollTarget: UUID?
    let emptyState: LibraryEmptyContent
    let onDelete: (Set<UUID>) -> Void
    let onRename: (ClipItem) -> Void
    let onSaveAsPrompt: (ClipItem) -> Void
    var onPreview: ((ClipItem) -> Void)?

    var body: some View {
        ScrollViewReader { proxy in
            TimelineView(.periodic(from: .now, by: 60)) { timeline in
                List(selection: $selection) {
                    ForEach(clips) { item in
                        LibraryClipRow(item: item, now: timeline.date)
                            .modifier(LibraryClipDragSource(model: model, item: item))
                            .tag(item.id)
                            .id(item.id)
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: UUID.self) { ids in
                    LibraryClipMenu(model: model, ids: ids, onDelete: onDelete, onRename: onRename,
                                    onSaveAsPrompt: onSaveAsPrompt, onPreview: onPreview)
                } primaryAction: { ids in
                    guard ids.count == 1, let id = ids.first, let item = model.clips.item(id) else { return }
                    Task { await model.copy(item) }
                }
                .onDeleteCommand { onDelete(selection) }
                .onKeyPress(.space) { previewSelection() ? .handled : .ignored }
            }
            .overlay {
                if clips.isEmpty { emptyState.view }
            }
            .onChange(of: scrollTarget) {
                guard let target = scrollTarget, clips.contains(where: { $0.id == target }) else { return }
                proxy.scrollTo(target, anchor: .center)
                scrollTarget = nil
            }
        }
    }

    /// Space: Quick Look / full size of the single selected clip, when it has one.
    private func previewSelection() -> Bool {
        guard let onPreview, selection.count == 1, let id = selection.first, let item = model.clips.item(id),
              LibraryClipActions.preview(for: item) != nil else { return false }
        onPreview(item)
        return true
    }
}

/// Lets a row be dragged into other apps (Mail, Finder, Slack…). Secrets get no drag source at all.
///
/// Uses `itemProvider`, the List-row drag API, not `onDrag`: `onDrag` installs its own gesture on the
/// row, and inside this List it swallowed clicks — after one selection change, clicking another clip
/// no longer selected it (reproduced with `--demo --probe=library-clicks`).
private struct LibraryClipDragSource: ViewModifier {
    let model: AppModel
    let item: ClipItem

    func body(content: Content) -> some View {
        content.itemProvider(item.isSensitive ? nil : {
            LibraryClipActions.dragItemProvider(for: item, model: model)
        })
    }
}

// MARK: - Row

/// Thumbnail · title · "App · 2m · detail" with pin / hidden accessories.
private struct LibraryClipRow: View {
    let item: ClipItem
    let now: Date

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            ClipThumbnail(item: item, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.Typography.rowTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(subtitle)
                    .font(Theme.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            accessories
        }
        .padding(.vertical, 5)
        .padding(.leading, Theme.Spacing.xxs)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(accessibilityText))
    }

    private var title: String { ClipText.title(for: item) }

    private var subtitle: String {
        var parts: [String] = []
        if let app = item.sourceAppName, !app.isEmpty { parts.append(app) }
        parts.append(RelativeTime.short(item.lastUsedAt, now: now))
        if let detail = ClipText.rowDetail(for: item, now: now) { parts.append(detail) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var accessories: some View {
        HStack(spacing: Theme.Spacing.xs) {
            if let kind = item.sensitiveKind {
                InlineBadge(ClipText.hiddenBadge, tint: kind.tint, systemImage: "eye.slash")
            } else if item.promptSuggestion == .suggested {
                Image(systemName: "sparkles")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.promptAccent)
                    .help("Looks like an AI prompt")
            }
            if item.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(35))
                    .help("Pinned")
            }
        }
    }

    private var accessibilityText: String {
        var parts = [title]
        if item.isSensitive { parts.append("hidden") }
        if item.isPinned { parts.append("pinned") }
        parts.append(subtitle)
        return parts.joined(separator: ", ")
    }
}

// MARK: - Context menu

/// Context menu for one or many clips.
struct LibraryClipMenu: View {
    let model: AppModel
    let ids: Set<UUID>
    let onDelete: (Set<UUID>) -> Void
    let onRename: (ClipItem) -> Void
    let onSaveAsPrompt: (ClipItem) -> Void
    var onPreview: ((ClipItem) -> Void)?

    var body: some View {
        let items = model.clips.items(in: ids)  // one pass, not a lookup per selected id
        if items.count == 1, let item = items.first {
            single(item)
        } else if items.count > 1 {
            let anyUnpinned = items.contains { !$0.isPinned }
            Button(anyUnpinned ? "Pin \(items.count) Clips" : "Unpin \(items.count) Clips",
                   systemImage: anyUnpinned ? "pin" : "pin.slash") {
                for item in items where item.isPinned != anyUnpinned { model.togglePin(item) }
            }
            Divider()
            Button("Delete \(items.count) Clips", systemImage: "trash", role: .destructive) {
                onDelete(Set(items.map(\.id)))
            }
        }
    }

    @ViewBuilder
    private func single(_ item: ClipItem) -> some View {
        Button("Copy", systemImage: "doc.on.doc") { Task { await model.copy(item) } }
        if item.hasFormatting || item.contentType == .file {
            Button("Copy as Plain Text", systemImage: "textformat") {
                Task { await model.copy(item, plainText: true) }
            }
        }
        Divider()
        Button(item.isPinned ? "Unpin" : "Pin", systemImage: item.isPinned ? "pin.slash" : "pin") {
            model.togglePin(item)
        }
        Button("Rename…", systemImage: "pencil") { onRename(item) }
        if item.contentType == .text, !item.isSensitive {
            Button("Save as Prompt", systemImage: "sparkles") { onSaveAsPrompt(item) }
        }
        if item.contentType == .image, item.ocrText?.isEmpty == false {
            // Concealed + wiped later when the recognized text holds a secret.
            Button("Copy Text from Image", systemImage: "text.viewfinder") { model.copyRecognizedText(item) }
        }
        if let onPreview, let preview = LibraryClipActions.preview(for: item) {
            switch preview {
            case .files:
                Button("Quick Look", systemImage: "eye") { onPreview(item) }
                    .keyboardShortcut("y", modifiers: .command)
            case .image:
                Button("View Full Size", systemImage: "arrow.up.left.and.arrow.down.right") { onPreview(item) }
                    .keyboardShortcut("y", modifiers: .command)
            }
        }
        if item.contentType == .file, !item.fileURLs.isEmpty {
            Button("Reveal in Finder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting(item.fileURLs)
            }
        }
        if let source = LibraryClipActions.excludableSource(of: item, model: model) {
            Divider()
            Button("Don't Record from \(source.name)", systemImage: "hand.raised") {
                LibraryClipActions.stopRecording(from: source.bundleID, name: source.name, model: model)
            }
        }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { onDelete([item.id]) }
    }
}

// MARK: - Suggestions

/// Inbox of copied texts that look like AI prompts, each with inline Save / Dismiss.
struct LibrarySuggestionList: View {
    let model: AppModel
    let clips: [ClipItem]
    @Binding var selection: Set<UUID>
    let isSearching: Bool
    let onDelete: (Set<UUID>) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            List(selection: $selection) {
                if !clips.isEmpty {
                    Section {
                        ForEach(clips) { item in
                            LibrarySuggestionRow(
                                item: item, now: timeline.date,
                                onSave: { save(item) },
                                onDismiss: { dismiss(item) }
                            )
                            .tag(item.id)
                        }
                    } header: {
                        LibrarySuggestionHeader()
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: UUID.self) { ids in
                let items = model.clips.items(in: ids)
                if !items.isEmpty {
                    Button(items.count == 1 ? "Save as Prompt" : "Save \(items.count) as Prompts", systemImage: "sparkles") {
                        for item in items { save(item) }
                    }
                    Button(items.count == 1 ? "Dismiss" : "Dismiss \(items.count)", systemImage: "xmark") {
                        for item in items { dismiss(item) }
                    }
                    Divider()
                    Button("Copy", systemImage: "doc.on.doc") {
                        if let item = items.first { Task { await model.copy(item) } }
                    }
                    .disabled(items.count != 1)
                    Button(items.count == 1 ? "Delete Clip" : "Delete \(items.count) Clips", systemImage: "trash",
                           role: .destructive) {
                        onDelete(Set(items.map(\.id)))
                    }
                }
            }
            .onDeleteCommand { onDelete(selection) }
        }
        .overlay {
            if clips.isEmpty {
                if isSearching {
                    EmptyStateView(systemImage: "magnifyingglass", title: "No results",
                                   message: "No suggestion matches your search.")
                } else {
                    EmptyStateView(
                        systemImage: "sparkles", title: "No suggestions",
                        message: "When you copy text that looks like an AI prompt, it appears here so you can keep it with one click.",
                        tint: Theme.promptAccent)
                }
            }
        }
    }

    private func save(_ item: ClipItem) {
        withAnimation(Theme.Motion.respecting(reduceMotion: reduceMotion, Theme.Motion.smooth)) {
            _ = model.saveAsPrompt(item)
        }
    }

    private func dismiss(_ item: ClipItem) {
        withAnimation(Theme.Motion.respecting(reduceMotion: reduceMotion, Theme.Motion.smooth)) {
            model.dismissSuggestion(item)
        }
    }
}

private struct LibrarySuggestionHeader: View {
    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.s) {
            Image(systemName: "sparkles")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.promptAccent)
                .padding(.top, 1)
            Text("Copied text that reads like an AI prompt")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .textCase(nil)
        .padding(.vertical, Theme.Spacing.s)
    }
}

private struct LibrarySuggestionRow: View {
    let item: ClipItem
    let now: Date
    let onSave: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.m) {
            IconTile(systemName: "sparkles", tint: Theme.promptAccent, size: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(Theme.Typography.rowTitle.weight(.medium))
                    .lineLimit(1)
                Text(snippet)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Theme.Spacing.xs) {
                    Text(meta)
                        .font(Theme.Typography.rowSubtitle)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(-1)
                    Spacer(minLength: Theme.Spacing.s)
                    Button("Dismiss", action: onDismiss)
                        .buttonStyle(.subtle)
                        .controlSize(.small)
                        .help("Not a prompt — hide this suggestion")
                    Button(action: onSave) {
                        Label("Save", systemImage: "plus")
                    }
                    .buttonStyle(.subtle(tint: Theme.promptAccent))
                    .controlSize(.small)
                    .help("Save to your prompt library")
                }
                .padding(.top, 3)
            }
        }
        .padding(.vertical, Theme.Spacing.s)
        .contentShape(Rectangle())
    }

    /// The title the prompt will get when saved (same wording as the detail's suggestion banner).
    private var title: String { LibraryText.promptTitle(for: item) }

    private var snippet: String {
        let collapsed = (item.text ?? "").split(whereSeparator: \.isNewline).joined(separator: " ")
        return String(collapsed.prefix(240))
    }

    private var meta: String {
        var parts: [String] = []
        if let app = item.sourceAppName, !app.isEmpty { parts.append(app) }
        parts.append(RelativeTime.short(item.lastUsedAt, now: now))
        return parts.joined(separator: " · ")
    }
}
