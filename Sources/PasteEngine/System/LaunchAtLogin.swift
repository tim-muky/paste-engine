import Foundation
import ServiceManagement

/// "Launch at login" through `SMAppService.mainApp` (macOS 13+). The app must run from its bundle
/// (ideally /Applications) for registration to succeed.
@MainActor
enum LaunchAtLogin {
    /// macOS's login item state for this app.
    static var status: SMAppService.Status { SMAppService.mainApp.status }

    /// True only when the login item is registered and allowed by the user.
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// `/Applications/…` or `~/Applications/…`, never a translocated (quarantined) copy, a disk image
    /// or a build folder — the only places a login item makes sense.
    nonisolated static func isInApplicationsFolder(_ bundlePath: String) -> Bool {
        let path = (bundlePath as NSString).resolvingSymlinksInPath
        if path.contains("/AppTranslocation/") { return false }
        let userApplications = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true).path
        return path.hasPrefix("/Applications/") || path.hasPrefix(userApplications + "/")
    }

    /// Registered, but the user switched it off in System Settings › General › Login Items.
    static var requiresApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    /// Human-readable status for Settings / diagnostics.
    static var statusDescription: String {
        switch SMAppService.mainApp.status {
        case .enabled: "Enabled"
        case .notRegistered: "Off"
        case .requiresApproval: "Needs approval in System Settings"
        case .notFound: "Unavailable"
        @unknown default: "Unknown"
        }
    }

    /// Registers / unregisters the app as a login item. Returns true when the requested state was
    /// reached (`on` → `.enabled`; off → not enabled). Failures are logged with their error code.
    @discardableResult
    static func setEnabled(_ on: Bool) -> Bool {
        let service = SMAppService.mainApp
        let before = service.status
        if on, before == .enabled { return true }
        if !on, before == .notRegistered || before == .notFound { return true }
        do {
            if on {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            let nsError = error as NSError
            Log.app.error("""
                Launch at login \(on ? "register" : "unregister", privacy: .public) failed: \
                \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public) \
                (status \(before.rawValue, privacy: .public))
                """)
            return on ? service.status == .enabled : service.status != .enabled
        }
        let after = service.status
        if on, after == .requiresApproval {
            Log.app.notice("Launch at login registered but needs approval in System Settings")
        }
        Log.app.info("Launch at login \(on ? "enabled" : "disabled", privacy: .public) (status \(after.rawValue, privacy: .public))")
        return on ? after == .enabled : after != .enabled
    }

    /// Opens System Settings › General › Login Items (for the `.requiresApproval` case).
    static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
