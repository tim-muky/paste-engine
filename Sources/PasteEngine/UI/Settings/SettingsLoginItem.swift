import AppKit
import ServiceManagement
import SwiftUI

/// What macOS will actually do at login, read from `SMAppService`, not from the stored preference.
///
/// `Preferences.launchAtLogin` stays the user's *intent* (so a later move to Applications still
/// registers automatically); the "Open at login" switches in Settings and Onboarding show this
/// *reality*, plus a one-line reason when the two differ.
@MainActor
struct SettingsLoginItemState: Equatable {
    var status: SMAppService.Status
    var isInApplicationsFolder: Bool

    /// Why the login item isn't working, phrased as what to do about it.
    enum Problem: Equatable {
        /// Registered, but switched off in System Settings › General › Login Items.
        case needsApproval
        /// Running from outside /Applications or ~/Applications (Downloads, a DMG, App Translocation…).
        case notInApplications

        var message: String {
            switch self {
            case .needsApproval: "Needs approval in System Settings."
            case .notInApplications: "Move Paste Engine to Applications to enable."
            }
        }
    }

    static func current() -> SettingsLoginItemState {
        SettingsLoginItemState(status: LaunchAtLogin.status,
                               isInApplicationsFolder: isInApplicationsFolder(Bundle.main.bundlePath))
    }

    /// `/Applications/…` or `~/Applications/…`, but never a translocated (quarantined) copy.
    nonisolated static func isInApplicationsFolder(_ bundlePath: String) -> Bool {
        LaunchAtLogin.isInApplicationsFolder(bundlePath)
    }

    /// Switch position. Demo runs never register a login item, so they show the stored preference.
    func isOn(preference: Bool) -> Bool {
        AppEnvironment.isDemo ? preference : status == .enabled
    }

    var problem: Problem? {
        guard !AppEnvironment.isDemo, status != .enabled else { return nil }
        if status == .requiresApproval { return .needsApproval }
        if !isInApplicationsFolder { return .notInApplications }
        return nil
    }
}

extension View {
    /// Keeps `state` in sync with macOS: on appear, and whenever the app becomes active again
    /// (e.g. coming back from System Settings › Login Items).
    func trackingLoginItem(_ state: Binding<SettingsLoginItemState>) -> some View {
        onAppear { state.wrappedValue = .current() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                let fresh = SettingsLoginItemState.current()
                if fresh != state.wrappedValue { state.wrappedValue = fresh }
            }
    }
}

/// "Open at login" switch bound to the real login-item state, with the fix-it button when macOS
/// needs the user's approval. Used by Settings › General and the last onboarding page.
struct SettingsLoginItemControls: View {
    let model: AppModel
    @Binding var state: SettingsLoginItemState

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            if state.problem == .needsApproval {
                Button("Open Login Items…") { LaunchAtLogin.openSystemSettings() }
                    .controlSize(.small)
                    .transition(.opacity)
            }
            Toggle("Open at login", isOn: Binding(
                get: { state.isOn(preference: model.preferences.launchAtLogin) },
                set: { enabled in
                    model.setLaunchAtLogin(enabled)
                    state = .current()
                }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
        }
    }
}
