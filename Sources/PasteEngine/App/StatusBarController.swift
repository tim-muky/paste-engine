import AppKit
import Observation
import SwiftUI

/// The menu bar icon and the dashboard that drops down from it.
///
/// - A press on the icon toggles the dashboard (`DashboardView` in a `DashboardPanel`) on mouse-*down*,
///   like the system's own menu bar items; right-press or ⌃-press shows a compact menu. ⌘-drag is left
///   to macOS (rearranging / removing the icon).
/// - The icon is a template image drawn in code (`StatusItemIcon`): normal / paused / locked / failed,
///   plus a short sparkle pulse whenever a copy is recorded (never anything about its content).
/// - `preferences.showMenuBarIcon` shows / hides the item live; ⌘-dragging it out of the menu bar
///   turns the preference off (Settings › General brings it back; reopening the app opens the Library).
/// - It checks whether macOS really shows the item — a full menu bar on a notched MacBook hides items
///   without telling anyone — and reports it as `AppModel.isMenuBarIconObscured` (once as a HUD hint).
@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    unowned let model: AppModel
    let dashboard = DashboardState()

    private(set) var statusItem: NSStatusItem?
    private var panel: DashboardPanel?
    private var variant: StatusItemIcon.Variant = .normal
    private var pulseAmount: CGFloat = 0
    private var pulseTimer: Timer?
    private var visibilityTimer: Timer?
    private var recheckTask: Task<Void, Never>?
    private var obscuredStreak = 0
    /// The screen is locked / the session is inactive (set and cleared only by lock and session
    /// notifications — waking the display does *not* unlock it).
    private var isScreenLocked = false
    /// The displays are asleep (set and cleared by the screen sleep / wake notifications).
    private var isDisplayAsleep = false
    private var hintShownThisLaunch = false
    private var observers: [NSObjectProtocol] = []
    private var visibleObservation: NSKeyValueObservation?
    private var clickMonitor: Any?
    private var eventMonitors: [Any] = []
    private var keyMonitor: Any?
    private var lastDismissal = Date.distantPast
    private var menuIsOpen = false
    private var isInstalled = false
    private var lastPhase: VaultPhase?
    /// The app that was in front when the dashboard opened (a later switch to another app closes it).
    private var openedOverPID: pid_t?
    /// While Touch ID was up, the user clicked into another app or switched apps / Spaces: once the
    /// prompt is gone the dashboard closes instead of taking keyboard focus back.
    private var leftDuringUnlock = false
    private var demoSignalSources: [DispatchSourceSignal] = []
    private var heightUpdateScheduled = false

    private static let autosaveName = AppEnvironment.isDemo ? "PasteEngineStatusItemDemo" : "PasteEngineStatusItem"
    /// Set while the "menu bar is full" hint was shown for the current hidden episode (reset once the
    /// icon is visible again, so a later episode is reported again — at most once per launch).
    private static let hintShownKey = "pe.menuBarHiddenHintShown"
    static let pulseDuration: TimeInterval = 0.6

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    // MARK: Install

    func install() {
        guard !isInstalled else { return }
        isInstalled = true
        if AppEnvironment.isDemo { prepareDemoDefaults() }
        lastPhase = model.phase
        // Switched off: no item at all until it is switched on (creating it hidden would make AppKit
        // forget the seeded position — the icon would then come back behind the notch).
        if model.preferences.showMenuBarIcon { showItem() }
        installClickMonitor()
        observeModel()
        observeSystem()
        startVisibilityChecks()
    }

    private func createStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = Self.autosaveName
        item.behavior = [.removalAllowed]
        if let button = item.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            // Fallback (and VoiceOver / keyboard press): presses are normally handled on mouse-down by
            // `clickMonitor`, which keeps the button from tracking at all — so this only fires when
            // that monitor didn't see the press.
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel(AppEnvironment.appName)
            button.setAccessibilityHelp("Shows the \(AppEnvironment.appName) dashboard. Right-click for more.")
            button.setAccessibilityCustomActions([
                NSAccessibilityCustomAction(name: "Show Menu") { [weak self] in
                    MainActor.assumeIsolated {
                        self?.closeDashboard(animated: false)
                        self?.showMenuSoon()
                    }
                    return true
                },
            ])
            button.toolTip = AppEnvironment.appName
        }
        statusItem = item
        updateIcon()
        // ⌘-dragged out of the menu bar, or switched off / on in System Settings › Menu Bar: the
        // preference follows (Settings › General shows the same switch).
        visibleObservation = item.observe(\.isVisible, options: [.new]) { [weak self] item, _ in
            let visible = item.isVisible
            Task { @MainActor [weak self] in
                guard let self, self.statusItem === item else { return }
                if self.model.preferences.showMenuBarIcon != visible { self.model.preferences.showMenuBarIcon = visible }
                if !visible { self.closeDashboard(animated: false) }
                self.checkVisibility()
            }
        }
    }

    // MARK: Placement
    //
    // macOS places a new status item at the far left of the status area — on a MacBook with a full
    // menu bar that is behind the camera notch, where nobody ever sees it. AppKit reads an item's
    // position from the app's defaults ("NSStatusItem Preferred Position <autosave name>": distance
    // from the screen's right edge), so it is seeded just left of the system items (Control Center,
    // Wi-Fi, battery): the last spot a crowded menu bar gives up.
    //
    // AppKit *deletes* that default whenever the item is hidden (isVisible = false, ⌘-drag out) or
    // removed, and a hidden item that is shown again then lands at the far left. So every show writes
    // a position first: the one AppKit still has, else the last spot where the icon was seen visible
    // (a ⌘-dragged position survives being switched off and on), else the default spot.

    /// Just left of the system items (Control Center ≈ 144, Wi-Fi ≈ 178, Battery ≈ 216).
    static let preferredPosition: Double = 230
    private static var positionKey: String { "NSStatusItem Preferred Position \(autosaveName)" }
    /// The last position at which the icon was seen visible (Paste Engine's own defaults).
    private static let lastVisiblePositionKey = "pe.statusItemLastVisiblePosition"
    /// The one automatic move was made (persisted, per vault/demo defaults).
    private static let autoPlacedKey = "pe.statusItemAutoPlaced"

    /// The position to write before showing the item: nil keeps the one AppKit has. Pure.
    static func positionToSeed(existing: Double?, lastVisible: Double?) -> Double? {
        if let existing, existing > 0 { return nil }
        if let lastVisible, lastVisible > 0 { return lastVisible }
        return preferredPosition
    }

    /// AppKit reads the position from the app's standard defaults, so that is where it is written.
    private func seedPosition() {
        let defaults = UserDefaults.standard
        let existing = defaults.object(forKey: Self.positionKey) as? Double
        let lastVisible = AppEnvironment.defaults.object(forKey: Self.lastVisiblePositionKey) as? Double
        if let position = Self.positionToSeed(existing: existing, lastVisible: lastVisible) {
            defaults.set(position, forKey: Self.positionKey)
        }
    }

    /// Shows the icon: creates it, or makes the hidden one visible again — always after seeding a position.
    private func showItem() {
        seedPosition()
        if let item = statusItem {
            if !item.isVisible { item.isVisible = true }
        } else {
            createStatusItem()
        }
        obscuredStreak = 0
        scheduleRecheck(after: 1.5)
    }

    private func hideItem() {
        closeDashboard(animated: false)
        statusItem?.isVisible = false
    }

    /// Moves the icon next to the system items (recreates it there) and checks again.
    func moveNextToSystemItems() {
        closeDashboard(animated: false)
        visibleObservation?.invalidate()  // removal flips isVisible — that is not the user hiding it
        visibleObservation = nil
        if let old = statusItem { NSStatusBar.system.removeStatusItem(old) }
        statusItem = nil
        // The remembered spot is the one that turned out hidden; after the removal (which deletes the
        // saved position) the default spot is written.
        AppEnvironment.defaults.removeObject(forKey: Self.lastVisiblePositionKey)
        UserDefaults.standard.set(Self.preferredPosition, forKey: Self.positionKey)
        if model.preferences.showMenuBarIcon {
            createStatusItem()
        }
        obscuredStreak = 0
        scheduleRecheck(after: 1.5)
    }

    // MARK: Demo isolation
    //
    // AppKit autosaves status items into the *standard* defaults, which a `--demo` run shares with the
    // installed app (same bundle ID). The demo item has its own autosave name, so the real app never
    // reads these keys — but they must not pile up there: they are removed when a demo run starts
    // (left-overs of a killed run), when it quits, and on SIGTERM / SIGINT.

    private func prepareDemoDefaults() {
        Self.removeDemoStatusItemDefaults()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cleanUpDemoDefaults() }
        }
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.cleanUpDemoDefaults() }
                exit(0)
            }
            source.resume()
            demoSignalSources.append(source)
        }
    }

    private func cleanUpDemoDefaults() {
        guard AppEnvironment.isDemo else { return }
        visibleObservation?.invalidate()
        if let item = statusItem { NSStatusBar.system.removeStatusItem(item) }
        statusItem = nil
        Self.removeDemoStatusItemDefaults()
    }

    private static func removeDemoStatusItemDefaults() {
        guard AppEnvironment.isDemo else { return }
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("NSStatusItem ") && key.hasSuffix(" \(autosaveName)") {
            defaults.removeObject(forKey: key)
        }
        defaults.synchronize()
    }

    // MARK: Icon

    private func currentVariant() -> StatusItemIcon.Variant {
        if case .failed = model.phase { return .failed }
        if model.isCapturePaused { return .paused }
        switch model.phase {
        case .locked, .unlocking: return .locked
        default: return .normal
        }
    }

    private func updateIcon() {
        variant = currentVariant()
        guard let button = statusItem?.button else { return }
        button.image = StatusItemIcon.image(variant, pulse: pulseAmount)
        button.setAccessibilityValue(variant.accessibilityState)
    }

    /// A copy was recorded: the sparkle twinkles for ~0.6 s (a held highlight under Reduce Motion).
    func noteCapture() {
        guard let item = statusItem, item.isVisible else { return }
        pulseTimer?.invalidate()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            pulseAmount = 1
            updateIcon()
            pulseTimer = Timer.scheduledTimer(withTimeInterval: Self.pulseDuration, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.pulseAmount = 0
                    self?.updateIcon()
                }
            }
            return
        }
        let start = Date()
        pulseTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let t = Date().timeIntervalSince(start) / Self.pulseDuration
                if t >= 1 {
                    timer.invalidate()
                    self.pulseAmount = 0
                } else {
                    self.pulseAmount = CGFloat(sin(.pi * t))  // 0 → 1 → 0
                }
                self.updateIcon()
            }
        }
        pulseTimer?.tolerance = 0.005
    }

    /// Re-renders the icon / visibility when the vault phase, pause or the preference change.
    private func observeModel() {
        withObservationTracking {
            _ = model.phase
            _ = model.isCapturePaused
            _ = model.preferences.showMenuBarIcon
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateIcon()
                let show = self.model.preferences.showMenuBarIcon
                if show, self.statusItem?.isVisible != true {
                    self.showItem()
                } else if !show, self.statusItem?.isVisible == true {
                    self.hideItem()
                }
                let phase = self.model.phase
                if self.lastPhase == .unlocking, phase != .unlocking { self.unlockDidFinish() }
                self.lastPhase = phase
                self.dashboard.dropDerivedDataIfLocked(self.model)  // locked / failed: nothing decrypted stays
                self.observeModel()
            }
        }
    }

    // MARK: Clicks

    /// Presses on the icon, on mouse-down: the dashboard (or the menu) opens the moment the button goes
    /// down, like Wi-Fi or Control Center. The event is swallowed, so the button never runs its own
    /// tracking loop — which would clear the "open" highlight on mouse-up. ⌘-presses go through to
    /// macOS (rearranging, dragging out).
    private func installClickMonitor() {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            let window = event.window
            let isPress = !event.modifierFlags.contains(.command)
            let secondary = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, isPress, let itemWindow = self.statusItem?.button?.window, window === itemWindow else { return false }
                self.handleIconPress(secondary: secondary)
                return true
            }
            return handled ? nil : event
        }
    }

    private func handleIconPress(secondary: Bool) {
        if secondary {
            closeDashboard(animated: false)
            showMenuSoon()
        } else {
            toggleDashboard()
        }
    }

    /// Button action: only reached when the click monitor didn't handle the press (and for VoiceOver's
    /// press). Only a real right / ⌃-click opens the menu — VoiceOver's ⌃⌥ keys must not.
    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isMouse = event?.type == .leftMouseUp || event?.type == .rightMouseUp
        let secondary = event?.type == .rightMouseUp || (isMouse && event?.modifierFlags.contains(.control) == true)
        handleIconPress(secondary: secondary)
    }

    // MARK: Dashboard

    var isDashboardVisible: Bool { dashboard.isVisible }

    func toggleDashboard() {
        if dashboard.isVisible {
            closeDashboard()
        } else if Date().timeIntervalSince(lastDismissal) > 0.3 {
            // (A press on the icon that just closed the dashboard by taking focus must not reopen it.)
            showDashboard()
        }
    }

    func showDashboard() {
        guard !dashboard.isVisible else {
            panel?.makeKeyAndOrderFront(nil)
            return
        }
        if model.windows.isPanelVisible { model.windows.hidePanel() }
        if !AppEnvironment.isDemo { model.monitor.checkForChanges() }  // a copy made a split second ago
        model.refreshAccessibility()
        model.refreshVaultStatus()
        model.refreshStorage()
        if case .failed = model.phase { Task { await model.reopenVault(interactive: false) } }

        leftDuringUnlock = false
        openedOverPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let panel = panel ?? makePanel()
        dashboard.prepareForOpen(model)
        let anchor = anchorFrame()
        let screen = anchor.flatMap { a in NSScreen.screens.first { $0.frame.intersects(a) } } ?? ScreenLocator.screenWithMouse()
        // Lay the content out once at the most the screen allows, so its measured height is known
        // before it shows; the scroll area is sized to what fits below the menu bar on this screen.
        dashboard.availableHeight = panel.place(anchor: anchor, on: screen, height: DashboardState.maxHeight)
        panel.contentView?.layoutSubtreeIfNeeded()
        let height = dashboard.totalHeight > 1 ? dashboard.totalHeight : min(520, dashboard.heightLimit)
        panel.place(anchor: anchor, on: screen, height: height)
        panel.present(on: screen)
        statusItem?.button?.highlight(true)
        installEventMonitors()
    }

    /// - Parameter animated: false hides it at once (before handing focus to another window or pasting).
    func closeDashboard(animated: Bool = true) {
        guard dashboard.isVisible || panel?.isVisible == true else { return }
        dashboard.isVisible = false
        leftDuringUnlock = false
        lastDismissal = Date()
        removeEventMonitors()
        statusItem?.button?.highlight(false)
        panel?.dismiss(animated: animated)
        let openCount = dashboard.openCount
        Task { @MainActor [weak self] in
            // After the fade: forget everything derived from the vault (unless it reopened meanwhile).
            try? await Task.sleep(for: .milliseconds(animated ? 250 : 0))
            guard let self, !self.dashboard.isVisible, self.dashboard.openCount == openCount else { return }
            self.dashboard.didClose()
        }
    }

    /// Closes the dashboard right away (no fade, so focus goes back cleanly), then runs `action`.
    func perform(_ action: @escaping @MainActor () -> Void) {
        closeDashboard(animated: false)
        action()
    }

    /// Unlock button / ↩ on the locked dashboard: Touch ID, then back to the dashboard — unless the
    /// user went elsewhere meanwhile (see `unlockDidFinish`).
    func unlockFromDashboard() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.model.unlock()
            self.unlockDidFinish()
        }
    }

    /// The Touch ID / password prompt is gone (unlocked, cancelled or failed). It took key status, so
    /// the dashboard takes it back — but only if the user stayed: a click into another app, an app or
    /// Space switch while the prompt was up, or another app now in front closes the dashboard instead
    /// (it must not pull keyboard focus away from where the user went, nor show freshly decrypted clips there).
    private func unlockDidFinish() {
        guard dashboard.isVisible, let panel, model.phase != .unlocking else { return }
        if leftDuringUnlock || anotherAppCameForward() {
            closeDashboard()
            return
        }
        panel.makeKeyAndOrderFront(nil)
    }

    /// A regular app other than the one the dashboard opened over (and other than us) is in front.
    private func anotherAppCameForward() -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication else { return false }
        let pid = front.processIdentifier
        return pid != ProcessInfo.processInfo.processIdentifier && pid != openedOverPID && front.activationPolicy == .regular
    }

    // MARK: Picking (↩ / click and ⌘↩ — the Quick Panel's keys)

    /// ↩ or a click: a clip is pasted into the app you were in (copied when the dashboard was opened
    /// over Paste Engine's own windows); a prompt is pasted, or its fill form opens first.
    func pick(_ item: DashboardState.Result) {
        switch item.kind {
        case let .clip(clip):
            if dashboard.hasPasteTarget { pasteClip(clip) } else { copyClip(clip) }
        case let .prompt(prompt):
            usePrompt(prompt, action: .paste)
        }
    }

    /// ⌘↩ or the row's Copy button: copied, never pasted.
    func copyItem(_ item: DashboardState.Result) {
        switch item.kind {
        case let .clip(clip): copyClip(clip)
        case let .prompt(prompt): usePrompt(prompt, action: .copy)
        }
    }

    private func pasteClip(_ clip: ClipItem) {
        closeDashboard(animated: false)
        Task { @MainActor [model] in
            try? await Task.sleep(for: .milliseconds(40))  // let the app you were in take its keyboard focus back
            await model.paste(clip)
        }
    }

    private func copyClip(_ clip: ClipItem) {
        perform { [model] in Task { await model.copy(clip) } }
    }

    /// A prompt picked in the dashboard: prompts with fields open the Quick Panel's fill form (with the
    /// action preset); others are pasted into the app you were in — or copied, for ⌘↩ and when the
    /// dashboard was opened over Paste Engine's own windows.
    func usePrompt(_ prompt: Prompt, action: PromptAction = .paste) {
        let needsFill = PromptTemplate.variables(in: prompt.body).contains { !$0.isBuiltin }
        let canPaste = dashboard.hasPasteTarget && !NSApp.isActive
        closeDashboard(animated: false)
        if needsFill {
            model.windows.showPanel(.prompts, preselectPrompt: prompt.id, fill: true, fillAction: action)
            return
        }
        let effective: PromptAction = action == .paste && !canPaste ? .copy : action
        Task { @MainActor [model] in
            if effective == .paste {
                try? await Task.sleep(for: .milliseconds(40))  // let the app you were in take its keyboard focus back
            }
            var resolved = model.resolveTemplateContext()
            let front = NSWorkspace.shared.frontmostApplication
            if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                resolved.context.frontmostAppName = front?.localizedName
            }
            await model.run(prompt, action: effective, context: resolved.context, clipboardWithheld: resolved.clipboardWithheld)
        }
    }

    /// Height the content reported (the panel follows it, top edge fixed). SwiftUI reports sizes from
    /// inside its layout pass, and resizing the window there re-enters AppKit layout — so the panel
    /// follows on the next run-loop turn, once per burst. Before it shows, `showDashboard` sizes it.
    func dashboardHeightDidChange() {
        guard !heightUpdateScheduled else { return }
        heightUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.heightUpdateScheduled = false
                guard let panel = self.panel, self.dashboard.isVisible, panel.isVisible else { return }
                panel.setContentHeight(self.dashboard.totalHeight, animated: true)
            }
        }
    }

    private func makePanel() -> DashboardPanel {
        let panel = DashboardPanel()
        panel.setContent(DashboardView(model: model, state: dashboard, controller: self))
        panel.onResignKey = { [weak self] in
            guard let self else { return }
            // The Touch ID sheet takes key status while unlocking — that is not "clicked away".
            guard self.model.phase != .unlocking, !self.menuIsOpen else { return }
            self.closeDashboard()
        }
        panel.onCancel = { [weak self] in self?.handleEscape() }
        self.panel = panel
        return panel
    }

    /// The status item button's window frame, when it is really on a screen.
    private func anchorFrame() -> NSRect? {
        guard let item = statusItem, item.isVisible, let window = item.button?.window else { return nil }
        let verdict = StatusItemVisibility.verdict(itemFrame: window.frame, screens: StatusItemVisibility.screens())
        return verdict.isObscured ? nil : window.frame
    }

    private enum OutsideEvent {
        case click(NSPoint)
        case appActivated(NSRunningApplication?)
        case spaceChanged
    }

    /// A click elsewhere or another app / Space coming forward closes the dashboard. While the Touch ID
    /// prompt it started is up (another process) nothing closes — but leaving for another app is
    /// remembered, so the dashboard doesn't grab focus back once the prompt is gone.
    private func handleOutsideEvent(_ event: OutsideEvent) {
        guard dashboard.isVisible else { return }
        guard model.phase == .unlocking else {
            closeDashboard()
            return
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        switch event {
        case let .click(point):
            // Clicks on the Touch ID prompt (a system agent, not a regular app) don't count; a click on
            // another app's window or on the desktop does.
            let windows = StatusItemVisibility.onScreenWindows()
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            if let pid = StatusItemVisibility.ownerPID(at: point, windows: windows, primaryHeight: primaryHeight) {
                if pid != ownPID, NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular {
                    leftDuringUnlock = true
                }
            } else {
                leftDuringUnlock = true
            }
        case let .appActivated(app):
            if let app, app.processIdentifier != ownPID, app.activationPolicy == .regular,
               app.processIdentifier != openedOverPID {
                leftDuringUnlock = true
            }
        case .spaceChanged:
            leftDuringUnlock = true
        }
    }

    private func handleEscape() {
        if !dashboard.query.isEmpty {
            dashboard.query = ""
            dashboard.refreshResults(model)
        } else {
            closeDashboard()
        }
    }

    // MARK: Dashboard events

    private func installEventMonitors() {
        removeEventMonitors()
        // A click anywhere else — another app, the desktop, another menu bar item — closes it.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            let location = NSEvent.mouseLocation
            MainActor.assumeIsolated { self?.handleOutsideEvent(.click(location)) }
        }) { eventMonitors.append(global) }
        // A click in one of our own windows (Library, Settings) closes it too; the icon toggles it.
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.dashboard.isVisible else { return }
                if event.window === self.panel || event.window === self.statusItem?.button?.window { return }
                self.closeDashboard()
            }
            return event
        }) { eventMonitors.append(local) }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.handleKey(event) ?? false }
            return handled ? nil : event
        }
    }

    private func removeEventMonitors() {
        for monitor in eventMonitors { NSEvent.removeMonitor(monitor) }
        eventMonitors = []
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// ↑ ↓ select (search results, or the recent clips and favorite prompts), ↩ picks, ⌘↩ copies,
    /// ↩ unlocks a locked vault, ⎋ clears the search then closes, ⌘, ⌘O ⌘Q ⌘W like the app menu.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard dashboard.isVisible, let panel, event.window === panel, panel.isKeyWindow else { return false }
        if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let isReturn = event.keyCode == 36 || event.keyCode == 76  // ↩ ⌅
        if flags == .command {
            if isReturn, model.phase == .unlocked, let item = dashboard.selectedItem(model) {
                copyItem(item)
                return true
            }
            switch event.charactersIgnoringModifiers?.lowercased() ?? "" {
            case ",": perform { [model] in model.windows.showSettings() }; return true
            case "o": perform { [model] in model.windows.showLibrary() }; return true
            case "q": NSApp.terminate(nil); return true
            case "w": closeDashboard(); return true
            default: return false
            }
        }
        guard flags.isEmpty || flags == .shift else { return false }
        switch event.keyCode {
        case 53:  // ⎋
            handleEscape()
            return true
        case 125, 126:  // ↓ ↑
            guard model.phase == .unlocked else { return false }
            let count = dashboard.items(for: model).count
            guard count > 0 else { return false }
            dashboard.moveSelection(by: event.keyCode == 125 ? 1 : -1, count: count)
            return true
        case 36, 76:
            switch model.phase {
            case .locked:
                unlockFromDashboard()
                return true
            case .failed:
                Task { [model] in await model.reopenVault(interactive: true) }
                return true
            case .unlocked:
                guard let item = dashboard.selectedItem(model) else { return false }
                pick(item)
                return true
            case .starting, .unlocking:
                return false
            }
        default:
            return false
        }
    }

    // MARK: Menu (right-click / ⌃-click)

    /// After the current event is handled, so the menu doesn't run its tracking loop inside an event monitor.
    private func showMenuSoon() {
        DispatchQueue.main.async { [weak self] in self?.showMenu() }
    }

    private func showMenu() {
        guard let item = statusItem, let button = item.button, item.isVisible else { return }
        item.menu = makeMenu()
        menuIsOpen = true
        button.performClick(nil)  // tracks the menu in the menu bar's own style
        item.menu = nil
    }

    func menuDidClose(_ menu: NSMenu) {
        menuIsOpen = false
    }

    private func makeMenu() -> NSMenu {
        let prefs = model.preferences
        let menu = NSMenu(title: AppEnvironment.appName)
        menu.delegate = self
        menu.autoenablesItems = false
        menu.addItem(menuItem("Open Dashboard", symbol: "rectangle.grid.2x2", action: #selector(menuOpenDashboard)))
        menu.addItem(.separator())
        menu.addItem(menuItem("Clipboard History", symbol: "doc.on.clipboard", action: #selector(menuClipboard),
                              combo: prefs.clipboardHotKey))
        menu.addItem(menuItem("Prompts", symbol: "sparkles", action: #selector(menuPrompts), combo: prefs.promptsHotKey))
        menu.addItem(menuItem("Open Library…", symbol: "books.vertical", action: #selector(menuLibrary)))
        menu.addItem(.separator())
        menu.addItem(menuItem(model.isCapturePaused ? "Resume Recording" : "Pause Recording",
                              symbol: model.isCapturePaused ? "record.circle" : "pause.circle",
                              action: #selector(menuTogglePause)))
        if prefs.requireUnlock {
            let lock = menuItem("Lock Now", symbol: "lock", action: #selector(menuLock))
            lock.isEnabled = model.isUnlocked
            menu.addItem(lock)
        }
        menu.addItem(.separator())
        let settings = menuItem("Settings…", symbol: "gearshape", action: #selector(menuSettings))
        settings.keyEquivalent = ","
        settings.keyEquivalentModifierMask = .command
        menu.addItem(settings)
        let quit = menuItem("Quit \(AppEnvironment.appName)", symbol: "power", action: #selector(menuQuit))
        quit.keyEquivalent = "q"
        quit.keyEquivalentModifierMask = .command
        menu.addItem(quit)
        return menu
    }

    private func menuItem(_ title: String, symbol: String, action: Selector, combo: KeyCombo? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        if let combo, let key = combo.keyCaps.last, key.count == 1 {
            // Shown for reference; the global shortcut itself is handled by HotKeyCenter.
            item.keyEquivalent = key.lowercased()
            item.keyEquivalentModifierMask = Self.modifierFlags(combo.carbonModifiers)
        }
        return item
    }

    static func modifierFlags(_ carbon: UInt32) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbon & KeyCombo.cmd != 0 { flags.insert(.command) }
        if carbon & KeyCombo.shift != 0 { flags.insert(.shift) }
        if carbon & KeyCombo.option != 0 { flags.insert(.option) }
        if carbon & KeyCombo.control != 0 { flags.insert(.control) }
        return flags
    }

    @objc private func menuOpenDashboard() {
        // After the menu has closed, so the dashboard can take key status.
        DispatchQueue.main.async { [weak self] in self?.showDashboard() }
    }
    @objc private func menuClipboard() { model.windows.showPanel(.clipboard) }
    @objc private func menuPrompts() { model.windows.showPanel(.prompts) }
    @objc private func menuLibrary() { model.windows.showLibrary() }
    @objc private func menuTogglePause() { model.setCapturePaused(!model.isCapturePaused) }
    @objc private func menuLock() { model.lock() }
    @objc private func menuSettings() { model.windows.showSettings() }
    @objc private func menuQuit() { NSApp.terminate(nil) }

    // MARK: Visibility (is the icon really in the menu bar?)

    private func startVisibilityChecks() {
        // Once laid out, then every minute (cheap: a few frame comparisons and one window list).
        scheduleRecheck(after: 2.5)
        visibilityTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkVisibility() }
        }
        visibilityTimer?.tolerance = 10
    }

    private func scheduleRecheck(after seconds: Double) {
        recheckTask?.cancel()
        recheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.checkVisibility()
        }
    }

    private func observeSystem() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.closeDashboard(animated: false)
                self?.scheduleRecheck(after: 1.5)
            }
        })
        let workspace = NSWorkspace.shared.notificationCenter
        // Switching apps or Spaces closes the dashboard, like a menu.
        observers.append(workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.handleOutsideEvent(.appActivated(app)) }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleOutsideEvent(.spaceChanged)
                // Back from a full-screen Space: the menu bar (and the icon) are back — look again.
                self?.scheduleRecheck(after: 2)
            }
        })
        // Displays asleep: nothing to judge until they wake. Waking is *not* unlocking — the lock
        // screen may still be up, so it only schedules a check that the lock flag still gates.
        observers.append(workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isDisplayAsleep = true
                self?.closeDashboard(animated: false)
            }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isDisplayAsleep = false
                self?.scheduleRecheck(after: 3)
            }
        })
        // Locked (or another user's session in front): only an unlock / the session coming back clears it.
        observers.append(workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isScreenLocked = true
                self?.closeDashboard(animated: false)
            }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isScreenLocked = false
                self?.scheduleRecheck(after: 3)
            }
        })
        let distributed = DistributedNotificationCenter.default()
        observers.append(distributed.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isScreenLocked = true
                self?.closeDashboard(animated: false)
            }
        })
        observers.append(distributed.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isScreenLocked = false
                self?.scheduleRecheck(after: 3)
            }
        })
    }

    /// Whether a visibility reading can mean anything right now: not while the screen is locked (by
    /// notification, or as the login session reports it), the displays sleep, or the menu bar is hidden.
    private var canJudgeVisibility: Bool {
        !isScreenLocked && !isDisplayAsleep && !StatusItemVisibility.isSessionLocked() && NSMenu.menuBarVisible()
    }

    /// The current reading (no side effects).
    func currentAssessment() -> StatusItemVisibility.Assessment {
        let frame = statusItem?.button?.window?.frame
        let verdict = StatusItemVisibility.verdict(itemFrame: frame, screens: StatusItemVisibility.screens())
        return StatusItemVisibility.assess(verdict, menuBarOnScreen: StatusItemVisibility.menuBarOnScreen(near: frame))
    }

    /// Asks whether macOS shows the item right now. Two "hidden" readings in a row (a few seconds
    /// apart) are needed before it is reported, so layout moments (Space switches, display changes,
    /// a menu bar sliding in) never raise a false alarm; readings taken while the menu bar is away
    /// count for nothing. Logs booleans only.
    func checkVisibility() {
        guard let item = statusItem, item.isVisible, model.preferences.showMenuBarIcon else {
            obscuredStreak = 0
            setObscured(false)  // hidden on purpose: nothing to report
            return
        }
        guard canJudgeVisibility else { return }
        switch currentAssessment() {
        case .inconclusive:
            return
        case .visible:
            obscuredStreak = 0
            rememberVisiblePosition()
            setObscured(false)
        case .hidden:
            obscuredStreak += 1
            guard obscuredStreak >= 2 else {
                scheduleRecheck(after: 4)
                return
            }
            // First time it is found hidden: move it next to the system items ourselves (once).
            let defaults = AppEnvironment.defaults
            if !defaults.bool(forKey: Self.autoPlacedKey) {
                defaults.set(true, forKey: Self.autoPlacedKey)
                Log.ui.info("Menu bar icon hidden — moving it next to the system items")
                moveNextToSystemItems()
                return
            }
            setObscured(true)
        }
    }

    /// Keeps the spot where the icon is seen (a ⌘-dragged one included) for the next time it is shown.
    private func rememberVisiblePosition() {
        guard let position = UserDefaults.standard.object(forKey: Self.positionKey) as? Double, position > 0 else { return }
        let defaults = AppEnvironment.defaults
        if defaults.object(forKey: Self.lastVisiblePositionKey) as? Double != position {
            defaults.set(position, forKey: Self.lastVisiblePositionKey)
        }
    }

    private func setObscured(_ obscured: Bool) {
        let defaults = AppEnvironment.defaults
        if !obscured, defaults.bool(forKey: Self.hintShownKey) {
            defaults.removeObject(forKey: Self.hintShownKey)  // a later hidden episode is reported again
        }
        guard model.isMenuBarIconObscured != obscured else { return }
        model.setMenuBarIconObscured(obscured)
        Log.ui.info("Menu bar icon obscured: \(obscured, privacy: .public)")
        guard obscured, !hintShownThisLaunch, !defaults.bool(forKey: Self.hintShownKey) else { return }
        defaults.set(true, forKey: Self.hintShownKey)
        hintShownThisLaunch = true
        let hotKey = model.preferences.clipboardHotKey.displayString
        HUD.show("Menu bar is full — \(AppEnvironment.appName)'s icon is hidden. Press \(hotKey) or ⌘-drag icons to make room.",
                 systemImage: "menubar.rectangle", duration: 6)
    }
}

extension DashboardState {
    /// Called when the vault leaves the unlocked phase while the dashboard may be showing.
    func dropDerivedDataIfLocked(_ model: AppModel) {
        guard model.phase != .unlocked else { return }
        dropDerivedData()
    }
}
