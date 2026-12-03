import SwiftUI

// MARK: - Locked

/// Vault locked: calm lock illustration, reassurance that capture continues sealed, Touch ID button.
struct QuickPanelLockedView: View {
    let model: AppModel
    let isUnlocking: Bool

    var body: some View {
        VStack(spacing: Theme.Spacing.m) {
            QuickPanelIllustration(systemImage: "lock.fill", tint: Theme.brand, badge: "touchid")
                .padding(.bottom, Theme.Spacing.xs)

            Text("Vault locked")
                .font(Theme.Typography.emptyTitle)
            Text("New copies are still saved — sealed.")
                .font(Theme.Typography.emptyMessage)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            ZStack {
                if isUnlocking {
                    HStack(spacing: Theme.Spacing.s) {
                        ProgressView().controlSize(.small)
                        Text("Waiting for Touch ID…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .transition(.opacity)
                } else {
                    unlockButton
                        .transition(.opacity)
                }
            }
            .frame(height: 40)
            .padding(.top, Theme.Spacing.xs)
            .animation(Theme.Motion.smooth, value: isUnlocking)

            Label(VaultStatus.algorithmDescription, systemImage: "lock.shield")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, Theme.Spacing.s)
        }
        .padding(Theme.Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }

    /// The app-wide hero call to action (same as the Library and menu bar lock screens).
    private var unlockButton: some View {
        Button {
            Task { await model.unlock() }
        } label: {
            Label(model.vaultStatus.requiresUserPresence ? "Unlock with Touch ID" : "Unlock",
                  systemImage: model.vaultStatus.requiresUserPresence ? "touchid" : "lock.open")
        }
        .buttonStyle(.brandFilled)
        .controlSize(.large)
    }
}

// MARK: - Failed

struct QuickPanelFailedView: View {
    let model: AppModel
    let message: String

    var body: some View {
        VStack(spacing: Theme.Spacing.m) {
            QuickPanelIllustration(systemImage: "exclamationmark.lock.fill", tint: .red, badge: nil)
                .padding(.bottom, Theme.Spacing.xs)
            Text("The vault couldn't be opened")
                .font(Theme.Typography.emptyTitle)
            Text(message)
                .font(Theme.Typography.emptyMessage)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .frame(maxWidth: 380)
            if model.vaultStatus.isPrepared {
                Label("New copies are still saved — sealed.", systemImage: "checkmark.shield")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: Theme.Spacing.s) {
                Button {
                    model.windows.showSettings(.privacy)
                } label: {
                    Label("Open Settings", systemImage: "gearshape")
                }
                .buttonStyle(.subtle)
                Button {
                    Task { await model.reopenVault(interactive: true) }
                } label: {
                    Label("Try Again", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.brandFilled)
            }
            .controlSize(.large)
            .padding(.top, Theme.Spacing.xs)
        }
        .padding(Theme.Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Soft tinted disc with a hierarchical symbol (+ optional small badge), matching EmptyStateView.
struct QuickPanelIllustration: View {
    let systemImage: String
    let tint: Color
    let badge: String?

    var body: some View {
        ZStack {
            Circle()
                .fill(LinearGradient(colors: [tint.opacity(0.22), tint.opacity(0.06)], startPoint: .top, endPoint: .bottom))
            Circle()
                .strokeBorder(LinearGradient(colors: [tint.opacity(0.35), tint.opacity(0.05)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
            Image(systemName: systemImage)
                .font(.system(size: 30, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(tint)
        }
        .frame(width: 72, height: 72)
        .overlay(alignment: .bottomTrailing) {
            if let badge {
                Image(systemName: badge)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(.background))
                    .overlay(Circle().strokeBorder(tint.opacity(0.25), lineWidth: 0.75))
                    .offset(x: 4, y: 4)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Empty states

struct QuickPanelClipEmptyState: View {
    let controller: QuickPanelController

    private var state: QuickPanelState { controller.state }

    var body: some View {
        let query = controller.trimmedQuery
        Group {
            if controller.model.clips.items.isEmpty {
                EmptyStateView(systemImage: "doc.on.clipboard", title: "Nothing copied yet",
                               message: "Copy anything — it lands here, encrypted on this Mac.")
            } else if !query.isEmpty {
                EmptyStateView(
                    systemImage: "magnifyingglass",
                    title: "No matches for “\(query)”",
                    message: state.clipFilter == .all
                        ? "Try fewer or different words — text inside images is searched too."
                        : "Nothing in \(state.clipFilter.title) matches. Try All.",
                    tint: .secondary,
                    actionTitle: state.clipFilter == .all ? nil : "Search All",
                    action: state.clipFilter == .all ? nil : {
                        controller.animate(Theme.Motion.snappy) { state.clipFilter = .all }
                    }
                )
            } else {
                EmptyStateView(systemImage: state.clipFilter.systemImage, title: filterTitle, message: filterMessage)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var filterTitle: String {
        switch state.clipFilter {
        case .pinned: "No pinned clips"
        case .text: "No text yet"
        case .links: "No links yet"
        case .images: "No images yet"
        case .files: "No files yet"
        case .code: "No code yet"
        case .sensitive: "No hidden clips"
        case .all: "Nothing copied yet"
        }
    }

    private var filterMessage: String {
        switch state.clipFilter {
        case .pinned: "Pin anything you paste often with ⌘P — pinned items never expire."
        case .images: "Copy a screenshot or an image and it shows up here, text inside included."
        case .files: "Copy files in Finder to keep quick references to them."
        case .sensitive: "Passwords, keys and card numbers you copy are detected and kept hidden."
        default: "Copy anything — it lands here, encrypted on this Mac."
        }
    }
}

struct QuickPanelPromptEmptyState: View {
    let controller: QuickPanelController

    private var state: QuickPanelState { controller.state }

    var body: some View {
        let query = controller.trimmedQuery
        Group {
            if !query.isEmpty {
                EmptyStateView(systemImage: "magnifyingglass", title: "No matches for “\(query)”",
                               message: "Search looks at titles, text, notes and tags.", tint: .secondary,
                               actionTitle: "New Prompt", action: newPrompt)
            } else {
                EmptyStateView(systemImage: symbol, title: title, message: message, tint: Theme.promptAccent,
                               actionTitle: "New Prompt", action: newPrompt)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func newPrompt() { controller.model.windows.showLibrary(.newPrompt) }

    private var symbol: String {
        switch state.promptFilter {
        case .favorites: "star"
        case .recent: "clock"
        case .collection: "folder"
        case .tag: "number"
        case .all: "sparkles"
        }
    }

    private var title: String {
        switch state.promptFilter {
        case .favorites: "No favorites yet"
        case .recent: "Nothing used yet"
        case let .collection(id): "\(controller.model.prompts.collection(id)?.name ?? "This collection") is empty"
        case let .tag(tag): "Nothing tagged #\(tag)"
        case .all: "No prompts yet"
        }
    }

    private var message: String {
        switch state.promptFilter {
        case .favorites: "Press ⌘P on a prompt to keep it at the top."
        case .recent: "Prompts you use show up here."
        default: "Save a prompt once, paste it anywhere with \(controller.model.preferences.promptsHotKey.displayString)."
        }
    }
}
