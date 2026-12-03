import SwiftUI
// Stand-ins used by scripts/ui-snapshot.sh while the real Settings / Onboarding / menu bar dashboard UI is being built.
struct SettingsView: View {
    let model: AppModel
    var body: some View { Text("Settings (stub)").frame(minWidth: 680, minHeight: 480) }
}
struct OnboardingView: View {
    let model: AppModel
    var body: some View { Text("Onboarding (stub)").frame(width: 560, height: 620) }
}
struct DashboardView: View {
    init(model: AppModel, state: DashboardState, controller: StatusBarController?) {}
    var body: some View { Text("Dashboard (stub)").frame(width: 380, height: 400) }
}
@MainActor enum SettingsSnapshots {
    static func shots(_ model: AppModel) -> [SnapshotShot] { [] }
}
