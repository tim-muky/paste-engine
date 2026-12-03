import AppKit
import SwiftUI

/// Quick Panel screens for `--snapshot` (see `SnapshotRunner`): every preview type, prompts, the fill
/// form and search, each in a fresh panel state aimed at Notes.
@MainActor
enum QuickPanelSnapshots {
    static func shots(_ model: AppModel) -> [SnapshotShot] {
        let clips = model.clips.items
        let variablePrompt = model.prompts.prompts.first { PromptTemplate.hasVariables($0.body) && $0.body.contains("|") }
            ?? model.prompts.prompts.first { PromptTemplate.hasVariables($0.body) }

        var shots = [panel("panel-clipboard", model) { $0.tab = .clipboard }]
        let picks: [(String, ClipItem?)] = [
            ("text", clips.first { $0.customTitle != nil && $0.contentType == .text }),
            ("code", clips.first { $0.category == .code }),
            ("image", clips.first { $0.contentType == .image }),
            ("link", clips.first { $0.category == .link }),
            ("files", clips.first { $0.contentType == .file }),
            ("secret", clips.first { $0.isSensitive }),
        ]
        for case let (name, clip?) in picks {
            shots.append(panel("panel-clipboard-\(name)", model) { $0.tab = .clipboard; $0.selectedClipID = clip.id })
        }
        shots.append(panel("panel-prompts", model) { $0.tab = .prompts })
        if let last = model.prompts.collections.last {
            // The last collection is the first to move into the "More" chip when space runs out.
            shots.append(panel("panel-prompts-collection", model) { $0.tab = .prompts; $0.promptFilter = .collection(last.id) })
        }
        if let variablePrompt {
            shots.append(panel("panel-prompt-fill", model) {
                $0.tab = .prompts; $0.selectedPromptID = variablePrompt.id; $0.fillingPromptID = variablePrompt.id
            })
        }
        shots.append(panel("panel-search", model) { $0.tab = .clipboard; $0.query = "launch" })
        shots.append(chipRows(model))
        return shots
    }

    private static func panel(_ name: String, _ model: AppModel,
                              configure: @escaping @MainActor (QuickPanelState) -> Void) -> SnapshotShot {
        SnapshotShot(name: name, size: WindowManager.panelSize, host: .panel, cornerRadius: Theme.Radius.panel) {
            let state = QuickPanelState()
            state.targetAppName = "Notes"
            state.targetBundleID = "com.apple.Notes"
            state.isVisible = true
            state.openCount = 1
            configure(state)
            return AnyView(QuickPanelView(model: model, state: state))
        }
    }

    /// Stress test of the prompt filter row at panel width, without touching the demo vault: the seed
    /// collections, three more, a hidden one selected, and an active #tag. No chip may be cut off.
    private static func chipRows(_ model: AppModel) -> SnapshotShot {
        let seed = model.prompts.collections
        let extra = [
            PromptCollection(name: "Customer Support", systemImage: "bubble.left.and.bubble.right", color: .teal),
            PromptCollection(name: "Research", systemImage: "magnifyingglass", color: .blue),
            PromptCollection(name: "Personal", systemImage: "person", color: .pink),
        ]
        let many = seed + extra
        let rows: [([PromptCollection], PromptFilter)] = [
            (seed, .all),
            (many, .all),
            (many, .collection(extra[2].id)),
            (seed, .tag("email")),
        ]
        let height = CGFloat(rows.count) * (Theme.Size.chipBar + 4) + 16
        return SnapshotShot(name: "panel-chip-rows", size: NSSize(width: WindowManager.panelSize.width, height: height),
                            host: .panel, cornerRadius: Theme.Radius.panel) {
            AnyView(QuickPanelChipRowsPreview(rows: rows))
        }
    }
}

/// Snapshot-only: prompt filter rows laid out exactly like the panel's chip bar (status pill included).
private struct QuickPanelChipRowsPreview: View {
    let rows: [([PromptCollection], PromptFilter)]
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { HairlineDivider() }
                HStack(spacing: Theme.Spacing.s) {
                    QuickPanelPromptFilterRow(collections: row.0, selection: row.1) { _ in }
                    StatusPill(text: "Encrypted", systemImage: "lock.shield.fill", tint: Theme.secure)
                        .padding(.trailing, 14)
                }
                .frame(height: Theme.Size.chipBar)
                .padding(.vertical, 2)
            }
        }
        .padding(.vertical, 8)
        .frame(width: Theme.Size.quickPanel.width)
        .background(colorScheme == .dark ? Color(white: 0.12).opacity(0.80) : Color.white.opacity(0.72))
    }
}
