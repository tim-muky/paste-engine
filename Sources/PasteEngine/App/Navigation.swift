import Foundation
import Observation

enum PanelTab: String, CaseIterable, Identifiable, Sendable {
    case clipboard, prompts
    var id: String { rawValue }
    var title: String { self == .clipboard ? "Clipboard" : "Prompts" }
    var systemImage: String { self == .clipboard ? "doc.on.clipboard" : "sparkles" }
}

/// Clipboard list filters (panel chips + library sidebar).
enum ClipFilter: String, CaseIterable, Identifiable, Sendable {
    case all, pinned, text, links, images, files, code, sensitive
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .pinned: "Pinned"
        case .text: "Text"
        case .links: "Links"
        case .images: "Images"
        case .files: "Files"
        case .code: "Code"
        case .sensitive: "Hidden"
        }
    }

    var systemImage: String {
        switch self {
        case .all: "tray.full"
        case .pinned: "pin"
        case .text: "text.alignleft"
        case .links: "link"
        case .images: "photo"
        case .files: "doc"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .sensitive: "eye.slash"
        }
    }

    func matches(_ item: ClipItem) -> Bool {
        switch self {
        case .all: true
        case .pinned: item.isPinned
        case .text: item.contentType == .text && [.plain, .richText, .number, .phone, .email].contains(item.category)
        case .links: item.category == .link || item.category == .email
        case .images: item.contentType == .image
        case .files: item.contentType == .file || item.category == .path
        case .code: item.category == .code || item.category == .json
        case .sensitive: item.isSensitive
        }
    }
}

enum PromptFilter: Hashable, Sendable {
    case all
    case favorites
    case recent
    case collection(UUID)
    case tag(String)
}

/// What to do with a (filled) prompt.
enum PromptAction: Equatable, Sendable {
    case paste
    case copy
    case openInAI(AITarget?)
}

enum LibraryRoute: Hashable, Sendable {
    case clipboard(ClipFilter)
    case clip(UUID)
    case prompts(PromptFilter)
    case prompt(UUID)
    case suggestions
    case newPrompt
}

enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general, shortcuts, clipboard, privacy, prompts, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"
        case .shortcuts: "Shortcuts"
        case .clipboard: "Clipboard"
        case .privacy: "Privacy & Security"
        case .prompts: "Prompts"
        case .about: "About"
        }
    }
    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .shortcuts: "command"
        case .clipboard: "doc.on.clipboard"
        case .privacy: "lock.shield"
        case .prompts: "sparkles"
        case .about: "info.circle"
        }
    }
}

extension Notification.Name {
    /// Asks every open editor (the Library's prompt editor) to save pending edits right now. Posted
    /// before locking the vault, quitting, and closing windows; editors observe it with block observers
    /// (`queue: nil`), so they save synchronously inside `post`.
    static let flushPendingEdits = Notification.Name("app.pasteengine.flushPendingEdits")
}

/// Cross-window navigation requests (set by the coordinator, consumed by views).
@MainActor @Observable
final class NavigationState {
    /// Set to ask the Library window to show something; the Library view clears it after handling.
    var libraryRoute: LibraryRoute?
    var settingsTab: SettingsTab = .general
}

/// State of the floating Quick Panel. Owned by WindowManager, rendered by QuickPanelView.
@MainActor @Observable
final class QuickPanelState {
    var tab: PanelTab = .clipboard
    var query: String = ""
    var clipFilter: ClipFilter = .all
    var promptFilter: PromptFilter = .all
    var selectedClipID: UUID?
    var selectedPromptID: UUID?
    /// Prompt whose variables are being filled in (right pane shows the form).
    var fillingPromptID: UUID?
    /// What the open fill form submits (↩ on the last field, its filled button): the action that
    /// opened it. Lives here so the Library can open the form with Copy / Open in … preset.
    var fillAction: PromptAction = .paste
    /// The panel was opened with a prompt preselected (and maybe its fill form): the panel keeps that
    /// selection instead of jumping to the first row. Cleared by the panel right after opening.
    var pendingPreselect = false
    var isVisible = false
    /// Incremented on every open — views use it to focus the search field and reset scroll/selection.
    var openCount = 0
    /// The app a pick is pasted into: the app that was frontmost when the panel opened, or — when the
    /// panel opened over one of Paste Engine's own windows — the last other app the user was in.
    /// nil when there is no such app; a pick is then only copied ("Copy" instead of "Paste in …").
    var targetAppName: String?
    var targetBundleID: String?
    var targetPID: pid_t?
    /// The panel opened while a Paste Engine window (Library, Settings, Onboarding) was frontmost.
    /// Pasting then hands focus back to the target app first, so ⌘V never lands in our own editors.
    var opensOverOwnWindow = false

    /// Whether picking an item pastes it somewhere (false: it is only copied).
    var hasPasteTarget: Bool { targetPID != nil || !opensOverOwnWindow }

    func reset(to tab: PanelTab) {
        self.tab = tab
        query = ""
        clipFilter = .all
        promptFilter = .all
        selectedClipID = nil
        selectedPromptID = nil
        fillingPromptID = nil
        fillAction = .paste
        pendingPreselect = false
    }
}

/// Coarse vault state for the UI.
enum VaultPhase: Equatable, Sendable {
    case starting
    case locked
    case unlocking
    case unlocked
    case failed(String)
}
