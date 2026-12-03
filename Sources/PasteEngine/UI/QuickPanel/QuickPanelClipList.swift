import SwiftUI

// MARK: - Clip list

/// Left column of the clipboard tab: sectioned, lazily rendered rows with a gliding selection.
struct QuickPanelClipList: View {
    let controller: QuickPanelController
    let sections: [QuickPanelClipSection]

    @Namespace private var selectionNamespace

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 0).id(QuickPanelScrollAnchor.top)
                    ForEach(sections) { section in
                        QuickPanelSectionHeader(title: section.title, count: section.items.count)
                            .padding(.top, section.startIndex == 0 ? 0 : 6)
                        ForEach(Array(section.items.enumerated()), id: \.element.id) { offset, item in
                            QuickPanelClipRow(
                                controller: controller,
                                item: item,
                                index: section.startIndex + offset,
                                namespace: selectionNamespace
                            )
                            .id(item.id)
                        }
                    }
                }
                .padding(.horizontal, QuickPanelMetrics.containerInset)
                .padding(.top, 2)
                .padding(.bottom, Theme.Spacing.s)
            }
            .scrollIndicators(.automatic)
            .background {
                QuickPanelScrollFollower(proxy: proxy, controller: controller) { $0.state.selectedClipID }
            }
        }
    }
}

enum QuickPanelScrollAnchor {
    static let top = "quickpanel.top"
}

/// Keeps the selected row visible and jumps to the top on reset — isolated so the list itself does
/// not re-render on every selection change.
struct QuickPanelScrollFollower: View {
    let proxy: ScrollViewProxy
    let controller: QuickPanelController
    let selection: (QuickPanelController) -> UUID?

    var body: some View {
        Color.clear
            .onAppear {
                // A preconfigured selection deep in the list (panel kept its state) must be visible.
                guard let id = selection(controller) else { return }
                DispatchQueue.main.async { proxy.scrollTo(id) }
            }
            .onChange(of: selection(controller)) { _, id in
                guard let id else { return }
                proxy.scrollTo(id)
            }
            .onChange(of: controller.scrollToTopToken) { _, _ in
                proxy.scrollTo(QuickPanelScrollAnchor.top, anchor: .top)
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Row

/// 44 pt clip row: thumbnail, title (+ secret label), "App · 2m · detail", pin glyph, ⌘N keycap.
struct QuickPanelClipRow: View {
    let controller: QuickPanelController
    let item: ClipItem
    let index: Int
    let namespace: Namespace.ID

    private var state: QuickPanelState { controller.state }

    var body: some View {
        let isSelected = state.selectedClipID == item.id
        let _ = state.openCount  // refresh relative times whenever the panel is shown
        HStack(spacing: 10) {
            ClipThumbnail(item: item, size: Theme.Size.iconTile)
                .padding(.trailing, 1)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(QuickPanelHighlighter.highlight(QuickPanelClipFormat.title(for: item),
                                                         query: item.isSensitive ? "" : controller.trimmedQuery))
                        .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(QuickPanelClipFormat.titleTruncation(for: item))
                    if let kind = item.sensitiveKind {
                        InlineBadge(ClipText.hiddenBadge, tint: kind.tint, systemImage: "eye.slash")
                    }
                }
                subtitle
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if item.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(30))
                    .accessibilityHidden(true)
            }
            if index < 9 {
                KeyCap("⌘\(index + 1)")
                    .opacity(isSelected ? 1 : 0.6)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, QuickPanelMetrics.contentInset - QuickPanelMetrics.containerInset)
        .frame(height: QuickPanelMetrics.rowHeight)
        .quickPanelRowChrome(isSelected: isSelected, namespace: namespace)
        .quickPanelClickActions(
            select: { controller.select(clip: item.id) },
            doubleAction: { controller.paste(item) }
        )
        .contextMenu { QuickPanelClipMenu(controller: controller, item: item) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(item.isSensitive ? "\(QuickPanelClipFormat.title(for: item)), hidden"
                                                  : QuickPanelClipFormat.title(for: item)))
        .accessibilityValue(Text(subtitleParts.joined(separator: ", ")))
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { controller.select(clip: item.id) }
        .accessibilityAction(named: Text("Paste")) { controller.paste(item) }
        .accessibilityAction(named: Text(item.isPinned ? "Unpin" : "Pin")) { controller.togglePin(item) }
        .accessibilityAction(named: Text("Delete")) { controller.delete(item) }
    }

    @ViewBuilder
    private var subtitle: some View {
        if let expires = item.expiresAt, item.isSensitive {
            HStack(spacing: 4) {
                if let app = QuickPanelClipFormat.appName(for: item) { Text(app); Text("·").foregroundStyle(.tertiary) }
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(QuickPanelClipFormat.expiryText(until: expires, now: context.date))
                        .foregroundStyle(item.sensitiveKind?.tint ?? .orange)
                }
            }
            .font(Theme.Typography.rowSubtitle)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        } else {
            QuickPanelDotLine(parts: subtitleParts)
                .font(Theme.Typography.rowSubtitle.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private var subtitleParts: [String] {
        var parts: [String] = []
        if let app = QuickPanelClipFormat.appName(for: item) { parts.append(app) }
        parts.append(RelativeTime.short(item.lastUsedAt))
        if let detail = QuickPanelClipFormat.detail(for: item) { parts.append(detail) }
        return parts
    }
}

// MARK: - Context menu

struct QuickPanelClipMenu: View {
    let controller: QuickPanelController
    let item: ClipItem

    var body: some View {
        Button { controller.paste(item) } label: { Label("Paste", systemImage: "arrow.turn.down.left") }
        if QuickPanelController.hasAlternatePaste(item) {
            let alternate = controller.alternatePaste(for: item)
            Button { controller.paste(item, alternate: true) } label: {
                Label(alternate.menuTitle, systemImage: alternate.systemImage)
            }
        }
        Button { controller.copy(item) } label: { Label("Copy", systemImage: "doc.on.doc") }
        Divider()
        Button { controller.togglePin(item) } label: {
            Label(item.isPinned ? "Unpin" : "Pin", systemImage: item.isPinned ? "pin.slash" : "pin")
        }
        Button { controller.beginRename(item) } label: { Label("Rename…", systemImage: "pencil") }
        if controller.canSaveAsPrompt(item) {
            Button { controller.saveAsPrompt(item) } label: { Label("Save as Prompt", systemImage: "sparkles") }
        }
        if item.contentType == .image, item.ocrText?.isEmpty == false {
            Button { controller.copyRecognizedText(item) } label: {
                Label("Copy Text from Image", systemImage: "text.viewfinder")
            }
        }
        if let source = ClipActions.excludableSource(of: item, model: controller.model) {
            Button { controller.excludeSourceApp(item) } label: {
                Label("Don't Record from \(source.name)", systemImage: "hand.raised")
            }
        }
        Divider()
        Button(role: .destructive) { controller.delete(item) } label: { Label("Delete", systemImage: "trash") }
    }
}
