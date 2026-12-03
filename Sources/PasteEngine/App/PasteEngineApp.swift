import AppKit
import SwiftUI

@main
enum Main {
    static func main() {
        if AppEnvironment.isSelfTest {
            _ = NSApplication.shared
            Task { @MainActor in
                let passed = await SelfTestRunner.runAll()
                exit(passed ? 0 : 1)
            }
            // Not dispatchMain(): that parks the main thread, and AppKit work must stay on it.
            while true { RunLoop.main.run() }
        }
        // Before any AppModel / RecordStore exists: opening the store cleans up temp files, which
        // would break the writes of an instance that is already running.
        InstanceLock.acquireOrExit()
        PasteEngineApp.main()
    }
}

/// One process per vault. Held with `flock` on `AppEnvironment.instanceLockFile` for the life of
/// the process (the kernel releases it on exit or crash, so a stale lock can't happen). A second
/// copy — another build, `open -n`, a second plain `--demo` run — activates the running one and
/// quits before touching anything. Snapshot runs each get their own folder, so they never collide.
enum InstanceLock {
    nonisolated(unsafe) private static var descriptor: Int32 = -1

    static func acquireOrExit() {
        let directory = AppEnvironment.supportDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let path = AppEnvironment.instanceLockFile.path
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            // Can't create the lock file (unusual): fall back to the bundle-ID check at launch.
            Log.app.error("Instance lock unavailable (errno \(errno, privacy: .public))")
            return
        }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let owner = runningOwner(fd)
            close(fd)
            if let owner { owner.activate() }
            FileHandle.standardError.write(Data("\(AppEnvironment.appName) is already running\(owner.map { " (pid \($0.processIdentifier))" } ?? ""); quitting.\n".utf8))
            exit(0)
        }
        // Record our PID so a second instance can bring this one to the front.
        _ = ftruncate(fd, 0)
        let pid = Data("\(ProcessInfo.processInfo.processIdentifier)\n".utf8)
        _ = pid.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, 0) }
        descriptor = fd  // never closed: the lock lives as long as the process
    }

    static var isHeld: Bool { descriptor >= 0 }

    private static func runningOwner(_ fd: Int32) -> NSRunningApplication? {
        var buffer = [UInt8](repeating: 0, count: 32)
        let count = pread(fd, &buffer, buffer.count, 0)
        guard count > 0,
              let text = String(bytes: buffer[0..<count], encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        return NSRunningApplication(processIdentifier: pid)
    }
}

struct PasteEngineApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        AppModel.bootstrap()
        _model = State(initialValue: AppModel.shared)
    }

    var body: some Scene {
        // The menu bar icon and its dashboard are AppKit (`StatusBarController`, installed by
        // `AppModel.start()`): a real NSStatusItem with a custom template icon, left click → dashboard,
        // right-click → menu. SwiftUI only needs a scene to host the app menu's commands.
        Settings {
            EmptyView()
        }
        .commands {
            // While the Library is open the app has a main menu: give it the standard Settings… / ⌘,.
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { model.windows.showSettings() }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The instance lock already decided in `main`; this is only the fallback when it couldn't be taken.
        if !AppEnvironment.isDemo, !InstanceLock.isHeld, Self.anotherInstanceIsRunning() {
            NSApp.terminate(nil)
            return
        }
        MainActor.assumeIsolated {
            AppModel.bootstrap()
            Task { await AppModel.shared.start() }
        }
    }

    /// Reopening the app (Finder, Spotlight, Dock) shows the Library — the only way in when the
    /// menu bar icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { AppModel.shared.windows.showLibrary() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Let pending encrypted writes finish before quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = MainActor.assumeIsolated({ AppModel.shared }) else { return .terminateNow }
        // Editors save their last edit synchronously inside `post` (block observers), before the queue is drained.
        NotificationCenter.default.post(name: .flushPendingEdits, object: nil)
        Task { @MainActor in
            // A secret we pasted must not outlive the app on the clipboard (its timed wipe dies with us).
            model.clearPendingSensitivePasteboard()
            await model.flush()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private static func anotherInstanceIsRunning() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0 != NSRunningApplication.current }
        if let existing = others.first {
            existing.activate()
            return true
        }
        return false
    }
}

/// Runs every module's self tests (`PasteEngine --self-test`).
@MainActor
enum SelfTestRunner {
    static func runAll() async -> Bool {
        var results: [SelfTestResult] = []
        results += await SecuritySelfTests.run()
        results += await ClipboardSelfTests.run()
        results += await PromptSelfTests.run()
        results += await SystemSelfTests.run()
        results += await DesignSystemSelfTests.run()
        results += await QuickPanelSelfTests.run()
        results += await AppSelfTests.run()
        results += await StatusBarSelfTests.run()
        let failed = results.filter { !$0.passed }
        for result in results {
            let detail = result.detail.isEmpty ? "" : " — \(result.detail)"
            print("\(result.passed ? "✓" : "✗") [\(result.module)] \(result.name)\(detail)")
        }
        print("\(results.count - failed.count)/\(results.count) passed")
        return failed.isEmpty
    }
}
