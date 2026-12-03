import AppKit
import SwiftUI

/// Owns every window: the floating Quick Panel and the Library / Settings / Onboarding windows.
/// The app is a menu-bar (accessory) app; while a regular window is open it temporarily becomes a
/// regular app so it shows in the Dock and ⌘-Tab, then returns to accessory when they close.
@MainActor
final class WindowManager: NSObject, NSWindowDelegate {
    unowned let model: AppModel
    let panelState = QuickPanelState()

    static let panelSize = NSSize(width: 780, height: 500)

    private var panel: FloatingPanel?
    private var library: NSWindow?
    private var settings: NSWindow?
    private var onboarding: NSWindow?
    /// The last app other than Paste Engine that was frontmost: where a pick goes when the panel is
    /// opened over one of our own windows (Library "Use", ⇧⌘V while Settings is in front).
    private var lastExternalApp: NSRunningApplication?
    private var activationObserver: NSObjectProtocol?

    init(model: AppModel) {
        self.model = model
        super.init()
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPID {
            lastExternalApp = front
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                guard let app, app.processIdentifier != ownPID else { return }
                self?.lastExternalApp = app
            }
        }
    }

    // MARK: Quick Panel

    var isPanelVisible: Bool { panel?.isVisible ?? false }

    func togglePanel(_ tab: PanelTab) {
        if isPanelVisible {
            if panelState.tab == tab { hidePanel() } else { panelState.tab = tab }
        } else {
            showPanel(tab)
        }
    }

    /// - Parameters:
    ///   - preselectPrompt: open on this prompt (Library › Use in Panel) instead of the first row.
    ///   - fill: also open its fill form, with `fillAction` as what ↩ submits.
    /// Set here, before `openCount` changes: the panel reacts to the open while it is laid out, so
    /// state written after `present` would be too late.
    func showPanel(_ tab: PanelTab, preselectPrompt: UUID? = nil, fill: Bool = false, fillAction: PromptAction = .paste) {
        model.statusBar?.closeDashboard(animated: false)  // one floating surface at a time
        model.monitor.checkForChanges()  // pick up a copy made a split second ago
        updatePasteTarget()
        if model.preferences.panelResetsOnOpen || preselectPrompt != nil {
            panelState.reset(to: tab)  // a preselected prompt must be in the (unfiltered) list
        } else {
            panelState.tab = tab
        }
        if let id = preselectPrompt {
            panelState.selectedPromptID = id
            panelState.fillAction = fill ? fillAction : .paste
            panelState.fillingPromptID = fill ? id : nil
            panelState.pendingPreselect = true
        }
        panelState.openCount += 1
        panelState.isVisible = true
        model.refreshAccessibility()

        let panel = panel ?? makePanel()
        panel.present(on: ScreenLocator.screenWithMouse())

        switch model.phase {
        case .locked:
            Task {
                await model.unlock()
                // The Touch ID sheet takes key status; give it back so typing works immediately.
                if panelState.isVisible { panel.makeKeyAndOrderFront(nil) }
            }
        case .failed:
            // Opening the panel is a good moment to try again (silently: no Keychain prompt).
            Task {
                await model.reopenVault(interactive: false)
                if panelState.isVisible { panel.makeKeyAndOrderFront(nil) }
            }
        default:
            break
        }
    }

    /// Picks where a pick will be pasted: the frontmost app, or — when that is Paste Engine itself
    /// (the panel opened over the Library or Settings) — the last other app the user was in. With no
    /// such app the target is cleared, so the footer says "Copy" and nothing is pasted into our own
    /// editors.
    private func updatePasteTarget() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication
        let frontIsSelf = front == nil || front?.processIdentifier == ownPID
        let target: NSRunningApplication? = frontIsSelf
            ? lastExternalApp.flatMap { $0.isTerminated ? nil : $0 }
            : front
        panelState.opensOverOwnWindow = frontIsSelf
        panelState.targetAppName = target?.localizedName
        panelState.targetBundleID = target?.bundleIdentifier
        panelState.targetPID = target?.processIdentifier
    }

    func hidePanel() {
        hidePanel(animated: true)
    }

    /// - Parameter animated: false orders the panel out right away (used before pasting).
    func hidePanel(animated: Bool) {
        panelState.isVisible = false
        if let panel, panel.isVisible { panel.dismiss(animated: animated) }
        scheduleHiddenCleanup()
    }

    /// Hides the Quick Panel immediately — no fade — before a paste. The non-activating panel holds
    /// keyboard focus while it is on screen, so a ⌘V posted during the 0.1 s fade-out would land in
    /// its own search field instead of the target app. Returns after giving the window server a
    /// moment to hand focus back. Esc / ⌘W / click-outside keep the fade.
    func hidePanelForPaste() async {
        let wasShowing = panel?.isVisible ?? false
        hidePanel(animated: false)
        if wasShowing { try? await Task.sleep(for: .milliseconds(30)) }
    }

    /// Once the panel is gone (after its fade), drop what only mattered while it was open: a search
    /// left in the hidden panel keeps re-filtering the history on every copy (its SwiftUI tree still
    /// renders), and decoded image previews hold memory.
    private func scheduleHiddenCleanup() {
        let openCount = panelState.openCount
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !self.panelState.isVisible, self.panelState.openCount == openCount else { return }
            if self.model.preferences.panelResetsOnOpen {  // otherwise the user wants the search kept
                if !self.panelState.query.isEmpty { self.panelState.query = "" }
                if self.panelState.clipFilter != .all { self.panelState.clipFilter = .all }
                if self.panelState.promptFilter != .all { self.panelState.promptFilter = .all }
            }
            if !(self.library?.isVisible ?? false) { self.model.clips.purgeImageCache() }
        }
    }

    private func makePanel() -> FloatingPanel {
        let panel = FloatingPanel(contentRect: NSRect(origin: .zero, size: Self.panelSize))
        panel.setContent(QuickPanelView(model: model, state: panelState))
        panel.onResignKey = { [weak self] in
            guard let self else { return }
            // Ignore focus loss caused by the Touch ID sheet while unlocking.
            guard self.model.phase != .unlocking else { return }
            self.hidePanel()
        }
        self.panel = panel
        return panel
    }

    // MARK: Windows

    func showLibrary(_ route: LibraryRoute? = nil) {
        if let route { model.navigation.libraryRoute = route }
        hidePanel()
        model.statusBar?.closeDashboard(animated: false)
        // Like the panel: opening the Library asks for Touch ID right away instead of showing a lock screen first.
        switch model.phase {
        case .locked: Task { await model.unlock() }
        case .failed: Task { await model.reopenVault(interactive: false) }
        default: break
        }
        let window = library ?? makeWindow(
            title: AppEnvironment.appName,
            size: NSSize(width: 1080, height: 700),
            minSize: NSSize(width: 820, height: 520),
            autosaveName: "PasteEngine.Library",
            toolbarStyle: .unified,
            content: LibraryView(model: model)
        )
        library = window
        present(window)
    }

    func showSettings(_ tab: SettingsTab? = nil) {
        if let tab { model.navigation.settingsTab = tab }
        hidePanel()
        model.statusBar?.closeDashboard(animated: false)
        let window = settings ?? makeWindow(
            title: "Settings",
            size: NSSize(width: 760, height: 560),
            minSize: NSSize(width: 680, height: 480),
            autosaveName: "PasteEngine.Settings",
            toolbarStyle: .unified,
            content: SettingsView(model: model)
        )
        settings = window
        model.refreshStorage()
        model.refreshVaultStatus()
        model.refreshLaunchAtLogin()
        present(window)
    }

    func showOnboarding() {
        let window = onboarding ?? makeWindow(
            title: "Welcome to \(AppEnvironment.appName)",
            size: NSSize(width: 560, height: 620),
            minSize: NSSize(width: 560, height: 620),
            autosaveName: nil,
            toolbarStyle: .unified,
            resizable: false,
            content: OnboardingView(model: model)
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        onboarding = window
        window.center()
        present(window)
    }

    func closeOnboarding() {
        onboarding?.close()
    }

    private func makeWindow<Content: View>(
        title: String,
        size: NSSize,
        minSize: NSSize,
        autosaveName: String?,
        toolbarStyle: NSWindow.ToolbarStyle,
        resizable: Bool = true,
        content: Content
    ) -> NSWindow {
        let controller = NSHostingController(rootView: content)
        controller.sceneBridgingOptions = [.all]
        let window = NSWindow(contentViewController: controller)
        window.title = title
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        if resizable { style.insert(.resizable) }
        window.styleMask = style
        window.toolbarStyle = toolbarStyle
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(size)
        window.minSize = minSize
        if let autosaveName {
            window.setFrameAutosaveName(autosaveName)
            if !window.setFrameUsingName(autosaveName) { window.center() }
        } else {
            window.center()
        }
        return window
    }

    private func present(_ window: NSWindow) {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        if closing === onboarding {
            if !model.preferences.hasCompletedOnboarding { model.preferences.hasCompletedOnboarding = true }
            // Drop the window so "Show Tour" starts on the welcome page again.
            onboarding = nil
        }
        // Async: the Library's own will-close handling (flushing a pending edit) runs first.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // Closed windows are released, not kept hidden: a retained SwiftUI tree keeps re-rendering
            // (and re-filtering the history) on every model change. Frames persist via autosave names,
            // and reopening by route still works (`showLibrary` sets the route before rebuilding).
            if closing === self.library, !closing.isVisible {  // not reopened meanwhile
                self.library = nil
                if !self.isPanelVisible { self.model.clips.purgeImageCache() }
            }
            if closing === self.settings, !closing.isVisible { self.settings = nil }
            let others = [self.library, self.settings, self.onboarding]
                .compactMap { $0 }
                .filter { $0 !== closing && $0.isVisible }
            if others.isEmpty { NSApp.setActivationPolicy(.accessory) }
        }
    }
}
